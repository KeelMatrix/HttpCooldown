namespace KeelMatrix.HttpCooldown;

/// <summary>Describes the effect of a delay or response observation.</summary>
public enum CooldownObservation
{
    /// <summary>The valid delay was considered for the maximum deadline.</summary>
    Recorded,
    /// <summary>The HTTP status was outside the supported 429 and 503 responses.</summary>
    IgnoredStatus,
    /// <summary>The response lacked Retry-After.</summary>
    MissingHeader,
    /// <summary>Retry-After was malformed or supplied more than one value.</summary>
    InvalidHeader,
    /// <summary>The duration was negative or the HTTP date was in the past.</summary>
    Past,
    /// <summary>The valid delay exceeded the limit or the gate was already suspended.</summary>
    Suspended
}
