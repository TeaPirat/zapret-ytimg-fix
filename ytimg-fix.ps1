param(
    [switch]$Remove,
    [switch]$Check,
    [switch]$DryRun,
    [switch]$NoRestart,
    [string]$ZapretDir
)

$ErrorActionPreference = 'Stop'

$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$hostsPath  = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$beginMark  = '# >>> ytimg-fix begin'
$endMark    = '# <<< ytimg-fix end'
$ytimgHosts = @('i.ytimg.com', 'i1.ytimg.com', 'i4.ytimg.com', 'i9.ytimg.com')

function Remove-FixBlock {
    param([string[]]$Lines)
    $out = @()
    $skip = $false
    foreach ($line in $Lines) {
        if ($line -eq $beginMark) { $skip = $true; continue }
        if ($line -eq $endMark)   { $skip = $false; continue }
        if (-not $skip) { $out += $line }
    }
    return ,$out
}

function Resolve-ZapretDirFromCmdLine {
    param([string]$CmdLine)
    if ([string]::IsNullOrWhiteSpace($CmdLine)) { return $null }
    $exePath = $null
    if ($CmdLine -match '^\s*"([^"]+)"') {
        $exePath = $Matches[1]
    } elseif ($CmdLine -match '^\s*(\S+)') {
        $exePath = $Matches[1]
    }
    if (-not $exePath) { return $null }
    $binDir = Split-Path -Parent $exePath
    if (-not $binDir) { return $null }
    $parentDir = Split-Path -Parent $binDir
    foreach ($candidate in @($parentDir, $binDir)) {
        if ($candidate -and (Test-Path (Join-Path $candidate 'lists\ipset-all.txt'))) {
            return $candidate
        }
    }
    return $null
}

function Find-ZapretRoot {
    if (-not [string]::IsNullOrWhiteSpace($ZapretDir)) {
        if (Test-Path (Join-Path $ZapretDir 'lists\ipset-all.txt')) {
            return $ZapretDir
        }
        Write-Warning "Specified ZapretDir does not contain lists\ipset-all.txt: $ZapretDir"
    }

    if (Test-Path (Join-Path $scriptRoot 'lists\ipset-all.txt')) {
        return $scriptRoot
    }

    try {
        $svc = Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction SilentlyContinue
        if ($svc -and $svc.PathName) {
            $found = Resolve-ZapretDirFromCmdLine -CmdLine $svc.PathName
            if ($found) { return $found }
        }
    } catch {}

    try {
        $procs = Get-CimInstance Win32_Process -Filter "Name='winws2.exe' OR Name='winws.exe'" -ErrorAction SilentlyContinue
        foreach ($p in $procs) {
            $found = Resolve-ZapretDirFromCmdLine -CmdLine $p.ExecutablePath
            if ($found) { return $found }
            $found = Resolve-ZapretDirFromCmdLine -CmdLine $p.CommandLine
            if ($found) { return $found }
        }
    } catch {}

    return $null
}

function Get-DomainIPv4s {
    param([string]$Domain)
    try {
        $records = Resolve-DnsName -Name $Domain -Type A -DnsOnly -ErrorAction Stop
        return @($records | Where-Object { $_.IPAddress } | Select-Object -ExpandProperty IPAddress)
    } catch {
        return @()
    }
}

function Test-YtimgIp {
    param([string]$Ip)
    $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
    if ($curl) {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $code = & $curl.Source -4 -I --connect-timeout 2 --max-time 3 -s --resolve "i.ytimg.com:443:$Ip" -o NUL -w "%{http_code}" "https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg" 2>$null
            return ($LASTEXITCODE -eq 0 -and "$code".Trim() -eq '200')
        } finally {
            $ErrorActionPreference = $prevEap
        }
    }

    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($Ip, 443, $null, $null)
        return ($ar.AsyncWaitHandle.WaitOne(2500) -and $c.Connected)
    } catch {
        return $false
    } finally {
        $c.Close()
    }
}

function Test-Thumbnails {
    $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
    if (-not $curl) {
        Write-Warning 'curl.exe not found; skipping HTTP verification.'
        return $true
    }

    $urls = @(
        'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
        'https://i.ytimg.com/vi_webp/dQw4w9WgXcQ/mqdefault.webp',
        'https://i1.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
        'https://i4.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
        'https://i9.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg'
    )

    $allOk = $true
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        foreach ($u in $urls) {
            $res = & $curl.Source -I --connect-timeout 3 --max-time 5 -s -o NUL -w "%{http_code} %{remote_ip} %{time_total}" $u 2>$null
            $parts = ("$res".Trim() -split '\s+')
            $code = if ($parts.Count -ge 1) { $parts[0] } else { '000' }
            $ip   = if ($parts.Count -ge 2) { $parts[1] } else { '-' }
            $sec  = if ($parts.Count -ge 3) { $parts[2] } else { '-' }
            if ($LASTEXITCODE -eq 0 -and $code -eq '200') {
                Write-Host "  [OK]   $u -> HTTP $code ($ip, ${sec}s)" -ForegroundColor Green
            } else {
                Write-Host "  [FAIL] $u -> HTTP $code ($ip, ${sec}s)" -ForegroundColor Red
                $allOk = $false
            }
        }
    } finally {
        $ErrorActionPreference = $prevEap
    }
    return $allOk
}

function Write-HostsAscii {
    param([string]$Path, [string[]]$Lines)
    $item = Get-Item -Path $Path -Force
    $wasReadOnly = $item.IsReadOnly
    if ($wasReadOnly) {
        $item.IsReadOnly = $false
    }
    try {
        [System.IO.File]::WriteAllLines($Path, [string[]]$Lines, [System.Text.Encoding]::ASCII)
    } finally {
        if ($wasReadOnly) {
            try { (Get-Item -Path $Path -Force).IsReadOnly = $true } catch {}
        }
    }
}

if (-not (Test-Path $hostsPath)) {
    throw "hosts file not found: $hostsPath"
}

if ($Check) {
    $zapretRoot = Find-ZapretRoot
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    $hasBlock = (Get-Content -Path $hostsPath -ErrorAction SilentlyContinue) -contains $beginMark

    Write-Host "Zapret folder : $(if ($zapretRoot) { $zapretRoot } else { 'not detected' })"
    Write-Host "Zapret service: $(if ($svc) { $svc.Status } else { 'not installed' })"
    Write-Host "hosts block   : $(if ($hasBlock) { 'present' } else { 'absent' })"
    Write-Host 'Checking YouTube thumbnail URLs...'
    $ok = Test-Thumbnails
    if ($ok) { exit 0 } else { exit 1 }
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

if ($Remove) {
    $cur = Remove-FixBlock -Lines (Get-Content -Path $hostsPath)
    if ($DryRun) {
        Write-Host '[DryRun] Would remove ytimg-fix block from hosts and flush DNS.'
        exit 0
    }
    Copy-Item -Path $hostsPath -Destination "$hostsPath.bak-$stamp"
    Write-Host "hosts backup: $hostsPath.bak-$stamp"
    Write-HostsAscii -Path $hostsPath -Lines $cur
    ipconfig /flushdns | Out-Null
    Write-Host 'ytimg-fix block removed from hosts and DNS cache flushed.'
    Write-Host 'Note: lists\ipset-all.txt was not modified (restore from ipset-all.txt.bak-* if needed).'
    exit 0
}

Write-Host '[1/5] Detecting zapret...'
$zapretRoot = Find-ZapretRoot
if ($zapretRoot) {
    Write-Host "  Found zapret: $zapretRoot"
} else {
    Write-Warning '  zapret folder was not auto-detected. hosts will still be updated, but ipset-all.txt will be skipped (pass -ZapretDir or put script in zapret root).'
}

Write-Host '[2/5] Searching for a working IPv4 for YouTube thumbnails...'
$ytimgDns = Get-DomainIPv4s -Domain 'i.ytimg.com'
$ytDns    = Get-DomainIPv4s -Domain 'www.youtube.com'
$imgDns   = Get-DomainIPv4s -Domain 'img.youtube.com'
$ggphtDns = Get-DomainIPv4s -Domain 'yt3.ggpht.com'
$fallback = @('142.251.155.4', '142.251.153.4', '173.194.73.119', '173.194.222.132', '64.233.165.119', '74.125.131.119')

$ytimgHead = @($ytimgDns | Select-Object -First 2)
$ytimgTail = @($ytimgDns | Select-Object -Skip 2)

$rawCandidates = @()
$rawCandidates += $ytimgHead
$rawCandidates += $ytDns
$rawCandidates += $ytimgTail
$rawCandidates += $imgDns
$rawCandidates += $ggphtDns
$rawCandidates += $fallback

$candidates = New-Object System.Collections.Generic.List[string]
$seen = New-Object System.Collections.Generic.HashSet[string]
foreach ($ip in $rawCandidates) {
    if (-not [string]::IsNullOrWhiteSpace($ip) -and $seen.Add($ip.Trim())) {
        $candidates.Add($ip.Trim())
    }
}

$good = $null
foreach ($ip in $candidates) {
    Write-Host -NoNewline "  Checking $ip... "
    if (Test-YtimgIp -Ip $ip) {
        Write-Host 'OK (HTTP 200)' -ForegroundColor Green
        $good = $ip
        break
    } else {
        Write-Host 'failed' -ForegroundColor DarkGray
    }
}

if (-not $good) {
    throw 'No working IPv4 found that returns HTTP 200 for i.ytimg.com. Check your internet/zapret connection.'
}

$block = @($beginMark) + ($ytimgHosts | ForEach-Object { "$good $_" }) + @($endMark)

if ($DryRun) {
    Write-Host ''
    Write-Host '[DryRun] Selected IP and planned changes (no files were modified):' -ForegroundColor Cyan
    Write-Host "  hosts ($hostsPath):"
    foreach ($line in $block) { Write-Host "    $line" }
    if ($zapretRoot) {
        $ipsetPath = Join-Path $zapretRoot 'lists\ipset-all.txt'
        $txt = @(Get-Content -Path $ipsetPath -ErrorAction SilentlyContinue)
        if ($txt -contains $good) {
            Write-Host "  ipset-all.txt ($ipsetPath): $good already present"
        } else {
            Write-Host "  ipset-all.txt ($ipsetPath): would append $good"
        }
    }
    exit 0
}

Write-Host '[3/5] Updating hosts...'
Copy-Item -Path $hostsPath -Destination "$hostsPath.bak-$stamp"
Write-Host "  Backup: $hostsPath.bak-$stamp"
$cur = Remove-FixBlock -Lines (Get-Content -Path $hostsPath)
Write-HostsAscii -Path $hostsPath -Lines ($cur + $block)
Write-Host "  Added $good for: $($ytimgHosts -join ', ')"

Write-Host '[4/5] Updating ipset-all.txt & flushing DNS...'
if ($zapretRoot) {
    $ipsetPath = Join-Path $zapretRoot 'lists\ipset-all.txt'
    $txt = @(Get-Content -Path $ipsetPath | Where-Object { $_ -ne '' })
    if ($txt -notcontains $good) {
        Copy-Item -Path $ipsetPath -Destination "$ipsetPath.bak-$stamp"
        Write-HostsAscii -Path $ipsetPath -Lines ($txt + $good)
        Write-Host "  Added $good to $ipsetPath (backup: $ipsetPath.bak-$stamp)"
    } else {
        Write-Host "  $good is already in $ipsetPath"
    }
} else {
    Write-Host '  Skipped ipset-all.txt (zapret folder not detected).'
}

ipconfig /flushdns | Out-Null
Write-Host '  DNS cache flushed.'

if (-not $NoRestart) {
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq 'Running') {
        Restart-Service -Name 'zapret' -Force
        Write-Host '  Restarted zapret service.'
    }
}

Write-Host '[5/5] Verifying thumbnails...'
$verified = Test-Thumbnails
Write-Host ''
if ($verified) {
    Write-Host 'Done! Open YouTube and refresh the page with Ctrl+F5.' -ForegroundColor Green
} else {
    Write-Warning 'Some thumbnail checks failed. If you use a browser with custom Secure DNS (DoH), switch it to OS default and retry.'
}
