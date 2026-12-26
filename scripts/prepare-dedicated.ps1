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
$baseMods = @('Northstar.Client', 'Northstar.Custom', 'Northstar.CustomServers')
$eastStarMods = @(
    'EastStar.AFK', 'EastStar.AntiCheat', 'EastStar.DynamicTitanSpawn', 'EastStar.Handling', 'EastStar.InboxLobby',
    'EastStar.LowTpsRestart', 'EastStar.TeamBalance', 'EastStar.TeamSwitch', 'EastStar.TitanLimit',
    'EastStar.TpsBroadcast', 'EastStar.TtdmMetrics', 'EastStar.TtdmRecorder', 'EastStar.WarmupBench'
)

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
# Only known pre-split LTS releases can omit the EastStar server mods.
function Get-StockModPaths([string]$Metadata, [bool]$HasServerMods, [bool]$HasLegacyMods) {
    $paths = @($baseMods | ForEach-Object { "mods\$_" })
    $folder = 'ServerMods'
    if ($Metadata) {
        $version = (ConvertFrom-Json -InputObject $Metadata).version
        if (!$HasServerMods -and $version -match '^v1\.31\.16-lts\.(\d+\.\d+)$') {
            $lts = [version]$Matches[1]
            if ($lts -le [version]'41.1' -and !$HasLegacyMods) { return $paths }
            if ($lts -le [version]'43.1') { $folder = 'mods' }
        }
    } elseif (!$HasServerMods -and $HasLegacyMods) {
        $folder = 'mods'
    }
    return $paths + @($eastStarMods | ForEach-Object { "$folder\$_" })
}

$requiredBase = $launcherFiles + @('R2Northstar\Northstar.dll')
$install = Join-Path $game 'EastStar'
if (!$LtsZip) {
    if (!(Test-Path -LiteralPath $install -PathType Container)) { $install = $game }
    $metadata = Join-Path $install 'R2Northstar\eaststar-version.json'
    $json = if (Test-Path -LiteralPath $metadata -PathType Leaf) { Get-Content -LiteralPath $metadata -Raw -Encoding UTF8 }
    $present = @($eastStarMods | Where-Object { Test-Path -LiteralPath (Join-Path $install "R2Northstar\mods\$_") })
    $hasServerMods = Test-Path -LiteralPath (Join-Path $install 'R2Northstar\ServerMods') -PathType Container
    $stockMods = @(Get-StockModPaths $json $hasServerMods ($present.Count -gt 0))
    $requiredInstalled = $requiredBase + @($stockMods | ForEach-Object { "R2Northstar\$_\mod.json" })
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
        $metadata = $zipPrefix + 'R2Northstar/eaststar-version.json'
        $entryInfo = $archive.Entries | Where-Object { ($_.FullName.Replace('\', '/') -replace '^\./', '') -eq $metadata } | Select-Object -First 1
        $json = $null
        if ($entryInfo) {
            $reader = [IO.StreamReader]::new($entryInfo.Open())
            try { $json = $reader.ReadToEnd() } finally { $reader.Dispose() }
        }
        $present = @($eastStarMods | Where-Object { $entryNames -like ($zipPrefix + "R2Northstar/mods/$_/*") })
        $hasServerMods = @($entryNames -like ($zipPrefix + 'R2Northstar/ServerMods/*')).Count -gt 0
        $stockMods = @(Get-StockModPaths $json $hasServerMods ($present.Count -gt 0))
        $requiredInstalled = $requiredBase + @($stockMods | ForEach-Object { "R2Northstar\$_\mod.json" })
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

# Respawn VPK 2.3. Copy compressed chunks unchanged, rewriting every archive ID and offset.
# Keep this helper inline so the standalone preparation script needs no external VPK tools.
if (-not ('EastStarDedicatedVpk' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Collections.Generic;

public static class EastStarDedicatedVpk
{
    static string ReadName(BinaryReader reader)
    {
        long start = reader.BaseStream.Position;
        while (reader.ReadByte() != 0) {}
        int length = checked((int)(reader.BaseStream.Position - start));
        reader.BaseStream.Position = start;
        return Encoding.UTF8.GetString(reader.ReadBytes(length), 0, length - 1);
    }

    static void Name(BinaryWriter writer, string value)
    {
        writer.Write(Encoding.UTF8.GetBytes(value));
        writer.Write((byte)0);
    }

    public static void Pack(string source, string target, string map)
    {
        string stem = "client_" + map + ".bsp.pak000_";
        string index = "english" + stem + "dir.vpk";
        var volumes = new Dictionary<int, FileStream>();
        byte[] buffer = new byte[1024 * 1024];
        bool hasMap = false;
        try
        {
            using (var input = new BinaryReader(new MemoryStream(File.ReadAllBytes(Path.Combine(source, index)))))
            using (var output = new BinaryWriter(File.Create(Path.Combine(target, index))))
            using (var data = File.Create(Path.Combine(target, stem + "000.vpk")))
            {
                if (input.ReadUInt32() != 0x55aa1234 || input.ReadUInt32() != 0x00030002 ||
                    input.ReadUInt32() != input.BaseStream.Length - 16 || input.ReadUInt32() != 0)
                    throw new InvalidDataException("Unsupported VPK header: " + index);
                input.BaseStream.Position = 0;
                output.Write(input.ReadBytes(16));
                string ext, path, name;
                while ((ext = ReadName(input)) != "")
                {
                    bool wroteExt = false;
                    while ((path = ReadName(input)) != "")
                    {
                        bool wrotePath = false;
                        bool keep = ext != "bsp_lump" && ext != "vtf" && (ext != "bsp" || path == "maps");
                        if (map == "frontend" && ((path == "shaders/fxc" && (ext == "vcs" || ext == "vcssubfile")) ||
                            (path == "resource" && ext == "vfont"))) keep = false;
                        while ((name = ReadName(input)) != "")
                        {
                            uint crc = input.ReadUInt32();
                            ushort preload = input.ReadUInt16();
                            if (keep)
                            {
                                if (!wroteExt) Name(output, ext);
                                if (!wrotePath) Name(output, path);
                                wroteExt = wrotePath = true;
                                if (ext == "bsp" && name == (map == "mp_common" ? "mp_lobby" : map)) hasMap = true;
                                Name(output, name);
                                output.Write(crc);
                                output.Write(preload);
                            }
                            int volume;
                            while ((volume = input.ReadUInt16()) != 65535)
                            {
                                byte[] flags = input.ReadBytes(6);
                                long offset = input.ReadInt64();
                                long size = input.ReadInt64();
                                long unpacked = input.ReadInt64();
                                if (!keep) continue;
                                FileStream file;
                                if (!volumes.TryGetValue(volume, out file))
                                {
                                    file = File.OpenRead(Path.Combine(source, stem + volume.ToString("D3") + ".vpk"));
                                    volumes.Add(volume, file);
                                }
                                if (offset < 0 || size < 0 || size > file.Length - offset)
                                    throw new InvalidDataException("Invalid VPK chunk: " + index + " " + name);
                                output.Write((ushort)0);
                                output.Write(flags);
                                output.Write(data.Position);
                                output.Write(size);
                                output.Write(unpacked);
                                file.Position = offset;
                                while (size > 0)
                                {
                                    int count = file.Read(buffer, 0, (int)Math.Min(size, buffer.Length));
                                    if (count == 0) throw new EndOfStreamException(file.Name);
                                    data.Write(buffer, 0, count);
                                    size -= count;
                                }
                            }
                            byte[] extra = input.ReadBytes(preload);
                            if (keep)
                            {
                                output.Write(ushort.MaxValue);
                                output.Write(extra);
                            }
                        }
                        if (wrotePath) Name(output, "");
                    }
                    if (wroteExt) Name(output, "");
                }
                if (input.BaseStream.Position != input.BaseStream.Length || data.Length == 0 || (map != "frontend" && !hasMap))
                    throw new InvalidDataException("Incomplete VPK: " + index);
                Name(output, "");
                int treeSize = checked((int)output.BaseStream.Position - 16);
                output.BaseStream.Position = 8;
                output.Write(treeSize);
            }
        }
        finally { foreach (var file in volumes.Values) file.Dispose(); }
    }
}
'@
}


$parent = Split-Path -Parent $output
New-Item -Path $parent -ItemType Directory -Force | Out-Null
$staging = Join-Path $parent ('.eaststar-slim-' + [guid]::NewGuid().ToString('N'))
New-Item -Path $staging -ItemType Directory | Out-Null
try {
    # Only copy the known Windows dedicated runtime. Keep the full Common patch chains.
    $runtime = @(
        'build.txt', 'gameversion.txt', 'server.dll', 'vpk\enable.txt',
        'r2\GameInfo.txt', 'r2\aidata.bin', 'r2\pilotaidata.bin', 'r2\spectreaidata.bin', 'r2\titanaidata.bin',
        'r2\paks\Win64\patch_master.rpak', 'r2\paks\Win64\common.rpak'
    )
    foreach ($number in 1..11) {
        $runtime += 'r2\paks\Win64\common({0:D2}).rpak' -f $number
        if ($number -ge 6) { $runtime += 'r2\paks\Win64\common_mp({0:D2}).rpak' -f $number }
    }
    foreach ($dll in @(
        'amd_ags_x64', 'bink2w64', 'binkawin64', 'd3dcompiler_46', 'datacache', 'engine',
        'filesystem_stdio', 'GFSDK_SSAO.win64', 'GFSDK_TXAA.win64', 'inputsystem', 'launcher',
        'localize', 'materialsystem_dx11', 'mileswin64', 'OriginSDK', 'rtech_game', 'studiorender',
        'tier0', 'vgui2', 'vguimatsurface', 'vphysics', 'vstdlib'
    )) { $runtime += "bin\x64_retail\$dll.dll" }
    foreach ($relative in $runtime) {
        $target = Join-Path $staging $relative
        [IO.Directory]::CreateDirectory((Split-Path -Parent $target)) | Out-Null
        Copy-Item -LiteralPath (Join-Path $game $relative) -Destination $target
    }
    foreach ($optional in @('server.cfg', 'r2ds.bat')) {
        $file = Join-Path $game $optional
        if (Test-Path -LiteralPath $file -PathType Leaf) { Copy-Item -LiteralPath $file -Destination $staging }
    }

    $maps = @(
        'frontend', 'mp_common', 'mp_angel_city', 'mp_black_water_canal', 'mp_coliseum', 'mp_coliseum_column',
        'mp_colony02', 'mp_complex3', 'mp_crashsite3', 'mp_drydock', 'mp_eden', 'mp_forwardbase_kodai',
        'mp_glitch', 'mp_grave', 'mp_homestead', 'mp_lf_deck', 'mp_lf_meadow', 'mp_lf_stacks', 'mp_lf_township',
        'mp_lf_traffic', 'mp_lf_uma', 'mp_relic02', 'mp_rise', 'mp_thaw', 'mp_wargames'
    )
    foreach ($map in $maps) {
        [EastStarDedicatedVpk]::Pack((Join-Path $game 'vpk'), (Join-Path $staging 'vpk'), $map)
    }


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
    foreach ($name in @('Northstar.dll', 'LEGAL.txt', 'eaststar-version.json')) {
        $file = Join-Path $profile $name
        if (Test-Path -LiteralPath $file -PathType Leaf) { Copy-Item -LiteralPath $file -Destination $profileOutput -Force }
    }
    foreach ($mod in $stockMods) {
        Copy-GameDirectory (Join-Path $profile $mod) (Join-Path $profileOutput $mod)
    }
    $pluginOutput = Join-Path $profileOutput 'plugins'
    New-Item -Path $pluginOutput -ItemType Directory -Force | Out-Null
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
