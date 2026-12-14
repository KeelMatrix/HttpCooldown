namespace KeelMatrix.HttpCooldown;

/// <summary>Describes a successful admission to the gate.</summary>
public sealed class CooldownWaitResult
{
    internal CooldownWaitResult(bool waited, TimeSpan elapsedWait)
    {
        Waited = waited;
        ElapsedWait = elapsedWait;
    }

    /// <summary>Gets whether the admission acquired a waiter slot during a pause.</summary>
    public bool Waited { get; }

    /// <summary>Gets the monotonic time spent waiting, or zero for immediate admission.</summary>
    public TimeSpan ElapsedWait { get; }
}
