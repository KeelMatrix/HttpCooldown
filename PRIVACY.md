# Privacy

HttpCooldown uses KeelMatrix.Telemetry for best-effort usage reporting on eligible
handler calls. The gate keeps timing, suspension, and waiter counts in memory. It
reads only the HTTP status and Retry-After field needed to decide a cooldown. It has no
content logging or file-backed state. A waiting handler invocation holds its
request until dispatch or completion.

An operation qualifies when it uses a waiting slot, is admitted, and receives
an inner HTTP response with its cancellation token still active. Gate-only use,
immediate admission, admission rejection, and transport faults or cancellation
without an eligible response yield no usage signal. HTTP errors and responses
that suspend the gate can qualify. Eligibility is decided at response receipt.
An observation failure or subsequent buffering by `HttpClient` does not
change that decision. The shared client manages deduplication and heartbeat cadence.

HttpCooldown gives the shared client the product identity `httpcooldown` and
the assembly for its version. It passes neither request nor response data as
telemetry fields. This includes URLs, credentials, headers, bodies, pool
identifiers, delays, and status codes. The background worker starts without
the calling request's execution context. The shared transport uses .NET's
default HTTP tracing configuration.
The shared client can send usage metadata and keep local state as described in
[KeelMatrix.Telemetry's privacy policy](https://github.com/KeelMatrix/Telemetry/blob/5b580fcbdb25c900a2d9d1aaee621ef4e89904c1/PRIVACY.md).

Set `KEELMATRIX_NO_TELEMETRY=1` before starting the process to opt out. Admission
and HTTP response handling continue if usage reporting fails.
