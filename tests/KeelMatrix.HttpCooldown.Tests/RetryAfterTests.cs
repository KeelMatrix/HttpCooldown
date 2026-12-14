using System.Globalization;
using System.Net;

namespace KeelMatrix.HttpCooldown.Tests;

public sealed class RetryAfterTests
{
    [Theory]
    [InlineData(429, null, CooldownObservation.MissingHeader)]
    [InlineData(503, "0", CooldownObservation.Recorded)]
    [InlineData(429, " \t001\t ", CooldownObservation.Recorded)]
    [InlineData(200, "99999999999999999", CooldownObservation.IgnoredStatus)]
    [InlineData(502, "1", CooldownObservation.IgnoredStatus)]
    [InlineData(429, "", CooldownObservation.InvalidHeader)]
    [InlineData(503, "\t ", CooldownObservation.InvalidHeader)]
    [InlineData(429, "-1", CooldownObservation.InvalidHeader)]
    [InlineData(429, "+1", CooldownObservation.InvalidHeader)]
    [InlineData(429, "1.0", CooldownObservation.InvalidHeader)]
    [InlineData(429, "1 2", CooldownObservation.InvalidHeader)]
    [InlineData(429, "1\t2", CooldownObservation.InvalidHeader)]
    [InlineData(429, "\u00a01", CooldownObservation.InvalidHeader)]
    [InlineData(429, "1\u00a0", CooldownObservation.InvalidHeader)]
    [InlineData(429, "١", CooldownObservation.InvalidHeader)]
    [InlineData(429, "１", CooldownObservation.InvalidHeader)]
    [InlineData(503, "1, 2", CooldownObservation.InvalidHeader)]
    [InlineData(429, "Wed, 31 Dec 2025 23:59:59 GMT", CooldownObservation.Past)]
    [InlineData(429, "Thu, 01 Jan 2026 00:00:00 GMT", CooldownObservation.Recorded)]
    [InlineData(429, "Thu, 01 Jan 2026 00:00:00 GMT, 5", CooldownObservation.InvalidHeader)]
    [InlineData(429, "Thu, 01 Jan 2026 00:00:00 GMT, Thu, 01 Jan 2026 00:00:10 GMT", CooldownObservation.InvalidHeader)]
    [InlineData(429, "Thu, 01 Jan 2026 00:00:00 GMT\n", CooldownObservation.InvalidHeader)]
    public void ClassifiesHeaderWhilePreservingAnExistingPause(int status, string? value, CooldownObservation expected)
    {
        var gate = new CooldownGate(new(), new TestClock());
        gate.Observe(TimeSpan.FromSeconds(2));
        using var response = Create((HttpStatusCode)status, value);
        Assert.Equal(expected, gate.Observe(response));
        Assert.Equal(TimeSpan.FromSeconds(2), gate.GetStatus().Remaining);
    }

    [Fact]
    public void MultipleRawValuesAndMalformedObservationsKeepSuspension()
    {
        var gate = new CooldownGate(new(), new TestClock());
        gate.Observe(TimeSpan.FromDays(2));
        using var multiple = Create(HttpStatusCode.TooManyRequests, "0");
        multiple.Headers.TryAddWithoutValidation("Retry-After", "1");
        using var absent = Create(HttpStatusCode.ServiceUnavailable, null);
        using var ignored = Create(HttpStatusCode.OK, "0");
        using var zero = Create(HttpStatusCode.ServiceUnavailable, "0");
        using var past = Create(HttpStatusCode.TooManyRequests, "Wed, 31 Dec 2025 23:59:59 GMT");
        Assert.Equal(CooldownObservation.InvalidHeader, gate.Observe(multiple));
        Assert.Equal(CooldownObservation.MissingHeader, gate.Observe(absent));
        Assert.Equal(CooldownObservation.IgnoredStatus, gate.Observe(ignored));
        Assert.Equal(CooldownObservation.Suspended, gate.Observe(zero));
        Assert.Equal(CooldownObservation.Past, gate.Observe(past));
        Assert.Equal(CooldownState.Suspended, gate.GetStatus().State);
    }

    [Fact]
    public void LongAsciiTokensAreFullyValidatedAfterSaturation()
    {
        var gate = new CooldownGate(new(maximumCooldown: TimeSpan.FromSeconds(1)), new TestClock());
        string huge = new('9', 20_000);
        using var leadingZeros = Create(HttpStatusCode.ServiceUnavailable, new string('0', 20_000) + "1");
        using var tooLarge = Create(HttpStatusCode.ServiceUnavailable, huge);
        using var suffix = Create(HttpStatusCode.ServiceUnavailable, huge + "x");
        Assert.Equal(CooldownObservation.Recorded, gate.Observe(leadingZeros));
        Assert.Equal(CooldownObservation.InvalidHeader, gate.Observe(suffix));
        Assert.Equal(TimeSpan.FromSeconds(1), gate.GetStatus().Remaining);
        Assert.Equal(CooldownObservation.Suspended, gate.Observe(tooLarge));
        Assert.Equal(CooldownObservation.InvalidHeader, gate.Observe(suffix));
    }

    [Fact]
    public async Task HttpDateConvertsOnceAndUtcJumpsDoNotMoveMonotonicDeadline()
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(), clock);
        string date = clock.GetUtcNow().AddSeconds(3).ToString("R", CultureInfo.InvariantCulture);
        using var response = Create(HttpStatusCode.TooManyRequests, " \t" + date + "\t ");
        Assert.Equal(CooldownObservation.Recorded, gate.Observe(response));
        Task<CooldownWaitResult> waiting = gate.WaitAsync().AsTask();
        clock.UtcOffset = TimeSpan.FromDays(20);
        clock.Advance(TimeSpan.FromSeconds(2));
        Assert.Equal(TimeSpan.FromSeconds(1), gate.GetStatus().Remaining);
        Assert.False(waiting.IsCompleted);
        clock.UtcOffset = TimeSpan.FromDays(-20);
        clock.Advance(TimeSpan.FromSeconds(1));
        Assert.Equal(TimeSpan.FromSeconds(3), (await waiting.WaitAsync(TimeSpan.FromSeconds(10))).ElapsedWait);
    }

    private static HttpResponseMessage Create(HttpStatusCode status, string? value)
    {
        var response = new HttpResponseMessage(status);
        if (value is not null)
            Assert.True(response.Headers.TryAddWithoutValidation("Retry-After", value));
        return response;
    }
}
