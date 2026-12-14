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

Public pushes to `main` validate Windows, Linux, and macOS. An iconless
development push runs pre-icon checks. Once the root icon is present, the push
runs the full checks. Manual dispatch takes an explicit pre-icon input for an
iconless development commit. The release workflow requires successful full
validation on a push to `main` for the exact tagged commit, finalized release
documentation, and NuGet.org Trusted Publishing configured for `release.yml`.
Validation checks the visible install instructions in both READMEs, the
release changelog entry, and the promoted API baseline before building the
release archives. For the first tag, use `# Changelog`, a short purpose
paragraph, an empty `## [Unreleased]` section, and one
`## [0.1.0] - YYYY-MM-DD` section. Put substantive Markdown bullets under
`### Added`. The bracketed section labels may use untitled Markdown reference
links. Comments, literal code blocks, and unused reference definitions do
not count as release prose. `CHANGELOG.md` records the release state. Keep
the purpose, notes, and both READMEs free of pending publication claims about
the package version being released.

Before creating package output, the guard reads rendered statements with
optional labels and time prefixes. Publication topics and supported predicates,
such as pending NuGet approval, supply publication context. Ordinary queue
descriptions pass. A version list can use bare versions, `version`, or
`versions`. A bare member inherits the preceding package. An unreadable
member interrupts inheritance, while any already resolved references still
count. The guard compares entire version tokens, including suffixes.

Within this contract, pending or ambiguous publication statements and conflicting
label and value references that involve the target fail validation. Review all
finalized wording on the exact release commit. The workflow receives the version
after archive inspection and the isolated consumer check.

Please send vulnerability reports through the [private reporting routes](SECURITY.md).
