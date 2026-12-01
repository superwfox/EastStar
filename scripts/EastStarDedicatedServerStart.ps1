$ErrorActionPreference = 'Stop'
$tokenPath = Join-Path $PSScriptRoot 'token.json'
$launcher = Join-Path $PSScriptRoot 'NorthstarLauncher.exe'
$tuiSource = Join-Path $PSScriptRoot 'EastStarDedicatedServerStart.cs'
if (!(Test-Path -LiteralPath $launcher -PathType Leaf)) { throw 'NorthstarLauncher.exe is missing.' }
Add-Type -TypeDefinition (Get-Content -LiteralPath $tuiSource -Raw -Encoding utf8) -ReferencedAssemblies System.dll,System.Core.dll,System.Security.dll

function Get-LaunchLock([string]$Name) {
    $mutex = [Threading.Mutex]::new($false, "Local\EastStarDedicated-$Name")
    try {
        if ($mutex.WaitOne(0)) { return $mutex }
    } catch [Threading.AbandonedMutexException] {
        return $mutex
    }
    $mutex.Dispose()
    return $null
}

function Get-PortLock([int]$Port) {
    $lock = Get-LaunchLock "UDP-$Port"
    if (!$lock) { return $null }

    $listeners = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveUdpListeners()
    if ($Port -in $listeners.Port) {
        $lock.ReleaseMutex()
        $lock.Dispose()
        return $null
    }
    return $lock
}

$configLock = Get-LaunchLock 'token-store'
if (!$configLock) { throw 'Another EastStar launch is being configured. Try again when it is ready.' }

$portLock = $null
try {
    try {
        $tokens = @()
        if (Test-Path -LiteralPath $tokenPath) {
            try {
                $tokens = @((Get-Content -LiteralPath $tokenPath -Raw | ConvertFrom-Json -ErrorAction Stop))
            } catch {
                throw 'token.json is not valid JSON.'
            }
        }

        $usedIds = @{}
        $usedPorts = @{}
        foreach ($token in $tokens) {
            $port = 0
            if ($token.id -cnotmatch '^[a-f0-9]{32}$' -or $token.key -cnotmatch '^[a-f0-9]{64}$' -or
                ![int]::TryParse([string]$token.port, [ref]$port) -or $port -lt 1 -or $port -gt 65535 -or
                $usedIds.ContainsKey($token.id) -or $usedPorts.ContainsKey($port)) {
                throw 'Each token.json entry must have a valid, unique server ID and UDP port and a valid key.'
            }
            $usedIds[$token.id] = $true
            $usedPorts[$port] = $true
        }

        $selected = $null
        foreach ($token in $tokens) {
            $portLock = Get-PortLock ([int]$token.port)
            if ($portLock) {
                $selected = $token
                break
            }
        }

        if (!$selected) {
            $secureCode = Read-Host 'Paste an EastStar host code (ID:port:key), or press Enter to cancel' -AsSecureString
            $code = [Net.NetworkCredential]::new('', $secureCode).Password.Trim()
            if (!$code) { return }
            if ($code -cnotmatch '^(?<id>[a-f0-9]{32}):(?<port>\d{1,5}):(?<key>[a-f0-9]{64})$') {
                throw 'The host code must use the format ID:port:key.'
            }
            $selected = [pscustomobject]@{ id = $Matches.id; port = [int]$Matches.port; key = $Matches.key }
            if ($selected.port -lt 1 -or $selected.port -gt 65535) { throw 'The host code contains an invalid UDP port.' }
            if ($usedIds.ContainsKey($selected.id) -or $usedPorts.ContainsKey($selected.port)) {
                throw 'This ID or UDP port is already saved. Use a different entry for a second server.'
            }
            $portLock = Get-PortLock $selected.port
            if (!$portLock) { throw "UDP port $($selected.port) is already in use." }

            $tokens += $selected
            $temporary = "$tokenPath.tmp-$PID"
            ConvertTo-Json -InputObject $tokens | Set-Content -LiteralPath $temporary -Encoding ascii
            Move-Item -LiteralPath $temporary -Destination $tokenPath -Force
        }

    } finally {
        $configLock.ReleaseMutex()
        $configLock.Dispose()
    }

    exit ([EastStarDedicatedTui]::Run($launcher, $PSScriptRoot, $selected.id, $selected.key, [int]$selected.port))
} finally {
    if ($portLock) {
        $portLock.ReleaseMutex()
        $portLock.Dispose()
    }
}
