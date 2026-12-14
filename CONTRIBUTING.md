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

Before creating the validation directories or package output, the shared
tagged check in `build/Test-Release.ps1` reads rendered clauses with optional
labels and time prefixes. Either side of a label can supply the publication
topic, predicate, package, version, or status. A generic label such as `Note`
supplies no package or version. A product label by itself supplies the package
name. A release topic, publication predicate, or explicit version provides the
context for states such as `pending` and `deferred`. Ordinary request status
and queue descriptions pass.

Version groups accept commas, `and`, `or`, and slashes with or without spaces.
Use bare versions or introduce them with `version` or `versions`. A bare
version uses the unique explicit owner from the other side of a label when
available, or the current package when no other owner is stated. Within a
group, a bare version inherits the preceding package until a member names
another package or cannot be read. Confirmed references still count. The
guard compares whole version tokens, including suffixes.

Commas and conjunctions join reference list members or separate complete
clauses. A status-only continuation such as `but remains deferred` inherits the
preceding subject within the sentence. A new explicit subject starts its own
scope. Sentences, semicolons, and rendered block boundaries start fresh.
Pending, unresolved, or conflicting evidence for the target blocks validation
even when another clause reports success. Affirmative NuGet approval wording
such as `is approved` or `has been granted` passes when the target evidence
agrees. Independently review the finalized wording on the exact release commit.
The workflow receives the version after archive inspection, including the
packed README check, and the isolated consumer check.

Please send vulnerability reports through the [private reporting routes](SECURITY.md).
