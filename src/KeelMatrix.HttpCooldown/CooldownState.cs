namespace KeelMatrix.HttpCooldown;

/// <summary>Describes whether a gate can admit new requests.</summary>
public enum CooldownState
{
    /// <summary>The gate admits immediately.</summary>
    Open,
    /// <summary>The gate holds new admissions until its deadline or a reset.</summary>
    Paused,
    /// <summary>The gate rejects admissions until reset.</summary>
    Suspended
}
