param(
    [switch]$PreIcon,
    [string]$Tag,
    [string]$OutputDirectory,
    [string]$GitHubOutput
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Set-Location (Join-Path $PSScriptRoot '..')

function Assert-ValidationTelemetry {
    $settings = [Environment]::GetEnvironmentVariables().Keys -imatch '^KEELMATRIX_(NO_?TEL|.*TELEM|.*METRY$)'
    if ($settings.Count -ne 1 -or !'KEELMATRIX_NO_TELEMETRY'.Equals($settings[0]) -or !'1'.Equals($env:KEELMATRIX_NO_TELEMETRY)) {
        throw 'Validation requires KEELMATRIX_NO_TELEMETRY=1 and no conflicting telemetry settings.'
    }
}

function Assert-WebsiteMetadata([System.Collections.IDictionary]$Manifest, [hashtable]$Metadata) {
    $classification = $Manifest.packages[$Metadata.PackageId]
    if ($Manifest.Count -ne 2 -or $Manifest.schemaVersion -isnot [long] -or $Manifest.schemaVersion -ne 1 -or
        $Manifest.packages.Count -ne 1 -or @($Manifest.packages.Keys)[0] -cne $Metadata.PackageId -or
        $classification.Count -ne 2 -or $classification.visibility -cne 'public-product' -or
        $classification.role -cne 'primary') {
        throw 'The website manifest must classify exactly the shipping package.'
    }

    $tags = @($Metadata.PackageTags -split ';')
    $visibility = @($tags | Where-Object { $_ -imatch '^keelmatrix-(public-product|internal-package)$' })
    $roles = @($tags | Where-Object { $_ -imatch '^keelmatrix-(primary|component)$' })
    if ($visibility.Count -ne 1 -or $visibility[0] -cne "keelmatrix-$($classification.visibility)" -or
        $roles.Count -ne 1 -or $roles[0] -cne "keelmatrix-$($classification.role)") {
        throw 'Package tag sentinels disagree with the website manifest.'
    }
}

function Assert-Ignores([string]$Repository, [string[]]$Paths) {
    $PSNativeCommandUseErrorActionPreference = $false
    foreach ($sample in $Paths) {
        git -C $Repository check-ignore --no-index --quiet -- $sample
        if ($LASTEXITCODE -ne 0) { throw "Repository ignore rules miss $sample." }
    }
}

# A local run can supply its own default. CI and tagged builds must provide it.
$setDefault = !$env:GITHUB_ACTIONS -and !$env:CI -and !$Tag -and !$GitHubOutput -and
    $null -eq $env:KEELMATRIX_NO_TELEMETRY
try {
    if ($setDefault) { $env:KEELMATRIX_NO_TELEMETRY = '1' }
    Assert-ValidationTelemetry

    $solution = 'KeelMatrix.HttpCooldown.slnx'
    $project = 'src/KeelMatrix.HttpCooldown/KeelMatrix.HttpCooldown.csproj'
    $commit = (git rev-parse HEAD).Trim()
    $work = Join-Path (Get-Location) "artifacts/validation/$([Guid]::NewGuid().ToString('N'))"
    $feed = if ($OutputDirectory) { [IO.Path]::GetFullPath($OutputDirectory) } else { Join-Path $work 'packages' }
    if ((Test-Path -LiteralPath $feed) -and @(Get-ChildItem -LiteralPath $feed -Force).Count -gt 0) {
        throw 'Choose an empty package output directory.'
    }
    if ($PreIcon -and ($Tag -or (Test-Path -LiteralPath 'icon.png'))) {
        throw 'Pre-icon validation is only valid on an iconless development checkout.'
    }
    if ($GitHubOutput -and !$Tag) {
        throw 'GitHub release output requires a release tag.'
    }

    $properties = 'IsPackable,PackageId,PackageVersion,TargetFramework,Authors,Description,PackageTags,PackageIcon,PackageReadmeFile,PackageLicenseExpression,PackageProjectUrl,RepositoryUrl'
    $evaluated = dotnet msbuild $project -nologo -p:Configuration=Release "-getProperty:$properties" | ConvertFrom-Json -AsHashtable
    $metadata = [hashtable]$evaluated.Properties
    if ($metadata.PackageId -cne 'KeelMatrix.HttpCooldown' -or $metadata.IsPackable -cne 'true' -or
        $metadata.TargetFramework -cne 'net10.0' -or $metadata.Authors -cne 'KeelMatrix' -or
        $metadata.PackageLicenseExpression -cne 'MIT' -or $metadata.PackageReadmeFile -cne 'README.md' -or
        $metadata.PackageIcon -cne 'icon.png' -or $metadata.RepositoryUrl -cne 'https://github.com/KeelMatrix/HttpCooldown' -or
        $metadata.PackageProjectUrl -cne $metadata.RepositoryUrl) {
        throw 'The evaluated shipping project has unexpected package metadata.'
    }

    # Run the shared document check before creating either validation directory.
    $releaseVersion = if ($Tag) {
        & "$PSScriptRoot/Test-Release.ps1" -Tag $Tag -Version $metadata.PackageVersion
    }
    New-Item -ItemType Directory -Path $work, $feed -Force | Out-Null

    foreach ($other in Get-ChildItem src, tests, examples -Recurse -Filter '*.csproj') {
        if ((Resolve-Path -LiteralPath $project).Path -ne $other.FullName) {
            $packable = dotnet msbuild $other.FullName -nologo -getProperty:IsPackable
            if ($packable.Trim() -cne 'false') { throw "Unexpected packable project $($other.Name)." }
        }
    }
    $manifest = Get-Content keelmatrix.website.json -Raw | ConvertFrom-Json -AsHashtable
    Assert-WebsiteMetadata $manifest $metadata
    $badMetadata = $metadata.Clone()
    $badMetadata.PackageTags += ';keelmatrix-component'
    $rejected = $false
    try { Assert-WebsiteMetadata $manifest $badMetadata } catch { $rejected = $true }
    if (!$rejected) { throw 'The website metadata guard accepted conflicting role tags.' }

    $localConfig = @('keelmatrix.telemetry.json', 'examples/SharedPool/keelmatrix.telemetry.json',
        '.env', 'examples/SharedPool/.env', 'examples/SharedPool/.env.local')
    $ignored = @('.vs/cache/file', '.idea/workspace.xml', 'test.user', 'test.suo', 'test.userprefs',
        'TestResults/results.trx', '.DS_Store', 'diagnostic.log', 'project.cache', '.env.local', 'settings.local.json',
        'src/a/bin/output.dll', 'src/a/obj/generated.cs', 'local/file.nupkg', 'local/file.snupkg') + $localConfig
    Assert-Ignores (Get-Location).Path $ignored
    $tracked = @(git ls-files -- ':(glob)**/keelmatrix.telemetry.json' ':(glob)**/.env' ':(glob)**/.env.*')
    if ($tracked) { throw "Repository tracks private configuration: $($tracked -join ', ')." }

    $ignoreControl = Join-Path $work 'ignore-control'
    git init --quiet $ignoreControl
    (Get-Content .gitignore | Where-Object { $_ -cnotin @('.vs/', 'keelmatrix.telemetry.json') }) |
        Set-Content (Join-Path $ignoreControl '.gitignore')
    foreach ($path in @('.vs/cache/file', $localConfig[0], $localConfig[1])) {
        $rejected = $false
        try { Assert-Ignores $ignoreControl @($path) } catch { $rejected = $true }
        if (!$rejected) { throw "The ignore guard accepted a missing rule for $path." }
    }
    Write-Host 'Website metadata, project roles and IDE and configuration ignores passed, including negative controls.'

    & "$PSScriptRoot/Test-Release.ps1" -Tag "v$($metadata.PackageVersion)" -Version $metadata.PackageVersion -SelfTest

    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    dotnet --version
    dotnet restore $solution --locked-mode --configfile NuGet.config --packages (Join-Path $work 'build-cache') --no-http-cache -p:Configuration=Release
    dotnet format $solution --verify-no-changes --no-restore
    dotnet build $solution -c Release --no-restore
    Assert-ValidationTelemetry
    dotnet test $solution -c Release --no-build --no-restore --blame-hang-timeout 30s --results-directory (Join-Path $work 'tests') `
        --environment HTTPCOOLDOWN_VALIDATION=1 -- RunConfiguration.TreatNoTestsAsError=true

    $audit = dotnet package list --project $solution --no-restore --vulnerable --include-transitive --config NuGet.config --format json |
        ConvertFrom-Json -AsHashtable
    if ($audit.projects.Count -ne 2 -or $audit.sources -cnotcontains 'https://api.nuget.org/v3/index.json' -or
        $audit.projects.frameworks.topLevelPackages.vulnerabilities -or $audit.projects.frameworks.transitivePackages.vulnerabilities -or
        $audit.problems -or $audit.projects.problems) {
        throw 'NuGet vulnerability audit did not return a clean graph.'
    }
    Write-Host "Build, tests, formatting and vulnerability audit passed in $($elapsed.Elapsed)."

    $elapsed.Restart()
    $packArgs = @('pack', $project, '-c', 'Release', '--no-build', '--no-restore', '--output', $feed)
    if ($PreIcon) {
        Write-Host 'Checking an iconless development package.'
        $packArgs += '-p:PreIconValidation=true'
    }
    Assert-ValidationTelemetry
    dotnet @packArgs
    & "$PSScriptRoot/Test-Package.ps1" -Directory $feed -Metadata $metadata -Commit $commit -PreIcon:$PreIcon
    Write-Host "Pack and archive inspection passed in $($elapsed.Elapsed)."

    $elapsed.Restart()
    $consumer = Join-Path $work 'consumer'
    $consumerPackages = Join-Path $work 'consumer-cache'
    New-Item -ItemType Directory -Path $consumer | Out-Null
    Copy-Item -LiteralPath 'examples/SharedPool/Program.cs', 'examples/SharedPool/ValidationTelemetry.cs', `
        'examples/SharedPool/SharedPool.csproj', 'global.json' -Destination $consumer
    $escapedFeed = [Security.SecurityElement]::Escape($feed)
    @"
    <configuration>
      <packageSources>
        <clear />
        <add key="candidate" value="$escapedFeed" />
        <add key="nuget.org" value="https://api.nuget.org/v3/index.json" />
      </packageSources>
      <packageSourceMapping>
        <packageSource key="candidate"><package pattern="KeelMatrix.HttpCooldown" /></packageSource>
        <packageSource key="nuget.org"><package pattern="KeelMatrix.Telemetry" /></packageSource>
      </packageSourceMapping>
    </configuration>
"@ | Set-Content -LiteralPath (Join-Path $consumer 'NuGet.config')

    # Stop the parent build and package settings from flowing into the sample.
    '<Project />' | Set-Content -LiteralPath (Join-Path $consumer 'Directory.Build.props')
    '<Project />' | Set-Content -LiteralPath (Join-Path $consumer 'Directory.Build.targets')
    '<Project />' | Set-Content -LiteralPath (Join-Path $consumer 'Directory.Packages.props')
    $lockPath = Join-Path (Split-Path -Parent $project) 'packages.lock.json'
    $libraryLock = Get-Content -LiteralPath $lockPath -Raw | ConvertFrom-Json -AsHashtable
    $lockedVersion = $libraryLock.dependencies[$metadata.TargetFramework]['KeelMatrix.Telemetry'].resolved
    Push-Location $consumer
    try {
        dotnet restore SharedPool.csproj --configfile NuGet.config --packages $consumerPackages --no-http-cache
        $consumerArchive = Join-Path $consumerPackages "keelmatrix.httpcooldown/$($metadata.PackageVersion)/keelmatrix.httpcooldown.$($metadata.PackageVersion).nupkg"
        $builtArchive = Join-Path $feed "$($metadata.PackageId).$($metadata.PackageVersion).nupkg"
        if ((Get-FileHash $consumerArchive).Hash -cne (Get-FileHash $builtArchive).Hash) {
            throw 'The consumer did not restore the exact candidate archive.'
        }
        $consumerAssets = Get-Content -LiteralPath 'obj/project.assets.json' -Raw | ConvertFrom-Json -AsHashtable
        if (!$lockedVersion -or !$consumerAssets.libraries.Contains("KeelMatrix.Telemetry/$lockedVersion")) {
            throw "The clean consumer did not resolve the tested KeelMatrix.Telemetry version ($lockedVersion)."
        }
        Assert-ValidationTelemetry
        dotnet run --project SharedPool.csproj -c Release --no-restore --no-launch-profile --environment HTTPCOOLDOWN_VALIDATION=1
    } finally { Pop-Location }
    Write-Host "Isolated consumer passed in $($elapsed.Elapsed). Archives: $feed"
    Assert-ValidationTelemetry
    if ($GitHubOutput) {
        "version=$releaseVersion" >> $GitHubOutput
    }
} finally {
    if ($setDefault) { $env:KEELMATRIX_NO_TELEMETRY = $null }
}
