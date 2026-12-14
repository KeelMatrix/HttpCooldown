namespace KeelMatrix.HttpCooldown;

/// <summary>Coordinates asynchronous admissions for one caller-selected pool within a process.</summary>
/// <remarks>
/// Share one instance between clients with the same provider quota. Use separate gates for distinct quotas.
/// Admission is decided under a lock. Later observations cannot revoke already-admitted calls.
/// </remarks>
public sealed class CooldownGate
{
    private static readonly CooldownWaitResult ImmediateAdmission = new(false, TimeSpan.Zero);

    private readonly Lock sync = new();
    private readonly TimeProvider clock;
    private readonly int maximumWaiters;
    private readonly TimeSpan maximumCooldown;

    private long pauseStarted;
    private TimeSpan pauseDuration;
    private bool suspended;
    private ulong suspensionVersion;
    private int waiterCount;
    private TaskCompletionSource? wakeWaiters;

    /// <summary>Creates a gate with its own state and a snapshot of the supplied limits.</summary>
    /// <param name="options">Limits for this pool.</param>
    /// <param name="timeProvider">An optional caller-owned clock and timer provider. Null uses the system provider.</param>
    /// <exception cref="ArgumentNullException"><paramref name="options"/> is null.</exception>
    public CooldownGate(CooldownOptions options, TimeProvider? timeProvider = null)
    {
        ArgumentNullException.ThrowIfNull(options);
        maximumWaiters = options.MaximumWaiters;
        maximumCooldown = options.MaximumCooldown;
        clock = timeProvider ?? TimeProvider.System;
    }

    /// <summary>Waits for admission, using one slot only if the gate is paused.</summary>
    /// <param name="cancellationToken">Cancels a pending admission, including an already-cancelled immediate call.</param>
    /// <returns>Whether a slot was used and the monotonic time spent waiting.</returns>
    /// <remarks>
    /// Timer creation and arming count toward the monotonic deadline. Positive delays round up to whole milliseconds.
    /// The timer provider and scheduler determine when a pending waiter wakes to recheck admission.
    /// </remarks>
    /// <exception cref="CooldownQueueFullException">The gate was paused with all waiting slots in use.</exception>
    /// <exception cref="CooldownSuspendedException">The gate was suspended before admission.</exception>
    /// <exception cref="OperationCanceledException">Cancellation won before admission.</exception>
    public async ValueTask<CooldownWaitResult> WaitAsync(CancellationToken cancellationToken = default)
    {
        bool hasSlot = false;
        long started = 0;
        ulong initialSuspensionVersion = 0;
        try
        {
            while (true)
            {
                Task wake;
                long sampledAt;
                TimeSpan remaining;
                lock (sync)
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    if (suspended || (hasSlot && initialSuspensionVersion != suspensionVersion))
                        throw new CooldownSuspendedException();

                    sampledAt = clock.GetTimestamp();
                    remaining = RemainingAt(sampledAt);
                    if (remaining == TimeSpan.Zero)
                    {
                        cancellationToken.ThrowIfCancellationRequested();
                        if (!hasSlot)
                            return ImmediateAdmission;

                        TimeSpan elapsed = clock.GetElapsedTime(started, sampledAt);
                        waiterCount--;
                        hasSlot = false;
                        return new CooldownWaitResult(true, elapsed);
                    }

                    if (!hasSlot)
                    {
                        if (waiterCount == maximumWaiters)
                            throw new CooldownQueueFullException();

                        started = sampledAt;
                        initialSuspensionVersion = suspensionVersion;
                        waiterCount++;
                        hasSlot = true;
                    }

                    wakeWaiters ??= new(TaskCreationOptions.RunContinuationsAsynchronously);
                    wake = wakeWaiters.Task;
                }

                await DelayOrWakeAsync(sampledAt, remaining, wake, cancellationToken).ConfigureAwait(false);
            }
        }
        finally
        {
            if (hasSlot)
            {
                lock (sync)
                    waiterCount--;
            }
        }
    }

    /// <summary>Records a duration without moving an existing deadline earlier.</summary>
    /// <param name="delay">A monotonic pause duration. A valid duration over the configured maximum suspends the gate.</param>
    /// <returns>
    /// <see cref="CooldownObservation.Past"/> for a negative duration.
    /// <see cref="CooldownObservation.Suspended"/> if a nonnegative duration finds the gate suspended
    /// or exceeds the maximum.
    /// Otherwise, <see cref="CooldownObservation.Recorded"/>. Zero and shorter durations leave the deadline in place.
    /// </returns>
    public CooldownObservation Observe(TimeSpan delay)
    {
        if (delay < TimeSpan.Zero)
            return CooldownObservation.Past;

        lock (sync)
        {
            if (suspended)
                return CooldownObservation.Suspended;

            if (delay > maximumCooldown)
            {
                suspended = true;
                suspensionVersion++;
                WakeWaiters();
                return CooldownObservation.Suspended;
            }

            if (delay > TimeSpan.Zero)
            {
                long now = clock.GetTimestamp();
                if (delay > RemainingAt(now))
                {
                    pauseStarted = now;
                    pauseDuration = delay;
                }
            }

            return CooldownObservation.Recorded;
        }
    }

    /// <summary>Observes a single Retry-After field on HTTP 429 or 503.</summary>
    /// <param name="response">A caller-owned response. Only status and Retry-After are inspected.</param>
    /// <returns>
    /// <see cref="CooldownObservation.IgnoredStatus"/>, <see cref="CooldownObservation.MissingHeader"/>,
    /// <see cref="CooldownObservation.InvalidHeader"/>, or <see cref="CooldownObservation.Past"/>
    /// when the response cannot record a pause. These outcomes leave the gate unchanged, even while suspended.
    /// A valid nonnegative delay follows the same rules as <see cref="Observe(TimeSpan)"/>.
    /// </returns>
    /// <exception cref="ArgumentNullException"><paramref name="response"/> is null.</exception>
    /// <remarks>
    /// Accepts ASCII delta-seconds and all three HTTP-date forms. The gate inspects the header representation
    /// exposed by .NET. HTTP dates must represent valid calendar times from year 1900 through 9999.
    /// A leap-second value must denote a recorded UTC insertion. HTTP-date conversion uses the supplied UTC clock.
    /// Waiting uses monotonic time.
    /// </remarks>
    public CooldownObservation Observe(HttpResponseMessage response)
    {
        ArgumentNullException.ThrowIfNull(response);
        CooldownObservation parsed = RetryAfter.Read(response, maximumCooldown, clock, out TimeSpan delay);
        return parsed == CooldownObservation.Recorded ? Observe(delay) : parsed;
    }

    /// <summary>Gets a snapshot of effective state, remaining time and pending admissions.</summary>
    public CooldownStatus GetStatus()
    {
        lock (sync)
        {
            if (suspended)
                return new(CooldownState.Suspended, null, waiterCount);

            TimeSpan remaining = RemainingAt(clock.GetTimestamp());
            return new(remaining > TimeSpan.Zero ? CooldownState.Paused : CooldownState.Open, remaining, waiterCount);
        }
    }

    /// <summary>Clears the pause or suspension and wakes pending callers to recheck admission.</summary>
    /// <remarks>Call after determining it is appropriate to resume this pool. Waiters affected by suspension still fail.</remarks>
    public void Reset()
    {
        lock (sync)
        {
            suspended = false;
            pauseDuration = TimeSpan.Zero;
            WakeWaiters();
        }
    }

    private TimeSpan RemainingAt(long now)
    {
        if (pauseDuration == TimeSpan.Zero)
            return TimeSpan.Zero;

        TimeSpan elapsed = clock.GetElapsedTime(pauseStarted, now);
        return elapsed >= pauseDuration ? TimeSpan.Zero : pauseDuration - elapsed;
    }

    private void WakeWaiters()
    {
        wakeWaiters?.SetResult();
        wakeWaiters = null;
    }

    private async Task DelayOrWakeAsync(long sampledAt, TimeSpan remaining, Task wake, CancellationToken cancellationToken)
    {
        var elapsed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using CancellationTokenRegistration cancellation = cancellationToken.UnsafeRegister(
            static signal => ((TaskCompletionSource)signal!).TrySetResult(), elapsed);

        ITimer timer = clock.CreateTimer(static signal => ((TaskCompletionSource)signal!).TrySetResult(),
            elapsed, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);
        // Keep the slot until disposal completes, including on expiry. Only then may
        // a recheck rearm this waiter or release the slot to another waiter.
        await using (timer.ConfigureAwait(false))
        {
            // A relative timer can consume part of the interval inside Change.
            // Allow one correction on the same timer without spinning on a slow provider.
            const long ticksPerMillisecond = TimeSpan.TicksPerMillisecond;
            TimeSpan untilDeadline = remaining - clock.GetElapsedTime(sampledAt);
            for (int arm = 0; arm < 2; arm++)
            {
                if (untilDeadline <= TimeSpan.Zero || wake.IsCompleted || elapsed.Task.IsCompleted)
                    return;

                long timerTicks = (untilDeadline.Ticks + ticksPerMillisecond - 1) / ticksPerMillisecond * ticksPerMillisecond;
                if (!timer.Change(TimeSpan.FromTicks(timerTicks), Timeout.InfiniteTimeSpan))
                    throw new InvalidOperationException("The cooldown timer could not be armed.");

                untilDeadline = remaining - clock.GetElapsedTime(sampledAt);
                // An unchanged rounded delay would only move the wake later.
                if (untilDeadline.Ticks > timerTicks - ticksPerMillisecond)
                    break;
            }

            if (untilDeadline > TimeSpan.Zero)
                await Task.WhenAny(elapsed.Task, wake).ConfigureAwait(false);
        }
    }
}
