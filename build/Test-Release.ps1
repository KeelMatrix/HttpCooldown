param(
    [Parameter(Mandatory)][string]$Tag,
    [Parameter(Mandatory)][string]$Version,
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

function Assert-Readme([string]$Readme, [string]$Version) {
    $prose = ($Readme -replace '(?m)^[ \t]*(?:>[ \t]*)+' -replace '[*`]' -replace '\s+', ' ')
    if ($prose -match 'status(?:%20|[ :_-])+unreleased|installation\s*\(\s*coming soon\s*\)|\b(?:coming soon|unreleased|before (?:the first )?(?:public )?release|(?:in anticipation|ahead) of (?:the )?(?:first )?(?:public )?release|not (?:yet |currently )?(?:been )?(?:released|published|available)|(?:is|has) yet to be (?:released|published))\b') {
        throw 'Both READMEs must be free of pre-publication markers.'
    }

    $install = [regex]::Matches($Readme, '(?m)^## Install[ \t]*\r?$')
    $command = "dotnet add package KeelMatrix.HttpCooldown --version $Version"
    if ($install.Count -ne 1) { throw 'Both READMEs must have one finalized Install section.' }

    $body = ($Readme.Substring($install[0].Index + $install[0].Length) -split '(?m)^ {0,3}#{1,2}[ \t]+', 2)[0]
    if ($body -cnotmatch "(?m)^$([regex]::Escape($command))[ \t]*\r?$") {
        throw 'Both Install sections must use the exact package and version.'
    }
    foreach ($line in ($Readme -split '\r?\n')) {
        if ($line -match '(?:\bdotnet[ \t]+(?:add\b.*\bpackage|package[ \t]+add)|\binstall-package\b|\bnuget[ \t]+install\b|<PackageReference\b)' -and
            $line.Trim() -cne $command) {
            throw 'A README contains a conflicting package installation command.'
        }
    }
}

function Assert-Release([string]$ReleaseTag, [string]$PackageVersion, [string]$Changelog, [string]$RootReadme, [string]$PackageReadme) {
    if ($PackageVersion -cnotmatch '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' -or
        $ReleaseTag -cne "v$PackageVersion") {
        throw 'Release tag must match the stable package version exactly.'
    }

    $escapedVersion = [regex]::Escape($PackageVersion)
    $releaseHeading = [regex]::Matches($Changelog, "(?m)^## \[$escapedVersion\] - (?<date>[0-9]{4}-[0-9]{2}-[0-9]{2})\r?$")
    $allTargetHeadings = [regex]::Matches($Changelog, "(?im)^ {0,3}#{1,6}[ \t]+\[?v?$escapedVersion(?![0-9.]).*$")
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
    $entry = ($Changelog.Substring($entryStart) -split '(?m)^ {0,3}#{1,2}[ \t]+', 2)[0]
    $prose = ($entry -replace '[*`]' -replace '\s+', ' ')
    if ($entry -notmatch '(?m)^- \S' -or
        $prose -match '\b(TBD|coming soon|planned|pending|unreleased|not (?:yet )?(?:been )?(?:published|released|available)|awaiting (?:the )?(?:publication|release))\b') {
        throw 'The target changelog entry needs finalized release notes.'
    }

    if ($PackageVersion -ceq '0.1.0') {
        $versions = [regex]::Matches($Changelog, '(?im)^ {0,3}#{1,6}[ \t]+\[?v?[0-9]+\.[0-9]+\.[0-9]+\b')
        $categories = [regex]::Matches($entry, '(?m)^ {0,3}#{1,6}[ \t]+.*$')
        if ($versions.Count -ne 1 -or $categories.Count -ne 1 -or $entry -cnotmatch '\A\s*### Added[ \t]*\r?\n' -or
            $entry -match '(?m)^ {0,3}(?:=+|-+)[ \t]*\r?$') {
            throw 'The first release needs a single version entry with only an Added section.'
        }
        if ($prose -match '\b(now|no longer|previously|formerly|used to|fixed|fixes|corrected|resolved|addressed|this removes|changed from)\b') {
            throw 'First-release notes must describe the initial capabilities.'
        }
    }

    foreach ($readme in @($RootReadme, $PackageReadme)) {
        Assert-Readme $readme $PackageVersion
    }
}

if ($SelfTest) {
    $readme = "## Install`ndotnet add package KeelMatrix.HttpCooldown --version 0.1.0"
    $good = "## [Unreleased]`n`n## [0.1.0] - 2026-01-01`n`n### Added`n`n- Share cooldowns."
    Assert-Release 'v0.1.0' '0.1.0' $good $readme $readme
    $negatives = @(
        @{ Tag = 'v0.1.1'; Log = $good; Readme = $readme },
        @{ Tag = 'v0.1.0'; Log = $good.Replace('2026-01-01', '2026-02-30'); Readme = $readme },
        @{ Tag = 'v0.1.0'; Log = $good + "`n### 0.1.0"; Readme = $readme },
        @{ Tag = 'v0.1.0'; Log = $good.Replace('0.1.0', '0.1.1'); Readme = $readme },
        @{ Tag = 'v0.1.0'; Log = $good + "`n`n## [0.0.1] - 2025-01-01"; Readme = $readme },
        @{ Tag = 'v0.1.0'; Log = $good.Replace('### Added', '### Fixed'); Readme = $readme }
    )
    foreach ($phrase in @('TBD', 'not yet published', 'now', 'no longer', 'previously', 'formerly', 'used to',
            'fixed', 'fixes', 'corrected', 'resolved', 'addressed', 'this removes', 'this fixes', 'changed from')) {
        $negatives += @{ Tag = 'v0.1.0'; Log = $good.Replace('Share cooldowns.', "Cooldowns $phrase."); Readme = $readme }
    }
    foreach ($invalidReadme in @(
            "![Status: Unreleased](https://img.shields.io/badge/Status-Unreleased-yellow)`n$readme",
            "> [!IMPORTANT]`n> Instructions are provided in anticipation of the first`n> public release.`n$readme",
            "> The package has not yet`n> been released.`n$readme",
            $readme.Replace('## Install', '## Installation (Coming Soon)'),
            $readme.Replace('0.1.0', '0.1.1'),
            "$readme`ndotnet add package KeelMatrix.HttpCooldown --version 0.1.1",
            "$readme`ndotnet package add KeelMatrix.Other --version=0.1.0")) {
        $negatives += @{ Tag = 'v0.1.0'; Log = $good; Readme = $invalidReadme }
    }
    foreach ($negative in $negatives) {
        foreach ($pair in @(@($negative.Readme, $readme), @($readme, $negative.Readme))) {
            $rejected = $false
            try { Assert-Release $negative.Tag '0.1.0' $negative.Log $pair[0] $pair[1] }
            catch { $rejected = $true }
            if (!$rejected) { throw 'The release guard accepted a negative control.' }
        }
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
