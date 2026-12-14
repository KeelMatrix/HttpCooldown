using KeelMatrix.Telemetry;

namespace KeelMatrix.HttpCooldown;

internal static class UsageTelemetry
{
    private static readonly Lazy<Client> Client = new(() => new Client("httpcooldown", typeof(CooldownGate)));

    internal static void Track()
    {
        Client.Value.TrackActivation();
        Client.Value.TrackHeartbeat();
    }
}
