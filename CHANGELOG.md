# Changelog

This changelog records user-facing changes to KeelMatrix.HttpCooldown.

## [Unreleased]

### 0.1.0

- Share a monotonic Retry-After deadline across explicit HttpClient pools.
- Accept ASCII delta-seconds and valid HTTP calendar dates using the supplied UTC clock.
- Bound and cancel queued admissions and recheck the monotonic deadline before dispatch.
- Suspend on a valid delay that exceeds the configured maximum and resume with
  an explicit reset.
- Support asynchronous .NET 10 HTTP pipelines with one inner send per admission.
- Use shared KeelMatrix.Telemetry for waited calls that receive an actual inner response
  before cancellation at the handler boundary.
- Accept KeelMatrix.Telemetry 0.1.2 and later 0.1.x versions so applications
  can share a compatible dependency with other packages.
