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
$adverbs = '(?:(?:still|temporarily|officially|tentatively|provisionally|yet) )*'
$copula = "(?:is|are|was|were|remains|(?:has|had) ${adverbs}been)"
$stateLead = "(?:$copula )?$adverbs"
$nuget = 'NuGet(?:\.org)?'
$approvalModifiers = '(?:(?:the|its|final|founder|release) )*'
$approval = '(?:approval|review|confirmation)'
$approvalTopic = "$approvalModifiers$nuget $approval"
$approved = '(?:approved|granted)'
$topic = "(?:$publicationTopic|$nuget availability|$approvalTopic)"
$availability = '(?:published|released|(?:made )?available)'
$nugetPlace = " (?:on|from|to) $nuget"
$calendarDate = '[0-9]{4}-[0-9]{2}-[0-9]{2}'
$weekday = '(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)'
$month = '(?:January|February|March|April|May|June|July|August|September|October|November|December)'
$englishDate = "(?:$weekday, )?$month [0-9]{1,2}(?:, [0-9]{4})?"
$negated = "$adverbs(?:(?:(?:is|are|was|were|has|had) $adverbs)?not |(?:isn|aren|wasn|weren|hasn|hadn)'t )$adverbs(?:been $adverbs)?"
$future = "(?:(?:will|to) $adverbs(?:not )?be $adverbs|(?:has |had )?yet to be )"
$deferred = '(?:pending|planned|scheduled|upcoming|awaited|deferred|delayed|postponed|(?:put )?on hold)'
$unknown = '(?:TBD|unknown|unconfirmed|unclear|undecided|to be determined)'
$approvalLead = "${stateLead}(?:$deferred )?(?:awaiting|pending) "

# Predicates contain only state words and venue/time modifiers. Ownership after
# a predicate has its own slot, just like ownership before it.
$publicationPending = @(
    "(?:$negated|$future)(?:published|released)(?:$nugetPlace)?(?: yet)?"
    "(?:$negated|$future)(?:made )?available$nugetPlace(?: yet)?"
    "${stateLead}unavailable$nugetPlace(?: yet)?"
    "${stateLead}(?:awaiting|pending|upcoming|scheduled for|planned for) $publicationArticle$publicationTopic"
    "$approvalLead$approvalModifiers$nuget $approval"
) -join '|'
$statePending = @(
    "$approvalLead$approvalModifiers$approval"
    "${stateLead}$deferred"
    "${stateLead}(?:unavailable|available soon|$unknown)"
    "${negated}(?:$availability|confirmed|finalized)(?:$nugetPlace)?(?: yet)?"
    "$future$availability(?:$nugetPlace)?(?: yet)?"
    "(?:$negated|$future)$approved(?: yet)?"
) -join '|'
$publicationAffirmative = "${stateLead}(?:(?:published|released)(?:$nugetPlace)?|(?:made )?available$nugetPlace)(?: $calendarDate)?"
$stateAffirmative = "${stateLead}(?:available|live|complete|completed)(?: $calendarDate)?"
$approvalAffirmative = "${stateLead}$approved(?: $calendarDate)?"
$predicate = "(?<publicationPending>$publicationPending)|$statePending|(?<publicationAffirmative>$publicationAffirmative)|(?<stateAffirmative>$stateAffirmative)|(?<approvalAffirmative>$approvalAffirmative)"
$assertion = "^(?:(?<subject>.+?) )??(?<predicate>$predicate)(?: (?:for|of) (?<references>.+))?$"
$sentenceSeparator = '(?<=[.!?]) |; *'
$labelSeparator = '\s*[:–—]\s*| - '
$clauseSeparator = ', *(?:(?:and|or|but|whereas|while) )?| (?:and|or|but|whereas|while) '
$memberSeparator = ', *(?:(?:and|or) )?| (?:and|or) | */ *'
$timeDay = "(?:$calendarDate|$englishDate|$weekday|today|tomorrow|yesterday|now)"
$timeQualifier = "(?:(?:on|as of) $timeDay|until (?:$timeDay|approval)|at (?:noon|midnight|present|this time|the moment)|for now)"
$timeAdverb = '(?:currently|presently|today)'
$timeWord = "(?>$timeQualifier|$timeAdverb)"
$wordStart = '(?<![\w.+-])'
$wordEnd = '(?=$|[ !?,:–—/]|\.(?![\w]))'
$completeVersion = "$($wordStart)v?$versionToken$wordEnd"
$explicitPackage = 'package '
$timeSpan = "(?<literalName>$wordStart$explicitPackage(?:package|$timeAdverb)$wordEnd)|$wordStart$timeWord$wordEnd"
$unqualifiedRelease = "$publicationArticle(?:target )?(?:$nuget )?(?:package|version)"
$neutralSubjectPattern = "(?:${publicationArticle}(?:status|availability)|$approvalModifiers$approval(?: status)?|$unqualifiedRelease)"
# A reserved time word can be a literal ID only with the Package introducer.
$implicitPackageName = "(?!$timeAdverb(?: |$))$packageName"
$literalOwner = "$publicationArticle$explicitPackage(?<id>$packageName)"
$literalMember = "(?:$publicationArticle$versionSelection of $literalOwner|$literalOwner(?: $versionSelection)?)"
$referenceOwner = "(?:$explicitPackage$packageName|$implicitPackageName|(?:$explicitPackage|unnamed ).+?)"
$versionedMember = "^(?:$publicationArticle$versionSelection(?: of (?<owner>.+))?|(?<owner>$publicationArticle$referenceOwner) $versionSelection)$"

function Test-BarePackageName([string]$Name) {
    # A single ordinary word could be a label or a package. Spelled-out
    # package identifiers can use "Package <id>" to remove that ambiguity.
    return $Name -match '[a-z]' -and (
        $Name -match '[.-]|[0-9]' -or $Name -cmatch '[a-z][A-Z]'
    )
}

function Read-LiteralPublicationMember([string]$Text, [switch]$AllowLabel) {
    $label = if ($AllowLabel) { "(?: (?<labelTopic>$topic))?(?: status)?" }
    if ($Text -match "^${literalMember}$label$") {
        $name = $Matches.id.ToLowerInvariant()
        if ($name -eq 'keelmatrix.httpcooldown') { $name = 'httpcooldown' }
        return @{
            Package = if ($name -eq 'httpcooldown') { 'HttpCooldown' } else { $name }
            Version = $Matches.number
            LabelTopic = $Matches.labelTopic
        }
    }
}

function Read-PublicationMember([string]$Text, [bool]$AllowBarePackage) {
    $literal = Read-LiteralPublicationMember $Text
    if ($literal) { return $literal }

    $version = $null
    $owner = $Text
    if ($Text -match $versionedMember) {
        # Keep a complete version even when its explicit owner is incomplete.
        $version = $Matches.number
        $owner = $Matches.owner
        if (!$owner) { return @{ Version = $version } }
    }

    if ($owner -match "^$publicationArticle(?<id>$implicitPackageName)$") {
        $name = $Matches.id
        if ($name -in @('KeelMatrix.HttpCooldown', 'HttpCooldown', 'release') -or $owner -eq 'package') {
            return @{ Package = 'HttpCooldown'; Version = $version }
        }
        if ($name -ne 'package' -and ($version -or $AllowBarePackage -or (Test-BarePackageName $name))) {
            return @{ Package = $name.ToLowerInvariant(); Version = $version }
        }
    }
    return @{ Unreadable = $true; Version = $version }
}

function Read-PublicationScope([string]$Text, [switch]$Reference) {
    $group = $Text
    $matchedTopic = $labelTopic = $null
    if ($group -match "^$publicationArticle(?<topic>$topic)(?: status)? (?:of|for) (?<group>.+)$") {
        $matchedTopic, $group = $Matches.topic, $Matches.group
    }

    $pieces = @($group -split $memberSeparator)
    # Bind the final introduced owner and its version before reading an optional
    # trailing label. In a group only the final member can carry that label.
    $last = Read-LiteralPublicationMember $pieces[-1] -AllowLabel
    $standaloneTopic = !$Reference -and !$matchedTopic -and $pieces.Count -eq 1 -and
        !$last.Version -and $group -match "^$publicationArticle$topic(?: status)?$"
    if ($last -and !$standaloneTopic) {
        $labelTopic = $last.LabelTopic
    } else {
        $last = $null
        $group = $group -replace ' status$', ''
        if (!$matchedTopic -and $group -match "^$publicationArticle(?<topic>$topic)$") {
            return @{ Topic = $true; Approval = $Matches.topic -match "^$approvalTopic$"; Members = @() }
        }
        if (!$matchedTopic -and (!$group -or $group -match "^$neutralSubjectPattern$")) { return }
        if (!$matchedTopic -and $group -match "^(?<group>.+?)(?:'s)? (?<topic>$topic)$") {
            $matchedTopic, $group = $Matches.topic, $Matches.group
        }
        if ($matchedTopic -and $group -match "^$unqualifiedRelease$") {
            return @{ Topic = $true; Approval = $matchedTopic -match "^$approvalTopic$"; Members = @() }
        }
        $pieces = @($group -split $memberSeparator)
    }

    $hasTopic = [bool]($matchedTopic -or $labelTopic)
    $isApproval = ($matchedTopic -match "^$approvalTopic$") -or ($labelTopic -match "^$approvalTopic$")
    # A generic label or subject cannot name a package by looking like one word.
    $allowBarePackage = $hasTopic -or ($pieces.Count -gt 1 -and $group -match "\b(?:HttpCooldown|$versionToken)\b")
    $members = @(for ($i = 0; $i -lt $pieces.Count; $i++) {
        if ($last -and $i -eq $pieces.Count - 1) { $last }
        else { Read-PublicationMember $pieces[$i] $allowBarePackage }
    })
    if ($hasTopic -or ($members | Where-Object { $_.Version -or !$_.Unreadable })) {
        return @{ Topic = $hasTopic; Approval = $isApproval; Members = $members }
    }
}

function Read-PublicationClause([string]$Text) {
    $parts = @($Text -split $labelSeparator)
    $scopes = [Collections.Generic.List[hashtable]]::new()
    $statuses = [Collections.Generic.List[string]]::new()
    $cue = $approvalContext = $ownsSubject = $complete = $openReferences = $recognized = $false
    $predicateStart = $predicateEnd = $null

    foreach ($part in $parts) {
        $text = ($part -replace '[.!?]+$', '').Trim()
        $subject = $text
        $state = $references = $null
        $publicationPredicate = $false
        $isApprovalPredicate = $false
        if ($text -match $assertion) {
            $match = $Matches
            $subject = $match.subject
            $references = $match.references
            $predicateStart = if ($subject) { $subject.Length + 1 } else { 0 }
            $predicateEnd = $predicateStart + $match.predicate.Length
            $publicationPredicate = [bool]($match.publicationPending -or $match.publicationAffirmative)
            $isApprovalPredicate = $publicationPredicate -and $match.predicate -match "\b$nuget $approval\b"
            $state = if ($match.approvalAffirmative) { 'Approved' }
                elseif ($match.publicationAffirmative -or $match.stateAffirmative) { 'Finalized' }
                else { 'Pending' }
        } elseif ($text -match "^(?:(?<subject>.+?) )?$copula .+$") {
            $subject = $Matches.subject
            $state = 'Unknown'
        }

        $scope = Read-PublicationScope $subject
        $neutralSubject = !$subject -or $subject -match "^$neutralSubjectPattern$"
        $releaseAssertion = $scope -or $neutralSubject -or $publicationPredicate
        $qualification = if ($references -and $releaseAssertion) { Read-PublicationScope $references -Reference }

        # A catch-all owner with no parsed version supplies no evidence for
        # continuing across a comma.
        $recognized = $recognized -or (
            ($scope -or $state) -and ($neutralSubject -or $scope) -and
            !(@($scope.Members) + @($qualification.Members) | Where-Object { $_.Unreadable -and !$_.Version })
        )
        if ($scope) { $scopes.Add($scope) }
        if ($qualification) { $scopes.Add($qualification) }
        $approvalContext = $approvalContext -or $scope.Approval -or $qualification.Approval -or
            ($neutralSubject -and ($subject -match "^$approvalModifiers$approval\b")) -or
            $isApprovalPredicate
        $cue = $cue -or $scope.Topic -or $qualification.Topic -or $publicationPredicate
        $ownsSubject = $ownsSubject -or $scope.Members.Count -or $qualification.Members.Count -or
            ($state -and !$neutralSubject -and !$scope)
        $complete = $complete -or [bool]$state
        $openReferences = ($references -and $releaseAssertion) -or (!$state -and $scope.Members.Count)

        # Generic request predicates only have meaning for their own subject.
        if ($state -and $releaseAssertion) {
            $statuses.Add($state)
        }
    }
    # A publication label with prose in its value can still have an unknown state.
    if (!$complete -and $parts.Count -gt 1 -and $cue -and !$openReferences) {
        $statuses.Add('Unknown')
        $complete = $true
    }

    return @{
        Scopes = $scopes.ToArray()
        Statuses = $statuses.ToArray()
        Cue = $cue
        Approval = $approvalContext
        OwnsSubject = $ownsSubject
        Complete = $complete
        OpenReferences = $openReferences
        Recognized = $recognized
        PredicateStart = $predicateStart
        PredicateEnd = $predicateEnd
    }
}

function Resolve-PublicationScopes([hashtable[]]$Scopes) {
    foreach ($scope in $Scopes) {
        $otherMembers = @($Scopes | Where-Object { ![object]::ReferenceEquals($_, $scope) } | ForEach-Object { $_.Members })
        $otherOwners = @($otherMembers | Where-Object Package | ForEach-Object Package | Sort-Object -Unique)
        $ownerUncertain = [bool]($otherMembers | Where-Object Unreadable)
        $owner = if (!$ownerUncertain) {
            if (!$otherOwners.Count) { 'HttpCooldown' } elseif ($otherOwners.Count -eq 1) { $otherOwners[0] }
        }
        $partial = $false
        $unbound = [Collections.Generic.List[hashtable]]::new()
        $references = @(foreach ($member in $scope.Members) {
            if ($member.Unreadable) {
                $partial = $true
                $owner = $null
            } elseif ($member.Package) {
                $owner = $member.Package
            }
            if ($owner) {
                @{ Package = $owner; Version = $member.Version }
            } elseif ($member.Version) {
                # An unqualified version can be limited to known unrelated
                # owners. An explicit incomplete owner has no such limit.
                $unbound.Add(@{
                    Version = $member.Version
                    CouldBeTarget = $partial -or $ownerUncertain -or 'HttpCooldown' -cin $otherOwners
                })
            }
        })
        @{
            References = $references
            Partial = $partial -or [bool]($unbound | Where-Object CouldBeTarget)
            Unbound = $unbound.ToArray()
        }
    }
}

function Test-PublicationClause($Clause, [string]$Version) {
    if (!$Clause.Statuses.Count) { return $false }

    $scopes = @(Resolve-PublicationScopes $Clause.Scopes)
    $references = @($scopes | ForEach-Object { $_.References })
    $unbound = @($scopes | ForEach-Object { $_.Unbound } | Where-Object CouldBeTarget | ForEach-Object Version)
    if (!$Clause.Cue -and !($references | Where-Object Version) -and !$unbound.Count) { return $false }

    $target = @($references | Where-Object Package -CEQ 'HttpCooldown')
    $versions = @($target | Where-Object Version | ForEach-Object Version)
    $applies = $Version -cin $unbound -or $Version -cin $versions -or
        (!$versions.Count -and ($target.Count -gt 0 -or (!$references.Count -and !$unbound.Count)))
    if (!$applies) { return $false }
    if ($Clause.Statuses -contains 'Pending' -or $Clause.Statuses -contains 'Unknown' -or
        ($Clause.Statuses -contains 'Approved' -and !$Clause.Approval) -or ($scopes | Where-Object Partial)) {
        return $true
    }

    # Compare independently supplied groups. A package-only reference can be
    # narrowed to a version. Exact references from either side remain evidence.
    foreach ($scope in $scopes) {
        foreach ($reference in $scope.References) {
            foreach ($other in $scopes | Where-Object { $_.References.Count -gt 0 }) {
                $agree = $other.References | Where-Object {
                    $_.Package -ceq $reference.Package -and
                    (!$_.Version -or !$reference.Version -or $_.Version -ceq $reference.Version)
                }
                if (!$agree) { return $true }
            }
        }
    }
    return $false
}

function Read-PublicationClauses([string]$Sentence) {
    $Sentence = Resolve-PublicationCommas $Sentence
    $fragments = @($Sentence -split "($clauseSeparator)")
    $text = $fragments[0]
    for ($i = 1; $i -le $fragments.Count; $i += 2) {
        $clause = Read-PublicationClause $text
        # A completed predicate can still end in a reference list.
        # Keep collecting members until a following assertion starts.
        if ($i -lt $fragments.Count -and $fragments[$i] -match "^(?:$memberSeparator)$" -and
            (!$clause.Complete -or ($clause.OpenReferences -and !(Read-PublicationClause $fragments[$i + 1]).Complete))) {
            $text += $fragments[$i] + $fragments[$i + 1]
            continue
        }
        $clause
        if ($i -lt $fragments.Count) { $text = $fragments[$i + 1] }
    }
}

function Test-ContinuousPublicationPart([string]$Text, [hashtable[]]$Parts) {
    $reading = Read-PublicationClause $Text
    if (!$reading.Recognized) { return $false }

    $members = @($reading.Scopes | ForEach-Object Members)
    $versions = @($members | Where-Object Version)
    # Each member consumes at most one full version. A loose owner can keep
    # its own version but cannot consume the version of a neighboring member.
    if ($versions.Count -ne [regex]::Matches($Text, $completeVersion, 'IgnoreCase').Count) { return $false }

    # A predicate ending such as "available on NuGet.org" can be part of
    # "will not be available on NuGet.org". It has no independent subject.
    $independent = @($Parts[0]) + @($Parts[1..($Parts.Count - 1)] | Where-Object OwnsSubject)
    $states = @($independent | Where-Object Recognized | ForEach-Object Statuses | Where-Object { $_ -ne 'Unknown' })
    if ($states.Count -gt 1 -or ($states.Count -and $states[0] -notin $reading.Statuses)) { return $false }

    $position = 0
    $originalMembers = @(foreach ($part in $Parts) {
        $end = $position + $part.Text.Length
        $inPredicate = $reading.PredicateEnd -and $position -ge $reading.PredicateStart -and $end -le $reading.PredicateEnd
        $position = $end + 1
        # A name inside the recognized predicate can be a venue, not an owner.
        if ($inPredicate) { continue }
        $original = @($part.Scopes | ForEach-Object Members | Where-Object { $_.Package -or $_.Version })
        if (!$original.Count -and $reading.OpenReferences -and $part.LiteralMember) {
            $part.LiteralMember
        } else {
            $original
        }
    })
    if ($originalMembers.Count -gt $members.Count) { return $false }
    foreach ($member in $originalMembers) {
        $preserved = $members | Where-Object {
            (!$member.Package -or $_.Package -ceq $member.Package) -and
            (!$member.Version -or $_.Version -ceq $member.Version) -and
            (!$member.Unreadable -or $_.Unreadable)
        }
        if (!$preserved) { return $false }
    }
    return $true
}

function Resolve-PublicationCommas([string]$Sentence) {
    # Only commas inside a single qualifier (such as a calendar date) belong
    # to that qualifier. A comma between adjacent qualifiers may join members.
    $time = [string][char]30
    $timeComma = [string][char]31
    $text = [regex]::Replace($Sentence, $timeSpan, {
        param($span)
        if ($span.Groups['literalName'].Success) { return $span.Value }
        return $time
    }, 'IgnoreCase')

    # No member can occur inside a run of modifiers and punctuation. Keep one
    # candidate boundary for that gap when it contains any external comma.
    $text = [regex]::Replace($text, "[, ]*$time[, $time]*", {
        param($gap)
        if ($gap.Value.Contains(',')) { return " $timeComma " }
        return ' '
    }).Trim()
    if (!$text.Contains($timeComma)) { return $text }

    # Resolve marked commas within each fixed span. The clause and scope
    # readers only see the resulting punctuation and use it for attribution.
    $fragments = @($text -split "($labelSeparator|$clauseSeparator| */ *)")
    for ($i = 0; $i -lt $fragments.Count; $i += 2) {
        $parts = @($fragments[$i] -split " *$timeComma *")
        if ($parts.Count -eq 1) { continue }
        $parts = @($parts | ForEach-Object Trim | Where-Object { $_ -and $_ -notmatch '^[.!?]+$' })
        $readings = @(foreach ($part in $parts) {
            $reading = Read-PublicationClause $part
            $reading.Text = $part -replace '[.!?]+$', ''
            $reading.LiteralMember = Read-LiteralPublicationMember ($part -replace '[.!?]+$', '') -AllowLabel
            $reading
        })

        $groups = [Collections.Generic.List[string]]::new()
        for ($start = 0; $start -lt $parts.Count; $start = $end + 1) {
            for ($end = $parts.Count - 1; $end -gt $start; $end--) {
                $candidate = $parts[$start..$end] -join ' '
                if (Test-ContinuousPublicationPart $candidate $readings[$start..$end]) { break }
            }
            $groups.Add(($parts[$start..$end] -join ' '))
        }
        $fragments[$i] = $groups -join ', '
    }
    return (($fragments -join '') -replace ' +', ' ').Trim()
}

function Test-PrePublicationText([string[]]$Prose, [string]$Version) {
    if (Test-DevelopmentMarker $Prose) { return $true }

    foreach ($block in $Prose) {
        foreach ($sentence in ($block -split $sentenceSeparator)) {
            $subject = $null
            foreach ($clause in (Read-PublicationClauses $sentence)) {
                if (!$clause.OwnsSubject -and $subject) {
                    $clause.Scopes = $subject.Scopes
                    $clause.Cue = $clause.Cue -or $subject.Cue
                    $clause.Approval = $clause.Approval -or $subject.Approval
                }
                if (Test-PublicationClause $clause $Version) { return $true }
                $subject = $clause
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
            [string]$Api = '#nullable enable', [string]$FixtureVersion = '0.1.0', [switch]$Valid,
            [string]$FailureMessage) {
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
            } elseif ($FailureMessage -and $failure.Exception.Message -cne $FailureMessage) {
                throw "Unexpected release guard failure for input $Log $Root $Packed. Error: $failure"
            }
        }

        function Assert-PublicationFixture([string]$Statement, [switch]$Valid) {
            $purpose = $good.Replace('This changelog records user-facing changes.', $Statement)
            $bullet = '- ' + ($Statement -replace "`n", "`n  ")
            $logFailure = 'The first-release changelog needs finalized release notes.'
            $readmeFailure = 'Both READMEs must be free of pre-publication markers.'
            Assert-Fixture 'v0.1.0' $purpose $readme $readme -Valid:$Valid -FailureMessage $logFailure
            Assert-Fixture 'v0.1.0' "$good`n$bullet" $readme $readme -Valid:$Valid -FailureMessage $logFailure
            Assert-Fixture 'v0.1.0' $good "$readme`n`n$Statement" $readme -Valid:$Valid -FailureMessage $readmeFailure
            Assert-Fixture 'v0.1.0' $good $readme "$readme`n`n$Statement" -Valid:$Valid -FailureMessage $readmeFailure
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
                'Pending NuGet approval.'
                'Awaiting NuGet approval.'
                'Status: currently awaiting final NuGet.org approval.'
                'NuGet approval for HttpCooldown v0.1.0 is pending.'
                'NuGet.org approval status for KeelMatrix.HttpCooldown version v0.1.0: still deferred.'
                'NuGet approval for HttpCooldown v0.1.0 remains unclear.'
                'HttpCooldown v0.1.1 is pending NuGet approval for v0.1.0.'
                'Still awaiting NuGet approval for Other.Package v0.1.0 and HttpCooldown v0.1.0.'
                'Pending NuGet approval for HttpCooldown v0.1.0 and the unnamed provider.'
                'Publication of HttpCooldown versions 0.1.1/v0.1.0 is pending.'
                'Publication of HttpCooldown v0.1.0/ v0.1.1 is pending.'
                'Publication of HttpCooldown v0.1.1 /v0.1.0 is pending.'
                'Publication of 7Zip4PowerShell v0.1.0/HttpCooldown v0.1.0 is deferred.'
                'Publication of HttpCooldown v0.1.0/7Zip4PowerShell v0.1.0 is deferred.'
                'Publication of HttpCooldown v0.1.1/ the unnamed provider / HttpCooldown v0.1.0 is pending.'
                'Publication of HttpCooldown v0.1.0 / the unnamed provider / v0.1.1 is pending.'
                'HttpCooldown v0.1.0 is pending and 7Zip4PowerShell v0.1.0 is published.'
                'HttpCooldown v0.1.0 is pending or 7Zip4PowerShell v0.1.0 is published.'
                '7Zip4PowerShell v0.1.0 is published and HttpCooldown v0.1.0 is pending.'
                'NuGet approval for HttpCooldown v0.1.0 is pending and Other.Package v0.1.0 is published.'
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
                'HttpCooldown: Requests are pending.'
                'HttpCooldown: Requests are deferred until the provider cooldown ends.'
                'HttpCooldown status: requests remain temporarily deferred.'
                'KeelMatrix.HttpCooldown v0.1.0: requests are still pending.'
                'Requests are pending.'
                'NuGet approval for Other.Package v0.1.0 is pending.'
                'NuGet approval for HttpCooldown v0.1.1 is still pending.'
                'Other.Package v0.1.1 is pending NuGet approval for v0.1.0.'
                'NuGet approval for HttpCooldown v0.1.0 is complete.'
                'Awaiting NuGet approval for 7Zip4PowerShell v0.1.0/v0.1.1.'
                'Publication of HttpCooldown v0.1.1/7Zip4PowerShell v0.1.2/v0.1.0 is deferred.'
                'Publication of HttpCooldown v0.1.0.1/v0.1.0-preview.1/v0.1.0+build.1 is pending.'
                'Other.Package v0.1.0 is pending and HttpCooldown v0.1.0 is published.'
                'HttpCooldown v0.1.0 is published and Other.Package v0.1.0 is pending.'
                'HttpCooldown v0.1.0 is published and NuGet approval for Other.Package v0.1.0 is pending.'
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

        # Each row states whether the same rendered assertion can reach version output.
        $clauseCases = [ordered]@{
            'Status: pending for HttpCooldown v0.1.0.' = $false
            'Status: pending for HttpCooldown v0.1.1.' = $true
            'NuGet approval is pending for HttpCooldown v0.1.0.' = $false
            'NuGet approval is pending for HttpCooldown v0.1.1.' = $true
            'NuGet approval is pending for Other.Package v0.1.0.' = $true
            'NuGet approval: pending for HttpCooldown v0.1.0.' = $false
            'NuGet approval: pending for HttpCooldown v0.1.1.' = $true
            'NuGet approval for HttpCooldown v0.1.0 is pending for Other.Package v0.1.0.' = $false
            'NuGet approval for Other.Package v0.1.0 is pending for HttpCooldown v0.1.0.' = $false
            'NuGet approval for HttpCooldown v0.1.1: pending for HttpCooldown v0.1.0.' = $false
            'NuGet approval for HttpCooldown v0.1.0: pending for HttpCooldown v0.1.1.' = $false
            'NuGet approval for HttpCooldown v0.1.1: pending for HttpCooldown v0.1.1.' = $true
            'NuGet approval for HttpCooldown v0.1.0: approved for Other.Package v0.1.0.' = $false
            'NuGet approval for Other.Package v0.1.0: approved for HttpCooldown v0.1.0.' = $false
            'NuGet approval for HttpCooldown: approved for HttpCooldown v0.1.0.' = $true
            'Status: deferred for Other.Package v0.1.0 and HttpCooldown v0.1.0.' = $false
            'Status: deferred for Other.Package v0.1.1 and v0.1.0.' = $true
            'Status: deferred for Other.Package v0.1.1, the unnamed provider, and v0.1.0.' = $false
            'Status: deferred for Other.Package v0.1.1, the unnamed provider, and v0.1.2.' = $true
            'Status: deferred for HttpCooldown v0.1.0.1/v0.1.0-preview.1/v0.1.0+build.1.' = $true
            'Note: planned for release to NuGet for HttpCooldown v0.1.0.' = $false
            'Note: planned for release to NuGet for Other.Package v0.1.0.' = $true
            'Other.Package v0.1.0 is published but status remains deferred for HttpCooldown v0.1.0.' = $false
            'Other.Package v0.1.0 is published **and** Status: deferred for HttpCooldown v0.1.0.' = $false
            'NuGet approval for HttpCooldown v0.1.0 is approved but remains deferred for HttpCooldown v0.1.1.' = $true
            'NuGet approval for HttpCooldown v0.1.0 is approved but remains deferred for Other.Package v0.1.0.' = $true
            'NuGet approval for HttpCooldown v0.1.0 is approved but remains deferred for HttpCooldown v0.1.0.' = $false
            'NuGet approval for HttpCooldown v0.1.0 is approved but remains deferred for publication.' = $false
            'NuGet approval for Other.Package v0.1.0 is approved but remains deferred for publication.' = $true
            'Other.Package v0.1.0 is published but status remains deferred.' = $true
            '7Zip4PowerShell: Awaiting NuGet approval.' = $true
            'Other.Package: Awaiting NuGet approval.' = $true
            'Package Polly: Awaiting NuGet approval.' = $true
            'HttpCooldown: Awaiting NuGet approval.' = $false
            'HttpCooldown: Requests remain temporarily deferred.' = $true
            'Note: HttpCooldown v0.1.0: still pending requests wait for a slot.' = $true
            'HttpCooldown v0.1.0: Requests are published by the example app and retries are pending.' = $true
            'Pending NuGet approval: HttpCooldown v0.1.0.' = $false
            'Pending NuGet approval: HttpCooldown v0.1.1.' = $true
            'Pending NuGet approval: 7Zip4PowerShell v0.1.0.' = $true
            'Note: Awaiting NuGet approval.' = $false
            'Update: NuGet approval for version v0.1.0 is pending.' = $false
            'Update: NuGet approval for version v0.1.1 is pending.' = $true
            'Note: Pending NuGet approval: version v0.1.0.' = $false
            'Update: version v0.1.0: Awaiting NuGet approval.' = $false
            'Update: version v0.1.0: NuGet approval for Other.Package is pending.' = $true
            'NuGet approval for Other.Package: version v0.1.0 is pending.' = $true
            'NuGet approval for HttpCooldown: version v0.1.0 is pending.' = $false
            'HttpCooldown v0.1.0: Status is unclear.' = $false
            'HttpCooldown v0.1.0: the status remains under discussion.' = $false
            'HttpCooldown v0.1.1: Status is unclear.' = $true
            'Other.Package v0.1.0: Status is unclear.' = $true
            'Note: HttpCooldown v0.1.0: requests remain temporarily deferred.' = $true
            'Note: As of December 14, 2026, Awaiting NuGet approval.' = $false
            'Pending NuGet approval: Other.Package v0.1.0, HttpCooldown v0.1.0.' = $false
            'Pending NuGet approval: Other.Package v0.1.0, v0.1.1.' = $true
            'Pending NuGet approval: Other.Package v0.1.1, the unnamed provider, version v0.1.0.' = $false
            'Publication of Other.Package v0.1.1 and the unnamed provider: version v0.1.0 is published.' = $false
            'Publication of HttpCooldown v0.1.0 is pending, 7Zip4PowerShell v0.1.0 is published.' = $false
            '7Zip4PowerShell v0.1.0 is published, Publication of HttpCooldown v0.1.0 is pending.' = $false
            'Publication of HttpCooldown v0.1.0 is live, 7Zip4PowerShell v0.1.0 is pending.' = $true
            'Publication of 7Zip4PowerShell v0.1.0 is pending, HttpCooldown v0.1.0 is published.' = $true
            'Awaiting NuGet approval for Other.Package v0.1.0, HttpCooldown v0.1.0 is published.' = $true
            'Awaiting NuGet approval for HttpCooldown v0.1.0, Other.Package v0.1.0 is published.' = $false
            'Publication for HttpCooldown v0.1.0 is live but remains deferred.' = $false
            'Publication for HttpCooldown v0.1.0 is deferred but is live.' = $false
            'HttpCooldown v0.1.0 is published, and its status remains unclear.' = $false
            'HttpCooldown v0.1.0 is published but the requests are pending.' = $true
            'Other.Package v0.1.0 is published but remains deferred.' = $true
            'HttpCooldown v0.1.0 is published but Other.Package v0.1.0 remains deferred.' = $true
            'Publication of HttpCooldown v0.1.0 is live. Requests remain deferred.' = $true
            'NuGet approval for HttpCooldown v0.1.0 is approved.' = $true
            'NuGet approval for HttpCooldown v0.1.0 has been granted.' = $true
            'NuGet approval has been granted: HttpCooldown v0.1.0.' = $true
            'HttpCooldown v0.1.0: NuGet approval is approved.' = $true
            'NuGet approval for HttpCooldown v0.1.0 has not yet been granted.' = $false
            'NuGet approval for Other.Package v0.1.0 has not yet been granted.' = $true
            'NuGet approval for HttpCooldown v0.1.0 is approved but remains pending.' = $false
            'NuGet approval for HttpCooldown v0.1.0 is pending but has been granted.' = $false
            'NuGet approval for HttpCooldown v0.1.0: Other.Package v0.1.0 is approved.' = $false
            'NuGet approval for Other.Package v0.1.0: HttpCooldown v0.1.0 is approved.' = $false
        }
        foreach ($case in $clauseCases.GetEnumerator()) {
            Assert-PublicationFixture $case.Key -Valid:$case.Value
        }

        # The same status and references must give the same result with or without time.
        $timedReferences = [ordered]@{
            'Other.Package v0.1.0 is published but status remains deferred for HttpCooldown v0.1.0{0}.' = $false
            'HttpCooldown v0.1.0 is published but status remains deferred for Other.Package v0.1.0{0}.' = $true
            'NuGet approval is pending for HttpCooldown v0.1.1{0}.' = $true
            'NuGet approval is pending for Other.Package v0.1.0{0}.' = $true
            'NuGet approval is pending for HttpCooldown v0.1.0-preview.1{0}.' = $true
            'Status: pending{0} for HttpCooldown v0.1.0.' = $false
            'NuGet approval: pending{0} for HttpCooldown v0.1.1.' = $true
            'NuGet approval: pending{0} for Other.Package v0.1.0.' = $true
            'NuGet approval: pending{0} for HttpCooldown v0.1.0+build.1.' = $true
            'Status: deferred{0} of KeelMatrix.HttpCooldown version v0.1.0.' = $false
            'Status: deferred for Other.Package v0.1.0 or HttpCooldown v0.1.0{0}.' = $false
            'Status: deferred for Other.Package v0.1.0 or v0.1.0{0}.' = $true
        }
        foreach ($case in $timedReferences.GetEnumerator()) {
            foreach ($time in @('', ' until Tuesday', ' on Tuesday', ' at noon', ' as of Tuesday')) {
                Assert-PublicationFixture ($case.Key -f $time) -Valid:$case.Value
            }
        }

        # Check the adjoining grammar boundaries with paired sentence variants.
        $timeBoundaries = @(
            @{ Statement = 'Status: deferred for Other.Package v0.1.0 or HttpCooldown v0.1.0{0}.'; Time = ' until approval'; Valid = $false }
            @{ Statement = 'Status: deferred for HttpCooldown v0.1.0{0}/Other.Package v0.1.1.'; Time = ' until Tuesday'; Valid = $false }
            @{ Statement = 'Status: deferred for Other.Package v0.1.1{0}, the unnamed provider, and HttpCooldown v0.1.0.'; Time = ' on Tuesday'; Valid = $false }
            @{ Statement = 'Status: deferred for HttpCooldown v0.1.0{0}, the unnamed provider, and Other.Package v0.1.1.'; Time = ' as of Monday, December 14, 2026'; Valid = $false }
            @{ Statement = 'Status: deferred for HttpCooldown v0.1.1{0}/v0.1.0.'; Time = ' until Tuesday'; Valid = $false }
            @{ Statement = 'Status: deferred for HttpCooldown v0.1.0.1{0}/v0.1.0+build.1.'; Time = ' on Tuesday'; Valid = $true }
            @{ Statement = 'Status: deferred for Other.Package v0.1.1, {0}v0.1.0.'; Time = 'as of Tuesday, '; Valid = $true }
            @{ Statement = 'Status: deferred for {0}HttpCooldown v0.1.0.'; Time = 'as of Tuesday, '; Valid = $false }
            @{ Statement = 'HttpCooldown v0.1.0{0} - pending NuGet approval.'; Time = ' as of Tuesday'; Valid = $false }
            @{ Statement = 'NuGet approval is granted for HttpCooldown v0.1.0, while approval remains pending for HttpCooldown v0.1.1{0}.'; Time = ' until Tuesday'; Valid = $true }
            @{ Statement = 'Other.Package v0.1.0 is published, while status remains deferred{0} for HttpCooldown v0.1.0.'; Time = ' as of Monday, December 14, 2026'; Valid = $false }
            @{ Statement = 'Status: deferred for HttpCooldown v0.1.0{0} but Other.Package v0.1.0 is published.'; Time = ' at noon'; Valid = $false }
            @{ Statement = 'NuGet approval for Other.Package v0.1.0{0}: approved for HttpCooldown v0.1.0.'; Time = ' as of Tuesday'; Valid = $false }
            @{ Statement = 'HttpCooldown v0.1.0 is published, but remains deferred{0}.'; Time = ' until Tuesday'; Valid = $false }
            @{ Statement = 'Other.Package v0.1.0 is published but remains deferred{0}.'; Time = ' until Tuesday'; Valid = $true }
            @{ Statement = 'NuGet approval: granted{0} for HttpCooldown v0.1.0.'; Time = ' on 2026-01-01'; Valid = $true }
            @{ Statement = 'Publication of HttpCooldown v0.1.0{0} is deferred.'; Time = ' on Tuesday'; Valid = $false }
            @{ Statement = 'NuGet approval: {0}granted for HttpCooldown v0.1.0.'; Time = 'as of Monday, December 14, 2026, '; Valid = $true }
            @{ Statement = 'HttpCooldown v0.1.0: pending requests wait for a slot{0}.'; Time = ' until Tuesday'; Valid = $true }
            @{ Statement = 'HttpCooldown v0.1.0: retries pending{0} will wait for a slot.'; Time = ' on Tuesday afternoons'; Valid = $true }
        )
        foreach ($case in $timeBoundaries) {
            Assert-PublicationFixture ($case.Statement -f '') -Valid:$case.Valid
            Assert-PublicationFixture ($case.Statement -f $case.Time) -Valid:$case.Valid
        }

        # The qualifier's commas must neither open a clause nor hide a real boundary.
        $modifierCommas = @('', ', as of Tuesday,', ', at noon,', ', as of Tuesday', ' at noon,',
            ', as of Monday, December 14, 2026,')
        foreach ($reference in @('HttpCooldown v0.1.0', 'HttpCooldown v0.1.1', 'Other.Package v0.1.0')) {
            $outsideRelease = $reference -cne 'HttpCooldown v0.1.0'
            foreach ($time in $modifierCommas) {
                Assert-PublicationFixture "NuGet approval$time is pending for $reference." -Valid:$outsideRelease
                Assert-PublicationFixture "NuGet approval is pending$time for $reference." -Valid:$outsideRelease
            }
            foreach ($gap in @('', ' ')) {
                foreach ($prefix in @('', 'as of Tuesday, ')) {
                    $pending = "${prefix}status remains deferred for $reference"
                    $published = 'Other.Package v0.1.0 is published'
                    Assert-PublicationFixture "$published;${gap}$pending." -Valid:$outsideRelease
                    Assert-PublicationFixture "$pending;${gap}$published." -Valid:$outsideRelease
                }
            }
        }

        $qualifiedClauses = [ordered]@{
            'NuGet approval{0} remains unclear for HttpCooldown v0.1.0.' = $false
            'NuGet approval for HttpCooldown v0.1.1: approved{0} for HttpCooldown v0.1.0.' = $false
            'NuGet approval is granted{0} for HttpCooldown v0.1.0.' = $true
            'HttpCooldown v0.1.0: Requests{0} remain deferred.' = $true
            'Publication of Other.Package v0.1.0, {1}HttpCooldown v0.1.0 is pending.' = $false
            'Publication of Other.Package v0.1.1, {1}v0.1.0 is pending.' = $true
            'Publication of HttpCooldown v0.1.1, {1}v0.1.0 is pending.' = $false
            'Publication of HttpCooldown v0.1.0, {1}the unnamed provider, and Other.Package v0.1.1 is published.' = $false
            'Status: deferred for Other.Package v0.1.1/{1}v0.1.0.' = $true
            'Status: deferred for HttpCooldown v0.1.1/{1}v0.1.0.' = $false
            'HttpCooldown v0.1.0 is published, {1}remains deferred.' = $false
            'Other.Package v0.1.0 is published, {1}remains deferred.' = $true
            'HttpCooldown v0.1.0 is published, {1}remains deferred for KeelMatrix.Other v0.1.0.' = $true
            'Other.Package v0.1.0 is published, {1}remains deferred for HttpCooldown v0.1.0.' = $false
            'Other.Package v0.1.0 is published, {1}HttpCooldown v0.1.0 remains deferred.' = $false
            'HttpCooldown v0.1.0 remains deferred, {1}Other.Package v0.1.0 is published.' = $false
            'HttpCooldown v0.1.0 is published, {1}Other.Package v0.1.0 remains deferred.' = $true
            'HttpCooldown v0.1.0 is published, {1}but remains deferred.' = $false
            'Other.Package v0.1.0 is published, {1}but remains deferred.' = $true
            'Other.Package v0.1.0 is published;{1}remains deferred for HttpCooldown v0.1.0.' = $false
            'Other.Package v0.1.0 is published;{1}remains deferred.' = $true
        }
        foreach ($case in $qualifiedClauses.GetEnumerator()) {
            Assert-PublicationFixture ($case.Key -f '', '') -Valid:$case.Value
            Assert-PublicationFixture ($case.Key -f ', as of Monday, December 14, 2026,', 'at noon, ') -Valid:$case.Value
        }

        # A time modifier must preserve both status and the exact reference at each position.
        $timedAssertions = @(
            @{ Text = 'NuGet approval{0} is pending for {1}.'; Pending = $true }
            @{ Text = 'NuGet approval is pending{0} for {1}.'; Pending = $true }
            @{ Text = 'Status: deferred{0} of {1}.'; Pending = $true }
            @{ Text = '{1} has{0} been deferred.'; Pending = $true }
            @{ Text = '{1} has been{0} deferred.'; Pending = $true }
            @{ Text = '{1} is{0} pending publication.'; Pending = $true }
            @{ Text = '{1} will{0} not be available on NuGet.org.'; Pending = $true }
            @{ Text = '{1} will not{0} be available on NuGet.org.'; Pending = $true }
            @{ Text = '{1} will not be{0} available on NuGet.org.'; Pending = $true }
            @{ Text = '{1} will not be available{0} on NuGet.org.'; Pending = $true }
            @{ Text = 'NuGet approval for {1} has{0} been granted.'; Pending = $false }
            @{ Text = 'NuGet approval is granted{0} for {1}.'; Pending = $false }
            @{ Text = '{1} is available{0} on NuGet.org.'; Pending = $false }
        )
        $modifiers = @('')
        foreach ($word in @('currently', 'presently', 'today', 'at noon', 'as of Tuesday')) {
            $modifiers += " $word", ", $word,"
        }
        foreach ($case in $timedAssertions) {
            foreach ($reference in @('HttpCooldown v0.1.0', 'HttpCooldown v0.1.1', 'KeelMatrix.HttpCooldown version 0.1.1', 'Other.Package v0.1.0')) {
                $valid = !$case.Pending -or $reference -cne 'HttpCooldown v0.1.0'
                foreach ($modifier in $modifiers) {
                    Assert-PublicationFixture ($case.Text -f $modifier, $reference) -Valid:$valid
                }
            }
        }

        $combinedCases = [ordered]@{
            'NuGet approval is pending{0} for Package Today v0.1.0.' = $true
            'NuGet approval is pending{0} for Other.Today v0.1.0.' = $true
            'NuGet approval is pending{0} for the unnamed provider and Other.Package v0.1.0.' = $true
            'NuGet approval is pending{0} for the unnamed provider and HttpCooldown v0.1.1.' = $true
            'NuGet approval is pending{0} for the unnamed provider and HttpCooldown v0.1.0.' = $false
            'NuGet approval is pending{0} for the unnamed provider, Other.Package v0.1.1, and v0.1.0.' = $true
            'NuGet approval is pending{0} for the unnamed provider, HttpCooldown v0.1.1, and v0.1.0.' = $false
            'NuGet approval is pending for Other.Package v0.1.0, {1}HttpCooldown v0.1.0 is published.' = $true
            'NuGet approval is pending for HttpCooldown v0.1.0, {1}Other.Package v0.1.0 is published.' = $false
            'NuGet approval for KeelMatrix.HttpCooldown version 0.1.0{0} is pending.' = $false
            'HttpCooldown v0.1.0 will not be available on{0} NuGet.org.' = $false
            'NuGet approval for HttpCooldown v0.1.0: approved{0} for Other.Package v0.1.0.' = $false
            'NuGet approval for Other.Package v0.1.0: approved{0} for HttpCooldown v0.1.0.' = $false
            'NuGet approval for HttpCooldown v0.1.0: approved{0} for v0.1.0.' = $true
            'NuGet approval is pending{0} for HttpCooldown v0.1.0.1 or 0.1.0+build.1.' = $true
            'Other.Package v0.1.0 is published but status remains deferred{0} for HttpCooldown v0.1.0.' = $false
            'HttpCooldown v0.1.0 is published but status remains deferred{0} for Other.Package v0.1.0.' = $true
            'HttpCooldown v0.1.0 is published;status remains deferred{0} for Other.Package v0.1.0.' = $true
            'Other.Package v0.1.0 is published; status remains deferred{0} for HttpCooldown v0.1.0.' = $false
            'Publication is pending for Other.Package v0.1.0, {1}v0.1.0.' = $true
            'Publication is pending for HttpCooldown v0.1.1, {1}v0.1.0.' = $false
            'Publication of HttpCooldown v0.1.0, {1}the unnamed provider, or Other.Package v0.1.0 is published.' = $false
            'HttpCooldown v0.1.0 is published, {1}Other.Package v0.1.0 remains deferred.' = $true
            'HttpCooldown v0.1.0 is published, {1}remains deferred.' = $false
            'HttpCooldown v0.1.0. {1}Requests are pending.' = $true
            'HttpCooldown v0.1.0: Requests{0} are pending.' = $true
            'NuGet **approval**{0} is pend&#105;ng for [HttpCooldown v0.1.0](https://example.invalid/package).' = $false
            'HttpCooldown v0.1.0 has{0}<br />been deferred.' = $false
            'NuGet approval{0} is pending{0} for Other.Package v0.1.0.' = $true
            'HttpCooldown v0.1.0 has{0} been{0} deferred.' = $false
        }
        foreach ($case in $combinedCases.GetEnumerator()) {
            foreach ($time in @('', 'currently', 'as of Monday, December 14, 2026')) {
                $inline = if ($time) { ", $time," } else { '' }
                $prefix = if ($time) { "$time, " } else { '' }
                Assert-PublicationFixture ($case.Key -f $inline, $prefix) -Valid:$case.Value
            }
        }

        $bareVersionCases = [ordered]@{
            '{0}0.1.0 is pending publication.' = $false
            '{0}version 0.1.0 is pending publication.' = $false
            'Other.Package v0.1.0 is published;{0}v0.1.0 is pending publication.' = $false
            'NuGet approval is pending for HttpCooldown v0.1.1 and {0}v0.1.0.' = $false
            'NuGet approval is pending for HttpCooldown v0.1.1, {0}version 0.1.0.' = $false
            'NuGet approval is pending for HttpCooldown v0.1.1 and versions {0}v0.1.0.' = $false
            'NuGet approval is pending for HttpCooldown v0.1.1/{0}v0.1.0.' = $false
            'NuGet approval is pending for HttpCooldown v0.1.1/version {0}0.1.0.' = $false
            'NuGet approval is pending for HttpCooldown v0.1.1, the unnamed provider, and {0}v0.1.0.' = $false
            'NuGet approval is granted for the unnamed provider and {0}v0.1.0.' = $false
            '{0}versions 0.1.1 is pending publication.' = $true
            'NuGet approval is pending for HttpCooldown v0.1.1 and {0}v0.1.0-preview.1.' = $true
            'NuGet approval is pending for Other.Package v0.1.1, {0}versions v0.1.0.' = $true
            'NuGet approval is pending for Other.Package v0.1.1 and versions {0}v0.1.0.' = $true
            'NuGet approval is pending for Package Today v0.1.1/{0}v0.1.0.' = $true
            'NuGet approval is granted for the unnamed provider and {0}v0.1.1.' = $true
            'NuGet approval is granted for {0}v0.1.0.' = $true
        }
        foreach ($case in $bareVersionCases.GetEnumerator()) {
            foreach ($modifier in @('', 'currently ', 'currently, ', 'presently ', 'presently, ',
                    'today ', 'today, ', 'at noon ', 'at noon, ')) {
                Assert-PublicationFixture ($case.Key -f $modifier) -Valid:$case.Value
            }
        }
        foreach ($name in @('Currently', 'Presently', 'Today')) {
            Assert-PublicationFixture "NuGet approval is pending for Package $name v0.1.0." -Valid
            Assert-PublicationFixture "NuGet approval is pending for v0.1.0 of Package $name." -Valid
        }

        # Owner resolution must preserve the whole version and explicit IDs.
        $referenceCases = [ordered]@{
            '{0}Package KeelMatrix.HttpCooldown v0.1.0' = $false
            '{0}v0.1.0 of HttpCooldown' = $false
            '{0}v0.1.0' = $false
            'HttpCooldown v0.1.1 and {0}v0.1.0' = $false
            'HttpCooldown v0.1.1 and {0}v0.1.0 of the package' = $false
            'HttpCooldown v0.1.1 and {0}v0.1.0 of the package to be confirmed' = $false
            'HttpCooldown v0.1.1 and package to be confirmed{1}v0.1.0' = $false
        }
        foreach ($id in @('Release', 'Package', 'Today')) {
            $referenceCases["Package $id{1}v0.1.0"] = $true
            $referenceCases["{0}v0.1.0 of Package $id"] = $true
        }
        foreach ($case in $referenceCases.GetEnumerator()) {
            foreach ($time in @('', 'presently', 'at noon')) {
                $prefix = if ($time) { "$time " } else { '' }
                $inline = if ($time) { ", $time, " } else { ' ' }
                $reference = $case.Key -f $prefix, $inline
                Assert-PublicationFixture "NuGet approval is pending for $reference." -Valid:$case.Value
            }
        }
        foreach ($separator in @(' and ', ', ', '/')) {
            foreach ($owner in @('the package to be confirmed', 'Package Release')) {
                foreach ($time in @('', 'presently, ', 'as of Tuesday, ')) {
                    $first = 'NuGet approval is pending for Other.Package v0.1.1'
                    Assert-PublicationFixture "$first${separator}${time}v0.1.0 of $owner." -Valid:($owner -ceq 'Package Release')
                }
            }
        }
        foreach ($owner in @('the package', 'Package HttpCooldown')) {
            foreach ($number in @('0.1.0', '0.1.1', '0.1.0-preview.1', '0.1.0+build.1', '0.1.0.1')) {
                foreach ($time in @('', 'presently ', 'as of Tuesday, ')) {
                    $reference = "$($time)v$number of $owner"
                    Assert-PublicationFixture "NuGet approval is pending for HttpCooldown v0.1.1 and $reference." -Valid:($number -cne '0.1.0')
                }
            }
        }
        # The same complete owner must survive articles, labels and time modifiers.
        foreach ($id in @('Acme.CooldownTools', 'Acme-CooldownTools', 'HttpCooldown')) {
            foreach ($article in @('', 'the ')) {
                foreach ($introducer in @('', 'Package ')) {
                    foreach ($time in @('', 'presently ')) {
                        $owner = $article + $introducer + $id
                        $valid = $id -ne 'HttpCooldown'
                        Assert-PublicationFixture "NuGet approval is pending for v0.1.0 of $time$owner." -Valid:$valid
                        Assert-PublicationFixture "NuGet approval is pending for $time$owner v0.1.0." -Valid:$valid
                    }
                }
            }
        }

        # A time qualifier must leave the membership and ownership of a comma list intact.
        $commaCases = @(
            @{ Left = 'Package HttpCooldown v0.1.0'; Right = 'v0.1.1'; Valid = $false }
            @{ Left = 'v0.1.0 of HttpCooldown'; Right = 'v0.1.1'; Valid = $false }
            @{ Left = 'Package KeelMatrix.HttpCooldown v0.1.1'; Right = 'v0.1.0'; Valid = $false }
            @{ Left = 'v0.1.1 of HttpCooldown'; Right = 'v0.1.0'; Valid = $false }
            @{ Left = 'the package to be confirmed v0.1.0'; Right = 'v0.1.1'; Valid = $false }
            @{ Left = 'v0.1.0 of the package to be confirmed'; Right = 'v0.1.1'; Valid = $false }
            @{ Left = 'the package to be confirmed v0.1.1'; Right = 'v0.1.0'; Valid = $false }
            @{ Left = 'v0.1.1 of the package to be confirmed'; Right = 'v0.1.0'; Valid = $false }
            @{ Left = 'HttpCooldown v0.1.0'; Right = 'the unnamed provider'; Valid = $false }
            @{ Left = 'v0.1.0 of HttpCooldown'; Right = 'v0.1.1 of the package to be confirmed'; Valid = $false }
            @{ Left = 'Package Status v0.1.0'; Right = 'v0.1.1'; Valid = $true }
            @{ Left = 'v0.1.0 of Package Acme.Other'; Right = 'v0.1.1'; Valid = $true }
            @{ Left = 'Package Status v0.1.1'; Right = 'v0.1.0'; Valid = $true }
            @{ Left = 'v0.1.1 of Acme.Other'; Right = 'v0.1.0'; Valid = $true }
            @{ Left = 'Package Status v0.1.0'; Right = 'HttpCooldown v0.1.1'; Valid = $true }
            @{ Left = 'v0.1.1 of HttpCooldown'; Right = 'v0.1.0 of Package Status'; Valid = $true }
            @{ Left = 'Acme.Other v0.1.1'; Right = 'Package HttpCooldown v0.1.0'; Valid = $false }
            @{ Left = 'v0.1.4 of Package Status'; Right = 'the Package KeelMatrix.HttpCooldown v0.1.0'; Valid = $false }
            @{ Left = 'Package Status v0.1.0'; Right = 'v0.1.3 of HttpCooldown'; Valid = $true }
            @{ Left = 'HttpCooldown v0.1.3'; Right = 'v0.1.0 of the Acme.CooldownTools'; Valid = $true }
            @{ Left = 'v0.1.0 of HttpCooldown'; Right = 'v0.1.1 of Acme.Other'; Valid = $false }
            @{ Left = 'HttpCooldown v0.1.0'; Right = 'v0.1.1 and v0.1.2'; Valid = $false }
            @{ Left = 'Package Status v0.1.1'; Right = 'Package Status v0.1.0'; Valid = $true }
            @{ Left = 'v0.1.1 of the package to be confirmed'; Right = 'Package Release, v0.1.0'; Valid = $true }
            @{ Left = 'v0.1.1 of the package to be confirmed, Package HttpCooldown'; Right = 'v0.1.0'; Valid = $false }
            @{ Left = 'HttpCooldown v0.1.0.1'; Right = 'v0.1.0-preview.1'; Valid = $true }
            @{ Left = 'v0.1.0+build.1 of HttpCooldown'; Right = 'v0.1.0.1'; Valid = $true }
            @{ Left = 'the package to be confirmed v0.1.0-preview.1'; Right = 'v0.1.0+build.1'; Valid = $true }
        )
        foreach ($case in $commaCases) {
            foreach ($separator in @(', ', ', presently ', ' presently, ', ', at noon ', ' at noon, ',
                    ', as of Monday, December 14, 2026, ', ' at noon, presently ',
                    ' as of Monday, December 14, on Tuesday, December 15, 2026, ')) {
                Assert-PublicationFixture "NuGet approval is pending for $($case.Left)$separator$($case.Right)." -Valid:$case.Valid
            }
        }

        foreach ($separator in @(', ', ' at noon, ', ', presently ', ' at noon, presently ')) {
            $published = 'Package Status v0.1.0 is published'
            $pending = 'NuGet approval is pending for HttpCooldown v0.1.0'
            Assert-PublicationFixture "$published$separator$pending."
            Assert-PublicationFixture "$pending$separator$published."
            $published = 'HttpCooldown v0.1.0 is published'
            $pending = 'NuGet approval is pending for Package Status v0.1.0'
            Assert-PublicationFixture "$published$separator$pending." -Valid
            Assert-PublicationFixture "$pending$separator$published." -Valid
        }

        foreach ($id in @('Release', 'Publication', 'Package', 'Today', 'Status', 'HttpCooldown')) {
            foreach ($caption in @('', ' status')) {
                foreach ($time in @('', ' at noon')) {
                    $reference = "v0.1.0 of Package $id$time$caption"
                    $valid = $id -ne 'HttpCooldown'
                    Assert-PublicationFixture "${reference}: NuGet approval is pending." -Valid:$valid
                    Assert-PublicationFixture "NuGet approval is pending: $reference." -Valid:$valid
                    Assert-PublicationFixture "HttpCooldown v0.1.1 and ${reference}: NuGet approval is pending." -Valid:$valid
                }
            }
        }

        foreach ($number in @('0.1.0', '0.1.1', '0.1.0.1', '0.1.0-preview.1', '0.1.0+build.1')) {
            foreach ($time in @('', 'presently, ')) {
                $reference = "v$number of $time"
                $valid = $number -ne '0.1.0'
                Assert-PublicationFixture "NuGet approval is pending for ${reference}the package." -Valid:$valid
                Assert-PublicationFixture "NuGet approval is pending for Other.Package v0.1.1/${reference}the package to be confirmed." -Valid:$valid
                Assert-PublicationFixture "Publication status for ${reference}the HttpCooldown: pending." -Valid:$valid
            }
        }
        Assert-PublicationFixture 'v0.1.0 of Package Release publication status: pending.' -Valid
        Assert-PublicationFixture 'v0.1.0 of Package Package release status: pending.' -Valid
        Assert-PublicationFixture 'Publication of HttpCooldown v0.1.1, v0.1.0 of the Acme-CooldownTools status: pending.' -Valid
        Assert-PublicationFixture 'Publication status for v0.1.0 of Package Publication: pending.' -Valid
        Assert-PublicationFixture 'Package publication status: pending.'
        Assert-PublicationFixture 'NuGet approval is pending: v0.1.0 of the package to be confirmed status.'
        Assert-PublicationFixture 'NuGet approval is pending: v0.1.0 of the Package Status.' -Valid
        Assert-PublicationFixture 'NuGet approval is pending: v0.1.0 of Package Release and HttpCooldown v0.1.0.'

        Assert-PublicationFixture 'NuGet approval is pending for Package Package today v0.1.0.' -Valid
        Assert-PublicationFixture 'NuGet approval is pending for v0.1.0 of the package, while approval is granted for HttpCooldown v0.1.0.'
        Assert-PublicationFixture 'NuGet approval is granted for HttpCooldown v0.1.0, while approval is pending for v0.1.0 of Package Release.' -Valid
        Assert-PublicationFixture 'Publication of 7Zip4PowerShell v0.1.1 and Other.Package v0.1.1: v0.1.0 of the package is pending.'
        Assert-PublicationFixture 'NuGet approval is presently granted for HttpCooldown v0.1.0.' -Valid
        Assert-PublicationFixture 'HttpCooldown v0.1.0: Requests are pending.' -Valid

        foreach ($separator in @(' while ', ', while ', ' whereas ', ', whereas ', ' but ', ', but ')) {
            Assert-PublicationFixture "Other.Package v0.1.0 is published$($separator)Publication for HttpCooldown v0.1.0 is pending."
            Assert-PublicationFixture "Publication for HttpCooldown v0.1.0 is pending$($separator)Other.Package v0.1.0 is published."
            Assert-PublicationFixture "HttpCooldown v0.1.0 is published$($separator)Publication for Other.Package v0.1.0 is pending." -Valid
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
    throw 'Move accepted API entries to PublicAPI.Shipped.txt and leave only #nullable enable in PublicAPI.Unshipped.txt.'
}
$Version
