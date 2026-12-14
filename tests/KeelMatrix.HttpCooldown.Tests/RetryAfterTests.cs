using System.Globalization;
using System.Net;
using System.Net.Http.Headers;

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
        Assert.Equal(2, clock.UtcReads);
        Task<CooldownWaitResult> waiting = gate.WaitAsync().AsTask();
        clock.UtcOffset = TimeSpan.FromDays(20);
        clock.Advance(TimeSpan.FromSeconds(2));
        Assert.Equal(TimeSpan.FromSeconds(1), gate.GetStatus().Remaining);
        Assert.False(waiting.IsCompleted);
        clock.UtcOffset = TimeSpan.FromDays(-20);
        clock.Advance(TimeSpan.FromSeconds(1));
        Assert.Equal(TimeSpan.FromSeconds(3), (await waiting.WaitAsync(TimeSpan.FromSeconds(10))).ElapsedWait);
        Assert.Equal(2, clock.UtcReads);
    }

    [Theory]
    [InlineData("ddd, dd MMM yyyy HH:mm:ss 'GMT'")]
    [InlineData("dddd, dd-MMM-yy HH:mm:ss 'GMT'")]
    [InlineData("ddd MMM  d HH:mm:ss yyyy")]
    public void AllHttpDateFormsUseTheSuppliedUtcClockAtZeroAndTheCap(string format)
    {
        DateTimeOffset target = new(2050, 1, 1, 0, 0, 1, TimeSpan.Zero);
        TimeSpan cap = TimeSpan.FromSeconds(3);
        string token = " \t" + target.ToString(format, CultureInfo.InvariantCulture) + "\t ";
        CultureInfo previous = CultureInfo.CurrentCulture;
        CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("th-TH");
        try
        {
            foreach (HttpStatusCode status in EligibleStatuses)
            {
                foreach (long ticks in new[] { -1, 0, 1, cap.Ticks - 1, cap.Ticks, cap.Ticks + 1 })
                {
                    var clock = new TestClock(target.AddTicks(-ticks));
                    var gate = new CooldownGate(new(maximumCooldown: cap), clock);
                    using var response = Create(status, token);
                    CooldownObservation expected = ticks < 0 ? CooldownObservation.Past :
                        ticks > cap.Ticks ? CooldownObservation.Suspended : CooldownObservation.Recorded;
                    Assert.Equal(expected, gate.Observe(response));
                    Assert.Equal(1, clock.UtcReads);
                    Assert.Equal(ticks > cap.Ticks ? null : TimeSpan.FromTicks(Math.Max(ticks, 0)),
                        gate.GetStatus().Remaining);
                }
            }
        }
        finally { CultureInfo.CurrentCulture = previous; }
    }

    [Theory]
    [InlineData("2026-12-31T23:59:58Z", "2027-01-01T00:00:01Z", CooldownObservation.Recorded)]
    [InlineData("2051-12-31T23:59:58Z", "2052-01-01T00:00:01Z", CooldownObservation.Recorded)]
    [InlineData("2070-12-31T23:59:58Z", "2071-01-01T00:00:01Z", CooldownObservation.Recorded)]
    [InlineData("2071-12-31T23:59:58Z", "2072-01-01T00:00:01Z", CooldownObservation.Recorded)]
    [InlineData("2099-12-31T23:59:58Z", "2100-01-01T00:00:01Z", CooldownObservation.Recorded)]
    [InlineData("2026-01-01T00:00:00.0000001Z", "2076-01-01T00:00:00Z", CooldownObservation.Suspended)]
    [InlineData("2026-01-01T00:00:00Z", "2076-01-01T00:00:00Z", CooldownObservation.Suspended)]
    [InlineData("2025-12-31T23:59:59.9999999Z", "1976-01-01T00:00:00Z", CooldownObservation.Past)]
    [InlineData("2050-02-28T00:00:00Z", "2000-02-29T00:00:00Z", CooldownObservation.Past)]
    public void Rfc850ResolvesTheCenturyBeforeCheckingTheWeekday(string now, string resolved, CooldownObservation expected)
    {
        var clock = new TestClock(DateTimeOffset.Parse(now, CultureInfo.InvariantCulture));
        var gate = new CooldownGate(new(maximumCooldown: TimeSpan.FromSeconds(3)), clock);
        using var response = Create(HttpStatusCode.ServiceUnavailable,
            DateTimeOffset.Parse(resolved, CultureInfo.InvariantCulture)
                .ToString("dddd, dd-MMM-yy HH:mm:ss 'GMT'", CultureInfo.InvariantCulture));
        Assert.Equal(expected, gate.Observe(response));
        Assert.Equal(1, clock.UtcReads);
        if (expected == CooldownObservation.Recorded)
            Assert.Equal(TimeSpan.FromSeconds(3), gate.GetStatus().Remaining);
    }

    [Fact]
    public void Rfc850RejectsFebruary29WhenTheSelectedCenturyIsNotALeapYear()
    {
        var clock = new TestClock(new DateTimeOffset(2050, 3, 1, 0, 0, 0, TimeSpan.Zero));
        var gate = new CooldownGate(new(), clock);
        using var response = Create(HttpStatusCode.TooManyRequests, "Tuesday, 29-Feb-00 00:00:00 GMT");
        Assert.Equal(CooldownObservation.InvalidHeader, gate.Observe(response));
        Assert.Equal(CooldownState.Open, gate.GetStatus().State);
        Assert.Equal(1, clock.UtcReads);
    }

    [Theory]
    [InlineData("Thu, 01 Jan 2026 00:00:04 UTC")]
    [InlineData("Thu, 01 Jan 2026 00:00:04")]
    [InlineData("Thu, 01 Jan 2026 00:00:04 +0000")]
    [InlineData("Thu, 01 Jan 2026 00:00:04 gmt")]
    [InlineData("Thu, 01\tJan 2026 00:00:04 GMT")]
    [InlineData("Thu,  01 Jan 2026 00:00:04 GMT")]
    [InlineData("Thu, 01 Jan 2026 00:00:04\r\n GMT")]
    [InlineData("Thu, 01 Jan 2026 00:00:04 GMT\v")]
    [InlineData("\u00a0Thu, 01 Jan 2026 00:00:04 GMT")]
    [InlineData("Thu, 01 Jan 2026 00:00:04 GMT,")]
    [InlineData("Thu, 01 Jan 2026 00:00:04 GMT junk")]
    [InlineData("Fri, 01 Jan 2026 00:00:04 GMT")]
    [InlineData("Thu, 01 Jan 2026 24:00:04 GMT")]
    [InlineData("Thu, 01 Jan 2026 00:00:60 GMT")]
    [InlineData("Thursday, 01 Jan-26 00:00:04 GMT")]
    [InlineData("Thursday, 01-Jan-26 00:00:04 +00:00")]
    [InlineData("Thursday, 01-Jan-26 00:00:04")]
    [InlineData("Thu Jan 1 00:00:04 2026")]
    [InlineData("Thu Jan  1 00:00:04 2026 GMT")]
    [InlineData("Thu Feb 30 00:00:04 2026")]
    [InlineData("Mon, 29 Feb 1900 00:00:04 GMT")]
    [InlineData("Mon Feb 29 00:00:04 1900")]
    [InlineData("Fri, 31 Dec 9999 23:59:60 GMT")]
    public async Task MalformedDatesLeaveAllStatesAndAdmissionsIntact(string token)
    {
        foreach (HttpStatusCode status in EligibleStatuses)
        {
            foreach (CooldownState state in Enum.GetValues<CooldownState>())
            {
                var clock = new TestClock();
                var gate = new CooldownGate(new(1, TimeSpan.FromSeconds(3)), clock);
                if (state == CooldownState.Paused)
                    gate.Observe(TimeSpan.FromSeconds(2));
                else if (state == CooldownState.Suspended)
                    gate.Observe(TimeSpan.FromSeconds(4));

                CooldownStatus before = gate.GetStatus();
                using var response = Create(status, token);
                Assert.Equal(CooldownObservation.InvalidHeader, gate.Observe(response));
                Assert.Equal(state, gate.GetStatus().State);
                Assert.Equal(before.Remaining, gate.GetStatus().Remaining);
                Assert.Equal(0, clock.UtcReads);

                Task<CooldownWaitResult> next = gate.WaitAsync().AsTask();
                if (state == CooldownState.Suspended)
                    await Assert.ThrowsAsync<CooldownSuspendedException>(() => next);
                else if (state == CooldownState.Paused)
                {
                    Assert.False(next.IsCompleted);
                    gate.Reset();
                    Assert.True((await next.WaitAsync(TimeSpan.FromSeconds(10))).Waited);
                }
                else
                    Assert.False((await next).Waited);
            }
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void FrameworkDateValuesRemainUsable(bool typed)
    {
        var clock = new TestClock();
        var gate = new CooldownGate(new(), clock);
        using var response = Create(HttpStatusCode.TooManyRequests,
            typed ? null : "Thu, 01 Jan 2026 00:00:03 UTC");
        if (typed)
            response.Headers.RetryAfter = new RetryConditionHeaderValue(
                new DateTimeOffset(2026, 1, 1, 0, 0, 3, TimeSpan.Zero));
        else
            Assert.NotNull(response.Headers.RetryAfter?.Date);

        Assert.Equal(CooldownObservation.Recorded, gate.Observe(response));
        Assert.Equal(TimeSpan.FromSeconds(3), gate.GetStatus().Remaining);
        Assert.Equal(1, clock.UtcReads);
    }

    [Fact]
    public void LeapSecondUsesTheEndOfTheUtcDay()
    {
        var clock = new TestClock(new DateTimeOffset(2016, 12, 31, 23, 59, 59, TimeSpan.Zero));
        var gate = new CooldownGate(new(), clock);
        using var response = Create(HttpStatusCode.ServiceUnavailable, "Sat, 31 Dec 2016 23:59:60 GMT");
        Assert.Equal(CooldownObservation.Recorded, gate.Observe(response));
        Assert.Equal(TimeSpan.FromSeconds(1), gate.GetStatus().Remaining);
        Assert.Equal(1, clock.UtcReads);
    }

    [Theory]
    [InlineData("1972-06-30T23:59:59Z", true)]
    [InlineData("2016-12-31T23:59:59Z", true)]
    [InlineData("2017-12-31T23:59:59Z", false)]
    [InlineData("2026-01-06T23:59:59Z", false)]
    [InlineData("2016-12-31T23:58:59Z", false)]
    [InlineData("2016-12-30T23:59:59Z", false)]
    public void LeapSecondClassificationPrecedesStateAndDelayLimits(string statedTime, bool valid)
    {
        DateTimeOffset precedingSecond = DateTimeOffset.Parse(statedTime, CultureInfo.InvariantCulture);
        DateTimeOffset representedTime = precedingSecond.AddSeconds(1);
        TimeSpan cap = TimeSpan.FromSeconds(1);
        foreach (string format in new[] { "ddd, dd MMM yyyy HH:mm:'60' 'GMT'", "dddd, dd-MMM-yy HH:mm:'60' 'GMT'",
                     "ddd MMM dd HH:mm:'60' yyyy" })
            foreach (HttpStatusCode status in EligibleStatuses)
                foreach (CooldownState state in Enum.GetValues<CooldownState>())
                    foreach (long ticks in new[] { -1, 0, cap.Ticks, cap.Ticks + 1 })
                    {
                        var clock = new TestClock(representedTime.AddTicks(-ticks));
                        var gate = new CooldownGate(new(maximumCooldown: cap), clock);
                        if (state == CooldownState.Paused)
                            gate.Observe(TimeSpan.FromMilliseconds(500));
                        else if (state == CooldownState.Suspended)
                            gate.Observe(cap + TimeSpan.FromTicks(1));

                        CooldownStatus before = gate.GetStatus();
                        using var response = Create(status, precedingSecond.ToString(format, CultureInfo.InvariantCulture));
                        CooldownObservation expected = !valid ? CooldownObservation.InvalidHeader :
                            ticks < 0 ? CooldownObservation.Past :
                            state == CooldownState.Suspended || ticks > cap.Ticks ? CooldownObservation.Suspended :
                            CooldownObservation.Recorded;
                        Assert.Equal(expected, gate.Observe(response));
                        TimeSpan? remaining = expected switch
                        {
                            CooldownObservation.Suspended => null,
                            CooldownObservation.Recorded => TimeSpan.FromTicks(Math.Max(before.Remaining!.Value.Ticks, ticks)),
                            _ => before.Remaining
                        };
                        Assert.Equal(remaining, gate.GetStatus().Remaining);
                        Assert.Equal(remaining is null ? CooldownState.Suspended :
                            remaining == TimeSpan.Zero ? CooldownState.Open : CooldownState.Paused, gate.GetStatus().State);
                        Assert.InRange(clock.UtcReads, valid ? 1 : 0, 1);
                    }
    }

    [Theory]
    [InlineData("1899-12-31T00:00:00Z", false)]
    [InlineData("1900-01-01T00:00:00Z", true)]
    [InlineData("2000-02-29T00:00:00Z", true)]
    [InlineData("9999-12-31T23:59:59Z", true)]
    public void CalendarYearLimitsApplyToEveryDateForm(string value, bool valid)
    {
        DateTimeOffset date = DateTimeOffset.Parse(value, CultureInfo.InvariantCulture);
        foreach (string format in new[] { "ddd, dd MMM yyyy HH:mm:ss 'GMT'", "dddd, dd-MMM-yy HH:mm:ss 'GMT'",
                     "ddd MMM dd HH:mm:ss yyyy" })
            foreach (HttpStatusCode status in EligibleStatuses)
            {
                var clock = new TestClock(date.AddSeconds(-1));
                var gate = new CooldownGate(new(maximumCooldown: TimeSpan.FromSeconds(1)), clock);
                using var response = Create(status, date.ToString(format, CultureInfo.InvariantCulture));
                Assert.Equal(valid ? CooldownObservation.Recorded : CooldownObservation.InvalidHeader, gate.Observe(response));
                Assert.Equal(valid ? TimeSpan.FromSeconds(1) : TimeSpan.Zero, gate.GetStatus().Remaining);
            }
    }

    private static IEnumerable<HttpStatusCode> EligibleStatuses =>
        [HttpStatusCode.TooManyRequests, HttpStatusCode.ServiceUnavailable];

    private static HttpResponseMessage Create(HttpStatusCode status, string? value)
    {
        var response = new HttpResponseMessage(status);
        if (value is not null)
            Assert.True(response.Headers.TryAddWithoutValidation("Retry-After", value));
        return response;
    }
}
