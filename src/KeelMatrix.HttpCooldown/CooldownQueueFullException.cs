namespace KeelMatrix.HttpCooldown;

/// <summary>Indicates that all waiting slots were in use and admission was refused.</summary>
public sealed class CooldownQueueFullException : InvalidOperationException
{
    internal CooldownQueueFullException() : base("The HTTP cooldown wait queue is full.") { }
}
