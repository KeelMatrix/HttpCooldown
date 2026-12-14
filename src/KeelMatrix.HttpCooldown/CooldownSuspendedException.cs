namespace KeelMatrix.HttpCooldown;

/// <summary>Indicates that an excessive delay suspended the gate and the caller must reset it to resume admission.</summary>
public sealed class CooldownSuspendedException : InvalidOperationException
{
    internal CooldownSuspendedException() : base("The HTTP cooldown gate is suspended. Reset it to resume admission.") { }
}
