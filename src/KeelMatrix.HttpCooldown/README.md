# KeelMatrix.HttpCooldown

HttpCooldown lets several HttpClients share one provider cooldown in a single
process. A caller-owned gate pauses new asynchronous requests after an HTTP
429 or 503 Retry-After response, preserves the longest deadline, and bounds
waiting callers. Retries and coordination across replicas belong to the application.

## Install

For .NET 10 on Windows, Linux, and macOS.

```sh
dotnet add package KeelMatrix.HttpCooldown --version 0.1.0
```

## Quick Start

Create one gate for each provider quota pool. Give each related client its own
handler and share the gate between those handlers. Use asynchronous HTTP methods.

```csharp
using System.Net;
using System.Net.Http.Headers;
using KeelMatrix.HttpCooldown;

Environment.SetEnvironmentVariable("KEELMATRIX_NO_TELEMETRY", "1"); // Synthetic demo only.

var gate = new CooldownGate(new CooldownOptions());
using var a = new HttpClient(new CooldownHandler(gate) { InnerHandler = new DemoTransport(true) });
using var b = new HttpClient(new CooldownHandler(gate) { InnerHandler = new DemoTransport(false) });
using var first = await a.GetAsync("https://example.invalid/a");
Console.WriteLine(first.StatusCode); // TooManyRequests, recording a one-second pause.
using var second = await b.GetAsync("https://example.invalid/b");
Console.WriteLine(second.StatusCode); // OK, after the pause.

sealed class DemoTransport(bool throttle) : HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(
        HttpRequestMessage request, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var response = new HttpResponseMessage(throttle ? HttpStatusCode.TooManyRequests : HttpStatusCode.OK);
        if (throttle)
            response.Headers.RetryAfter = new RetryConditionHeaderValue(TimeSpan.FromSeconds(1));

        return Task.FromResult(response);
    }
}
```

Use one gate per quota pool, one handler per pipeline, and async HTTP methods.
Put retry policies outside the cooldown handler so each attempt crosses
admission. Dispose each returned response.

## Before using a shared gate

- HTTP 429 and 503 with a valid Retry-After can make new calls wait. A valid
  delay above the configured maximum suspends the pool until a trusted caller
  calls `Reset()`. Already-admitted calls can continue.
- The default caps are 256 waiting callers and a 24-hour cooldown. A full
  waiting queue rejects new waiters, and cancellation or `HttpClient.Timeout`
  can end a wait before dispatch. Queued calls recheck the monotonic deadline
  when they wake.
- Each admission sends once and returns the original response. The handler
  does not replay requests.

See [gate limits, Retry-After validation and observation outcomes](https://github.com/KeelMatrix/HttpCooldown#behavior)
and [how to handle a full queue, suspension or timeout](https://github.com/KeelMatrix/HttpCooldown#troubleshooting).

## Privacy

Waited handler calls that receive an eligible response can share best-effort
usage data. Set `KEELMATRIX_NO_TELEMETRY=1` before starting the process to opt out.
See [what qualifies and what the sender can transmit](https://github.com/KeelMatrix/HttpCooldown/blob/main/PRIVACY.md).

## License

[MIT](https://github.com/KeelMatrix/HttpCooldown/blob/main/LICENSE).
