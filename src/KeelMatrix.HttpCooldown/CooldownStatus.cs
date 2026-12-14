namespace KeelMatrix.HttpCooldown;

/// <summary>A point-in-time view of a gate's state and pending admissions.</summary>
public sealed class CooldownStatus
{
    internal CooldownStatus(CooldownState state, TimeSpan? remaining, int waiterCount)
    {
        State = state;
        Remaining = remaining;
        WaiterCount = waiterCount;
    }

    /// <summary>Gets the effective state when the snapshot was taken.</summary>
    public CooldownState State { get; }

    /// <summary>Gets zero while open, a positive duration while paused, or null while suspended.</summary>
    public TimeSpan? Remaining { get; }

    /// <summary>Gets the number of outstanding wait operations.</summary>
    public int WaiterCount { get; }
}
