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

function Get-RenderedText([Xml.Linq.XElement]$Element, [switch]$Prose) {
    $blockSeparator = if ($Prose) { [string][char]0 } else { ' ' }
    $parts = foreach ($node in $Element.Nodes()) {
        if ($node -is [Xml.Linq.XText]) {
            $node.Value
        } elseif ($node -is [Xml.Linq.XElement]) {
            # Inline emphasis can split a word. Rendered line breaks and block
            # boundaries separate words, including in compact HTML.
            if ($Prose -and $node.Name.LocalName -ceq 'pre') {
                $blockSeparator
            } elseif ($node.Name.LocalName -ceq 'br') {
                ' '
            } elseif ($node.Name.LocalName -match '^(article|blockquote|details|div|hr|li|p|pre|section|summary|td|th|h[1-6])$') {
                $blockSeparator
                Get-RenderedText $node -Prose:$Prose
                $blockSeparator
            } else {
                Get-RenderedText $node -Prose:$Prose
            }
        }
    }
    return ($parts -join '')
}

function Get-RenderedProse([Xml.Linq.XElement[]]$Blocks) {
    # XML text cannot contain the separator, so only rendered blocks split prose.
    foreach ($block in $Blocks) {
        if ($block.Name.LocalName -ceq 'pre') { continue }
        foreach ($part in (Get-RenderedText $block -Prose) -split '\x00') {
            if ($part.Trim()) { Get-ReleaseProse $part }
        }
    }
}

function Test-DevelopmentMarker([string[]]$Prose) {
    return [bool]($Prose -match 'status[ :_-]+unreleased|\b(?:coming soon|unreleased|before (?:the first )?(?:public )?release|(?:in anticipation|ahead) of (?:the )?(?:first )?(?:public )?release)\b')
}

$publicationTopic = "(?:(?:first|initial|public|package|NuGet(?:\.org)?) )*(?:publication|publishing|release)(?: (?:on|to|from) NuGet(?:\.org)?)?"
$publicationArticle = '(?:(?:the|a|this|its|our) )?'
$packageName = '[a-z0-9_]+(?:[.-][a-z0-9_]+)*'
$versionToken = '[0-9]+(?:\.[0-9]+){2,}(?:-[a-z0-9-]+(?:\.[a-z0-9-]+)*)?(?:\+[a-z0-9-]+(?:\.[a-z0-9-]+)*)?'
$versionSelection = "(?:versions? )?v?(?<number>$versionToken)"
$adverbs = '(?:(?:still|currently|presently|temporarily|officially|tentatively|provisionally|yet) )*'
$copula = "(?:is|are|was|were|remains|(?:has|had) ${adverbs}been)"
$stateLead = "(?:$copula )?$adverbs"
$approval = '(?:(?:the|its|final|founder|release|NuGet(?:\.org)?) )*(?:approval|review|confirmation)'
$nugetTopic = 'NuGet(?:\.org)? (?:availability|approval)'
$availability = '(?:published|released|(?:made )?available)'
$nugetPlace = '(?:(?: on| from| to) NuGet(?:\.org)?)'
$calendarDate = '[0-9]{4}-[0-9]{2}-[0-9]{2}'
$englishDate = '(?:[^,]+, )?(?:January|February|March|April|May|June|July|August|September|October|November|December) [0-9]{1,2}(?:, [0-9]{4})?'
$negated = "$adverbs(?:(?:(?:is|are|was|were|has|had) $adverbs)?not |(?:isn|aren|wasn|weren|hasn|hadn)'t )$adverbs(?:been $adverbs)?"
$future = "(?:(?:will|to) $adverbs(?:not )?be $adverbs|(?:has |had )?yet to be )"
$deferred = '(?:pending|planned|scheduled|upcoming|awaited|deferred|delayed|postponed|(?:put )?on hold)'
$unknown = '(?:TBD|unknown|unconfirmed|unclear|undecided|to be determined)'

# Match whole predicates. In particular, the word "pending" can introduce a
# state or modify a noun. Only approval and publication are state complements.
$intrinsicPending = @(
    "(?:$negated|$future)(?:published|released)${nugetPlace}?(?: yet)?"
    "(?:$negated|$future)(?:made )?available$nugetPlace(?: yet)?"
    "${stateLead}unavailable$nugetPlace(?: yet)?"
    "${stateLead}(?:awaiting|pending|upcoming|scheduled for|planned for) $publicationArticle$publicationTopic"
    "${publicationArticle}NuGet(?:\.org)? approval ${stateLead}(?:pending|deferred|$unknown)"
) -join '|'
$pendingState = @(
    $intrinsicPending
    "${stateLead}(?:$deferred )?(?:awaiting|pending) $approval"
    "$approval (?:$copula )?$adverbs(?:pending|deferred|$unknown)"
    "${stateLead}$deferred(?: (?:for|on|until|at|as) .+)?"
    "${stateLead}(?:unavailable|available soon|$unknown)"
    "${negated}(?:$availability|confirmed|finalized)${nugetPlace}?(?: yet)?"
    "$future$availability${nugetPlace}?(?: yet)?"
) -join '|'
$affirmativeState = "${stateLead}(?:published|released|available|live|complete|completed)${nugetPlace}?(?: (?:on |as of )?$calendarDate)?"
$publicationClause = "^(?:(?<subject>.+?) )??(?:(?<pending>$pendingState)|(?<affirmative>$affirmativeState))$"
$timePrefix = "^(?:(?:(?:as of (?:today|now|$calendarDate|$englishDate)|at (?:present|this time|the moment)|for now|currently|presently|today),? |as of [^,]+, (?:[0-9]{4}, )?))+"

function Get-PublicationScope([string]$Text, [string]$DefaultPackage) {
    $scope = $Text -replace ' status$', ''
    $explicit = $scope -ne $Text
    if ($scope -match "^$publicationArticle(?:$publicationTopic|$nugetTopic)$") {
        return @{ Explicit = $true; References = @(); Partial = $false }
    }
    if ($scope -match "^$publicationArticle$publicationTopic(?: status)? (?:of|for) (?<group>.+)$" -or
        $scope -match "^(?<group>.+?)(?:'s)? $publicationTopic$") {
        $scope = $Matches.group
        $explicit = $true
    }
    if ($scope -match "^$publicationArticle(?:target )?(?:NuGet(?:\.org)? )?(?:package|version)$") {
        return @{ Explicit = $explicit; References = @(); Partial = $false }
    }

    $owner = $DefaultPackage
    $partial = $false
    $hasMember = $false
    $references = @(foreach ($member in ($scope -split ', *(?:(?:and|or) )?| (?:and|or|/) ')) {
        if ($member -match "^$publicationArticle$versionSelection of (?:package )?(?<package>$packageName)$" -or
            $member -match "^$publicationArticle$versionSelection$" -or
            $member -match "^$publicationArticle(?:package )?(?<package>$packageName) $versionSelection$" -or
            $member -match "^(?<package>$packageName)$") {
            $hasMember = $true
            if ($Matches.package) {
                $owner = if ($Matches.package -in @('KeelMatrix.HttpCooldown', 'HttpCooldown', 'package', 'release')) {
                    'HttpCooldown'
                } else {
                    $Matches.package.ToLowerInvariant()
                }
            }
            if ($owner) {
                @{ Package = $owner; Version = $Matches.number }
            } else {
                $partial = $true
            }
        } else {
            # A malformed member might have switched packages. Keep resolved
            # references and resume inheritance at the next named member.
            $partial = $true
            $owner = $null
        }
    })
    if ($hasMember) {
        return @{ Explicit = $explicit; References = $references; Partial = $partial }
    }
}

function Read-PublicationStatement([string]$Text) {
    $value = ($Text -replace $timePrefix, '' -replace '[.!?]+$', '').Trim()
    $labelScope = $null
    $defaultPackage = 'HttpCooldown'
    if ($value -match '^(?<label>.+?)(?:\s*[:–—]\s*| - )(?<value>.+)$') {
        $label = $Matches.label
        $labelledValue = $Matches.value
        if ($label -notmatch '^(?:status|availability)$') {
            $labelScope = Get-PublicationScope $label $defaultPackage
        }
        if ($labelScope -or $label -match '^(?:status|availability)$') {
            $value = $labelledValue -replace $timePrefix, ''
            $owners = @($labelScope.References.Package | Select-Object -Unique)
            if ($owners.Count) {
                $defaultPackage = if ($owners.Count -eq 1 -and !$labelScope.Partial) { $owners[0] }
            }
        }
    }

    $valueScope = $null
    $subject = $pending = ''
    $state = 'Unknown'
    if ($value -match $publicationClause) {
        $subject = $Matches.subject
        $pending = $Matches.pending
        $state = if ($pending) { 'Pending' } else { 'Finalized' }
        if ($subject) { $valueScope = Get-PublicationScope $subject $defaultPackage }
    } elseif ($value -match "^(?<subject>.+?) $copula .+$") {
        # A publication topic or label can carry an unknown predicate.
        $valueScope = Get-PublicationScope $Matches.subject $defaultPackage
    }

    $intrinsic = !$subject -and $pending -match "^(?:$intrinsicPending)$"
    $publication = $labelScope.Explicit -or $valueScope.Explicit -or $intrinsic -or
        ($state -ne 'Unknown' -and ($valueScope -or ($labelScope -and !$subject)))
    return @{
        Publication = $publication
        State = $state
        Label = $labelScope
        Value = $valueScope
    }
}

function Get-PublicationStatements([string]$Block) {
    foreach ($sentence in ($Block -split '(?<=[.!?;]) |,? (?:but|whereas) |, while ')) {
        $start = 0
        foreach ($separator in [regex]::Matches($sentence, ', (?:and|or) ', 'IgnoreCase')) {
            $left = Read-PublicationStatement ($sentence.Substring($start, $separator.Index - $start))
            # A conjunction after a complete clause separates statements.
            # The same conjunction within a reference group joins versions.
            if ($left.Publication -and $left.State -ne 'Unknown') {
                $left
                $start = $separator.Index + $separator.Length
            }
        }
        Read-PublicationStatement ($sentence.Substring($start))
    }
}

function Test-PrePublicationText([string[]]$Prose, [string]$Version) {
    if (Test-DevelopmentMarker $Prose) { return $true }

    foreach ($block in $Prose) {
        foreach ($statement in (Get-PublicationStatements $block)) {
            if (!$statement.Publication) { continue }

            $labelReferences = @($statement.Label.References | Where-Object { $_ })
            $valueReferences = @($statement.Value.References | Where-Object { $_ })
            $references = $labelReferences + $valueReferences
            $packageReferences = @($references | Where-Object Package -CEQ 'HttpCooldown')
            $versions = @($packageReferences | Where-Object Version | ForEach-Object { $_.Version })
            # An explicit version narrows a package-only reference. A generic
            # topic defaults to this release only in the absence of references.
            $applies = if ($versions.Count) {
                $Version -cin $versions
            } else {
                !$references.Count -or $packageReferences.Count -gt 0
            }
            if (!$applies) { continue }

            if ($statement.State -ne 'Finalized' -or $statement.Label.Partial -or $statement.Value.Partial) { return $true }
            if ($labelReferences -and $valueReferences) {
                $otherReferences = @($references | Where-Object {
                    $_.Package -cne 'HttpCooldown' -or ($_.Version -and $_.Version -cne $Version)
                })
                $labelKeys = @($labelReferences | ForEach-Object { "$($_.Package) $($_.Version)" } | Sort-Object -Unique)
                $valueKeys = @($valueReferences | ForEach-Object { "$($_.Package) $($_.Version)" } | Sort-Object -Unique)
                if ($otherReferences -and (Compare-Object $labelKeys $valueKeys -CaseSensitive)) { return $true }
            }
        }
    }
    return $false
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
    if ($intro.Value -notmatch '[\p{L}\p{N}]' -or $prose -match '^(?:TBD|planned|pending)[.!]?$' -or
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
    if (!$bullets -or $prose -match '^(?:TBD|planned|pending)[.!]?$' -or (Test-PrePublicationText $prose $PackageVersion)) {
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
        $invalidLogs += $good.Replace('Share cooldowns.', "$phrase.")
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
    $invalidLogs += $good.Replace('- Share cooldowns.', '<p>HttpCooldown will<br />be pub<strong>lish</strong>ed.</p>' + "`n`n- Share cooldowns.")
    $invalidLogs += $good.Replace('- Share cooldowns.', '- HttpCooldown will<br />be pub<strong>lish</strong>ed.')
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
                if ($failure) {
                    throw "The release guard rejected a positive control. Tag: $FixtureTag; input: $Log $Root $Packed; error: $failure"
                }
                if ($output.Count -ne 1 -or $output[0] -cne $FixtureVersion) { throw 'Expected the validated version.' }
            } elseif (!$failure -or $output.Count) {
                throw "The release guard accepted a negative control or emitted a version before validation. Tag: $FixtureTag; input: $Log $Root $Packed"
            }
        }

        function Assert-PublicationFixture([string]$Statement, [switch]$Valid) {
            $purpose = $good.Replace('This changelog records user-facing changes.', $Statement)
            $bullet = '- ' + ($Statement -replace "`n", "`n  ")
            Assert-Fixture 'v0.1.0' $purpose $readme $readme -Valid:$Valid
            Assert-Fixture 'v0.1.0' "$good`n$bullet" $readme $readme -Valid:$Valid
            Assert-Fixture 'v0.1.0' $good "$readme`n`n$Statement" $readme -Valid:$Valid
            Assert-Fixture 'v0.1.0' $good $readme "$readme`n`n$Statement" -Valid:$Valid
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
                'KeelMatrix.HttpCooldown **version 0.1.0** is not currently available on NuGet.org.'
                'HttpCooldown version v0.1.0 isn&#8217;t available on NuGet.org yet.'
                "KeelMatrix.Http**Cool**down version v0.1.0<br />is`nnot yet pub&#108;ished."
                'As of today, publication is still scheduled.'
                'At present, publication is still on hold.'
                'At present publication is still on hold.'
                'As of today HttpCooldown version 0.1.0 is not yet available on NuGet.org.'
                'Release status: As of today, publishing is still deferred.'
                'NuGet availability status: unknown.'
                'Status: KeelMatrix.HttpCooldown version v0.1.0 is on hold.'
                'Publication status for HttpCooldown version v0.1.0—on hold.'
                'Other.Package version 0.1.0 is pending, and HttpCooldown version 0.1.0 is not yet published.'
                'Publication of Other.Package version 0.1.0 or HttpCooldown v0.1.0 is pending.'
                'HttpCooldown version 0.1.0-preview.1 or v0.1.0 has not yet been published.'
                'Publication of version 0.1.0 of HttpCooldown is unconfirmed.'
            )) {
            Assert-PublicationFixture $status
        }

        foreach ($name in @('KeelMatrix.HttpCooldown', 'HttpCooldown', 'Other.Package')) {
            foreach ($introducer in @('', 'v', 'version ', 'version v')) {
                foreach ($number in @('0.1.0', '0.1.1', '0.1.0.1', '0.1.0-preview.1', '0.1.0+build.1')) {
                    $reference = "$name $introducer$number"
                    $other = $name -eq 'Other.Package' -or $number -ne '0.1.0'
                    foreach ($status in @(
                            "$reference is not currently available on NuGet.org."
                            "At present, $reference isn't available on NuGet.org yet."
                            "Version status: $reference is not yet published."
                            "Publication of $reference is still pending."
                            "Publication of $reference status: deferred."
                        )) {
                        Assert-Fixture 'v0.1.0' "$good`n- $status" $readme $readme -Valid:$other
                    }
                }
            }
        }

        foreach ($status in @(
                'At present, provider version 0.1.0-preview.1 is not yet published.'
                'Version 0.1.0 of Other.Package is not yet available on NuGet.org.'
                'Other.Package version 0.1.0 or 0.1.1 has not yet been published.'
                'Publication of Other.Package version 0.1.0 or HttpCooldown version 0.1.1 is pending.'
                'Other.Package version 0.1.0 status: publication is still on hold.'
                'Publication status for Other.Package version 0.1.0: TBD.'
                'Release status: HttpCooldown 0.1.0.1 has been deferred.'
                'HttpCooldown pending requests wait for a slot.'
                'HttpCooldown is available on NuGet.org. The provider version 0.1.0-preview.1 is not yet published.'
                'HttpCooldown version 0.1.0 is published. Other.Package version 0.1.0 is still pending.'
                'KeelMatrix.HttpCooldown version 0.1.0 is available on NuGet.org.'
                'Publication status: At present, KeelMatrix.HttpCooldown version 0.1.0 is published on NuGet.org.'
                'Publication status: published on 2026-01-01.'
            )) {
            Assert-PublicationFixture $status -Valid
        }
        foreach ($status in @(
                'NuGet publication: pending approval.'
                'NuGet publication: pending NuGet approval.'
                'HttpCooldown v0.1.0: deferred pending NuGet approval.'
                'NuGet publication status: Approval is pending.'
                'NuGet publication: approval remains still pending.'
                'NuGet publication: NuGet Approval has been deferred.'
                'NuGet approval: still pending.'
                'NuGet approval is pending.'
                'HttpCooldown v0.1.0: currently pending final NuGet approval.'
                'Publication of this version is pending.'
                'HttpCooldown version 0.1.0 pending approval.'
                'KeelMatrix.HttpCooldown version v0.1.0: pending approval.'
                'NuGet publication status: pending approval.'
                'NuGet publication: deferred.'
                'NuGet publication: deferred pending approval.'
                'KeelMatrix.HttpCooldown v0.1.0: pending final approval.'
                'HttpCooldown version 0.1.0 status: deferred pending approval.'
                'NuGet publi**ca**tion: As of today, pending appr&#111;val.'
                "HttpCooldown version v0.1.0 —<br />pending`napproval."
                'Publication status for HttpCooldown version 0.1.1: HttpCooldown version v0.1.0 is not yet published.'
                'Publication status for HttpCooldown version v0.1.0: HttpCooldown version 0.1.1 is not yet published.'
                'Publication status for HttpCooldown v0.1.0: Other.Package v0.1.0 is deferred.'
                'Publication status for Other.Package v0.1.0: HttpCooldown v0.1.0 is deferred.'
                'Publication status for HttpCooldown v0.1.0: KeelMatrix.HttpCooldown version 0.1.0 is pending.'
                'Publication status for HttpCooldown v0.1.1: HttpCooldown v0.1.0 is published.'
                'Publication for HttpCooldown v0.1.0: HttpCooldown v0.1.1 is available.'
                'Publication of HttpCooldown v0.1.0, v0.1.1 or v0.1.2 is pending.'
                'Publication of HttpCooldown v0.1.1, v0.1.0, and v0.1.2 is pending.'
                'Publication of HttpCooldown v0.1.1, v0.1.2, or v0.1.0 is pending.'
                'Publication of Other.Package v0.1.0, HttpCooldown v0.1.1, and v0.1.0 is pending.'
                'Publication of HttpCooldown v0.1.1 and v0.1.0: deferred.'
                'HttpCooldown version 0.1.0, Other.Package version 0.1.0, and version 0.1.1 are on hold.'
                'Publication of 7Zip4PowerShell v0.1.1 and HttpCooldown v0.1.0 is pending.'
                'Publication of HttpCooldown v0.1.0 and 7Zip4PowerShell v0.1.1 is pending.'
                'Publication of 7Zip4PowerShell v0.1.0, v0.1.1, HttpCooldown v0.1.2 and v0.1.0 is deferred.'
                'Publication of HttpCooldown v0.1.2, v0.1.0, 7Zip4PowerShell v0.1.1 and v0.1.0 is deferred.'
                'Publication of HttpCooldown v0.1.0 and the unnamed provider is pending.'
                'Publication of the unnamed provider and HttpCooldown v0.1.0 is pending.'
                'Publication of HttpCooldown v0.1.0 and the unnamed provider is published.'
                'Publication of the unnamed provider and HttpCooldown v0.1.0 is published.'
                'Publication of HttpCooldown v0.1.0 is under discussion.'
                'Publication status for HttpCooldown v0.1.0: under discussion.'
                'As of December 14, 2026, HttpCooldown v0.1.0 is deferred.'
                'As of Monday, December 14, 2026, Publication of HttpCooldown v0.1.0 is deferred.'
                'As of 2026-12-14, HttpCooldown v0.1.0 is deferred.'
                'As of December 14, 2026, **HttpCooldown** v0.1.0: still pend&#105;ng NuGet approval.'
                'As of today HttpCooldown v0.1.0, v0.1.1 and v0.1.2 are pending.'
                'Publication of HttpCooldown v0.1.0 and Other.Package v0.1.1: version 0.1.0 is published.'
            )) {
            Assert-PublicationFixture $status
        }
        foreach ($status in @(
                'NuGet publication: published.'
                'KeelMatrix.HttpCooldown version v0.1.0: available on NuGet.org.'
                'HttpCooldown version 0.1.0 status: completed.'
                'NuGet publication status: complete.'
                'HttpCooldown: pending requests wait for a slot.'
                'HttpCooldown: still pending requests wait for a slot.'
                'HttpCooldown: Currently pending requests wait for a slot.'
                'HttpCooldown still pending requests wait for a slot.'
                'HttpCooldown: still pending requests are admitted after cooldown.'
                'Other.Package version v0.1.0: pending approval.'
                'Publication status for HttpCooldown v0.1.0: KeelMatrix.HttpCooldown version 0.1.0 is published.'
                'Publication status for Other.Package v0.1.0: Other.Package version 0.1.1 is deferred.'
                'Publication status for Other.Package v0.1.1: version 0.1.0 is not yet published.'
                'Publication status for HttpCooldown v0.1.1: HttpCooldown v0.1.2 is pending.'
                'Publication status: Other.Package v0.1.0 is deferred.'
                'HttpCooldown: version 0.1.1 is deferred.'
                'Publication of Other.Package version 0.1.0, v0.1.1 or v0.1.0 is pending.'
                'Publication of Other.Package v0.1.1, v0.1.2, or v0.1.0 is pending.'
                'Publication of HttpCooldown v0.1.1, v0.1.2, and v0.1.3 is pending.'
                'Publication of HttpCooldown v0.1.1, Other.Package v0.1.2, and v0.1.0 is pending.'
                'Publication of HttpCooldown v0.1.0.1, v0.1.0-preview.1 or v0.1.0+build.1 is pending.'
                'Publication of HttpCooldown v0.1.0, v0.1.1, and v0.1.2 is complete.'
                'Publication of HttpCooldown v0.1.1 and 7Zip4PowerShell v0.1.2, or v0.1.0 is pending.'
                'Publication of 7Zip4PowerShell v0.1.0 and v0.1.2 is pending.'
                'Publication of 7Zip4PowerShell versions v0.1.1 and v0.1.0 is pending.'
                'Publication of 7Zip4PowerShell v0.1.0 and Other.Package v0.1.1: version 0.1.0 is pending.'
                'Publication of HttpCooldown v0.1.1 and the unnamed provider is pending.'
                'Publication of HttpCooldown v0.1.1 is under discussion.'
                'As of December 14, 2026, 7Zip4PowerShell v0.1.0 is deferred.'
                'As of Monday, December 14, 2026, Publication of 7Zip4PowerShell v0.1.0 is deferred.'
                'As of December 14, 2026, HttpCooldown v0.1.0 is published on NuGet.org.'
                'HttpCooldown v0.1.0 is published, and 7Zip4PowerShell v0.1.0 is pending.'
                'HttpCooldown v0.1.0 is published; 7Zip4PowerShell v0.1.0 is pending.'
                'Publication of HttpCooldown v0.1.0-preview-rc.1+build-id.1 is pending.'
            )) {
            Assert-PublicationFixture $status -Valid
        }

        foreach ($introducer in @('', 'version ', 'versions ')) {
            foreach ($members in @('0.1.0, 0.1.1 and 0.1.2', '0.1.1, 0.1.0, and 0.1.2', '0.1.1, 0.1.2 and 0.1.0')) {
                Assert-PublicationFixture "Publication of HttpCooldown $introducer$members is pending."
                Assert-PublicationFixture "Publication of 7Zip4PowerShell $introducer$members is pending." -Valid
            }
        }

        Assert-Fixture 'v0.1.0' $good "> [!NOTE]`n> Publication is still scheduled.`n`n$readme" $readme
        $example = "~~~markdown`n### 0.1.0`nPublication is scheduled.`n~~~"
        $nonHeading = $good.Replace('## [Unreleased]', "## [Unreleased]`n`n$example`n`n<!-- <h3>0.1.0</h3> -->")
        Assert-Fixture 'v0.1.0' $nonHeading "$readme`n`n$example" $readme -Valid
        $separate = "$good`n- KeelMatrix.HttpCooldown version 0.1.0.`n- Pending requests wait for a slot."
        $separateReadme = "$readme`n`nKeelMatrix.HttpCooldown version 0.1.0.`n`nPending requests wait for a slot."
        Assert-Fixture 'v0.1.0' $separate $separateReadme $separateReadme -Valid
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
