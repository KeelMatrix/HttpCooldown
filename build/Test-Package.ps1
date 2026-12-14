param(
    [Parameter(Mandatory)][string]$Directory,
    [Parameter(Mandatory)][hashtable]$Metadata,
    [Parameter(Mandatory)][string]$Commit,
    [switch]$PreIcon
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Reflection.Metadata
$packageId = $Metadata.PackageId
$stem = "$packageId.$($Metadata.PackageVersion)"
$assetPath = "lib/$($Metadata.TargetFramework)/$packageId"
$projectDirectory = Join-Path $PSScriptRoot "../src/$packageId"

function Read-Entry($Archive, [string]$Name) {
    $stream = $Archive.GetEntry($Name).Open()
    $reader = [IO.StreamReader]::new($stream)
    try { $reader.ReadToEnd() } finally { $reader.Dispose() }
}

function Get-EntryHash($Archive, [string]$Name) {
    $stream = $Archive.GetEntry($Name).Open()
    try { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)) }
    finally { $stream.Dispose() }
}

function Assert-Entries($Archive, [string[]]$Files) {
    $names = @($Archive.Entries | ForEach-Object FullName)
    $core = @($names | Where-Object { $_ -cmatch '^package/services/metadata/core-properties/(?:nuget|[a-f0-9]+)\.psmdcp$' })
    if ($core.Count -ne 1) { throw 'Expected one archive core-properties entry.' }
    $expected = $Files + $core + @('_rels/.rels', '[Content_Types].xml', "$packageId.nuspec")
    if ($names.Count -ne $expected.Count) { throw "Unexpected archive entries: $($names -join ', ')" }
    foreach ($name in $expected) {
        if (@($names | Where-Object { $_ -ceq $name }).Count -ne 1) {
            throw "Missing or duplicate package entry $name."
        }
    }
    Write-Host ($names -join ', ')
}

$nupkg = Join-Path $Directory "$stem.nupkg"
$snupkg = Join-Path $Directory "$stem.snupkg"
$names = @(Get-ChildItem -LiteralPath $Directory -Force | ForEach-Object Name)
if ($names.Count -ne 2 -or "$stem.nupkg" -cnotin $names -or "$stem.snupkg" -cnotin $names) {
    throw 'Expected exactly one library package and its symbols package.'
}

$archive = [IO.Compression.ZipFile]::OpenRead($nupkg)
try {
    $files = @("$assetPath.dll", "$assetPath.xml", 'README.md')
    if (!$PreIcon) { $files += 'icon.png' }
    Assert-Entries $archive $files
    [xml]$nuspec = Read-Entry $archive "$packageId.nuspec"
    $actual = $nuspec.package.metadata
    $tags = @(([string]$actual.tags) -split '[;\s]+' | Where-Object { $_ })
    $expectedTags = @($Metadata.PackageTags -split ';')
    if ($actual.id -cne $packageId -or $actual.version -cne $Metadata.PackageVersion -or
        $actual.authors -cne $Metadata.Authors -or $actual.description -cne $Metadata.Description -or
        $actual.license.type -cne 'expression' -or $actual.license.'#text' -cne 'MIT' -or
        $actual.readme -cne 'README.md' -or $actual.projectUrl -cne $Metadata.PackageProjectUrl -or
        $actual.repository.url -cne $Metadata.RepositoryUrl -or $actual.repository.type -cne 'git' -or
        $actual.repository.commit -cne $Commit -or ($tags -join ';') -cne ($expectedTags -join ';')) {
        throw 'Packed NuGet metadata differs from the evaluated project.'
    }

    $groups = @($actual.dependencies.group)
    $dependencies = @($groups[0].dependency)
    if ($groups.Count -ne 1 -or $groups[0].targetFramework -cne $Metadata.TargetFramework -or
        $dependencies.Count -ne 1 -or $dependencies[0].id -cne 'KeelMatrix.Telemetry' -or
        $dependencies[0].version -cnotin @('[0.1.2,0.2.0)', '[0.1.2, 0.2.0)')) {
        throw 'Unexpected package dependency graph.'
    }

    $readmeHash = (Get-FileHash -LiteralPath (Join-Path $projectDirectory 'README.md')).Hash
    if ((Get-EntryHash $archive 'README.md') -cne $readmeHash) { throw 'Packed README differs from the project README.' }

    [xml]$documentation = Read-Entry $archive "$assetPath.xml"
    if ($documentation.doc.assembly.name -cne $packageId -or !$documentation.doc.members.member) {
        throw 'Expected XML documentation for the shipping assembly.'
    }

    if ($PreIcon) {
        if ($actual.icon) { throw 'Pre-icon validation unexpectedly advertised an icon.' }
    } else {
        $iconPath = Join-Path $PSScriptRoot '../icon.png'
        $icon = [IO.File]::ReadAllBytes($iconPath)
        $signature = if ($icon.Length -ge 24) { [Convert]::ToHexString($icon, 0, 8) }
        if ($actual.icon -cne 'icon.png' -or $icon.Length -gt 200000 -or $signature -cne '89504E470D0A1A0A' -or
            [Convert]::ToHexString($icon, 8, 16) -cne '0000000D494844520000020000000200' -or
            (Get-EntryHash $archive 'icon.png') -cne (Get-FileHash $iconPath).Hash) {
            throw 'Expected the repository PNG, 512x512 and at most 200 KB, at the package root.'
        }
    }

    $dllStream = [IO.MemoryStream]::new()
    try {
        $entry = $archive.GetEntry("$assetPath.dll").Open()
        try { $entry.CopyTo($dllStream) } finally { $entry.Dispose() }
        $dllStream.Position = 0
        $pe = [Reflection.PortableExecutable.PEReader]::new($dllStream)
        try {
            $codeView = @($pe.ReadDebugDirectory() | Where-Object Type -eq CodeView)
            if ($codeView.Count -ne 1 -or !$codeView[0].IsPortableCodeView) { throw 'Expected one portable PDB reference.' }
            $pdbGuid = $pe.ReadCodeViewDebugDirectoryData($codeView[0]).Guid
            $pdbStamp = $codeView[0].Stamp
        } finally { $pe.Dispose() }
    } finally { $dllStream.Dispose() }
} finally { $archive.Dispose() }

$symbols = [IO.Compression.ZipFile]::OpenRead($snupkg)
try {
    Assert-Entries $symbols @("$assetPath.pdb")
    [xml]$symbolSpec = Read-Entry $symbols "$packageId.nuspec"
    if ($symbolSpec.package.metadata.id -cne $packageId -or $symbolSpec.package.metadata.version -cne $Metadata.PackageVersion) {
        throw 'Symbols package identity does not match the library.'
    }

    $pdbStream = [IO.MemoryStream]::new()
    try {
        $entry = $symbols.GetEntry("$assetPath.pdb").Open()
        try { $entry.CopyTo($pdbStream) } finally { $entry.Dispose() }
        $pdbStream.Position = 0
        $provider = [Reflection.Metadata.MetadataReaderProvider]::FromPortablePdbStream($pdbStream)
        try {
            $pdb = $provider.GetMetadataReader()
            $contentId = [Reflection.Metadata.BlobContentId]::new($pdb.DebugMetadataHeader.Id)
            if ($contentId.Guid -ne $pdbGuid -or $contentId.Stamp -ne $pdbStamp) {
                throw 'Portable PDB does not match the library.'
            }

            $sourceLinks = @($pdb.CustomDebugInformation | ForEach-Object {
                $information = $pdb.GetCustomDebugInformation($_)
                if ($pdb.GetGuid($information.Kind) -eq [Guid]'CC110556-A091-4D38-9FEC-25AB9A351A6A') {
                    [Text.Encoding]::UTF8.GetString($pdb.GetBlobBytes($information.Value)) | ConvertFrom-Json -AsHashtable
                }
            })
            $expectedSource = "https://raw.githubusercontent.com/KeelMatrix/HttpCooldown/$Commit/*"
            if ($sourceLinks.Count -ne 1 -or $sourceLinks[0].documents.Count -ne 1 -or
                $sourceLinks[0].documents['/_/*'] -cne $expectedSource) {
                throw 'Expected one deterministic SourceLink mapping to the exact repository commit.'
            }
            foreach ($document in $pdb.Documents) {
                $name = $pdb.GetString($pdb.GetDocument($document).Name)
                if (!$name.StartsWith('/_/', [StringComparison]::Ordinal)) {
                    throw "Unexpected source path in symbols: $name"
                }
            }
        } finally { $provider.Dispose() }
    } finally { $pdbStream.Dispose() }
} finally { $symbols.Dispose() }
Get-FileHash -LiteralPath $nupkg, $snupkg | Format-Table -AutoSize
