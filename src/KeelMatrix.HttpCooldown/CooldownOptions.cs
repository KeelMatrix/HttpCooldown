namespace KeelMatrix.HttpCooldown;

/// <summary>Defines the immutable waiting and suspension limits for one gate.</summary>
public sealed class CooldownOptions
{
    /// <summary>Creates validated limits for a cooldown gate.</summary>
    /// <param name="maximumWaiters">Maximum simultaneous waiters, from 1 to 4096. Defaults to 256.</param>
    /// <param name="maximumCooldown">Longest permitted pause, greater than zero and at most seven days. Null selects 24 hours.</param>
    /// <exception cref="ArgumentOutOfRangeException">A limit is outside its supported range.</exception>
    public CooldownOptions(int maximumWaiters = 256, TimeSpan? maximumCooldown = null)
    {
        ArgumentOutOfRangeException.ThrowIfLessThan(maximumWaiters, 1);
        ArgumentOutOfRangeException.ThrowIfGreaterThan(maximumWaiters, 4096);

        TimeSpan duration = maximumCooldown ?? TimeSpan.FromHours(24);
        ArgumentOutOfRangeException.ThrowIfLessThanOrEqual(duration, TimeSpan.Zero, nameof(maximumCooldown));
        ArgumentOutOfRangeException.ThrowIfGreaterThan(duration, TimeSpan.FromDays(7), nameof(maximumCooldown));
        MaximumWaiters = maximumWaiters;
        MaximumCooldown = duration;
    }

    /// <summary>Gets the maximum number of pending admissions while paused.</summary>
    public int MaximumWaiters { get; }

    /// <summary>Gets the longest accepted pause before an observation suspends the gate.</summary>
    public TimeSpan MaximumCooldown { get; }
}
