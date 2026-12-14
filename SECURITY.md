# Security Policy

## Reporting a Vulnerability

Report vulnerabilities privately by email to [keelmatrix@gmail.com](mailto:keelmatrix@gmail.com)
or through [GitHub private vulnerability reporting](https://github.com/KeelMatrix/HttpCooldown/security/advisories/new)
when the repository offers that option.
Keep vulnerability details out of public issues. Include the package version,
runtime, minimal synthetic reproduction, impact, and any known mitigation.

## Supported Versions

Security fixes are prioritized for the latest released package line.

## Safe Configuration

Only share a gate among clients that can safely share a cooldown. An upstream
HTTP 429 or 503 response with a valid Retry-After can pause or suspend its
configured pool. Restrict `Reset()` to trusted application code. The waiting cap
bounds retained admissions, and
additional request-rate and concurrency limits can be enforced in the host.
See [PRIVACY.md](PRIVACY.md) for the usage reporting and data boundary.
