[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ReleaseZip,
    [Parameter(Mandatory)][string]$UpgradeZip
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$required = @(
    'NorthstarLauncher.exe',
    'EastStarDedicatedServerStart.bat',
    'EastStarDedicatedServerStart.ps1',
    'EastStarDedicatedServerStart.cs',
    'R2Northstar/Northstar.dll',
    'R2Northstar/LEGAL.txt',
    'R2Northstar/eaststar-version.json',
    'bin/x64_dedi/d3d11.dll',
    'R2Northstar/mods/Northstar.Client/mod.json',
    'R2Northstar/mods/Northstar.Custom/mod.json',
    'R2Northstar/mods/Northstar.CustomServers/mod.json',
    'R2Northstar/mods/Northstar.CustomServers/mod/scripts/vscripts/eaststar_server_fallbacks.nut',
    'R2Northstar/mods/Northstar.Client/mod/scripts/vscripts/eaststar_team_switch_client.nut',
    'R2Northstar/mods/Northstar.Custom/mod/scripts/vscripts/eaststar_scoreboard_tps.nut'
)
# Include only the shipped server mods and reject releases missing any of their payloads.
$modsRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../mods')).ProviderPath
foreach ($mod in Get-ChildItem -LiteralPath $modsRoot -Directory -Filter 'EastStar.*') {
    foreach ($file in Get-ChildItem -LiteralPath $mod.FullName -Recurse -File) {
        $required += 'R2Northstar/ServerMods/' + $file.FullName.Substring($modsRoot.Length + 1).Replace('\', '/')
    }
}

$entries = [ordered]@{}
$source = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $ReleaseZip).ProviderPath)
try {
    foreach ($entry in $source.Entries) {
        if (!$entry.Name -or !$entry.FullName.StartsWith('EastStar/', [StringComparison]::Ordinal)) { continue }
        $path = $entry.FullName.Substring('EastStar/'.Length)
        if ($path -notin $required -and $path -notmatch '^(bin/x64_dedi/[^/]+\.dll$|R2Northstar/mods/Northstar\.(Client|Custom|CustomServers)/)') { continue }
        if ($path -match '(^|/)autoexec_ns_(client|server)\.cfg$') { continue }
        if ($path -match '[:\\]|(^|/)\.{1,2}(/|$)|//') { throw "Invalid path in release ZIP: $path" }
        $entries.Add($path, $entry)
    }

    $missing = @($required | Where-Object { !$entries.Contains($_) })
    if ($missing.Count) { throw "Release ZIP is missing dedicated server files: $($missing -join ', ')" }

    $output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($UpgradeZip)
    $upgrade = [IO.Compression.ZipFile]::Open($output, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($record in $entries.GetEnumerator()) {
            $entry = $record.Value
            $target = $upgrade.CreateEntry($record.Key, [IO.Compression.CompressionLevel]::Optimal)
            $target.LastWriteTime = $entry.LastWriteTime
            $inputStream = $entry.Open()
            try {
                $outputStream = $target.Open()
                try { $inputStream.CopyTo($outputStream) }
                finally { $outputStream.Dispose() }
            } finally { $inputStream.Dispose() }
        }
    } finally { $upgrade.Dispose() }

    Write-Host "Packaged $($entries.Count) dedicated server files in $output"
} finally { $source.Dispose() }
