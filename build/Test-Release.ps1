param(
    [Parameter(Mandatory)][string]$Tag,
    [Parameter(Mandatory)][string]$Version,
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

function Assert-Release([string]$ReleaseTag, [string]$PackageVersion, [string]$Changelog, [string]$RootReadme, [string]$PackageReadme) {
    if ($PackageVersion -cnotmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$' -or
        $ReleaseTag -cne "v$PackageVersion") {
        throw 'Release tag must match the stable package version exactly.'
    }

    $escapedVersion = [regex]::Escape($PackageVersion)
    $releaseHeading = [regex]::Matches($Changelog, "(?m)^## \[$escapedVersion\] - (?<date>[0-9]{4}-[0-9]{2}-[0-9]{2})\r?$")
    $allTargetHeadings = [regex]::Matches($Changelog, "(?m)^#{2,6}\s+(?:\[$escapedVersion\]|$escapedVersion)(?=\s|\r?$).*$")
    if ($releaseHeading.Count -ne 1 -or $allTargetHeadings.Count -ne 1) {
        throw 'Finalize one dated changelog entry for the target version.'
    }

    $date = [DateOnly]::MinValue
    if (![DateOnly]::TryParseExact($releaseHeading[0].Groups['date'].Value, 'yyyy-MM-dd',
            [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$date) -or
        $date -gt [DateOnly]::FromDateTime([DateTime]::UtcNow)) {
        throw 'The target changelog entry needs a valid release date.'
    }

    $entryStart = $releaseHeading[0].Index + $releaseHeading[0].Length
    $entry = ($Changelog.Substring($entryStart) -split '(?m)^## ', 2)[0]
    if ($entry -notmatch '(?m)^- \S' -or $entry -match '(?i)\b(TBD|coming soon|planned|unreleased)\b') {
        throw 'The target changelog entry needs finalized release notes.'
    }

    foreach ($readme in @($RootReadme, $PackageReadme)) {
        if ($readme -match 'Status-Unreleased|Installation \(Coming Soon\)|NuGet package is not available|has not yet\s+>?[ \t]*been released' -or
            $readme -cnotmatch '(?m)^## Install\r?$' -or
            $readme -cnotmatch "(?m)^dotnet add package KeelMatrix\.HttpCooldown --version $escapedVersion\r?$") {
            throw 'Both READMEs must use the finalized installation section and exact package version.'
        }
    }
}

if ($SelfTest) {
    $readme = "## Install`ndotnet add package KeelMatrix.HttpCooldown --version 0.1.0"
    $good = "## Unreleased`n`n## [0.1.0] - 2026-01-01`n`n- Add cooldowns."
    Assert-Release 'v0.1.0' '0.1.0' $good $readme $readme
    $negatives = @(
        @{ Tag = 'v0.1.1'; Log = $good; Readme = $readme },
        @{ Tag = 'v0.1.0'; Log = $good.Replace('2026-01-01', '2026-02-30'); Readme = $readme },
        @{ Tag = 'v0.1.0'; Log = $good + "`n### 0.1.0"; Readme = $readme },
        @{ Tag = 'v0.1.0'; Log = $good.Replace('Add cooldowns.', 'TBD'); Readme = $readme },
        @{ Tag = 'v0.1.0'; Log = $good; Readme = $readme.Replace('## Install', '## Installation (Coming Soon)') },
        @{ Tag = 'v0.1.0'; Log = $good; Readme = $readme.Replace('0.1.0', '0.1.1') }
    )
    foreach ($negative in $negatives) {
        $rejected = $false
        try { Assert-Release $negative.Tag '0.1.0' $negative.Log $negative.Readme $readme }
        catch { $rejected = $true }
        if (!$rejected) { throw 'The release guard accepted a negative control.' }
    }
    Write-Host 'Release guard positive and negative controls passed.'
    return
}

$changelog = Get-Content "$PSScriptRoot/../CHANGELOG.md" -Raw
$rootReadme = Get-Content "$PSScriptRoot/../README.md" -Raw
$packageReadme = Get-Content "$PSScriptRoot/../src/KeelMatrix.HttpCooldown/README.md" -Raw
Assert-Release $Tag $Version $changelog $rootReadme $packageReadme

if ((Get-Content "$PSScriptRoot/../src/KeelMatrix.HttpCooldown/PublicAPI.Unshipped.txt" -Raw).Trim() -cne '#nullable enable') {
    throw 'Promote the accepted public API to the shipped baseline during release finalization.'
}
