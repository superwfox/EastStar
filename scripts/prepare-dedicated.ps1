[CmdletBinding()]
param(
    [string]$LtsZip,
    [string]$Destination = (Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'EastStar-Dedicated-Slim'),
    [ValidateRange(1, 65535)]
    [int]$Port = 37015
)

$ErrorActionPreference = 'Stop'
$game = (Get-Location).Path
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$gamePrefix = $game.TrimEnd('\') + '\'
$desktop = [Environment]::GetFolderPath('DesktopDirectory')
$stockMods = @('Northstar.Client', 'Northstar.Custom', 'Northstar.CustomServers')

foreach ($required in @('Titanfall2.exe', 'bin\x64_retail\tier0.dll', 'r2\GameInfo.txt', 'r2\paks\Win64\patch_master.rpak')) {
    if (!(Test-Path -LiteralPath (Join-Path $game $required) -PathType Leaf)) {
        throw "Run from the Titanfall 2 installation. Missing $required."
    }
}
if ($output -eq $game -or $output.StartsWith($gamePrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Choose an output directory outside the game installation.'
}
if (Test-Path -LiteralPath $output) {
    throw "Output already exists. Choose a new directory: $output"
}

$launcherFiles = @('NorthstarLauncher.exe', 'EastStarDedicatedServerStart.bat',
    'EastStarDedicatedServerStart.ps1', 'EastStarDedicatedServerStart.cs')
$requiredInstalled = $launcherFiles + @('R2Northstar\Northstar.dll')
$requiredInstalled += $stockMods | ForEach-Object { "R2Northstar\mods\$_\mod.json" }
$install = Join-Path $game 'EastStar'
if (!$LtsZip) {
    if (!(Test-Path -LiteralPath $install -PathType Container)) { $install = $game }
    $missing = @($requiredInstalled | Where-Object { !(Test-Path -LiteralPath (Join-Path $install $_) -PathType Leaf) })
    if ($missing.Count -gt 0) {
        $legacyZip = Join-Path $desktop 'EastStar.release.v1.31.16.zip'
        if (!(Test-Path -LiteralPath $legacyZip -PathType Leaf)) {
            throw "Install the EastStar LTS in the game directory or use -LtsZip. Missing $($missing -join ', ')."
        }
        $LtsZip = $legacyZip
    }
}

$zipPath = $null
if ($LtsZip) {
    if (!(Test-Path -LiteralPath $LtsZip -PathType Leaf)) { throw "EastStar LTS ZIP was not found: $LtsZip" }
    $zipPath = (Resolve-Path -LiteralPath $LtsZip).Path
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
        $entryNames = $archive.Entries | ForEach-Object { $_.FullName.Replace('\', '/') -replace '^\./', '' }
        $zipPrefix = if ($entryNames -contains 'EastStar/NorthstarLauncher.exe') { 'EastStar/' } else { '' }
        foreach ($required in $requiredInstalled) {
            $entry = $zipPrefix + $required.Replace('\', '/')
            if ($entryNames -notcontains $entry) { throw "Use the EastStar release ZIP itself. Missing $entry." }
        }
    } finally {
        $archive.Dispose()
    }
}

function Copy-GameDirectory([string]$Source, [string]$Target, [string[]]$Filters = @()) {
    & robocopy.exe $Source $Target /E /XJ /R:1 /W:1 /NFL /NDL /NP @Filters
    if ($LASTEXITCODE -ge 8) { throw "Copy failed for $Source (Robocopy exit code: $LASTEXITCODE)" }
}

$parent = Split-Path -Parent $output
New-Item -Path $parent -ItemType Directory -Force | Out-Null
$staging = Join-Path $parent ('.eaststar-slim-' + [guid]::NewGuid().ToString('N'))
New-Item -Path $staging -ItemType Directory | Out-Null
try {
    # Keep the game assets used by the Windows dedicated server and leave client profiles in the source installation.
    $gameDirectories = @('__Installer', 'bin', 'Core', 'platform', 'r2', 'Support', 'vpk')
    $excludedDirectories = @(Get-ChildItem -LiteralPath $game -Directory |
        Where-Object { $_.Name -notin $gameDirectories } | ForEach-Object { $_.FullName })
    $excludedDirectories += @('bin\x64_dedi', 'r2\maps', 'r2\paks', 'r2\sound', 'r2\media', 'r2\screenshots') |
        ForEach-Object { Join-Path $game $_ }
    $excludedFiles = @('*client_sp_*.vpk', 'token.json', 'token.json.tmp-*', 'eaststar-dedicated-*.cfg', '*.zip',
        'EastStarClient.exe', 'EastStarClient.pdb', 'EastStar Client.exe', 'EastStar Client.lnk', 'prepare-dedicated.ps1', 'sweep.bat', 'sweep.ps1')
    $excludedFiles += $launcherFiles + @('Northstar.dll', 'Northstar.pdb', 'NorthstarLauncher.pdb')
    $excludedFiles += @(Get-ChildItem -LiteralPath (Join-Path $game 'r2\cfg') -Filter '*.ekv' -File |
        ForEach-Object { $_.FullName })
    Copy-GameDirectory $game $staging (@('/XD') + $excludedDirectories + @('/XF') + $excludedFiles)

    $pakSource = Join-Path $game 'r2\paks\Win64'
    $pakOutput = Join-Path $staging 'r2\paks\Win64'
    New-Item -Path $pakOutput -ItemType Directory -Force | Out-Null
    Get-ChildItem -LiteralPath $pakSource -File | Where-Object {
        $_.Name -like 'ui*' -or $_.Name -match '^(patch_master|common(?:_mp)?(?:\(\d+\))?)\.(rpak|starpak)$'
    } | Copy-Item -Destination $pakOutput

    if ($zipPath) {
        $extracted = Join-Path $staging ('.lts-' + [guid]::NewGuid().ToString('N'))
        Expand-Archive -LiteralPath $zipPath -DestinationPath $extracted
        $install = if ($zipPrefix) { Join-Path $extracted 'EastStar' } else { $extracted }
    }

    foreach ($name in $launcherFiles) {
        Copy-Item -LiteralPath (Join-Path $install $name) -Destination $staging -Force
    }
    $stubs = Join-Path $install 'bin\x64_dedi'
    if (Test-Path -LiteralPath $stubs -PathType Container) {
        Copy-GameDirectory $stubs (Join-Path $staging 'bin\x64_dedi')
    }
    $profile = Join-Path $install 'R2Northstar'
    $profileOutput = Join-Path $staging 'R2Northstar'
    New-Item -Path $profileOutput -ItemType Directory -Force | Out-Null
    foreach ($name in @('Northstar.dll', 'LEGAL.txt')) {
        $file = Join-Path $profile $name
        if (Test-Path -LiteralPath $file -PathType Leaf) { Copy-Item -LiteralPath $file -Destination $profileOutput }
    }
    foreach ($mod in $stockMods) {
        Copy-GameDirectory (Join-Path $profile "mods\$mod") (Join-Path $profileOutput "mods\$mod")
    }
    $pluginOutput = Join-Path $profileOutput 'plugins'
    New-Item -Path $pluginOutput -ItemType Directory -Force | Out-Null
    foreach ($name in @('DiscordRPC.dll', 'ranim.dll', 'serialized_io.dll')) {
        $file = Join-Path $profile "plugins\$name"
        if (Test-Path -LiteralPath $file -PathType Leaf) { Copy-Item -LiteralPath $file -Destination $pluginOutput }
    }
    if ($zipPath) {
        if (!(Split-Path -Parent $extracted).Equals($staging, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'Refusing to clean up outside the staging directory.'
        }
        Remove-Item -LiteralPath $extracted -Recurse -Force
    }

    Set-Content -LiteralPath (Join-Path $staging 'ns_startup_args_dedi.txt') `
        -Encoding ascii -Value "-port $Port +setplaylist private_match"
    $bytes = (Get-ChildItem -LiteralPath $staging -Recurse -File | Measure-Object -Property Length -Sum).Sum
    [IO.Directory]::Move($staging, $output)
} finally {
    if (Test-Path -LiteralPath $staging -PathType Container) {
        Remove-Item -LiteralPath $staging -Recurse -Force
    }
}

Write-Output ('Dedicated server directory {0} ({1:N2} GiB)' -f $output, ($bytes / 1GB))
