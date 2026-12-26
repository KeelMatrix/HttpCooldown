using System.Net;
using System.Net.Http.Headers;
using Polly;
using Polly.Retry;

namespace KeelMatrix.HttpCooldown.Tests;

public sealed class HandlerTests
{
    private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(10);

    [Fact]
    public void TestHostDisablesUsageReportingBeforeTheFirstRequest()
    {
        var status = KeelMatrix.Telemetry.RepositoryTelemetry.GetEffectiveStatus(string.Empty);
        Assert.False(status.IsEnabled);
        Assert.Equal(KeelMatrix.Telemetry.RepositoryTelemetryScope.ProcessEnvironment, status.Scope);
        Assert.Equal("KEELMATRIX_NO_TELEMETRY", status.WinningVariableName);
    }

    [Fact]
    public async Task SharedClientsWaitAndSeparatePoolIsUnaffected()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        using HttpResponseMessage throttled = Throttled("1");
        using HttpResponseMessage success = new(HttpStatusCode.OK);
        using var responseBody = new UnreadableContent();
        throttled.Content = responseBody;
        using var firstTransport = new Transport((_, _) => Task.FromResult(throttled));
        using var secondTransport = new Transport((_, _) => Task.FromResult(success));
        using var unrelated = new Transport((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)));
        using var first = Client(gate, firstTransport);
        using var second = Client(gate, secondTransport);
        using var separate = Client(new(new(), clock), unrelated);

        Assert.Same(throttled, await first.GetAsync("https://example.invalid/a", HttpCompletionOption.ResponseHeadersRead));
        Task<HttpResponseMessage> waiting = second.GetAsync("https://example.invalid/b");
        Assert.Equal(0, secondTransport.AsyncCalls);
        await Assert.ThrowsAsync<CooldownQueueFullException>(() => second.GetAsync("https://example.invalid/full"));
        using HttpResponseMessage isolated = await separate.GetAsync("https://example.invalid/c").WaitAsync(Timeout);
        Assert.Equal(HttpStatusCode.OK, isolated.StatusCode);
        Assert.Equal(1, unrelated.AsyncCalls);
        Assert.Equal(1, firstTransport.AsyncCalls);
        Assert.Equal(0, responseBody.Disposals);
        Assert.Equal(0, responseBody.Reads);
        clock.Advance(TimeSpan.FromSeconds(1));
        Assert.Same(success, await waiting.WaitAsync(Timeout));
        Assert.Equal(1, secondTransport.AsyncCalls);
    }

    [Fact]
    public async Task ArmLagDoesNotDelayTheSendPastItsCallerTimeout()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        using var callerTimeout = clock.CancelAfter(TimeSpan.FromMilliseconds(1200));
        using var success = new HttpResponseMessage(HttpStatusCode.OK);
        using var transport = new Transport((_, _) => Task.FromResult(success));
        using var client = Client(gate, transport);
        clock.BeforeTimerArm = () =>
        {
            clock.BeforeTimerArm = null;
            clock.Advance(TimeSpan.FromMilliseconds(900));
        };
        gate.Observe(TimeSpan.FromSeconds(1));

        Task<HttpResponseMessage> waiting = client.GetAsync("https://example.invalid/queued", callerTimeout.Token);
        Assert.Equal(TimeSpan.FromMilliseconds(100), clock.LastDueTime);
        clock.Advance(TimeSpan.FromMilliseconds(99));
        Assert.Equal(0, transport.AsyncCalls);
        clock.Advance(TimeSpan.FromMilliseconds(1));
        Assert.Same(success, await waiting.WaitAsync(Timeout));
        Assert.False(callerTimeout.IsCancellationRequested);
        clock.Advance(TimeSpan.FromSeconds(1));
        Assert.True(callerTimeout.IsCancellationRequested);
        Assert.Equal(1, transport.AsyncCalls);
        Assert.Equal(0, gate.GetStatus().WaiterCount);
        Assert.Equal(1, clock.TimersCreated);
        Assert.Equal(1, clock.TimersDisposed);
        Assert.Equal(0, clock.LiveTimers);
    }

    [Fact]
    public async Task CancellationAndSuspensionPreventDispatchAndReturnTheObservingResponse()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        using HttpResponseMessage oversize = Throttled("86401");
        using var hold = new TaskCompletionSourceScope();
        using var transport = new Transport((_, _) => hold.Response.Task);
        using var client = Client(gate, transport);

        Task<HttpResponseMessage> admitted = client.GetAsync("https://example.invalid/admitted");
        gate.Observe(TimeSpan.FromSeconds(1));
        using var cancellation = new CancellationTokenSource();
        Task<HttpResponseMessage> cancelled = client.GetAsync("https://example.invalid/cancel", cancellation.Token);
        cancellation.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => cancelled.WaitAsync(Timeout));

        Task<HttpResponseMessage> waiting = client.GetAsync("https://example.invalid/wait");
        hold.Response.SetResult(oversize);
        Assert.Same(oversize, await admitted.WaitAsync(Timeout));
        await Assert.ThrowsAsync<CooldownSuspendedException>(() => waiting.WaitAsync(Timeout));
        await Assert.ThrowsAsync<CooldownSuspendedException>(() => client.GetAsync("https://example.invalid/suspended"));
        Assert.Equal(1, transport.AsyncCalls);
        Assert.Equal(0, gate.GetStatus().WaiterCount);
    }

    [Fact]
    public async Task OuterPollyRetryCrossesGateForEachAttemptAndKeepsOriginalRequest()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(), clock);
        using var request = new HttpRequestMessage(HttpMethod.Post, "https://example.invalid/private-path");
        using var body = new UnreadableContent();
        request.Content = body;
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", "synthetic-private-marker");
        using HttpResponseMessage first = Throttled("1");
        using HttpResponseMessage second = new(HttpStatusCode.OK);
        var entered = new List<HttpRequestMessage>();
        using var transport = new Transport((message, _) =>
        {
            entered.Add(message);
            return Task.FromResult(entered.Count == 1 ? first : second);
        });
        using var inner = new CooldownHandler(gate) { InnerHandler = transport };
        var retry = new ResiliencePipelineBuilder<HttpResponseMessage>()
            .AddRetry(new RetryStrategyOptions<HttpResponseMessage>
            {
                MaxRetryAttempts = 1,
                Delay = TimeSpan.Zero,
                ShouldHandle = new PredicateBuilder<HttpResponseMessage>()
                    .HandleResult(response => response.StatusCode == HttpStatusCode.TooManyRequests),
                OnRetry = args =>
                {
                    args.Outcome.Result?.Dispose();
                    return default;
                }
            }).Build();
        using var client = new HttpClient(new RetryHandler(retry) { InnerHandler = inner });

        Task<HttpResponseMessage> sending = client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead);
        Assert.Single(entered);
        Assert.Equal(1, gate.GetStatus().WaiterCount);
        clock.Advance(TimeSpan.FromSeconds(1));
        Assert.Same(second, await sending.WaitAsync(Timeout));
        Assert.Equal(2, entered.Count);
        Assert.All(entered, sent => Assert.Same(request, sent));
        Assert.Equal(0, body.Reads);
    }

    [Fact]
    public async Task ObservationFailureDisposesUnreturnedResponseAndPreservesOriginalException()
    {
        var clock = new TestClock { FailUtc = true };
        var gate = new CooldownGate(new(), clock);
        using var response = Throttled("Thu, 01 Jan 2026 00:00:10 GMT");
        using var body = new UnreadableContent { FailOnFirstDispose = true };
        response.Content = body;
        using var transport = new Transport((_, _) => Task.FromResult(response));
        using var client = Client(gate, transport);
        InvalidOperationException failure = await Assert.ThrowsAsync<InvalidOperationException>(
            () => client.GetAsync("https://example.invalid/private-path", HttpCompletionOption.ResponseHeadersRead));
        Assert.Equal("Clock unavailable.", failure.Message);
        Assert.Equal(1, body.Disposals);
        Assert.Equal(0, body.Reads);
        Assert.Equal(CooldownState.Open, gate.GetStatus().State);
        Assert.Equal(1, transport.AsyncCalls);
        client.Dispose();
        Assert.False((await gate.WaitAsync()).Waited);
    }

    [Fact]
    public void SynchronousSendRejectsBeforeDispatchAndHonorsPreCancellation()
    {
        using var transport = new Transport((_, _) => throw new InvalidOperationException());
        using var client = Client(new(new()), transport);
        using var request = new HttpRequestMessage(HttpMethod.Get, "https://example.invalid/synthetic-private-path");
        NotSupportedException error = Assert.Throws<NotSupportedException>(() => client.Send(request));
        Assert.Equal("HttpCooldown supports asynchronous HTTP requests only. Use SendAsync.", error.Message);
        using var other = new HttpRequestMessage(HttpMethod.Get, "https://example.invalid/cancel");
        using var cancellation = new CancellationTokenSource();
        cancellation.Cancel();
        Assert.ThrowsAny<OperationCanceledException>(() => client.Send(other, cancellation.Token));
        Assert.Throws<ArgumentNullException>("request", () => client.Send(null!));
        Assert.Equal(0, transport.SyncCalls);
        Assert.Equal(0, transport.AsyncCalls);
    }

    [Fact]
    public async Task TelemetryRequiresWaitAndResponseAndCannotChangeReturnedOutcome()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(1), clock);
        int calls = 0;
        InvalidOperationException innerFailure = new("Transport unavailable.");
        using var body = new UnreadableContent();
        using var returned = new HttpResponseMessage(HttpStatusCode.BadGateway) { Content = body };
        using var transport = new Transport((request, _) =>
            request.RequestUri!.AbsolutePath == "/fail" ? Task.FromException<HttpResponseMessage>(innerFailure) :
            Task.FromResult(request.RequestUri.AbsolutePath == "/immediate" ? new HttpResponseMessage(HttpStatusCode.OK) : returned));
        using var handler = new CooldownHandler(gate, () =>
        {
            Interlocked.Increment(ref calls);
            throw new InvalidOperationException("Usage reporting unavailable.");
        })
        { InnerHandler = transport };
        using var client = new HttpClient(handler);
        using HttpResponseMessage initial = await client.GetAsync("https://example.invalid/immediate");
        Assert.Equal(0, calls);

        gate.Observe(TimeSpan.FromSeconds(1));
        Task<HttpResponseMessage> failed = client.GetAsync("https://example.invalid/fail");
        clock.Advance(TimeSpan.FromSeconds(1));
        Assert.Same(innerFailure, await Assert.ThrowsAsync<InvalidOperationException>(() => failed.WaitAsync(Timeout)));
        Assert.Equal(0, calls);
        Assert.Equal(CooldownState.Open, gate.GetStatus().State);

        gate.Observe(TimeSpan.FromSeconds(1));
        using var cancellation = new CancellationTokenSource();
        Task<HttpResponseMessage> rejected = client.GetAsync("https://example.invalid/cancel", cancellation.Token);
        CooldownQueueFullException full = await Assert.ThrowsAsync<CooldownQueueFullException>(
            () => client.GetAsync("https://example.invalid/synthetic-private-marker"));
        Assert.DoesNotContain("synthetic-private-marker", full.ToString(), StringComparison.Ordinal);
        cancellation.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => rejected.WaitAsync(Timeout));
        Assert.Equal(0, calls);

        Task<HttpResponseMessage> waited = client.GetAsync("https://example.invalid/wait", HttpCompletionOption.ResponseHeadersRead);
        clock.Advance(TimeSpan.FromSeconds(1));
        Assert.Same(returned, await waited.WaitAsync(Timeout));
        Assert.Equal(1, calls);
        Assert.Equal(0, body.Disposals);
        Assert.Equal(0, body.Reads);
        await gate.WaitAsync();
        gate.Observe(TimeSpan.FromDays(2));
        await Assert.ThrowsAsync<CooldownSuspendedException>(() => client.GetAsync("https://example.invalid/suspended"));
        Assert.Equal(1, calls);
    }

    [Theory]
    [InlineData(false, false)]
    [InlineData(true, false)]
    [InlineData(false, true)]
    [InlineData(true, true)]
    public async Task MissingInnerResponseCannotBeObservedOrCounted(bool waited, bool cancelBeforeReceipt)
    {
        var clock = new TestClock { FailUtc = true };
        var gate = new CooldownGate(new(1), clock);
        using var cancellation = new CancellationTokenSource();
        using var transport = new Transport((_, _) =>
        {
            if (cancelBeforeReceipt)
                cancellation.Cancel();

            return Task.FromResult<HttpResponseMessage>(null!);
        });
        int signals = 0;
        using var handler = new CooldownHandler(gate, () => Interlocked.Increment(ref signals)) { InnerHandler = transport };
        using var client = new HttpClient(handler, disposeHandler: false);
        if (waited)
            gate.Observe(TimeSpan.FromSeconds(1));

        Task<HttpResponseMessage> pending = client.GetAsync("https://example.invalid/no-response", cancellation.Token);
        if (waited)
        {
            Assert.Equal(0, transport.AsyncCalls);
            clock.Advance(TimeSpan.FromSeconds(1));
        }

        await Assert.ThrowsAsync<InvalidOperationException>(() => pending.WaitAsync(Timeout));
        Assert.Equal(1, transport.AsyncCalls);
        Assert.Equal(0, signals);
        Assert.Equal(0, clock.UtcReads);
        Assert.Equal(0, clock.LiveTimers);
        Assert.Equal(CooldownState.Open, gate.GetStatus().State);
    }

    [Theory]
    [InlineData("returned after cancellation", 0)]
    [InlineData("transport cancellation", 0)]
    [InlineData("observing fails", 1)]
    [InlineData("response suspends", 1)]
    [InlineData("503 records", 1)]
    [InlineData("outer buffering cancels", 1)]
    public async Task UsageEligibilityIsDecidedAtInnerResponseReceipt(string scenario, int expectedSignals)
    {
        var clock = new TestClock { FailUtc = scenario == "observing fails" };
        var gate = new CooldownGate(new(1), clock);
        var dispatched = new TaskCompletionSource<CancellationToken>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var inner = new TaskCompletionSourceScope();
        using var cancellation = new CancellationTokenSource();
        using var body = new UnreadableContent { FailOnFirstDispose = scenario == "observing fails" };
        using var buffer = new PendingContent();
        using var response = scenario switch
        {
            "observing fails" => Throttled("Thu, 01 Jan 2026 00:00:10 GMT"),
            "response suspends" => Throttled("9999999"),
            "503 records" => new HttpResponseMessage(HttpStatusCode.ServiceUnavailable),
            _ => new HttpResponseMessage(HttpStatusCode.BadGateway)
        };
        response.Content = scenario == "outer buffering cancels" ? buffer : body;
        if (scenario == "503 records")
            response.Headers.TryAddWithoutValidation("Retry-After", "1");
        using var transport = new Transport((_, token) =>
        {
            dispatched.TrySetResult(token);
            return inner.Response.Task;
        });
        int signals = 0;
        using var handler = new CooldownHandler(gate, () => Interlocked.Increment(ref signals)) { InnerHandler = transport };
        using HttpMessageInvoker client = scenario == "outer buffering cancels" ?
            new HttpClient(handler, disposeHandler: false) : new HttpMessageInvoker(handler, disposeHandler: false);
        using var request = new HttpRequestMessage(HttpMethod.Get, "https://example.invalid/boundary");
        gate.Observe(TimeSpan.FromSeconds(1));
        Task<HttpResponseMessage> pending = client.SendAsync(request, cancellation.Token);
        Assert.Equal(0, transport.AsyncCalls);
        clock.Advance(TimeSpan.FromSeconds(1));
        CancellationToken token = await dispatched.Task.WaitAsync(Timeout);
        Assert.Equal(0, signals);
        if (scenario is "returned after cancellation" or "transport cancellation")
        {
            cancellation.Cancel();
            Assert.True(token.IsCancellationRequested);
        }

        if (scenario == "transport cancellation")
            inner.Response.SetCanceled(token);
        else
            inner.Response.SetResult(response);

        switch (scenario)
        {
            case "transport cancellation":
                await Assert.ThrowsAnyAsync<OperationCanceledException>(() => pending.WaitAsync(Timeout));
                Assert.Equal(0, body.Disposals);
                break;
            case "observing fails":
                InvalidOperationException error = await Assert.ThrowsAsync<InvalidOperationException>(() => pending.WaitAsync(Timeout));
                Assert.Equal("Clock unavailable.", error.Message);
                Assert.Equal(1, body.Disposals);
                break;
            case "outer buffering cancels":
                await buffer.Started.Task.WaitAsync(Timeout);
                cancellation.Cancel();
                await Assert.ThrowsAnyAsync<OperationCanceledException>(() => pending.WaitAsync(Timeout));
                Assert.Equal(1, buffer.Disposals);
                break;
            default:
                Assert.Same(response, await pending.WaitAsync(Timeout));
                Assert.Equal(0, body.Disposals);
                break;
        }

        Assert.Equal(1, transport.AsyncCalls);
        Assert.Equal(expectedSignals, signals);
        Assert.Equal(0, body.Reads);
        Assert.Equal(0, clock.LiveTimers);
        Assert.Equal(scenario switch
        {
            "response suspends" => CooldownState.Suspended,
            "503 records" => CooldownState.Paused,
            _ => CooldownState.Open
        }, gate.GetStatus().State);
    }

    private static HttpClient Client(CooldownGate gate, Transport transport) =>
        new(new CooldownHandler(gate) { InnerHandler = transport });

    private static HttpResponseMessage Throttled(string value)
    {
        var response = new HttpResponseMessage(HttpStatusCode.TooManyRequests);
        response.Headers.TryAddWithoutValidation("Retry-After", value);
        return response;
    }

    private sealed class Transport(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> send) : HttpMessageHandler
    {
        private int asyncCalls;
        internal int AsyncCalls => Volatile.Read(ref asyncCalls);
        internal int SyncCalls { get; private set; }

        protected override HttpResponseMessage Send(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            SyncCalls++;
            throw new InvalidOperationException("Unexpected synchronous dispatch.");
        }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Interlocked.Increment(ref asyncCalls);
            return send(request, cancellationToken);
        }
    }

    private sealed class RetryHandler(ResiliencePipeline<HttpResponseMessage> pipeline) : DelegatingHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            pipeline.ExecuteAsync(ct => new ValueTask<HttpResponseMessage>(base.SendAsync(request, ct)), cancellationToken).AsTask();
    }

    private sealed class UnreadableContent : HttpContent
    {
        internal int Reads { get; private set; }
        internal int Disposals { get; private set; }
        internal bool FailOnFirstDispose { get; init; }

        protected override bool TryComputeLength(out long length)
        {
            length = -1;
            return false;
        }

        protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context)
        {
            Reads++;
            throw new InvalidOperationException("Body read unexpectedly.");
        }

        protected override void Dispose(bool disposing)
        {
            base.Dispose(disposing);
            if (disposing && ++Disposals == 1 && FailOnFirstDispose)
                throw new InvalidOperationException("Disposal failed.");
        }
    }

    private sealed class TaskCompletionSourceScope : IDisposable
    {
        internal TaskCompletionSource<HttpResponseMessage> Response { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public void Dispose() => Response.TrySetCanceled();
    }

    private sealed class PendingContent : HttpContent
    {
        internal TaskCompletionSource Started { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal int Disposals { get; private set; }

        protected override bool TryComputeLength(out long length)
        {
            length = -1;
            return false;
        }

        protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context) =>
            throw new InvalidOperationException("Expected cancellable buffering.");

        protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context, CancellationToken cancellationToken)
        {
            Started.TrySetResult();
            return Task.Delay(System.Threading.Timeout.InfiniteTimeSpan, cancellationToken);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
                Disposals++;
            base.Dispose(disposing);
        }
    }
}
