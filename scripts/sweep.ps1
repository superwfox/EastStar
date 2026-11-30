$ErrorActionPreference = 'Stop'
$packageProfile = Join-Path $PSScriptRoot 'R2Northstar'
if (!(Test-Path -LiteralPath (Join-Path $PSScriptRoot 'NorthstarLauncher.exe') -PathType Leaf) -or
    !(Test-Path -LiteralPath (Join-Path $packageProfile 'Northstar.dll') -PathType Leaf)) {
    throw '请从完整解压后的 EastStar 文件夹运行 sweep.bat。'
}

function Test-GameDirectory([string]$Path) {
    (Test-Path -LiteralPath (Join-Path $Path 'Titanfall2.exe') -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $Path 'bin\x64_retail\tier0.dll') -PathType Leaf)
}

$game = Split-Path -Parent $PSScriptRoot
if (!(Test-GameDirectory $game)) {
    $path = (Read-Host '输入泰坦陨落 2 游戏根目录，直接回车则退出').Trim().Trim('"')
    if (!$path) { return }
    $game = (Resolve-Path -LiteralPath $path).ProviderPath
    if (!(Test-GameDirectory $game)) { throw "找不到完整的泰坦陨落 2 游戏目录：$game" }
}

$oldProfile = Join-Path $game 'R2Northstar'
$newProfile = Join-Path $game 'EastStar\R2Northstar'
Write-Host "游戏目录：$game"

function Show-OldContent([string]$Folder, [string]$Label, [string]$TargetFolder) {
    $source = Join-Path $oldProfile $Folder
    $target = Join-Path $newProfile $TargetFolder
    $bundled = Join-Path $packageProfile $TargetFolder
    $entries = @(if (Test-Path -LiteralPath $source -PathType Container) {
        Get-ChildItem -LiteralPath $source -Force | Sort-Object Name
    })
    if ($Folder -eq 'mods') {
        $entries = @($entries | Where-Object {
            $_.PSIsContainer -and (Test-Path -LiteralPath (Join-Path $_.FullName 'mod.json') -PathType Leaf)
        })
    }
    Write-Host ("旧目录中有 {0} 个{1}（{2}）" -f $entries.Count, $Label, $source)
    foreach ($entry in $entries) {
        $destination = Join-Path $target $entry.Name
        if ((Test-Path -LiteralPath $destination) -or (Test-Path -LiteralPath (Join-Path $bundled $entry.Name))) {
            Write-Host "  $($entry.Name)（安装包或新目录已有同名项，请核对版本）"
            continue
        }
        Write-Host "  $($entry.Name)"
        $quotedSource = $entry.FullName.Replace("'", "''")
        $quotedDestination = $destination.Replace("'", "''")
        Write-Host "    Move-Item -LiteralPath '$quotedSource' -Destination '$quotedDestination'"
    }
}

function Get-LegacyItem([string]$RelativePath, [switch]$Directory) {
    $item = Get-Item -LiteralPath (Join-Path $game $RelativePath) -Force -ErrorAction SilentlyContinue
    if (!$item -or [bool]$item.PSIsContainer -ne [bool]$Directory) { return }
    for ($entry = $item; $entry; $entry = Get-Item -LiteralPath $parentPath -Force) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            Write-Warning "跳过链接路径：$($entry.FullName)"
            return
        }
        $parentPath = Split-Path -Parent $entry.FullName
        if (!$parentPath) { break }
    }
    return $item
}

$launchers = @('EastStarMenuIsolated.bat', 'EastStarMenuLauncher.exe', 'EastStarMenuLauncher.pdb',
    'EastStarClient.exe', 'EastStar Client.exe', 'EastStarClient.pdb', 'EastStar Client.lnk',
    'EastStarDedicatedServerStart.bat', 'EastStarDedicatedServerStart.ps1', 'EastStarDedicatedServerStart.cs')
$foundLaunchers = @($launchers | Where-Object { Get-LegacyItem $_ })
$targets = @()
$testProfile = Get-LegacyItem 'R2EastStarMenuTest' -Directory
if ($foundLaunchers.Count -or $testProfile) {
    $targets += @('NorthstarLauncher.exe', 'NorthstarLauncher.pdb', 'Northstar.dll', 'Northstar.pdb',
        'ns_startup_args.txt', 'ns_startup_args_dedi.txt', 'prepare-dedicated.ps1',
        'R2Northstar\Northstar.dll', 'R2Northstar\Northstar.pdb',
        'bin\x64_dedi\d3d11.dll', 'bin\x64_dedi\dxgi.dll',
        'bin\x64_dedi\GFSDK_SSAO.win64.dll', 'bin\x64_dedi\GFSDK_TXAA.win64.dll') |
        Where-Object { Get-LegacyItem $_ }
    $proxy = Get-LegacyItem 'bin\x64_retail\wsock32.dll'
    if ($proxy -and [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($proxy.FullName)).Contains('Northstar Wsock32 Proxy Error')) {
        $targets += 'bin\x64_retail\wsock32.dll'
        if (Get-LegacyItem 'bin\x64_retail\wsock32.pdb') { $targets += 'bin\x64_retail\wsock32.pdb' }
    }
}
if ((Get-LegacyItem 'EastStar\NorthstarLauncher.exe') -and (Get-LegacyItem 'EastStar\R2Northstar\Northstar.dll')) {
    $targets += @('EastStar\EastStarClient.exe', 'EastStar\EastStar Client.lnk') |
        Where-Object { Get-LegacyItem $_ }
}
if ($testProfile) { $targets += 'R2EastStarMenuTest' }
$targets += $foundLaunchers

if ($targets.Count) {
    $parent = Split-Path -Parent $game
    if (!$parent) { throw '请将游戏安装在独立文件夹中，以便在游戏目录外创建备份。' }
    $backupName = 'EastStar-Sweep-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $backup = Join-Path $parent $backupName
    Write-Host "将以下旧项目移至备份：$backup"
    $targets | ForEach-Object { Write-Host "  $_" }
    if ((Read-Host '输入 Y 归档，直接回车则跳过') -eq 'Y') {
        if (Get-Process -Name Titanfall2, NorthstarLauncher, EastStarMenuLauncher, EastStarClient, 'EastStar Client', r2ds -ErrorAction SilentlyContinue) {
            Write-Warning '检测到游戏或专用服正在运行。退出后可重新执行清理。'
        } else {
            New-Item -ItemType Directory -Path $backup | Out-Null
            $moved = 0
            foreach ($relative in $targets) {
                try {
                    $item = Get-LegacyItem $relative -Directory:($relative -eq 'R2EastStarMenuTest')
                    if (!$item) { throw '源路径已变化。' }
                    $destination = Join-Path $backup $relative
                    New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
                    Move-Item -LiteralPath $item.FullName -Destination $destination
                    $moved++
                } catch {
                    Write-Warning "无法归档：$relative（$($_.Exception.Message)）"
                    break
                }
            }
            Write-Host "已归档 $moved / $($targets.Count) 项。恢复时可把备份内容按原路径移回游戏目录。"
        }
    }
} else {
    Write-Host '没有找到可归档的旧版 EastStar 启动组件或实验目录。'
}

Write-Host '旧目录的 Mod 和插件均已保留。安装新版并关闭游戏后，可用下面的命令逐项迁移。'
Show-OldContent 'mods' ' Mod' 'mods'
foreach ($folder in @('plugins', 'plugin')) {
    if (Test-Path -LiteralPath (Join-Path $oldProfile $folder) -PathType Container) {
        Show-OldContent $folder '插件项目' 'plugins'
    }
}
