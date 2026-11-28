[CmdletBinding()]
param(
    [string]$LtsZip = (Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'EastStar.release.v1.31.16.zip'),
    [string]$Destination = (Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'EastStar-Dedicated-Slim'),
    [ValidateRange(1, 65535)]
    [int]$Port = 37015
)

$ErrorActionPreference = 'Stop'
$game = (Get-Location).Path
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$gamePrefix = $game.TrimEnd('\') + '\'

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
if (!(Test-Path -LiteralPath $LtsZip -PathType Leaf)) {
    throw "EastStar LTS ZIP was not found: $LtsZip"
}
$zipPath = (Resolve-Path -LiteralPath $LtsZip).Path

Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $entryNames = $archive.Entries | ForEach-Object { $_.FullName.Replace('\', '/') -replace '^\./', '' }
    foreach ($required in @('EastStarDedicatedServerStart.bat', 'NorthstarLauncher.exe', 'R2Northstar/Northstar.dll')) {
        if ($entryNames -notcontains $required) {
            throw "Use the EastStar release ZIP itself. Missing $required."
        }
    }
} finally {
    $archive.Dispose()
}

# Apply the Northstar dedicated asset exclusions while copying to the new directory.
$excludedDirectories = @('R2Northstar', 'r2\maps', 'r2\paks', 'r2\sound', 'r2\media', 'r2\screenshots') |
    ForEach-Object { Join-Path $game $_ }
$excludedFiles = @('*client_sp_*.vpk', (Join-Path $game 'token.json'), $zipPath)
$excludedFiles += @(Get-ChildItem -LiteralPath (Join-Path $game 'r2\cfg') -Filter '*.ekv' -File |
    ForEach-Object { $_.FullName })

robocopy.exe $game $output /E /XJ /R:1 /W:1 /NFL /NDL /NP /XD $excludedDirectories /XF $excludedFiles
if ($LASTEXITCODE -ge 8) {
    throw "Game copy failed. Robocopy exit code: $LASTEXITCODE"
}

$pakSource = Join-Path $game 'r2\paks\Win64'
$pakOutput = Join-Path $output 'r2\paks\Win64'
New-Item -Path $pakOutput -ItemType Directory -Force | Out-Null
Get-ChildItem -LiteralPath $pakSource -File | Where-Object {
    $_.Name -like 'ui*' -or $_.Name -match '^(patch_master|common(?:_mp)?(?:\(\d+\))?)\.(rpak|starpak)$'
} | Copy-Item -Destination $pakOutput

Expand-Archive -LiteralPath $zipPath -DestinationPath $output -Force
Set-Content -LiteralPath (Join-Path $output 'ns_startup_args_dedi.txt') `
    -Encoding ascii -Value "-port $Port +setplaylist private_match"

$bytes = (Get-ChildItem -LiteralPath $output -Recurse -File | Measure-Object -Property Length -Sum).Sum
Write-Output ('Dedicated server directory {0} ({1:N2} GiB)' -f $output, ($bytes / 1GB))
