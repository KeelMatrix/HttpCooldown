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
    $text = $decoded -replace '(?m)^[ \t]*(?:>[ \t]*)+' -replace '^\s*\[!(?:NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s+'
    return ($text -replace '[*`]' -replace '[\u2018\u2019]', "'" -replace '\s+', ' ').Trim()
}

function Get-RenderedText([Xml.Linq.XElement]$Element, [string]$BlockSeparator = ' ') {
    $parts = foreach ($node in $Element.Nodes()) {
        if ($node -is [Xml.Linq.XText]) {
            $node.Value
        } elseif ($node -is [Xml.Linq.XElement]) {
            # Inline emphasis can split a word. Rendered line breaks and block
            # boundaries separate words, including in compact HTML.
            if ($node.Name.LocalName -ceq 'br') {
                ' '
            } elseif ($node.Name.LocalName -match '^(article|blockquote|details|div|hr|li|p|pre|section|summary|td|th|h[1-6])$') {
                $BlockSeparator
                Get-RenderedText $node $BlockSeparator
                $BlockSeparator
            } else {
                Get-RenderedText $node $BlockSeparator
            }
        }
    }
    return ($parts -join '')
}

function Get-RenderedProse([Xml.Linq.XElement[]]$Blocks) {
    # XML text cannot contain the separator, so only rendered blocks split prose.
    foreach ($block in $Blocks) {
        foreach ($part in (Get-RenderedText $block ([string][char]0)) -split '\x00') {
            if ($part.Trim()) { Get-ReleaseProse $part }
        }
    }
}

function Test-DevelopmentMarker([string[]]$Prose) {
    return [bool]($Prose -match 'status[ :_-]+unreleased|\b(?:coming soon|unreleased|before (?:the first )?(?:public )?release|(?:in anticipation|ahead) of (?:the )?(?:first )?(?:public )?release)\b')
}

function Test-PrePublicationText([string[]]$Prose, [string]$Version) {
    $nuget = 'NuGet(?:\.org)?\b'
    $releaseNoun = '(?:publication|publishing|release)\b'
    $release = "(?:(?:first|initial|public|package|$nuget) )*$releaseNoun(?: (?:on|to|from) $nuget)?"
    $article = '(?:(?:the|a|this|its|our) )?'
    $exactVersion = "v?$([regex]::Escape($Version))(?![\w+-]|\.\w)"
    $package = '(?:KeelMatrix\.)?HttpCooldown\b'
    $target = "(?:$package(?: $exactVersion)?|(?:version )?$exactVersion|(?:this|the target) version|(?:this|the (?:target |NuGet )?)package)"
    $subject = "(?:$article$release(?: of $target)?|$article$nuget availability|$target(?:'s $release)?)"

    $adverbs = '(?:(?:still|currently|presently|temporarily|officially|tentatively|provisionally|yet) )*'
    $copula = "(?:(?:is|was|remains|(?:has|had) ${adverbs}been) )?"
    $waiting = '(?:awaiting|pending|upcoming|scheduled for|planned for)'
    $status = "(?:pending|planned|scheduled|upcoming|awaited|deferred|delayed|postponed|(?:put )?on hold|$waiting $article$release)\b"
    $negative = "(?:(?:(?:is|was|has|had) $adverbs)?not |(?:isn|wasn|hasn|hadn)'t )"
    $availability = '(?:published|released|available)\b'
    $negatedState = "$adverbs$negative$adverbs(?:been $adverbs)?"
    $future = "(?:will|to) ${adverbs}be $adverbs(?:published|released|(?:made )?available)\b"
    $predicate = "(?:$copula$adverbs(?:$status|unavailable\b|yet to be (?:published|released)\b)|$negatedState$availability|$future)"
    # Require a release subject for general status words. Keep common shorthand
    # that explicitly refers to publishing or to NuGet.
    $clause = '(?:^|(?<=[.!?;:]) )'
    $patterns = @(
        "$clause$subject(?: |(?: status)?\s*[:–—-]\s*)$predicate"
        "\b(?:$nuget $releaseNoun|$releaseNoun (?:on|to) $nuget) $copula$adverbs$status"
        "\b$waiting $article(?:$nuget $releaseNoun|$releaseNoun (?:on|to) $nuget)"
        "\b(?:$negatedState|(?:will|to) ${adverbs}be $adverbs)published\b"
        "${clause}(?:$negatedState(?:released\b|available (?:on|from) $nuget)|$future)"
    )
    return (Test-DevelopmentMarker $Prose) -or [bool]($Prose -match ($patterns -join '|'))
}

function Assert-Readme([string]$Readme, [string]$Version) {
    $document = Get-MarkdownDocument $Readme
    # Badge URLs and image labels can carry a development marker outside text nodes.
    if ((Test-DevelopmentMarker (Get-ReleaseProse $Readme)) -or
        (Test-PrePublicationText (Get-RenderedProse $document.Elements()) $Version)) {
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

function Assert-ReleaseDate([string]$ReleaseDate) {
    $date = [DateOnly]::MinValue
    if (![DateOnly]::TryParseExact($ReleaseDate, 'yyyy-MM-dd',
            [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$date) -or
        $date -gt [DateOnly]::FromDateTime([DateTime]::UtcNow)) {
        throw 'The target changelog entry needs a valid release date.'
    }
}

function Get-FirstReleaseHeadingText([Xml.Linq.XElement]$Heading, [switch]$BracketedLabel) {
    if ($Heading.Attributes() | Where-Object Name -CNE 'id') {
        throw 'Use visible changelog headings.'
    }
    if (!$Heading.HasElements) { return $Heading.Value }

    # A Markdown reference definition can turn the bracketed label into a link.
    $link = $Heading.FirstNode
    if (!$BracketedLabel -or $link -isnot [Xml.Linq.XElement] -or $link.Name -cne 'a' -or
        @($Heading.Elements()).Count -ne 1 -or $link.HasElements -or
        !$link.Attribute('href') -or @($link.Attributes()).Count -ne 1) {
        throw 'Use plain changelog headings with optional links on bracketed release labels.'
    }
    return "[$($link.Value)]" + $Heading.Value.Substring($link.Value.Length)
}

function Assert-FirstReleaseChangelog([Xml.Linq.XElement]$Document, [string]$PackageVersion) {
    $blocks = @(foreach ($block in $Document.Elements()) {
        if ($block.Name -ceq 'pre' -and !$block.HasAttributes -and @($block.Nodes()).Count -eq 1) {
            $code = $block.Element('code')
            if ($code -and !$code.HasElements -and
                !($code.Attributes() | Where-Object { $_.Name -cne 'class' -or $_.Value -cnotmatch '^language-\S+$' })) {
                continue
            }
        }
        $block
    })

    # The dated slot is the only version heading. Extra visible blocks under
    # Unreleased and extra headings anywhere are invalid regardless of wording.
    $shape = ($blocks | ForEach-Object { $_.Name.ToString() }) -join ' '
    if ($shape -cnotmatch '^h1 p h2 h2 h3(?: ul)+$' -or
        (Get-FirstReleaseHeadingText $blocks[0]) -cne 'Changelog' -or
        (Get-FirstReleaseHeadingText $blocks[2] -BracketedLabel) -cne '[Unreleased]' -or
        (Get-FirstReleaseHeadingText $blocks[4]) -cne 'Added') {
        throw 'Use a Changelog title, purpose paragraph, empty Unreleased section, one dated release and its Added list.'
    }
    $escapedVersion = [regex]::Escape($PackageVersion)
    $heading = Get-FirstReleaseHeadingText $blocks[3] -BracketedLabel
    $release = [regex]::Match($heading, "^\[$escapedVersion\] - (?<date>[0-9]{4}-[0-9]{2}-[0-9]{2})$")
    if (!$release.Success) { throw 'Use one dated heading for the exact package version.' }
    Assert-ReleaseDate $release.Groups['date'].Value

    $intro = $blocks[1]
    $lists = $blocks[5..($blocks.Count - 1)]
    foreach ($list in $lists) {
        if (!$list.HasElements -or ($list.Nodes() | Where-Object {
                    ($_ -is [Xml.Linq.XElement] -and ($_.Name -cne 'li' -or $_.Value -notmatch '[\p{L}\p{N}]')) -or
                    ($_ -is [Xml.Linq.XText] -and $_.Value.Trim())
                })) {
            throw 'Write substantive Markdown bullets under Added.'
        }
    }
    $proseBlocks = @($intro) + $lists
    foreach ($block in $proseBlocks) {
        foreach ($node in $block.DescendantsAndSelf()) {
            if ($node.Name -ceq 'a' -and $node.Attribute('href') -and @($node.Attributes()).Count -eq 1) {
                continue
            }
            if ($node.HasAttributes -or $node.Name.ToString() -cnotin @('p', 'ul', 'li', 'em', 'strong', 'code', 'br')) {
                throw 'Use visible Markdown prose and bullets in the changelog.'
            }
        }
    }
    $prose = Get-RenderedProse $proseBlocks
    if ($intro.Value -notmatch '[\p{L}\p{N}]' -or $prose -match '\b(TBD|planned|pending)\b' -or
        (Test-PrePublicationText $prose $PackageVersion)) {
        throw 'The first-release changelog needs finalized release notes.'
    }
    if ($prose -match '\b(now|no longer|previously|formerly|used to|fixed|fixes|corrected|resolved|addressed|this removes|changed from)\b') {
        throw 'First-release notes must describe the initial capabilities.'
    }
}

function Assert-LaterReleaseChangelog([Xml.Linq.XElement]$Document, [string]$PackageVersion) {
    $headings = @($Document.Descendants() | Where-Object { $_.Name.LocalName -match '^h[1-6]$' })
    $escapedVersion = [regex]::Escape($PackageVersion)
    $target = "(?<![\p{L}\p{N}.])v?$escapedVersion(?![\p{L}\p{N}.])"
    $targetHeadings = @($headings | Where-Object { (Get-ReleaseProse (Get-RenderedText $_)) -match $target })
    if ($targetHeadings.Count -ne 1) {
        throw 'Finalize one dated changelog entry for the target version.'
    }

    $heading = $targetHeadings[0]
    $releaseHeading = [regex]::Match($heading.Value, "^\[$escapedVersion\] - (?<date>[0-9]{4}-[0-9]{2}-[0-9]{2})$")
    if (!$releaseHeading.Success -or $heading.Name -cne 'h2' -or $heading.Parent -ne $Document -or
        ($heading.Attributes() | Where-Object Name -CNE 'id') -or $heading.HasElements) {
        throw 'Use a plain, visible level-two heading for the dated release.'
    }

    Assert-ReleaseDate $releaseHeading.Groups['date'].Value

    $content = @(Get-SectionContent $heading)
    $prose = Get-RenderedProse $content
    $bullets = @($content | Where-Object { $_.Name.LocalName -ceq 'ul' -and !$_.HasAttributes } |
        ForEach-Object { $_.Elements('li') } | Where-Object {
            !$_.HasAttributes -and $_.Value.Trim() -and
                !($_.Descendants() | Where-Object { $_.Attribute('hidden') -or $_.Attribute('style') })
        })
    if (!$bullets -or $prose -match '\b(TBD|planned|pending)\b' -or (Test-PrePublicationText $prose $PackageVersion)) {
        throw 'The target changelog entry needs finalized release notes.'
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
    if ($PackageVersion -ceq '0.1.0') {
        Assert-FirstReleaseChangelog $document $PackageVersion
    } else {
        Assert-LaterReleaseChangelog $document $PackageVersion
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
        '### Release notes for v0.1.0.'
        '### Release notes for **v0.1.0**.'
        '### Release notes for &#118;&#48;&#46;1&#46;0&#46;'
        '### Release notes for v0.0.1.'
        '### Release notes for v0.1.0.1'
        '### Release notes for v0.1.0-preview.1'
    )
    $publicationPhrases = @('not yet published', 'awaiting NuGet publication', 'will be published to NuGet.org',
        'NuGet publication is scheduled', 'release on NuGet.org is pending', 'scheduled for NuGet.org publication')
    $invalidLogs = @(
        $good.Replace('2026-01-01', '2026-02-30')
        $good.Replace('2026-01-01', '9999-01-01')
        ($good + "`n### 0.1.0")
        $good.Replace('0.1.0', '0.1.1')
        $good.Replace('0.1.0', '0.1.0.')
        $good.Replace('0.1.0', '0.1.0.1')
        $good.Replace('0.1.0', '0.1.0-preview.1')
        $good.Replace('This changelog records user-facing changes.', 'Version 0.1.0 is **not yet published**.')
        ($good + "`n`n## [0.0.1] - 2025-01-01")
        ($good + "`n`n## Fixed`n`n- A separate category.")
        $good.Replace('### Added', '### Fixed')
        $good.Replace('- Share cooldowns.', "<!--`n- Share cooldowns.`n-->")
        $good.Replace('- Share cooldowns.', '- **.**')
        ($good + "`n`n<!--`n## Heading inside a comment`n-->`n`nPublication is scheduled.")
        $good.Replace('## [0.1.0] - 2026-01-01', "<!--`n## [0.1.0] - 2026-01-01`n-->")
    )
    foreach ($phrase in ($publicationPhrases + @('TBD', 'now', 'no longer', 'previously', 'formerly',
                'used to', 'fixed', 'fixes', 'corrected', 'resolved', 'addressed', 'this removes', 'changed from'))) {
        $invalidLogs += $good.Replace('Share cooldowns.', "Cooldowns $phrase.")
    }
    foreach ($heading in $headings) {
        $invalidLogs += $good.Replace('## [Unreleased]', "## [Unreleased]`n`n$heading")
    }
    foreach ($pending in @('Version 0.1.0 is **not yet published**.', '- Version 0.1.0 is not yet published.',
            'Publication is scheduled.', '- Draft note for the next release.')) {
        $invalidLogs += $good.Replace('## [Unreleased]', "## [Unreleased]`n`n$pending")
    }
    $invalidLogs += $good.Replace('## [0.1.0] - 2026-01-01', '<h2 hidden>[0.1.0] - 2026-01-01</h2>')
    $invalidLogs += $good.Replace('### Added', "### Added`n`n> ### Changed")
    $invalidLogs += $good.Replace('### Added', '<h3 hidden>Added</h3>')
    $invalidLogs += $good.Replace('- Share cooldowns.', '<ul hidden><li>Share cooldowns.</li></ul>')
    $invalidLogs += $good.Replace('- Share cooldowns.', '<ul><li><span hidden>Share cooldowns.</span></li></ul>')
    $invalidLogs += $good.Replace('- Share cooldowns.', '<div></div>Publication is scheduled.<ul><li>Share cooldowns.</li></ul>')
    $invalidLogs += $good.Replace('- Share cooldowns.', '<p>Cooldowns will<br />be pub<strong>lish</strong>ed.</p>' + "`n`n- Share cooldowns.")
    $invalidLogs += $good.Replace('- Share cooldowns.', '- Cooldowns will<br />be pub<strong>lish</strong>ed.')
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
            [string]$Api = '#nullable enable', [string]$FixtureVersion = '0.1.0', [switch]$Valid) {
            Set-Content -LiteralPath (Join-Path $fixture.FullName 'CHANGELOG.md') -Value $Log
            Set-Content -LiteralPath (Join-Path $fixture.FullName 'README.md') -Value $Root
            Set-Content -LiteralPath (Join-Path $project.FullName 'README.md') -Value $Packed
            Set-Content -LiteralPath (Join-Path $project.FullName 'PublicAPI.Unshipped.txt') -Value $Api

            $output = [Collections.Generic.List[string]]::new()
            $failure = $null
            try { & $validator -Tag $FixtureTag -Version $FixtureVersion | ForEach-Object { $output.Add($_) } }
            catch { $failure = $_ }

            if ($Valid) {
                if ($failure) { throw $failure }
                if ($output.Count -ne 1 -or $output[0] -cne $FixtureVersion) { throw 'Expected the validated version.' }
            } elseif (!$failure -or $output.Count) {
                throw "The release guard accepted a negative control or emitted a version before validation. Tag: $FixtureTag; input: $Log $Root $Packed"
            }
        }

        Assert-Fixture 'v0.1.0' $good $readme $readme -Valid
        foreach ($status in @(
                'Publication is still scheduled.'
                'Publication status: scheduled.'
                'This version is still awaiting its first public release on NuGet.org.'
                'The NuGet.org release is on hold.'
                'Package publication has been deferred.'
                "Version 0.1.0 isn't available on NuGet.org yet."
                'Version 0.1.0 is currently not available on NuGet.org.'
                'NuGet availability status: not yet available.'
                'Version 0.1.0 isn&#8217;t available on NuGet.org yet.'
                "Publi**ca**tion is<br />still`nsched&#117;led."
            )) {
            Assert-Fixture 'v0.1.0' ($good.Replace('This changelog records user-facing changes.', $status)) $readme $readme
            $bullet = '- ' + ($status -replace "`n", "`n  ")
            Assert-Fixture 'v0.1.0' "$good`n$bullet" $readme $readme
            Assert-Fixture 'v0.1.0' $good "$readme`n`n$status" $readme
            Assert-Fixture 'v0.1.0' $good $readme "$readme`n`n$status"
        }
        Assert-Fixture 'v0.1.0' $good "> [!NOTE]`n> Publication is still scheduled.`n`n$readme" $readme
        $example = "~~~markdown`n### 0.1.0`nPublication is scheduled.`n~~~"
        $nonHeading = $good.Replace('## [Unreleased]', "## [Unreleased]`n`n$example`n`n<!-- <h3>0.1.0</h3> -->")
        Assert-Fixture 'v0.1.0' $nonHeading $readme $readme -Valid
        $links = "$good`n`n[Unreleased]: https://example.invalid/compare`n[0.1.0]: https://example.invalid/releases/0.1.0"
        $links = $links.Replace('- Share cooldowns.',
            "- Share [cooldowns](https://example.invalid/docs) with version 0.1.0.`n`n- Support provider versions 0.1.0.1 and 0.1.0-preview.1.")
        Assert-Fixture 'v0.1.0' $links $readme $readme -Valid
        $productProse = "Connection release is scheduled by the host. A response isn't available during the cooldown. " +
            "The HTTP status is 429. Version 0.1.0.1 is not available on NuGet.org. Version 0.1.0-preview.1 isn't available on NuGet.org."
        $ordinary = $good.Replace('Share cooldowns.', $productProse)
        $ordinaryReadme = "$readme`n`n### Release`n`nScheduled requests wait for a slot.`n`n$productProse"
        Assert-Fixture 'v0.1.0' $ordinary $ordinaryReadme $ordinaryReadme -Valid
        $later = $good.Replace('## [0.1.0]', '## [0.2.0]').Replace('### Added', '### Fixed') +
            "`n`n## [0.1.0] - 2025-12-31`n`n- Initial release.`n`n## [0.3.0]`n`n- Publication is still scheduled."
        $laterReadme = $readme.Replace('0.1.0', '0.2.0')
        Assert-Fixture 'v0.2.0' $later $laterReadme $laterReadme -FixtureVersion '0.2.0' -Valid
        $pendingLater = $later.Replace('Share cooldowns.', 'Publication is still scheduled.')
        Assert-Fixture 'v0.2.0' $pendingLater $laterReadme $laterReadme -FixtureVersion '0.2.0'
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
