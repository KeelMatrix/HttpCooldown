using KeelMatrix.Telemetry;

namespace KeelMatrix.HttpCooldown;

internal static class UsageTelemetry
{
    private static readonly Lazy<Client> Client = new(() => new Client("httpcooldown", typeof(CooldownGate)));

    internal static void Track()
    {
        // Keep the caller's execution context out of the shared background worker.
        using AsyncFlowControl flow = ExecutionContext.IsFlowSuppressed() ? default : ExecutionContext.SuppressFlow();
        Client.Value.TrackActivation();
        Client.Value.TrackHeartbeat();
    }
}
