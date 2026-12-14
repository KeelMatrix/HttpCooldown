param(
    [Parameter(Mandatory)][string]$Tag,
    [Parameter(Mandatory)][string]$Version,
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

function Get-MarkdownDocument([string]$Markdown) {
    $html = (ConvertFrom-Markdown -InputObject $Markdown).Html
    # Read the rendered hierarchy so comments, code examples and collapsed HTML
    # cannot supply the required top-level release headings or install command.
    return ,([Xml.Linq.XElement]::Parse("<main>$html</main>"))
}

function Get-SectionContent([Xml.Linq.XElement]$Heading) {
    foreach ($element in $Heading.ElementsAfterSelf()) {
        if ($element.Name.LocalName -cin @('h1', 'h2')) { break }
        $element
    }
}

function Get-ReleaseProse([string]$Text) {
    $decoded = [Net.WebUtility]::HtmlDecode([Uri]::UnescapeDataString([Net.WebUtility]::HtmlDecode($Text)))
    return ($decoded -replace '(?m)^[ \t]*(?:>[ \t]*)+' -replace '[*`]' -replace '\s+', ' ')
}

function Test-PrePublicationText([string]$Prose) {
    $markers = @(
        'status[ :_-]+unreleased|\b(?:coming soon|unreleased|before (?:the first )?(?:public )?release|(?:in anticipation|ahead) of (?:the )?(?:first )?(?:public )?release)\b'
        '\b(?:not (?:yet |currently )?(?:been )?(?:released|published|available)|(?:is|has) yet to be (?:released|published))\b'
        '\b(?:will|to)\s+be\s+(?:published|released|(?:made )?available)\b'
        '\b(?:awaiting|pending|upcoming|scheduled for|planned for)\s+(?:the )?(?:first )?(?:public )?(?:NuGet(?:\.org)?\s+)?(?:publication|publishing|release)\b'
        '\b(?:publication|publishing|release)(?:\s+(?:on|to)\s+NuGet(?:\.org)?)?\s+(?:(?:is|has)\s+(?:been\s+)?)?(?:pending|planned|scheduled|upcoming|awaited)\b'
    )
    return $Prose -match ($markers -join '|')
}

function Assert-Readme([string]$Readme, [string]$Version) {
    $document = Get-MarkdownDocument $Readme
    if ((Test-PrePublicationText (Get-ReleaseProse $Readme)) -or
        (Test-PrePublicationText (Get-ReleaseProse ($document.Elements().Value -join ' ')))) {
        throw 'Both READMEs must be free of pre-publication markers.'
    }

    $install = @($document.Elements('h2') | Where-Object { $_.Value -ceq 'Install' -and !$_.Attribute('hidden') -and !$_.Attribute('style') })
    if ($install.Count -ne 1) { throw 'Both READMEs must have one visible, finalized Install section.' }

    $command = "dotnet add package KeelMatrix.HttpCooldown --version $Version"
    $codeBlocks = @(Get-SectionContent $install[0] | Where-Object { $_.Name.LocalName -ceq 'pre' -and !$_.HasAttributes })
    $visibleCommands = @($codeBlocks | ForEach-Object { $_.Elements('code') } |
        Where-Object { !$_.HasElements -and !$_.Attribute('hidden') -and !$_.Attribute('style') } |
        ForEach-Object { $_.Value -split '\r?\n' | ForEach-Object { $_.TrimEnd() } })
    if ($command -cnotin $visibleCommands) {
        throw 'Both Install sections must visibly show the exact package and version in a code block.'
    }
    $renderedCode = @($document.Descendants('code') | ForEach-Object { $_.Value -split '\r?\n' })
    foreach ($line in (($Readme -split '\r?\n') + $renderedCode)) {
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

    $document = Get-MarkdownDocument $Changelog
    $headingText = $releaseHeading[0].Value.TrimEnd().Substring(3)
    $visibleHeading = @($document.Elements('h2') | Where-Object { $_.Value -ceq $headingText })
    if ($visibleHeading.Count -ne 1) { throw 'The target changelog heading must be visible.' }

    $content = @(Get-SectionContent $visibleHeading[0])
    $prose = Get-ReleaseProse ($content.Value -join ' ')
    $bullets = @($content | Where-Object { $_.Name.LocalName -ceq 'ul' } |
        ForEach-Object { $_.Elements('li') } | Where-Object { $_.Value.Trim() })
    if (!$bullets -or $prose -match '\b(TBD|planned|pending)\b' -or (Test-PrePublicationText $prose)) {
        throw 'The target changelog entry needs finalized release notes.'
    }

    if ($PackageVersion -ceq '0.1.0') {
        $versions = [regex]::Matches($Changelog, '(?im)^ {0,3}#{1,6}[ \t]+\[?v?[0-9]+\.[0-9]+\.[0-9]+\b')
        $categories = @($content | Where-Object { $_.Name.LocalName -cmatch '^h[3-6]$' })
        $laterHeadings = @($visibleHeading[0].ElementsAfterSelf() | Where-Object { $_.Name.LocalName -cin @('h1', 'h2') })
        if ($versions.Count -ne 1 -or $categories.Count -ne 1 -or $laterHeadings.Count -ne 0 -or
            $content[0].Name.LocalName -cne 'h3' -or
            $content[0].Value -cne 'Added') {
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
    $readme = "## Install`n`n~~~sh`ndotnet add package KeelMatrix.HttpCooldown --version 0.1.0`n~~~"
    $good = "## [Unreleased]`n`n## [0.1.0] - 2026-01-01`n`n### Added`n`n- Share cooldowns."
    $publicationPhrases = @('not yet published', 'awaiting NuGet publication', 'will be published to NuGet.org',
        'NuGet publication is scheduled', 'release on NuGet.org is pending', 'scheduled for NuGet.org publication')
    $invalidLogs = @(
        $good.Replace('2026-01-01', '2026-02-30')
        ($good + "`n### 0.1.0")
        $good.Replace('0.1.0', '0.1.1')
        ($good + "`n`n## [0.0.1] - 2025-01-01")
        ($good + "`n`n## Fixed`n`n- A separate category.")
        $good.Replace('### Added', '### Fixed')
        $good.Replace('- Share cooldowns.', "<!--`n- Share cooldowns.`n-->")
        ($good + "`n`n<!--`n## Heading inside a comment`n-->`n`nPublication is scheduled.")
        $good.Replace('## [0.1.0] - 2026-01-01', "<!--`n## [0.1.0] - 2026-01-01`n-->")
    )
    foreach ($phrase in ($publicationPhrases + @('TBD', 'now', 'no longer', 'previously', 'formerly',
                'used to', 'fixed', 'fixes', 'corrected', 'resolved', 'addressed', 'this removes', 'changed from'))) {
        $invalidLogs += $good.Replace('Share cooldowns.', "Cooldowns $phrase.")
    }
    $invalidReadmes = @(
        "![Status: Unreleased](https://img.shields.io/badge/Status-Unreleased-yellow)`n`n$readme"
        "![Status](https://img.shields.io/badge/Status-%55nreleased-yellow)`n`n$readme"
        "![Status](https://img.shields.io/badge/Status-&#85;nreleased-yellow)`n`n$readme"
        "> [!IMPORTANT]`n> Instructions are provided in anticipation of the first`n> public release.`n`n$readme"
        $readme.Replace('## Install', '## Installation (Coming Soon)')
        $readme.Replace('0.1.0', '0.1.1')
        $readme.Replace('~~~sh', '<!--').Replace('~~~', '-->')
        "<details>`n`n$readme`n`n</details>"
        "## Install`n`n<pre><code><span hidden>dotnet add package KeelMatrix.HttpCooldown --version 0.1.0</span></code></pre>"
        "$readme`n`n<pre><code>dotnet add package KeelMatrix.HttpCooldown --versio&#110; 0.1.1</code></pre>"
        "$readme`n`n~~~sh`ndotnet add package KeelMatrix.HttpCooldown --version 0.1.1`n~~~"
        "$readme`n`n~~~sh`ndotnet package add KeelMatrix.Other --version=0.1.0`n~~~"
    )
    foreach ($phrase in $publicationPhrases) {
        $invalidReadmes += "> [!IMPORTANT]`n> $phrase.`n`n$readme"
    }

    $fixture = [IO.Directory]::CreateTempSubdirectory('httpcooldown-release-')
    try {
        $build = New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'build')
        $project = New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'src/KeelMatrix.HttpCooldown')
        $validator = Join-Path $build.FullName 'Test-Release.ps1'
        Copy-Item -LiteralPath $PSCommandPath -Destination $validator

        function Assert-Fixture([string]$FixtureTag, [string]$Log, [string]$Root, [string]$Packed,
            [string]$Api = '#nullable enable', [switch]$Valid) {
            Set-Content -LiteralPath (Join-Path $fixture.FullName 'CHANGELOG.md') -Value $Log
            Set-Content -LiteralPath (Join-Path $fixture.FullName 'README.md') -Value $Root
            Set-Content -LiteralPath (Join-Path $project.FullName 'README.md') -Value $Packed
            Set-Content -LiteralPath (Join-Path $project.FullName 'PublicAPI.Unshipped.txt') -Value $Api

            $output = [Collections.Generic.List[string]]::new()
            $failure = $null
            try { & $validator -Tag $FixtureTag -Version '0.1.0' | ForEach-Object { $output.Add($_) } }
            catch { $failure = $_ }

            if ($Valid) {
                if ($failure) { throw $failure }
                if ($output.Count -ne 1 -or $output[0] -cne '0.1.0') { throw 'Expected the validated version.' }
            } elseif (!$failure -or $output.Count) {
                throw "The release guard accepted a negative control or emitted a version before validation. Tag: $FixtureTag; input: $Log $Root $Packed"
            }
        }

        Assert-Fixture 'v0.1.0' $good $readme $readme -Valid
        Assert-Fixture 'v0.1.1' $good $readme $readme
        Assert-Fixture 'v0.1.0' $good $readme $readme -Api "#nullable enable`nPendingSymbol"
        foreach ($log in $invalidLogs) { Assert-Fixture 'v0.1.0' $log $readme $readme }
        foreach ($invalid in $invalidReadmes) {
            Assert-Fixture 'v0.1.0' $good $invalid $readme
            Assert-Fixture 'v0.1.0' $good $readme $invalid
        }
    } finally {
        $fixture.Delete($true)
    }
    Write-Host 'Release guard positive and negative controls passed, including version output.'
    return
}

$changelog = Get-Content "$PSScriptRoot/../CHANGELOG.md" -Raw
$rootReadme = Get-Content "$PSScriptRoot/../README.md" -Raw
$packageReadme = Get-Content "$PSScriptRoot/../src/KeelMatrix.HttpCooldown/README.md" -Raw
Assert-Release $Tag $Version $changelog $rootReadme $packageReadme

if ((Get-Content "$PSScriptRoot/../src/KeelMatrix.HttpCooldown/PublicAPI.Unshipped.txt" -Raw).Trim() -cne '#nullable enable') {
    throw 'Promote the accepted public API to the shipped baseline during release finalization.'
}
$Version
