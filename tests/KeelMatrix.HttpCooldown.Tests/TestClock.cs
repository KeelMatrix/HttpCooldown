using Microsoft.Extensions.Time.Testing;

namespace KeelMatrix.HttpCooldown.Tests;

internal sealed class TestClock(DateTimeOffset? start = null) : TimeProvider
{
    private readonly FakeTimeProvider clock = new(start ?? new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero));
    private int liveTimers;
    private int timersCreated;
    private int timersDisposed;
    private int peakTimers;
    private int utcReads;

    internal int LiveTimers => Volatile.Read(ref liveTimers);
    internal int TimersCreated => Volatile.Read(ref timersCreated);
    internal int TimersDisposed => Volatile.Read(ref timersDisposed);
    internal int PeakTimers => Volatile.Read(ref peakTimers);
    internal int UtcReads => Volatile.Read(ref utcReads);
    internal TimeSpan LastDueTime { get; private set; }
    internal TimeSpan UtcOffset { get; set; }
    internal bool FailUtc { get; set; }
    internal bool FailTimer { get; set; }
    internal Action? BeforeTimerCreate { get; set; }
    internal Func<Task>? BeforeTimerDispose { get; set; }

    public override DateTimeOffset GetUtcNow()
    {
        Interlocked.Increment(ref utcReads);
        return FailUtc ? throw new InvalidOperationException("Clock unavailable.") : clock.GetUtcNow() + UtcOffset;
    }

    public override long GetTimestamp() => clock.GetTimestamp();
    public override long TimestampFrequency => clock.TimestampFrequency;
    internal void Advance(TimeSpan amount) => clock.Advance(amount);

    public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
    {
        if (FailTimer)
            throw new InvalidOperationException("Timer unavailable.");

        BeforeTimerCreate?.Invoke();
        LastDueTime = dueTime;
        ITimer timer = clock.CreateTimer(callback, state, dueTime, period);
        int live = Interlocked.Increment(ref liveTimers);
        int peak = PeakTimers;
        while (live > peak)
        {
            int previous = Interlocked.CompareExchange(ref peakTimers, live, peak);
            if (previous == peak)
                break;

            peak = previous;
        }
        Interlocked.Increment(ref timersCreated);
        return new CountedTimer(this, timer);
    }

    private sealed class CountedTimer(TestClock owner, ITimer timer) : ITimer
    {
        private int disposed;

        public bool Change(TimeSpan dueTime, TimeSpan period) => timer.Change(dueTime, period);

        public void Dispose()
        {
            Interlocked.Increment(ref owner.timersDisposed);
            if (Interlocked.Exchange(ref disposed, 1) != 0)
                return;

            if (owner.BeforeTimerDispose is { } barrier)
                barrier().GetAwaiter().GetResult();

            timer.Dispose();
            Interlocked.Decrement(ref owner.liveTimers);
        }

        public async ValueTask DisposeAsync()
        {
            Interlocked.Increment(ref owner.timersDisposed);
            if (Interlocked.Exchange(ref disposed, 1) != 0)
                return;

            if (owner.BeforeTimerDispose is { } barrier)
            {
                await barrier();
            }

            await timer.DisposeAsync();
            Interlocked.Decrement(ref owner.liveTimers);
        }
    }
}
