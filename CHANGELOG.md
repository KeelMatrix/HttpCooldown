# Changelog

## Unreleased

### 0.1.0

- Share a monotonic Retry-After deadline across explicit HttpClient pools.
- Bound and cancel queued admissions. Suspend on a valid delay that exceeds the
  configured maximum and resume with an explicit reset.
- Support asynchronous .NET 10 HTTP pipelines with one inner send per admission.
- Signal waited calls that receive a response through shared KeelMatrix.Telemetry.
