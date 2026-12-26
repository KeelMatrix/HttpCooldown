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

Run all tests with `dotnet test` or select a case with
`dotnet test --filter FullyQualifiedName~SharedClientsWaitAndSeparatePoolIsUnaffected`.
The test host and the example disable usage reporting on startup, including
when run directly. No environment setup is needed. The validation script
supplies the local default and rejects conflicting telemetry settings.
CI and tagged validation must supply `KEELMATRIX_NO_TELEMETRY=1`.
When updating KeelMatrix.Telemetry, check the process switch used by
[the validation hosts](examples/SharedPool/ValidationTelemetry.cs). It keeps
the delivery worker off even if the environment changes after startup.

The solution contains the library and tests. Validation copies the
[shared-pool example](examples/SharedPool/) to an isolated directory and restores
the exact library version from the local artifact. The example is non-packable.
For synthetic runs of your own applications, set `KEELMATRIX_NO_TELEMETRY=1` before startup.

Public pushes to `main` validate Windows, Linux, and macOS. An iconless
development push runs pre-icon checks. Once the root icon is present, the push
runs the full checks. Manual dispatch takes an explicit pre-icon input for an
iconless development commit. The release workflow requires successful full
validation on a push to `main` for the exact tagged commit, finalized release
documentation, and NuGet.org Trusted Publishing configured for `release.yml`.
Validation checks the visible install instructions in both READMEs, the
release changelog entry, and the API baseline before building the release
archives. Record the accepted 0.1.0 API in `PublicAPI.Shipped.txt` and leave
only `#nullable enable` in `PublicAPI.Unshipped.txt`.

For the first tag, use `# Changelog`, a short purpose
paragraph, an empty `## [Unreleased]` section, and one
`## [0.1.0] - YYYY-MM-DD` section. Put substantive Markdown bullets under
`### Added`. The bracketed section labels may use untitled Markdown reference
links. Comments, literal code blocks, and unused reference definitions do
not count as release prose. `CHANGELOG.md` records the release state. Keep
the purpose, notes, and both READMEs free of pending publication claims about
the package version being released.

The shared tagged check in `build/Test-Release.ps1` checks rendered release
statements before creating the validation directories or package output.
Either side of a label can supply a topic, reference group, or status. The
check retains references in the subject and in a `for` or `of` phrase after
the status. A release topic, publication predicate, or explicit version
provides the context for states such as `pending` and `deferred`. Ordinary
request status and queue descriptions pass.

The check treats adverbs such as `currently`, `presently`, and `today` like
time phrases such as `until Tuesday`, `on Tuesday`, `at noon`, and
`as of Tuesday`. Within the supported release statement forms, they can
precede a clause or list member, follow a subject or reference, appear inside
a predicate such as `has been deferred`, or precede the venue or a
`for`/`of` reference. The statement
`NuGet approval is pending, presently, for HttpCooldown v0.1.1` still refers
to v0.1.1. Commas inside a recognized date belong to the date. For commas
outside dates, the check reads both sides before deciding whether the comma
separates clauses or list members, even when both sides have time qualifiers.
It drops an inline modifier's comma only when the surrounding text forms a
single grammatical part and preserves the complete versions, package owners,
and release status. For example, `Package Status v0.1.1 at noon, presently
v0.1.0 of HttpCooldown` names two packages. If the second member is just
`presently v0.1.0`, that version inherits the literal ID `Status`.

Directly before a bare version, a time adverb keeps the same package and
release status as the statement without it. The phrase `HttpCooldown v0.1.1
and presently v0.1.0` refers to two HttpCooldown versions. Set off a time adverb
after the word `package` with commas, as in `the package, today, is pending
publication`.

A bare label identifies a package when it is a current package alias, a
dotted or hyphenated ID, or a name with both letters and digits or a
lowercase-to-uppercase transition. Generic labels such as `Note` and
`Update` supply no owner. A reference can include an article before the owner,
as in `v0.1.0 of the Acme.CooldownTools` or `v0.1.0 of the Package Release`.
In a package reference, `Package <id>` names that ID literally. For example,
`v0.1.0 of Package Release status: pending` refers to the `Release` package.
The owner stays the same on either side of a label or in a list.
`Package HttpCooldown` and `Package KeelMatrix.HttpCooldown` name this package.
A standalone topic such as `Package publication status` can describe publication
without naming an owner.

Version groups accept commas, `and`, `or`, and slashes with or without spaces.
Use bare versions or introduce them with `version` or `versions`. A bare
version uses the unique explicit owner from the other side of a label when
available, or the current package when no other owner is stated. Within a
group, a bare version inherits the preceding package until a member names
another package or cannot be read. A version with an incomplete explicit
owner stays unresolved, even when another member names the package.
For instance, `v0.1.0 of the package to be confirmed` keeps the exact version
`0.1.0` and has an unresolved owner even when a timed sibling follows.
An incomplete sibling leaves previously recognized references intact.
The check compares the complete version token in both reference orders,
including prerelease and build suffixes.

Commas, `and`, and `or` can separate assertions or join reference list
members. `But`, `while`, and `whereas` separate clauses with or without a
comma. A status-only continuation such as `but remains deferred` inherits
the preceding subject within the sentence. A continuation with its own
reference, including one after the status, uses that reference. Sentences,
semicolons with or without a following space, and rendered block boundaries
start fresh.

Pending, unresolved, or conflicting evidence for the target blocks validation
even when another clause reports success. Affirmative NuGet approval wording
such as `is approved` or `has been granted` passes when the target evidence
agrees. The tagged check is a structural backstop. Independently review the
finalized wording on the exact release commit before authorizing the tag.
Archive inspection compares the packed README byte for byte with the checked
project README. The workflow receives the version after archive inspection and
the isolated consumer check.

Please send vulnerability reports through the [private reporting routes](SECURITY.md).
