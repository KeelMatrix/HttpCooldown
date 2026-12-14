using Microsoft.Extensions.Time.Testing;

namespace KeelMatrix.HttpCooldown.Tests;

internal sealed class TestClock : TimeProvider
{
    private readonly FakeTimeProvider clock = new(new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero));
    private int liveTimers;
    private int timersCreated;

    internal int LiveTimers => Volatile.Read(ref liveTimers);
    internal int TimersCreated => Volatile.Read(ref timersCreated);
    internal TimeSpan LastDueTime { get; private set; }
    internal TimeSpan UtcOffset { get; set; }
    internal bool FailUtc { get; set; }
    internal bool FailTimer { get; set; }

    public override DateTimeOffset GetUtcNow() =>
        FailUtc ? throw new InvalidOperationException("Clock unavailable.") : clock.GetUtcNow() + UtcOffset;

    public override long GetTimestamp() => clock.GetTimestamp();
    public override long TimestampFrequency => clock.TimestampFrequency;
    internal void Advance(TimeSpan amount) => clock.Advance(amount);

    public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
    {
        if (FailTimer)
            throw new InvalidOperationException("Timer unavailable.");

        LastDueTime = dueTime;
        ITimer timer = clock.CreateTimer(callback, state, dueTime, period);
        Interlocked.Increment(ref liveTimers);
        Interlocked.Increment(ref timersCreated);
        return new CountedTimer(this, timer);
    }

    private sealed class CountedTimer(TestClock owner, ITimer timer) : ITimer
    {
        private int disposed;

        public bool Change(TimeSpan dueTime, TimeSpan period) => timer.Change(dueTime, period);

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) == 0)
            {
                timer.Dispose();
                Interlocked.Decrement(ref owner.liveTimers);
            }
        }

        public ValueTask DisposeAsync()
        {
            Dispose();
            return ValueTask.CompletedTask;
        }
    }
}
