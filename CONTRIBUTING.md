# Contributing

Use the .NET SDK selected by `global.json`, Git, and PowerShell 7. Keep changes
focused and add behavior coverage for regressions. Match public API changes
with XML documentation, both READMEs, and the changelog.

Run the build, tests, package inspection, and isolated consumer with:

```powershell
./build/Validate.ps1
```

A normal validation expects the repository icon. Before it is present, run
`./build/Validate.ps1 -PreIcon` to exercise the other packaging and consumer
checks. This creates a local development artifact without icon metadata.
Workflows and scripts disable usage reporting for synthetic checks.

The solution contains the library and tests. Validation copies the
[shared-pool example](examples/SharedPool/) to an isolated directory and restores
the exact library version from the local artifact. The example is non-packable.
Set `KEELMATRIX_NO_TELEMETRY=1` for other local runs.

While the repository is private, CI is available by manual dispatch. The same
workflow runs the local validation entry point on Windows, Linux, and macOS.
Dispatch with the pre-icon input only for an iconless development commit.
The release workflow requires a matching version tag on a finalized commit and
NuGet.org Trusted Publishing configured for `release.yml`. It always uses the
complete package checks and validates the release documentation before packing.

Please send vulnerability reports through the [private reporting routes](SECURITY.md).
