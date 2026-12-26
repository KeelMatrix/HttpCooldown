using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text.RegularExpressions;
using KeelMatrix.Telemetry;

internal static class ValidationTelemetry
{
    [ModuleInitializer]
    internal static void Initialize()
    {
        const string key = "KEELMATRIX_NO_TELEMETRY";

        // Direct test and sample runs have no parent script to configure the process.
        if (Environment.GetEnvironmentVariable("HTTPCOOLDOWN_VALIDATION") is null)
        {
            Environment.SetEnvironmentVariable(key, "1");
        }
        else
        {
            var settings = Environment.GetEnvironmentVariables().Keys.Cast<string>()
                .Where(name => Regex.IsMatch(name, "^KEELMATRIX_(NO_?TEL|.*TELEM|.*METRY$)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant));
            if (!settings.SequenceEqual([key]))
                throw new InvalidOperationException("Expected only KEELMATRIX_NO_TELEMETRY in the validation host.");
        }

        var status = RepositoryTelemetry.GetEffectiveStatus(string.Empty);
        if (status.IsEnabled || status.WinningVariableName != key || Environment.GetEnvironmentVariable(key) != "1")
            throw new InvalidOperationException("Validation requires KEELMATRIX_NO_TELEMETRY=1.");

        // The locked client has no public process switch. Prevent worker creation
        // even if the environment changes later, before any queue or network access.
        var config = typeof(Client).Assembly.GetType("KeelMatrix.Telemetry.TelemetryConfig", throwOnError: true)!;
        const string method = "DisableTelemetryForCurrentProcess";
        var disable = config.GetMethod(method, BindingFlags.Static | BindingFlags.NonPublic)
            ?? throw new MissingMethodException(config.FullName, method);
        disable.Invoke(null, null);
    }
}
