# KeelMatrix.HttpCooldown

![Status: Unreleased](https://img.shields.io/badge/Status-Unreleased-yellow)

HttpCooldown lets several HttpClients share one provider cooldown in a single
process. A caller-owned gate pauses new asynchronous requests after an HTTP
429 or 503 Retry-After response, preserves the longest deadline, and bounds
waiting callers. Retries and coordination across replicas belong to the application.

> [!IMPORTANT]
> This project is currently under active development and has not yet
> been released. The NuGet package is not available at this time.
> Installation instructions are provided in anticipation of the first
> public release.

## Installation (Coming Soon)

Release validation targets .NET 10 on Windows, Linux, and macOS. Older .NET
targets, Native AOT, trimming, and single-file publishing are outside 0.1.0
qualification.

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

The example uses controlled transports. In an application, create a fresh
`CooldownHandler` per pipeline and manage the shared gate at the scope of the
quota pool, such as a singleton registered for that pool. Distinct quota pools
use distinct gates, even on the same host. Place a retry policy outside
`CooldownHandler` so each attempt crosses admission. Inner transport redirects
and retries follow that transport's policy. Always dispose returned responses.

## Behavior

- The default limits are 256 concurrent waiters and a 24-hour maximum cooldown.
  Configure 1–4096 waiters and a positive maximum up to seven days. Only waiting
  requests take a slot. Admissions already granted can still dispatch after a
  new observation. The gate provides no FIFO, rate smoothing, or in-flight limit.
- On status 429 or 503, the gate reads one Retry-After value from the header
  representation exposed by .NET. It accepts nonnegative ASCII delta-seconds
  and all three HTTP-date forms. Dates must represent valid calendar times in
  years 1900–9999. The legacy two-digit form uses the HTTP 50-year rule.
  A leap-second value must match a recorded UTC insertion. The gate converts
  dates once with the supplied UTC clock. Waiting uses monotonic time, counts
  timer creation and arming toward the deadline, and rounds positive timer
  delays up to whole milliseconds. A queued call rechecks the gate when it
  wakes. The timer provider and scheduler can delay that wake.
- `GetStatus()` reports Open with zero remaining, Paused with positive remaining,
  or Suspended with null remaining, plus the number of outstanding waiters.
  Direct callers may use `Observe` and `WaitAsync` without an HTTP handler.
- One admission calls the inner async handler once. The handler returns the
  original response, including HTTP errors, and leaves its content to the caller.
  The gate and handler keep no request identifiers. They copy and read no bodies.
  If a custom inner handler completes without a response, HttpCooldown throws
  `InvalidOperationException`.

| `Observe` result | Meaning |
| --- | --- |
| `Recorded` | A nonnegative duration, or valid Retry-After at or after the current UTC time, on an open or paused gate. Zero and shorter delays leave the deadline as it was. A longer delay pauses the gate or extends its pause. |
| `Suspended` | A valid delay exceeds the configured maximum, or a valid nonnegative delay finds the gate already suspended. Call `Reset()` to clear the suspension. |
| `Past` | A negative direct duration or an HTTP date before the current UTC time. The gate stays in its current state. |
| `IgnoredStatus` | Status other than 429 or 503. The gate stays in its current state. |
| `MissingHeader` | An eligible status with no Retry-After field. The gate stays in its current state. |
| `InvalidHeader` | An eligible status with an empty, malformed, or multiple Retry-After value. The gate stays in its current state. |

## Troubleshooting

| Symptom | What to do |
| --- | --- |
| `CooldownQueueFullException` | The wait queue is at capacity. Apply load shedding or a separately configured retry policy. |
| `CooldownSuspendedException` | A valid delay exceeded the configured maximum. Investigate the provider response and call `Reset()` when it is appropriate to resume. Reset also clears an ordinary pause. |
| Cancellation or timeout | Check the caller cancellation token and `HttpClient.Timeout`. Both include the time spent waiting. |
| `NotSupportedException` from `HttpClient.Send` | Use `SendAsync`, `GetAsync`, or another asynchronous HTTP method. |

For example, `gate.Observe(TimeSpan.FromDays(8))` with default options suspends
the gate. The next `await gate.WaitAsync()` throws before admission. The handler
still returns the response that caused a suspension.

## Privacy

Waited handler calls that receive an actual response before cancellation can
share best-effort usage reports through KeelMatrix.Telemetry. Gate-only callers
generate no usage events. Set `KEELMATRIX_NO_TELEMETRY=1` before starting the
process to opt out. The [privacy policy](PRIVACY.md) explains eligibility,
caller-data isolation, and the shared sender's trace behavior.

## License

MIT. See [LICENSE](https://github.com/KeelMatrix/HttpCooldown/blob/main/LICENSE).

The [runnable example](examples/SharedPool/Program.cs) checks admission and
suspension through the built package. See [CONTRIBUTING](CONTRIBUTING.md) for local
validation and [SECURITY](SECURITY.md) for safe pool configuration and private reporting.
