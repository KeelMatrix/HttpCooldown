# Privacy

The gate keeps timing, suspension, and waiter counts in memory. It reads only the
HTTP status and raw Retry-After field needed to decide a cooldown. It has no
content logging or file-backed state. A waiting handler invocation holds its
request until dispatch or completion.

The handler calls KeelMatrix.Telemetry after an operation waits, is admitted,
and receives an HTTP response. Immediate admissions, gate-only use, queue
rejection, suspension, cancellation, and transport failures do not signal usage.
The shared client manages deduplication and the heartbeat cadence.

HttpCooldown gives the shared client the product identity `httpcooldown` and
the assembly for its version. It passes no request or response data, including
URLs, credentials, headers, bodies, pool identifiers, delays, or status codes.
The shared client can send usage metadata and keep local state as described in
[KeelMatrix.Telemetry's privacy policy](https://github.com/KeelMatrix/Telemetry/blob/5b580fcbdb25c900a2d9d1aaee621ef4e89904c1/PRIVACY.md).

Set `KEELMATRIX_NO_TELEMETRY=1` before starting the process to opt out. Admission
and HTTP response handling continue if usage reporting fails.
