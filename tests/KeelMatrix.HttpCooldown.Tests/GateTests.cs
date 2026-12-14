namespace KeelMatrix.HttpCooldown.Tests;

public sealed class GateTests
{
    private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(10);

    [Theory]
    [InlineData(0, false)]
    [InlineData(1, true)]
    [InlineData(256, true)]
    [InlineData(4096, true)]
    [InlineData(4097, false)]
    public void WaiterLimits(int count, bool valid)
    {
        if (valid)
            Assert.Equal(count, new CooldownOptions(count).MaximumWaiters);
        else
            Assert.Throws<ArgumentOutOfRangeException>("maximumWaiters", () => new CooldownOptions(count));
    }

    [Theory]
    [InlineData(-1, false)]
    [InlineData(0, false)]
    [InlineData(1, true)]
    [InlineData(TimeSpan.TicksPerDay, true)]
    [InlineData(7 * TimeSpan.TicksPerDay, true)]
    [InlineData(7 * TimeSpan.TicksPerDay + 1, false)]
    public void DurationLimits(long ticks, bool valid)
    {
        var duration = TimeSpan.FromTicks(ticks);
        if (valid)
            Assert.Equal(duration, new CooldownOptions(maximumCooldown: duration).MaximumCooldown);
        else
            Assert.Throws<ArgumentOutOfRangeException>("maximumCooldown", () => new CooldownOptions(maximumCooldown: duration));
    }

    [Fact]
    public async Task DefaultsNullArgumentsAndOpenAdmission()
    {
        var options = new CooldownOptions();
        Assert.Equal(256, options.MaximumWaiters);
        Assert.Equal(TimeSpan.FromDays(1), options.MaximumCooldown);
        Assert.Throws<ArgumentNullException>("options", () => new CooldownGate(null!));
        Assert.Throws<ArgumentNullException>("gate", () => new CooldownHandler(null!));
        var gate = new CooldownGate(options);
        Assert.Throws<ArgumentNullException>("response", () => gate.Observe(null!));
        using var cancelled = new CancellationTokenSource();
        cancelled.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => gate.WaitAsync(cancelled.Token).AsTask());
        CooldownWaitResult result = await gate.WaitAsync();
        Assert.False(result.Waited);
        Assert.Equal(TimeSpan.Zero, result.ElapsedWait);
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
    }

    [Fact]
    public async Task MaximumDeadlineSurvivesShorterObservationAndSleeperRechecksExtension()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(), clock);
        gate.Observe(TimeSpan.FromSeconds(1));
        Task<CooldownWaitResult> waiting = gate.WaitAsync().AsTask();
        Assert.Equal(1, clock.LiveTimers);
        clock.Advance(TimeSpan.FromMilliseconds(500));
        gate.Observe(TimeSpan.FromSeconds(30));
        gate.Observe(TimeSpan.FromSeconds(1));
        clock.Advance(TimeSpan.FromMilliseconds(500));
        await WaitForCondition(() => clock.TimersArmed == 2 || waiting.IsCompleted);
        Assert.False(waiting.IsCompleted);
        Assert.Equal(TimeSpan.FromSeconds(29.5), gate.GetStatus().Remaining);
        clock.Advance(TimeSpan.FromSeconds(29.5));
        CooldownWaitResult result = await waiting.WaitAsync(Timeout);
        Assert.True(result.Waited);
        Assert.Equal(TimeSpan.FromSeconds(30.5), result.ElapsedWait);
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Fact]
    public async Task ExactMaximumQueuesAndOneTickOverSuspendsEvenWithImmediateReset()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1, TimeSpan.FromSeconds(1)), clock);
        Assert.Equal(CooldownObservation.Recorded, gate.Observe(TimeSpan.FromSeconds(1)));
        CooldownStatus snapshot = gate.GetStatus();
        Task<CooldownWaitResult> pending = gate.WaitAsync().AsTask();
        await Assert.ThrowsAsync<CooldownQueueFullException>(() => gate.WaitAsync().AsTask());
        AssertStatus(gate, CooldownState.Paused, TimeSpan.FromSeconds(1), 1);
        Assert.Equal(0, snapshot.WaiterCount);

        Assert.Equal(CooldownObservation.Suspended, gate.Observe(TimeSpan.FromSeconds(1) + TimeSpan.FromTicks(1)));
        Assert.Equal(CooldownObservation.Suspended, gate.Observe(TimeSpan.Zero));
        Assert.Equal(CooldownObservation.Suspended, gate.Observe(TimeSpan.FromTicks(1)));
        Assert.Equal(CooldownObservation.Past, gate.Observe(TimeSpan.FromTicks(-1)));
        Assert.Null(gate.GetStatus().Remaining);
        await Assert.ThrowsAsync<CooldownSuspendedException>(() => gate.WaitAsync().AsTask());
        gate.Reset();
        await Assert.ThrowsAsync<CooldownSuspendedException>(() => pending.WaitAsync(Timeout));
        Assert.False((await gate.WaitAsync()).Waited);
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Theory]
    [InlineData("expire")]
    [InlineData("cancel")]
    [InlineData("reset")]
    public async Task PositiveTickSchedulesOneMillisecondAndCleansUp(string outcome)
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(), clock);
        using var source = new CancellationTokenSource();
        gate.Observe(TimeSpan.FromTicks(1));
        Assert.Equal(0, clock.LiveTimers);

        // A timeout bounds the negative control: a zero-delay spin never yields.
        Task<CooldownWaitResult> waiting = Task.Run(async () => await gate.WaitAsync(source.Token));
        await WaitForCondition(() => clock.TimersArmed == 1 || waiting.IsCompleted);
        Assert.False(waiting.IsCompleted);
        Assert.Equal(TimeSpan.FromMilliseconds(1), clock.LastDueTime);

        if (outcome == "cancel")
        {
            source.Cancel();
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => waiting.WaitAsync(Timeout));
        }
        else
        {
            if (outcome == "reset")
                gate.Reset();
            else
                clock.Advance(TimeSpan.FromMilliseconds(1));

            CooldownWaitResult result = await waiting.WaitAsync(Timeout);
            Assert.True(result.Waited);
            Assert.Equal(outcome == "reset" ? TimeSpan.Zero : TimeSpan.FromMilliseconds(1), result.ElapsedWait);
        }

        Assert.Equal(0, gate.GetStatus().WaiterCount);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Fact]
    public async Task ConcurrentObservationsPreserveLargestAndSixtyFourWaitersTerminate()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(64), clock);
        gate.Observe(TimeSpan.FromSeconds(1));
        Task<CooldownWaitResult>[] waiters = Enumerable.Range(0, 64)
            .Select(_ => gate.WaitAsync().AsTask()).ToArray();
        await Task.WhenAll(Enumerable.Range(1, 64)
            .Select(seconds => Task.Run(() => gate.Observe(TimeSpan.FromSeconds(seconds))))).WaitAsync(Timeout);
        AssertStatus(gate, CooldownState.Paused, TimeSpan.FromSeconds(64), 64);

        clock.Advance(TimeSpan.FromSeconds(1));
        // Drive the final tick after the clock has registered all replacement timers.
        await WaitForCondition(() => clock.TimersArmed == 128 || waiters.Any(waiter => waiter.IsCompleted));
        Assert.All(waiters, w => Assert.False(w.IsCompleted));
        Assert.Equal(64, clock.LiveTimers);
        Assert.Equal(64, clock.TimersDisposed);
        clock.Advance(TimeSpan.FromSeconds(63));
        Assert.All(await Task.WhenAll(waiters).WaitAsync(Timeout), result =>
        {
            Assert.True(result.Waited);
            Assert.Equal(TimeSpan.FromSeconds(64), result.ElapsedWait);
        });
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
        Assert.Equal(64, clock.PeakTimers);
        Assert.Equal(128, clock.TimersCreated);
        Assert.Equal(clock.TimersCreated, clock.TimersDisposed);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Theory]
    [InlineData(false, 0)]
    [InlineData(false, 1)]
    [InlineData(true, 0)]
    [InlineData(true, 1)]
    public async Task DeadlineCrossedDuringTimerRegistrationStillWakesWaiter(bool rearm, int overshootTicks)
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        using var source = new CancellationTokenSource();
        TimeSpan interval = TimeSpan.FromSeconds(1);
        TimeSpan advanceDuringRegistration = interval + TimeSpan.FromTicks(overshootTicks);
        gate.Observe(interval);
        if (!rearm)
            clock.BeforeTimerCreate = () => clock.Advance(advanceDuringRegistration);

        Task<CooldownWaitResult> waiting = gate.WaitAsync(source.Token).AsTask();
        if (rearm)
        {
            gate.Observe(interval * 2);
            clock.BeforeTimerCreate = () => clock.Advance(advanceDuringRegistration);
            clock.Advance(interval);
        }

        CooldownWaitResult result;
        try
        {
            result = await waiting.WaitAsync(Timeout);
        }
        finally
        {
            source.Cancel();
        }

        Assert.True(result.Waited);
        Assert.Equal(advanceDuringRegistration + (rearm ? interval : TimeSpan.Zero), result.ElapsedWait);
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
        Assert.Equal(rearm ? 2 : 1, clock.TimersCreated);
        Assert.Equal(clock.TimersCreated, clock.TimersDisposed);
        Assert.Equal(1, clock.PeakTimers);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Theory]
    [InlineData(false, 0)]
    [InlineData(false, 9_000_000)]
    [InlineData(false, 9_999_999)]
    [InlineData(true, 0)]
    [InlineData(true, 9_000_000)]
    [InlineData(true, 9_999_999)]
    public async Task DelayedRegistrationArmsAgainstTheOriginalDeadline(bool rearm, int registrationTicks)
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        TimeSpan interval = TimeSpan.FromSeconds(1);
        TimeSpan lag = TimeSpan.FromTicks(registrationTicks);
        TimeSpan deadline = rearm ? interval * 2 : interval;
        using var callerTimeout = clock.CancelAfter(deadline + TimeSpan.FromMilliseconds(50));

        gate.Observe(interval);
        if (!rearm)
            clock.BeforeTimerCreate = () => clock.Advance(lag);

        Task<CooldownWaitResult> waiting = gate.WaitAsync(callerTimeout.Token).AsTask();
        if (rearm)
        {
            gate.Observe(deadline);
            clock.BeforeTimerCreate = () => clock.Advance(lag);
            clock.Advance(interval);
        }

        await WaitForCondition(() => clock.TimersArmed == (rearm ? 2 : 1) || waiting.IsCompleted);
        TimeSpan remaining = interval - lag;
        AssertStatus(gate, CooldownState.Paused, remaining, 1);
        TimeSpan rounded = TimeSpan.FromMilliseconds(Math.Ceiling(remaining.TotalMilliseconds));
        Assert.Equal(rounded, clock.LastDueTime);
        clock.Advance(rounded);
        Assert.Equal(deadline + rounded - remaining, (await waiting.WaitAsync(Timeout)).ElapsedWait);
        Assert.False(callerTimeout.IsCancellationRequested);
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
        Assert.Equal(1, clock.PeakTimers);
        Assert.Equal(clock.TimersCreated, clock.TimersDisposed);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Theory]
    [InlineData("reset")]
    [InlineData("cancel")]
    [InlineData("suspend")]
    public async Task TerminalSignalDuringRegistrationReleasesTheTimerAndSlot(string signal)
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        using var source = new CancellationTokenSource();
        TimeSpan interval = TimeSpan.FromSeconds(1);
        gate.Observe(interval);
        clock.BeforeTimerCreate = () =>
        {
            clock.Advance(interval / 2);
            if (signal == "reset")
                gate.Reset();
            else if (signal == "cancel")
                source.Cancel();
            else
                gate.Observe(TimeSpan.FromDays(2));
        };

        Task<CooldownWaitResult> waiting = gate.WaitAsync(source.Token).AsTask();
        if (signal == "reset")
            Assert.Equal(interval / 2, (await waiting.WaitAsync(Timeout)).ElapsedWait);
        else if (signal == "cancel")
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => waiting.WaitAsync(Timeout));
        else
            await Assert.ThrowsAsync<CooldownSuspendedException>(() => waiting.WaitAsync(Timeout));

        Assert.Equal(0, gate.GetStatus().WaiterCount);
        Assert.Equal(1, clock.PeakTimers);
        Assert.Equal(1, clock.TimersDisposed);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Fact]
    public async Task ExtensionDuringPendingRegistrationKeepsTheWaiterUntilTheNewDeadline()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        TimeSpan interval = TimeSpan.FromSeconds(1);
        gate.Observe(interval);
        clock.BeforeTimerCreate = () =>
        {
            clock.BeforeTimerCreate = null;
            clock.Advance(interval / 2);
            gate.Observe(interval * 2);
        };

        Task<CooldownWaitResult> waiting = gate.WaitAsync().AsTask();
        Assert.Equal(interval / 2, clock.LastDueTime);
        clock.Advance(interval / 2);
        await WaitForCondition(() => clock.TimersArmed == 2 || waiting.IsCompleted);
        Assert.False(waiting.IsCompleted);
        Assert.Equal(interval * 1.5, clock.LastDueTime);
        AssertStatus(gate, CooldownState.Paused, interval * 1.5, 1);
        clock.Advance(interval * 1.5);
        Assert.Equal(interval * 2.5, (await waiting.WaitAsync(Timeout)).ElapsedWait);
        Assert.Equal(1, clock.PeakTimers);
        Assert.Equal(2, clock.TimersDisposed);
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
    }

    [Fact]
    public async Task DeadlineCrossedDuringRegistrationRechecksConcurrentExtension()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        TimeSpan interval = TimeSpan.FromSeconds(1);
        gate.Observe(interval);
        clock.BeforeTimerCreate = () =>
        {
            clock.BeforeTimerCreate = null;
            clock.Advance(interval);
            gate.Observe(interval * 2);
        };

        Task<CooldownWaitResult> waiting = gate.WaitAsync().AsTask();
        await WaitForCondition(() => clock.TimersArmed >= 1 || waiting.IsCompleted);
        Assert.False(waiting.IsCompleted);
        AssertStatus(gate, CooldownState.Paused, interval * 2, 1);
        Assert.Equal(interval * 2, clock.LastDueTime);
        Assert.Equal(1, clock.LiveTimers);
        Assert.Equal(1, clock.TimersDisposed);

        clock.Advance(interval * 2);
        CooldownWaitResult result = await waiting.WaitAsync(Timeout);
        Assert.True(result.Waited);
        Assert.Equal(interval * 3, result.ElapsedWait);
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
        Assert.Equal(1, clock.PeakTimers);
        Assert.Equal(clock.TimersCreated, clock.TimersDisposed);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Fact]
    public async Task MaximumCapacityCancellationExpansionAndExpiryReleaseAllResources()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(4096), clock);
        using var source = new CancellationTokenSource();
        gate.Observe(TimeSpan.FromSeconds(10));
        Task<CooldownWaitResult>[] waiters = Enumerable.Range(0, 4096)
            .Select(index => gate.WaitAsync(index % 2 == 0 ? source.Token : default).AsTask()).ToArray();
        await Assert.ThrowsAsync<CooldownQueueFullException>(() => gate.WaitAsync().AsTask());
        Assert.Equal(4096, clock.LiveTimers);
        gate.Observe(TimeSpan.FromSeconds(20));
        source.Cancel();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            Task.WhenAll(waiters.Where((_, index) => index % 2 == 0)).WaitAsync(Timeout));
        Assert.Equal(2048, gate.GetStatus().WaiterCount);
        Assert.Equal(2048, clock.LiveTimers);
        Task<CooldownWaitResult> replacement = gate.WaitAsync().AsTask();
        clock.Advance(TimeSpan.FromSeconds(20));

        await Task.WhenAll(waiters.Where((_, index) => index % 2 != 0).Append(replacement)).WaitAsync(Timeout);
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task TimerFailurePropagatesAndReleasesSlot(bool failOnArm)
    {
        var clock = new TestClock { FailTimer = !failOnArm, FailTimerArm = failOnArm };
        var gate = new CooldownGate(new(1), clock);
        gate.Observe(TimeSpan.FromSeconds(1));
        await Assert.ThrowsAsync<InvalidOperationException>(() => gate.WaitAsync().AsTask());
        Assert.Equal(0, gate.GetStatus().WaiterCount);
        clock.FailTimer = false;
        clock.FailTimerArm = false;
        Assert.Equal(0, clock.LiveTimers);
        Task<CooldownWaitResult> waiting = gate.WaitAsync().AsTask();
        gate.Reset();
        Assert.True((await waiting.WaitAsync(Timeout)).Waited);
        Assert.Equal(1, clock.PeakTimers);
        Assert.Equal(clock.TimersCreated, clock.TimersDisposed);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task CancellationRacesOverrideAndExpiryWithoutLeakingSlots(bool suspend)
    {
        for (int iteration = 0; iteration < 32; iteration++)
        {
            var clock = new TestClock();
            var gate = new CooldownGate(new(1), clock);
            using var source = new CancellationTokenSource();
            gate.Observe(TimeSpan.FromMilliseconds(1));
            Task<CooldownWaitResult> waiting = gate.WaitAsync(source.Token).AsTask();
            await Task.WhenAll(Task.Run(source.Cancel), Task.Run(() =>
            {
                if (suspend)
                    gate.Observe(TimeSpan.FromDays(2));
                gate.Reset();
            }), Task.Run(() => clock.Advance(TimeSpan.FromMilliseconds(1)))).WaitAsync(Timeout);
            try
            {
                Assert.True((await waiting.WaitAsync(Timeout)).Waited);
            }
            catch (Exception error) when (error is OperationCanceledException or CooldownSuspendedException)
            {
                Assert.True(source.IsCancellationRequested || suspend);
            }

            AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
            Assert.Equal(0, clock.LiveTimers);
            Assert.Equal(1, clock.PeakTimers);
            Assert.Equal(clock.TimersCreated, clock.TimersDisposed);
        }
    }

    [Fact]
    public async Task RepeatedExtensionsKeepThePreviousTimerUntilTeardownFinishes()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        TimeSpan interval = TimeSpan.FromMilliseconds(1024);
        gate.Observe(interval);
        Task<CooldownWaitResult> waiting = gate.WaitAsync().AsTask();

        for (int expectedTimers = 1; expectedTimers <= 4; expectedTimers++)
        {
            var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            clock.BeforeTimerDispose = () =>
            {
                entered.TrySetResult();
                return release.Task;
            };
            clock.Advance(interval / 2);
            gate.Observe(interval);
            Task expiry = Task.Run(() => clock.Advance(interval / 2));
            try
            {
                await entered.Task.WaitAsync(Timeout);
                await Assert.ThrowsAsync<TimeoutException>(() => waiting.WaitAsync(TimeSpan.FromMilliseconds(50)));
                Assert.Equal(expectedTimers, clock.TimersCreated);
                Assert.Equal(1, clock.LiveTimers);
                AssertStatus(gate, CooldownState.Paused, interval / 2, 1);
            }
            finally { release.TrySetResult(); }

            await expiry.WaitAsync(Timeout);
            await WaitForCondition(() => clock.TimersArmed > expectedTimers);
            interval /= 2;
        }

        clock.BeforeTimerDispose = null;
        clock.Advance(interval);
        Assert.True((await waiting.WaitAsync(Timeout)).Waited);
        Assert.Equal(1, clock.PeakTimers);
        Assert.Equal(5, clock.TimersCreated);
        Assert.Equal(5, clock.TimersDisposed);
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Theory]
    [InlineData("expiry")]
    [InlineData("reset")]
    [InlineData("suspension")]
    [InlineData("cancel")]
    [InlineData("expiry then cancel")]
    public async Task AnotherWaiterCannotReuseTheSlotDuringTimerTeardown(string transition)
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        using var source = new CancellationTokenSource();
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        clock.BeforeTimerDispose = () =>
        {
            entered.TrySetResult();
            return release.Task;
        };
        TimeSpan pause = TimeSpan.FromSeconds(1);
        gate.Observe(pause);
        Task<CooldownWaitResult> first = gate.WaitAsync(source.Token).AsTask();
        Task wake = Task.Run(() =>
        {
            switch (transition)
            {
                case "expiry":
                case "expiry then cancel":
                    clock.Advance(pause);
                    break;
                case "reset":
                    gate.Reset();
                    break;
                case "suspension":
                    gate.Observe(TimeSpan.FromDays(2));
                    gate.Reset();
                    break;
                case "cancel":
                    source.Cancel();
                    break;
            }
        });

        try
        {
            await entered.Task.WaitAsync(Timeout);
            if (transition == "expiry then cancel")
                source.Cancel();

            await Assert.ThrowsAsync<TimeoutException>(() => first.WaitAsync(TimeSpan.FromMilliseconds(50)));
            gate.Observe(pause);
            await Assert.ThrowsAsync<CooldownQueueFullException>(() => gate.WaitAsync().AsTask());
            AssertStatus(gate, CooldownState.Paused, pause, 1);
            Assert.Equal(1, clock.LiveTimers);
        }
        finally { release.TrySetResult(); }

        await wake.WaitAsync(Timeout);
        if (transition == "suspension")
            await Assert.ThrowsAsync<CooldownSuspendedException>(() => first.WaitAsync(Timeout));
        else if (source.IsCancellationRequested)
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => first.WaitAsync(Timeout));
        else
        {
            clock.Advance(pause);
            Assert.True((await first.WaitAsync(Timeout)).Waited);
        }

        Assert.Equal(0, clock.LiveTimers);
        gate.Observe(pause);
        Task<CooldownWaitResult> replacement = gate.WaitAsync().AsTask();
        gate.Reset();
        Assert.True((await replacement.WaitAsync(Timeout)).Waited);
        Assert.Equal(1, clock.PeakTimers);
        Assert.Equal(clock.TimersCreated, clock.TimersDisposed);
        Assert.Equal(0, clock.LiveTimers);
        AssertStatus(gate, CooldownState.Open, TimeSpan.Zero, 0);
    }

    private static async Task WaitForCondition(Func<bool> ready)
    {
        using var deadline = new CancellationTokenSource(Timeout);
        while (!ready())
            await Task.Delay(1, deadline.Token);
    }

    private static void AssertStatus(CooldownGate gate, CooldownState state, TimeSpan? remaining, int waiters)
    {
        CooldownStatus status = gate.GetStatus();
        Assert.Equal(state, status.State);
        Assert.Equal(remaining, status.Remaining);
        Assert.Equal(waiters, status.WaiterCount);
    }
}
