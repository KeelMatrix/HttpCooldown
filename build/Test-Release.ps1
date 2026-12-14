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
    return ,([Xml.Linq.XElement]::Parse("<main>$html</main>", [Xml.Linq.LoadOptions]::PreserveWhitespace))
}

function Get-SectionContent([Xml.Linq.XElement]$Heading) {
    foreach ($element in $Heading.ElementsAfterSelf()) {
        if ($element.Name.LocalName -in @('h1', 'h2')) { break }
        $element
    }
}

function Get-ReleaseProse([string]$Text) {
    $decoded = [Net.WebUtility]::HtmlDecode([Uri]::UnescapeDataString([Net.WebUtility]::HtmlDecode($Text)))
    return ($decoded -replace '(?m)^[ \t]*(?:>[ \t]*)+' -replace '[*`]' -replace '\s+', ' ')
}

function Get-RenderedText([Xml.Linq.XElement]$Element) {
    $parts = foreach ($node in $Element.Nodes()) {
        if ($node -is [Xml.Linq.XText]) {
            $node.Value
        } elseif ($node -is [Xml.Linq.XElement]) {
            # Inline emphasis can split a word. Rendered line breaks and block
            # boundaries separate words, including in compact HTML.
            if ($node.Name.LocalName -match '^(article|blockquote|br|details|div|hr|li|p|pre|section|summary|td|th|h[1-6])$') {
                ' '
                Get-RenderedText $node
                ' '
            } else {
                Get-RenderedText $node
            }
        }
    }
    return ($parts -join '')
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

    $document = Get-MarkdownDocument $Changelog
    if ($document.Nodes() | Where-Object { $_ -is [Xml.Linq.XText] -and $_.Value.Trim() }) {
        throw 'Put release notes in rendered Markdown blocks.'
    }

    $headings = @($document.Descendants() | Where-Object { $_.Name.LocalName -match '^h[1-6]$' })
    $escapedVersion = [regex]::Escape($PackageVersion)
    $target = "(?<![\p{L}\p{N}.])v?$escapedVersion(?![\p{L}\p{N}.])"
    $targetHeadings = @($headings | Where-Object { (Get-ReleaseProse (Get-RenderedText $_)) -match $target })
    if ($targetHeadings.Count -ne 1) {
        throw 'Finalize one dated changelog entry for the target version.'
    }

    $heading = $targetHeadings[0]
    $releaseHeading = [regex]::Match($heading.Value, "^\[$escapedVersion\] - (?<date>[0-9]{4}-[0-9]{2}-[0-9]{2})$")
    if (!$releaseHeading.Success -or $heading.Name -cne 'h2' -or $heading.Parent -ne $document -or
        ($heading.Attributes() | Where-Object Name -CNE 'id') -or $heading.HasElements) {
        throw 'Use a plain, visible level-two heading for the dated release.'
    }

    $date = [DateOnly]::MinValue
    if (![DateOnly]::TryParseExact($releaseHeading.Groups['date'].Value, 'yyyy-MM-dd',
            [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$date) -or
        $date -gt [DateOnly]::FromDateTime([DateTime]::UtcNow)) {
        throw 'The target changelog entry needs a valid release date.'
    }

    $content = @(Get-SectionContent $heading)
    $prose = Get-ReleaseProse (($content | ForEach-Object { Get-RenderedText $_ }) -join ' ')
    $bullets = @($content | Where-Object { $_.Name.LocalName -ceq 'ul' -and !$_.HasAttributes } |
        ForEach-Object { $_.Elements('li') } | Where-Object {
            !$_.HasAttributes -and $_.Value.Trim() -and
                !($_.Descendants() | Where-Object { $_.Attribute('hidden') -or $_.Attribute('style') })
        })
    if (!$bullets -or $prose -match '\b(TBD|planned|pending)\b' -or (Test-PrePublicationText $prose)) {
        throw 'The target changelog entry needs finalized release notes.'
    }

    if ($PackageVersion -ceq '0.1.0') {
        $versions = @($headings | Where-Object { (Get-ReleaseProse (Get-RenderedText $_)) -match '^\s*\[?v?[0-9]+\.[0-9]+\.[0-9]+\b' })
        $categories = @($content | ForEach-Object { $_.DescendantsAndSelf() } |
            Where-Object { $_.Name.LocalName -match '^h[1-6]$' })
        $laterHeadings = @($heading.ElementsAfterSelf() | Where-Object { $_.Name.LocalName -in @('h1', 'h2') })
        if ($versions.Count -ne 1 -or $categories.Count -ne 1 -or $laterHeadings.Count -ne 0 -or
            $content[0].Name.LocalName -cne 'h3' -or
            $content[0].Value -cne 'Added' -or ($content[0].Attributes() | Where-Object Name -CNE 'id')) {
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
    $good = "# Changelog`n`nThis changelog records user-facing changes.`n`n## [Unreleased]`n`n## [0.1.0] - 2026-01-01`n`n### Added`n`n- Share cooldowns."
    $headings = @(
        '### 0.1.0'
        "0.1.0`n-----"
        '### **0.1.0**'
        '### [v0.1.0](https://example.invalid/version)'
        '### &#48;.1.0'
        '<h3>0.1.0</h3>'
        '<div><H3>v<span>0.1</span>.0</H3></div>'
        '> ### Pending v0.1.0'
    )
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
    foreach ($heading in $headings) {
        $invalidLogs += $good.Replace('## [Unreleased]', "## [Unreleased]`n`n$heading`n`nPublication is scheduled.")
    }
    $invalidLogs += $good.Replace('## [0.1.0] - 2026-01-01', '<h2 hidden>[0.1.0] - 2026-01-01</h2>')
    $invalidLogs += $good.Replace('### Added', "### Added`n`n> ### Changed")
    $invalidLogs += $good.Replace('### Added', '<h3 hidden>Added</h3>')
    $invalidLogs += $good.Replace('- Share cooldowns.', '<ul hidden><li>Share cooldowns.</li></ul>')
    $invalidLogs += $good.Replace('- Share cooldowns.', '<ul><li><span hidden>Share cooldowns.</span></li></ul>')
    $invalidLogs += $good.Replace('- Share cooldowns.', '<div></div>Publication is scheduled.<ul><li>Share cooldowns.</li></ul>')
    $invalidLogs += $good.Replace('- Share cooldowns.', '<p>Cooldowns will<br />be pub<strong>lish</strong>ed.</p>' + "`n`n- Share cooldowns.")
    $invalidLogs += $good.Replace('- Share cooldowns.', "- A release is **sched&#117;led**.`n- Share cooldowns.")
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
        $example = "~~~markdown`n### 0.1.0`n~~~"
        $nonHeading = $good.Replace('## [Unreleased]', "## [Unreleased]`n`n$example`n`n<!-- <h3>0.1.0</h3> -->")
        Assert-Fixture 'v0.1.0' $nonHeading $readme $readme -Valid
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
