using System.Net;
using System.Net.Http.Headers;

namespace KeelMatrix.HttpCooldown;

internal static class RetryAfter
{
    internal static CooldownObservation Read(
        HttpResponseMessage response, TimeSpan maximum, TimeProvider clock, out TimeSpan delay)
    {
        delay = TimeSpan.Zero;
        if (response.StatusCode is not (HttpStatusCode.TooManyRequests or HttpStatusCode.ServiceUnavailable))
            return CooldownObservation.IgnoredStatus;

        if (!response.Headers.NonValidated.TryGetValues("Retry-After", out HeaderStringValues values))
            return CooldownObservation.MissingHeader;

        if (values.Count != 1)
            return CooldownObservation.InvalidHeader;

        using HeaderStringValues.Enumerator enumerator = values.GetEnumerator();
        enumerator.MoveNext();
        string raw = enumerator.Current;
        ReadOnlySpan<char> token = raw.AsSpan().Trim(" \t");
        if (token.IsEmpty)
            return CooldownObservation.InvalidHeader;

        if (TryReadSeconds(token, maximum.Ticks / TimeSpan.TicksPerSecond + 1, out long seconds))
        {
            delay = TimeSpan.FromSeconds(seconds);
            return CooldownObservation.Recorded;
        }

        // All three HTTP-date forms begin with a weekday. Keep numeric junk out of
        // the general parser and pass the original string to avoid copying the field.
        if (!char.IsAsciiLetter(token[0]) || !IsAsciiFieldValue(raw) ||
            !RetryConditionHeaderValue.TryParse(raw, out RetryConditionHeaderValue? parsed) ||
            parsed.Date is not DateTimeOffset date)
            return CooldownObservation.InvalidHeader;

        delay = date - clock.GetUtcNow();
        return delay < TimeSpan.Zero ? CooldownObservation.Past : CooldownObservation.Recorded;
    }

    private static bool TryReadSeconds(ReadOnlySpan<char> token, long saturation, out long seconds)
    {
        seconds = 0;
        foreach (char digit in token)
        {
            if (!char.IsAsciiDigit(digit))
                return false;

            seconds = Math.Min(seconds * 10 + digit - '0', saturation);
        }

        return true;
    }

    private static bool IsAsciiFieldValue(ReadOnlySpan<char> value)
    {
        foreach (char character in value)
        {
            if (character != '\t' && character is < ' ' or > '~')
                return false;
        }

        return true;
    }
}
