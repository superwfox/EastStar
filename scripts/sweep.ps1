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

$legacyFiles = @('EastStarClient.exe', 'EastStarClient.pdb', 'EastStar Client.lnk',
    'EastStarDedicatedServerStart.bat', 'EastStarDedicatedServerStart.ps1', 'EastStarDedicatedServerStart.cs')
$legacyEastStar = @($legacyFiles | Where-Object {
    Test-Path -LiteralPath (Join-Path $game $_) -PathType Leaf
}).Count -gt 0
if ($legacyEastStar) {
    $legacyFiles += @('NorthstarLauncher.exe', 'NorthstarLauncher.pdb', 'Northstar.dll', 'Northstar.pdb', 'prepare-dedicated.ps1')
    $profileFolder = Get-Item -LiteralPath $oldProfile -ErrorAction SilentlyContinue
    if ($profileFolder -and !(($profileFolder.Attributes) -band [IO.FileAttributes]::ReparsePoint)) {
        $legacyFiles += @('R2Northstar\Northstar.dll', 'R2Northstar\Northstar.pdb')
    }
    $oldBin = Get-Item -LiteralPath (Join-Path $game 'bin') -ErrorAction SilentlyContinue
    $oldStubs = Get-Item -LiteralPath (Join-Path $game 'bin\x64_dedi') -ErrorAction SilentlyContinue
    if ($oldBin -and $oldStubs -and !(($oldBin.Attributes -bor $oldStubs.Attributes) -band [IO.FileAttributes]::ReparsePoint)) {
        foreach ($name in @('GFSDK_SSAO.win64.dll', 'GFSDK_TXAA.win64.dll', 'd3d11.dll')) {
            $relative = "bin\x64_dedi\$name"
            if (Test-Path -LiteralPath (Join-Path $PSScriptRoot $relative) -PathType Leaf) {
                $legacyFiles += $relative
            }
        }
    }
    $retail = Get-Item -LiteralPath (Join-Path $game 'bin\x64_retail') -ErrorAction SilentlyContinue
    $proxyPath = Join-Path $game 'bin\x64_retail\wsock32.dll'
    if ($oldBin -and $retail -and !(($oldBin.Attributes -bor $retail.Attributes) -band [IO.FileAttributes]::ReparsePoint) -and
        (Test-Path -LiteralPath $proxyPath -PathType Leaf) -and
        [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($proxyPath)).Contains('Northstar Wsock32 Proxy Error')) {
        $legacyFiles += @('bin\x64_retail\wsock32.dll', 'bin\x64_retail\wsock32.pdb')
    }
}
$targets = @($legacyFiles | ForEach-Object { Join-Path $game $_ } |
    Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })

if ($targets.Count -gt 0) {
    Write-Host '以下文件属于旧版 EastStar 启动组件：'
    $targets | ForEach-Object { Write-Host "  $_" }
    if ((Read-Host '输入 Y 清理这些文件，直接回车则跳过') -eq 'Y') {
        if (Get-Process -Name Titanfall2, NorthstarLauncher, EastStarClient -ErrorAction SilentlyContinue) {
            Write-Warning '检测到游戏或专用服正在运行。退出后可重新执行清理。'
        } else {
            $removed = 0
            foreach ($target in $targets) {
                try {
                    Remove-Item -LiteralPath $target
                    $removed++
                } catch {
                    Write-Warning "无法清理：$target（$($_.Exception.Message)）"
                }
            }
            Write-Host ("已清理 {0} 个旧文件。" -f $removed)
        }
    }
} else {
    Write-Host '游戏根目录没有找到可清理的旧版 EastStar 启动文件。'
}

Write-Host '旧目录的 Mod 和插件均已保留。安装新版并关闭游戏后，可用下面的命令逐项迁移。'
Show-OldContent 'mods' ' Mod' 'mods'
foreach ($folder in @('plugins', 'plugin')) {
    if (Test-Path -LiteralPath (Join-Path $oldProfile $folder) -PathType Container) {
        Show-OldContent $folder '插件项目' 'plugins'
    }
}
