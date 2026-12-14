using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using KeelMatrix.HttpCooldown;

Environment.SetEnvironmentVariable("KEELMATRIX_NO_TELEMETRY", "1");

TimeSpan pause = TimeSpan.FromSeconds(1);
var gate = new CooldownGate(new CooldownOptions(maximumWaiters: 1));
using var aTransport = new DemoTransport(pause);
using var bTransport = new DemoTransport();
using var a = new HttpClient(new CooldownHandler(gate) { InnerHandler = aTransport });
using var b = new HttpClient(new CooldownHandler(gate) { InnerHandler = bTransport });

long beforeObservation = Stopwatch.GetTimestamp();
using var first = await a.GetAsync("https://example.invalid/a");
Check(first.StatusCode == HttpStatusCode.TooManyRequests && aTransport.Calls == 1, "Client A did not record its 429.");
Task<HttpResponseMessage> waiting = b.GetAsync("https://example.invalid/b");
Check(bTransport.Calls == 0 && gate.GetStatus().WaiterCount == 1, "Client B must wait before dispatch.");

await ExpectRejection<CooldownQueueFullException>(b);
Check(bTransport.Calls == 0, "The full queue allowed a dispatch.");
using var second = await waiting.WaitAsync(TimeSpan.FromSeconds(10));
Check(second.StatusCode == HttpStatusCode.OK && bTransport.Calls == 1, "Client B did not complete one send.");
Check(Stopwatch.GetElapsedTime(beforeObservation, bTransport.EnteredAt) >= pause, "Client B entered early.");
Console.WriteLine("Shared 429 cooldown: the second client waited and sent once.");

Check(gate.Observe(TimeSpan.FromDays(8)) == CooldownObservation.Suspended, "Expected suspension.");
await ExpectRejection<CooldownSuspendedException>(b);
Check(bTransport.Calls == 1, "Suspension allowed a dispatch.");
gate.Reset();
using var resumed = await b.GetAsync("https://example.invalid/resumed");
Check(resumed.StatusCode == HttpStatusCode.OK && bTransport.Calls == 2, "Reset did not reopen admission.");
Console.WriteLine("Queue capacity and suspension blocked dispatch. Reset reopened admission.");

static async Task ExpectRejection<TException>(HttpClient client) where TException : Exception
{
    try
    {
        using var unexpected = await client.GetAsync("https://example.invalid/rejected");
        throw new InvalidOperationException($"Expected {typeof(TException).Name}.");
    }
    catch (TException)
    {
    }
}

static void Check(bool condition, string message)
{
    if (!condition)
        throw new InvalidOperationException(message);
}

sealed class DemoTransport(TimeSpan? retryAfter = null) : HttpMessageHandler
{
    public int Calls { get; private set; }
    public long EnteredAt { get; private set; }

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        Calls++;
        EnteredAt = Stopwatch.GetTimestamp();
        var response = new HttpResponseMessage(retryAfter.HasValue ? HttpStatusCode.TooManyRequests : HttpStatusCode.OK);
        if (retryAfter is TimeSpan pause)
            response.Headers.RetryAfter = new RetryConditionHeaderValue(pause);

        return Task.FromResult(response);
    }
}
