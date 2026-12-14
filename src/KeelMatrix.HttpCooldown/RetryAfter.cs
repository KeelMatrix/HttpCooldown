using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Text.RegularExpressions;

namespace KeelMatrix.HttpCooldown;

internal static partial class RetryAfter
{
    private const string DayName = @"(?<weekday>Mon|Tue|Wed|Thu|Fri|Sat|Sun)";
    private const string LongDayName = @"(?<weekday>Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)";
    private const string Month = @"(?<month>Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)";
    private const string Day = @"(?<day>[0-9]{2})";
    private const string Year = @"(?<year>[0-9]{4})";
    private const string Time = @"(?<hour>[0-9]{2}):(?<minute>[0-9]{2}):(?<second>[0-9]{2})";

    [GeneratedRegex(@"\A(?:" +
        DayName + ", " + Day + " " + Month + " " + Year + " " + Time + " GMT|" +
        LongDayName + ", " + Day + "-" + Month + @"-(?<year>[0-9]{2}) " + Time + " GMT|" +
        DayName + " " + Month + @" (?<day>[0-9]{2}| [0-9]) " + Time + " " + Year + @")\z")]
    private static partial Regex HttpDate();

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

        if (!TryReadDate(token, clock, out delay))
            return CooldownObservation.InvalidHeader;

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

    private static bool TryReadDate(ReadOnlySpan<char> token, TimeProvider clock, out TimeSpan delay)
    {
        delay = TimeSpan.Zero;
        // Bound the work and copy to the lengths of the three RFC 9110 date forms.
        if (token.Length is < 24 or > 33 || !char.IsAsciiLetter(token[0]))
            return false;

        Match match = HttpDate().Match(token.ToString());
        if (!match.Success)
            return false;

        GroupCollection parts = match.Groups;
        int month = Array.IndexOf(DateTimeFormatInfo.InvariantInfo.AbbreviatedMonthNames, parts["month"].Value) + 1;
        int day = int.Parse(parts["day"].ValueSpan, CultureInfo.InvariantCulture);
        int hour = int.Parse(parts["hour"].ValueSpan, CultureInfo.InvariantCulture);
        int minute = int.Parse(parts["minute"].ValueSpan, CultureInfo.InvariantCulture);
        int second = int.Parse(parts["second"].ValueSpan, CultureInfo.InvariantCulture);
        int year = int.Parse(parts["year"].ValueSpan, CultureInfo.InvariantCulture);
        if (day < 1 || day > DateTime.DaysInMonth(2000, month) || hour > 23 || minute > 59 || second > 60 ||
            (second == 60 && (hour != 23 || minute != 59)))
            return false;

        DateTimeOffset? utc = null;
        if (parts["year"].Length == 2)
        {
            utc = clock.GetUtcNow().ToUniversalTime();
            DateTimeOffset cutoff = utc.Value.Year <= 9949 ? utc.Value.AddYears(50) : DateTimeOffset.MaxValue;
            year += cutoff.Year / 100 * 100;
            if ((year, month, day, hour, minute, second)
                .CompareTo((cutoff.Year, cutoff.Month, cutoff.Day, cutoff.Hour, cutoff.Minute, cutoff.Second)) > 0)
            {
                year -= 100;
            }
        }

        if (year < 1900 || day > DateTime.DaysInMonth(year, month) ||
            (second == 60 && !IsLeapSecondDay(year, month, day)))
            return false;

        // Validate the weekday on the stated date before carrying a leap second into the next minute.
        var date = new DateTimeOffset(year, month, day, hour, minute, Math.Min(second, 59), TimeSpan.Zero);
        if (!date.DayOfWeek.ToString().AsSpan().StartsWith(parts["weekday"].ValueSpan, StringComparison.Ordinal))
            return false;

        if (second == 60)
            date = date.AddSeconds(1);

        delay = date - (utc ?? clock.GetUtcNow());
        return true;
    }

    private static bool IsLeapSecondDay(int year, int month, int day)
    {
        // UTC insertion days from the IERS history, through Bulletin C 72.
        // https://hpiers.obspm.fr/iers/bul/bulc/Leap_Second.dat lists the following effective dates.
        ReadOnlySpan<int> insertionDays =
        [
            19720630, 19721231, 19731231, 19741231, 19751231, 19761231, 19771231,
            19781231, 19791231, 19810630, 19820630, 19830630, 19850630, 19871231,
            19891231, 19901231, 19920630, 19930630, 19940630, 19951231, 19970630,
            19981231, 20051231, 20081231, 20120630, 20150630, 20161231
        ];
        return insertionDays.BinarySearch(year * 10_000 + month * 100 + day) >= 0;
    }
}
