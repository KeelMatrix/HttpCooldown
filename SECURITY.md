# Security Policy

Report vulnerabilities privately by email to [keelmatrix@gmail.com](mailto:keelmatrix@gmail.com)
or through [GitHub private vulnerability reporting](https://github.com/KeelMatrix/HttpCooldown/security/advisories/new).
Keep vulnerability details out of public issues. Include the package version,
runtime, minimal synthetic reproduction, impact, and any known mitigation.
Security fixes are prioritized for the latest released package line.

Only share a gate among clients that can safely share a cooldown. An upstream
response can pause or suspend its configured pool. Restrict `Reset()` to
trusted application code. The waiting cap bounds retained admissions, and
additional request-rate and concurrency limits can be enforced in the host.
See [PRIVACY.md](PRIVACY.md) for the usage reporting and data boundary.
