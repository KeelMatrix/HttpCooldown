namespace KeelMatrix.HttpCooldown;

/// <summary>Applies a shared cooldown gate to an asynchronous HTTP pipeline.</summary>
/// <remarks>Place retry policies outside this handler so each attempt crosses the gate.</remarks>
public sealed class CooldownHandler : DelegatingHandler
{
    private readonly CooldownGate gate;
    private readonly Action trackUsage;

    /// <summary>Creates a handler for a caller-owned gate. Set <see cref="DelegatingHandler.InnerHandler"/> before use.</summary>
    /// <param name="gate">The gate shared by clients within one explicit quota pool.</param>
    /// <exception cref="ArgumentNullException"><paramref name="gate"/> is null.</exception>
    public CooldownHandler(CooldownGate gate) : this(gate, UsageTelemetry.Track) { }

    internal CooldownHandler(CooldownGate gate, Action trackUsage)
    {
        ArgumentNullException.ThrowIfNull(gate);
        this.gate = gate;
        this.trackUsage = trackUsage;
    }

    /// <summary>Refuses synchronous HTTP before dispatch.</summary>
    /// <exception cref="NotSupportedException">Use an asynchronous HTTP method.</exception>
    protected override HttpResponseMessage Send(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        cancellationToken.ThrowIfCancellationRequested();
        throw new NotSupportedException("HttpCooldown supports asynchronous HTTP requests only. Use SendAsync.");
    }

    /// <summary>Waits for admission, sends once, and returns the caller-owned response after observation.</summary>
    /// <exception cref="InvalidOperationException">The inner handler completed without a response.</exception>
    /// <remarks>
    /// Usage reporting applies when the call waited and the inner handler returned a response before cancellation
    /// was observed at response receipt. Later observation or caller-side buffering cannot change that eligibility.
    /// <para>
    /// Usage reports exclude caller request data and trace context. When the host enables .NET HTTP tracing, the
    /// shared telemetry transport can generate its own trace ID for a usage request.
    /// </para>
    /// </remarks>
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        CooldownWaitResult wait = await gate.WaitAsync(cancellationToken).ConfigureAwait(false);
        HttpResponseMessage response = await base.SendAsync(request, cancellationToken).ConfigureAwait(false)
            ?? throw new InvalidOperationException("The inner handler completed without a response.");
        bool eligible = wait.Waited && !cancellationToken.IsCancellationRequested;
        try
        {
            gate.Observe(response);
        }
        catch
        {
            try
            {
                response.Dispose();
            }
            catch
            {
                // Preserve the observation failure when disposal also fails.
            }

            throw;
        }

        finally
        {
            if (eligible)
            {
                try
                {
                    trackUsage();
                }
                catch
                {
                    // Telemetry must preserve the HTTP outcome.
                }
            }
        }

        return response;
    }
}
