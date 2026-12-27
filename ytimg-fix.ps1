param(
    [switch]$Remove,
    [switch]$Check,
    [switch]$DryRun,
    [switch]$NoRestart,
    [switch]$YouTubeOnly,
    [switch]$DiscordOnly,
    [switch]$AutoHeal,
    [switch]$InstallTask,
    [switch]$RemoveTask,
    [switch]$FixWarp,
    [switch]$UndoWarp,
    [string]$Site,
    [switch]$TestStrategies,
    [switch]$All,
    [switch]$IPv4Only,
    [switch]$IPv4OnlyRemove,
    [string]$ZapretDir
)

$ErrorActionPreference = 'Stop'

if ($YouTubeOnly -and $DiscordOnly) {
    throw 'Cannot use -YouTubeOnly and -DiscordOnly together.'
}
if ($FixWarp -and $UndoWarp) {
    throw 'Cannot use -FixWarp and -UndoWarp together.'
}

$scriptPath = $MyInvocation.MyCommand.Path
$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $scriptPath }
$hostsPath  = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$beginMark  = '# >>> ytimg-fix begin'
$endMark    = '# <<< ytimg-fix end'
$taskName   = 'ZapretMediaFixAutoHeal'

$ytCoreHosts = @('i.ytimg.com', 'i1.ytimg.com', 'i4.ytimg.com', 'i9.ytimg.com')
$ytOptionalChecks = @(
    @('yt3.ggpht.com', 'https://yt3.ggpht.com/favicon.ico'),
    @('yt4.ggpht.com', 'https://yt4.ggpht.com/favicon.ico'),
    @('yt3.googleusercontent.com', 'https://yt3.googleusercontent.com/favicon.ico'),
    @('s.ytimg.com', 'https://s.ytimg.com/yts/img/favicon-vfl8qSV2F.ico'),
    @('i2.ytimg.com', 'https://i2.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg'),
    @('i3.ytimg.com', 'https://i3.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg')
)
$discordHosts = @(
    'media.discordapp.net',
    'cdn.discordapp.com',
    'images-ext-1.discordapp.net',
    'images-ext-2.discordapp.net',
    'discord.com',
    'canary.discord.com',
    'ptb.discord.com',
    'updates.discord.com'
)
$scriptVersion = 'v2.6.0'
$stateRegPath  = 'HKLM:\SOFTWARE\ytimg-fix'
$svcRegPath    = 'HKLM:\SYSTEM\CurrentControlSet\Services\zapret'
$safetyNetTask = 'ZapretMediaFixSafetyNet'
$userAgent     = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
$browserProcessNames = @('chrome', 'msedge', 'firefox', 'yandexbrowser', 'opera', 'brave', 'vivaldi', 'librewolf', 'waterfox', 'centbrowser', 'chromium', 'thorium', 'iridium', 'coccoc', 'dragon', 'slimjet', 'uran', 'epicbrowser')
$script:LastDiscordOk = $null
$script:DiagIpv6Broken = $false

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
    } elseif ($CmdLine -match '([A-Za-z]:\\[^"]*?\\winws2?\.exe)') {
        $exePath = $Matches[1]
    } elseif ($CmdLine -match '^\s*(\S+)') {
        $exePath = $Matches[1]
    }
    if (-not $exePath) { return $null }
    $binDir = Split-Path -Parent $exePath
    if (-not $binDir) { return $null }
    $parentDir = Split-Path -Parent $binDir
    foreach ($candidate in @($parentDir, $binDir)) {
        if ($candidate -and (Test-Path -LiteralPath (Join-Path $candidate 'lists\ipset-all.txt'))) {
            return $candidate
        }
    }
    return $null
}

function Find-ZapretRoot {
    if (-not [string]::IsNullOrWhiteSpace($ZapretDir)) {
        if (Test-Path -LiteralPath (Join-Path $ZapretDir 'lists\ipset-all.txt')) {
            return $ZapretDir
        }
        Write-Warning "Specified ZapretDir does not contain lists\ipset-all.txt: $ZapretDir"
    }

    if (Test-Path -LiteralPath (Join-Path $scriptRoot 'lists\ipset-all.txt')) {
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

function Merge-UniqueIps {
    param([string[]]$RawIps)
    $list = New-Object System.Collections.Generic.List[string]
    $seen = New-Object System.Collections.Generic.HashSet[string]
    foreach ($ip in $RawIps) {
        if (-not [string]::IsNullOrWhiteSpace($ip)) {
            $trimmed = $ip.Trim()
            if ($seen.Add($trimmed)) {
                $list.Add($trimmed)
            }
        }
    }
    return ,($list.ToArray())
}

function Invoke-CurlCheck {
    param(
        [string]$Url,
        [int]$MinBytes = 0,
        [switch]$HeadOnly,
        [string[]]$AcceptedCodes = @('200'),
        [int]$MaxTimeSec = 6
    )
    $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
    if (-not $curl) {
        return [PSCustomObject]@{ Ok = $false; Code = '000'; Ip = '-'; Bytes = 0; TimeSec = 0.0; Missing = $true }
    }

    $args = @('-4', '--ssl-no-revoke', '--connect-timeout', '4', '--max-time', "$MaxTimeSec", '-s', '-o', 'NUL', '-w', '%{http_code}|%{remote_ip}|%{size_download}|%{time_total}')
    if ($HeadOnly) {
        $args = @('-I') + $args
    }
    $args += $Url

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = & $curl.Source @args 2>$null
        $exit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }

    $parts = ("$raw".Trim() -split '\|')
    $code  = if ($parts.Count -ge 1 -and $parts[0]) { $parts[0].Trim() } else { '000' }
    $ip    = if ($parts.Count -ge 2 -and $parts[1] -and $parts[1].Trim()) { $parts[1].Trim() } else { '-' }
    $bytes = [long]0
    $sec   = [double]0.0
    if ($parts.Count -ge 3) { [void][long]::TryParse($parts[2].Trim(), [ref]$bytes) }
    if ($parts.Count -ge 4) {
        $timeNorm = $parts[3].Trim() -replace ',', '.'
        [void][double]::TryParse($timeNorm, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$sec)
    }

    $ok = ($exit -eq 0 -and ($AcceptedCodes -contains $code) -and $bytes -ge $MinBytes)
    return [PSCustomObject]@{ Ok = $ok; Code = $code; Ip = $ip; Bytes = $bytes; TimeSec = $sec; ExitCode = $exit; Missing = $false }
}

function Test-IpViaDotNetTls {
    param(
        [string]$Ip,
        [string]$TestHost,
        [string]$TestUrl,
        [int]$MinBytes = 1000,
        [int]$TimeoutMs = 5000
    )
    $tcp = $null
    $ssl = $null
    try {
        $uri = [Uri]$TestUrl
        $reqPath = if ($uri.PathAndQuery) { $uri.PathAndQuery } else { '/' }
        $sw = [System.Diagnostics.Stopwatch]::StartNew()

        $tcp = New-Object System.Net.Sockets.TcpClient
        $ar = $tcp.BeginConnect($Ip, 443, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(3500, $false) -or -not $tcp.Connected) {
            throw 'TCP connect timeout'
        }
        $tcp.EndConnect($ar)

        $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false)
        $ssl.ReadTimeout = $TimeoutMs
        $ssl.WriteTimeout = $TimeoutMs
        $tlsProto = [System.Security.Authentication.SslProtocols]::Tls12
        if ([Enum]::GetNames([System.Security.Authentication.SslProtocols]) -contains 'Tls13') {
            $tlsProto = $tlsProto -bor [System.Security.Authentication.SslProtocols]::Tls13
        }
        $ssl.AuthenticateAsClient($TestHost, $null, $tlsProto, $false)

        $req = "GET $reqPath HTTP/1.1`r`nHost: $TestHost`r`nUser-Agent: Mozilla/5.0`r`nAccept-Encoding: identity`r`nConnection: close`r`n`r`n"
        $reqBytes = [System.Text.Encoding]::ASCII.GetBytes($req)
        $ssl.Write($reqBytes, 0, $reqBytes.Length)
        $ssl.Flush()

        $ms = New-Object System.IO.MemoryStream
        $buf = New-Object byte[] 8192
        while ($true) {
            $read = $ssl.Read($buf, 0, $buf.Length)
            if ($read -le 0) { break }
            $ms.Write($buf, 0, $read)
        }
        $sw.Stop()

        $allBytes = $ms.ToArray()
        $hdrEnd = -1
        for ($i = 0; $i -le ($allBytes.Length - 4); $i++) {
            if ($allBytes[$i] -eq 13 -and $allBytes[$i + 1] -eq 10 -and $allBytes[$i + 2] -eq 13 -and $allBytes[$i + 3] -eq 10) {
                $hdrEnd = $i + 4
                break
            }
        }
        if ($hdrEnd -lt 0) {
            return [PSCustomObject]@{ Ip = $Ip; Ok = $false; Code = '000'; Bytes = 0; TimeSec = 999.0; ExitCode = -1 }
        }
        $hdrText = [System.Text.Encoding]::ASCII.GetString($allBytes, 0, $hdrEnd)
        $code = '000'
        if ($hdrText -match '^HTTP/\d\.\d\s+(\d{3})') { $code = $Matches[1] }
        $bodyLen = $allBytes.Length - $hdrEnd
        $sec = [math]::Round($sw.Elapsed.TotalSeconds, 3)
        $ok = ($code -eq '200' -and $bodyLen -ge $MinBytes)
        return [PSCustomObject]@{ Ip = $Ip; Ok = $ok; Code = $code; Bytes = $bodyLen; TimeSec = $sec; ExitCode = 0 }
    } catch {
        return [PSCustomObject]@{ Ip = $Ip; Ok = $false; Code = '000'; Bytes = 0; TimeSec = 999.0; ExitCode = -1 }
    } finally {
        if ($ssl) { try { $ssl.Close() } catch {} }
        if ($tcp) { try { $tcp.Close() } catch {} }
    }
}

function Find-FastestIp {
    param(
        [string[]]$Candidates,
        [string]$TestHost,
        [string]$TestUrl,
        [int]$MinBytes = 1000,
        [int]$MaxConcurrency = 6,
        [int]$MaxTimeSec = 7
    )
    $working = @()
    $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
    if ($curl) {
        $pool = [runspacefactory]::CreateRunspacePool(1, $MaxConcurrency)
        $pool.Open()
        $jobs = @()

        $workerScript = {
            param($CurlPath, $Ip, $HostHeader, $Url, $MinSize, $TimeoutSec)
            $ErrorActionPreference = 'Continue'
            $raw = & $CurlPath -4 --ssl-no-revoke --connect-timeout 4 --max-time $TimeoutSec -s --resolve "${HostHeader}:443:${Ip}" -o NUL -w "%{http_code} %{size_download} %{time_total}" $Url 2>$null
            $exit = $LASTEXITCODE
            $parts = ("$raw".Trim() -split '\s+')
            $code  = if ($parts.Count -ge 1 -and $parts[0]) { $parts[0] } else { '000' }
            $bytes = [long]0
            $sec   = [double]999.0
            if ($parts.Count -ge 2) { [void][long]::TryParse($parts[1], [ref]$bytes) }
            if ($parts.Count -ge 3) {
                $timeNorm = $parts[2] -replace ',', '.'
                [void][double]::TryParse($timeNorm, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$sec)
            }
            $ok = ($exit -eq 0 -and $code -eq '200' -and $bytes -ge $MinSize)
            return [PSCustomObject]@{
                Ip       = $Ip
                Ok       = $ok
                Code     = $code
                Bytes    = $bytes
                TimeSec  = $sec
                ExitCode = $exit
            }
        }

        try {
            foreach ($ip in $Candidates) {
                $ps = [powershell]::Create()
                $ps.RunspacePool = $pool
                [void]$ps.AddScript($workerScript).AddArgument($curl.Source).AddArgument($ip).AddArgument($TestHost).AddArgument($TestUrl).AddArgument($MinBytes).AddArgument($MaxTimeSec)
                $jobs += [PSCustomObject]@{ Pipe = $ps; Handle = $ps.BeginInvoke() }
            }

            $results = @()
            foreach ($j in $jobs) {
                try {
                    $res = $j.Pipe.EndInvoke($j.Handle)
                    if ($res) { $results += $res }
                } catch {
                    # ignore individual probe failure
                } finally {
                    $j.Pipe.Dispose()
                }
            }
        } finally {
            $pool.Close()
            $pool.Dispose()
        }

        foreach ($r in $results) {
            if ($r.Ok) {
                $ms = [int][math]::Round($r.TimeSec * 1000)
                $kb = [int][math]::Round($r.Bytes / 1024)
                Write-Host "  $($r.Ip) -> OK (${ms} ms, ${kb} KB)" -ForegroundColor Green
                $working += $r
            } else {
                Write-Host "  $($r.Ip) -> failed (HTTP $($r.Code), curl=$($r.ExitCode))" -ForegroundColor DarkGray
            }
        }
    }

    if ($working.Count -eq 0) {
        if ($curl) {
            Write-Host '  curl checks returned no working IPs; trying .NET TLS fallback...' -ForegroundColor Yellow
        } else {
            Write-Host '  curl.exe not found; using .NET TLS fallback...' -ForegroundColor Yellow
        }
        foreach ($ip in $Candidates) {
            $r = Test-IpViaDotNetTls -Ip $ip -TestHost $TestHost -TestUrl $TestUrl -MinBytes $MinBytes -TimeoutMs ($MaxTimeSec * 1000)
            if ($r.Ok) {
                $ms = [int][math]::Round($r.TimeSec * 1000)
                $kb = [int][math]::Round($r.Bytes / 1024)
                Write-Host "  [fallback] $($r.Ip) -> OK (${ms} ms, ${kb} KB)" -ForegroundColor Green
                $working += $r
            } else {
                Write-Host "  [fallback] $($r.Ip) -> failed (HTTP $($r.Code))" -ForegroundColor DarkGray
            }
        }
    }

    if ($working.Count -eq 0) { return $null }
    $best = $working | Sort-Object TimeSec | Select-Object -First 1
    return $best
}

function Write-AsciiLines {
    param([string]$Path, [string[]]$Lines)
    $wasReadOnly = $false
    if (Test-Path -LiteralPath $Path) {
        $item = Get-Item -LiteralPath $Path -Force
        $wasReadOnly = $item.IsReadOnly
        if ($wasReadOnly) {
            $item.IsReadOnly = $false
        }
    } else {
        $parent = Split-Path -Parent $Path
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            [void](New-Item -ItemType Directory -Path $parent -Force)
        }
    }
    try {
        [System.IO.File]::WriteAllLines($Path, [string[]]$Lines, [System.Text.Encoding]::ASCII)
    } finally {
        if ($wasReadOnly) {
            try { (Get-Item -LiteralPath $Path -Force).IsReadOnly = $true } catch {}
        }
    }
}

function Find-WarpCli {
    $candidates = @()
    if ($env:ProgramFiles) {
        $candidates += (Join-Path $env:ProgramFiles 'Cloudflare\Cloudflare WARP\warp-cli.exe')
    }
    $pf86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if ($pf86) {
        $candidates += (Join-Path $pf86 'Cloudflare\Cloudflare WARP\warp-cli.exe')
    }
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) {
            return $c
        }
    }
    $cmd = Get-Command 'warp-cli.exe' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Invoke-WarpCli {
    param([string]$WarpCli, [string[]]$Arguments)
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $WarpCli @Arguments 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $lines = @($out | ForEach-Object { "$_".TrimEnd() } | Where-Object { $_ -ne '' })
    return [PSCustomObject]@{
        ExitCode = $code
        Output   = $lines
    }
}

function Get-WarpSettingsInfo {
    param([string]$WarpCli)
    $st = Invoke-WarpCli -WarpCli $WarpCli -Arguments @('status')
    $cf = Invoke-WarpCli -WarpCli $WarpCli -Arguments @('settings')

    $statusText = 'Unknown'
    foreach ($line in $st.Output) {
        if ($line -match '^Status update:\s*(.+)$') {
            $statusText = $Matches[1].Trim()
            break
        }
    }

    $protocol = 'Unknown'
    $mode = 'Unknown'
    foreach ($line in $cf.Output) {
        if ($line -match 'WARP tunnel protocol:\s*(.+)$') {
            $protocol = $Matches[1].Trim()
        } elseif ($line -match '(?:^|\t|\))\s*Mode:\s*(.+)$') {
            $mode = $Matches[1].Trim()
        }
    }

    return [PSCustomObject]@{
        Status   = $statusText
        Protocol = $protocol
        Mode     = $mode
    }
}

function Find-ActiveVpnAdapters {
    $names = New-Object System.Collections.Generic.List[string]
    try {
        $up = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' }
        foreach ($ad in $up) {
            if ($ad.InterfaceDescription -match 'VirtualBox|VMware|Hyper-V|Loopback|Npcap') { continue }
            if ($ad.InterfaceDescription -match 'Wintun|WireGuard|TAP-Windows|OpenVPN|Cloudflare WARP|Amnezia|Proton|Outline|Radmin|Tailscale|ZeroTier|Tun' -or
                $ad.Name -match 'VPN|WARP|WireGuard|Amnezia|Outline') {
                $names.Add($ad.Name)
            }
        }
    } catch {}
    return ,($names.ToArray())
}

function Get-ConflictingHostsEntries {
    param([string[]]$Lines, [string[]]$TargetHosts)
    $targetSet = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($h in $TargetHosts) { [void]$targetSet.Add($h) }

    $conflicts = @()
    $inOwn = $false
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $raw = $Lines[$i]
        if ($raw -eq $beginMark) { $inOwn = $true; continue }
        if ($raw -eq $endMark)   { $inOwn = $false; continue }
        if ($inOwn) { continue }

        $noComment = ($raw -replace '#.*$', '').Trim()
        if ([string]::IsNullOrWhiteSpace($noComment)) { continue }
        $tokens = $noComment -split '\s+'
        if ($tokens.Count -lt 2) { continue }

        $matched = @()
        for ($j = 1; $j -lt $tokens.Count; $j++) {
            if ($targetSet.Contains($tokens[$j])) {
                $matched += $tokens[$j]
            }
        }
        if ($matched.Count -gt 0) {
            $conflicts += [PSCustomObject]@{
                LineNumber   = ($i + 1)
                Line         = $raw.Trim()
                MatchedHosts = $matched
            }
        }
    }
    return $conflicts
}

function CommentOut-ConflictingHostsEntries {
    param([string[]]$Lines, [string[]]$TargetHosts)
    $targetSet = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($h in $TargetHosts) { [void]$targetSet.Add($h) }

    $out = New-Object System.Collections.Generic.List[string]
    $disabledLines = New-Object System.Collections.Generic.List[string]
    $inOwn = $false
    foreach ($raw in $Lines) {
        if ($raw -eq $beginMark) { $inOwn = $true; $out.Add($raw); continue }
        if ($raw -eq $endMark)   { $inOwn = $false; $out.Add($raw); continue }
        if ($inOwn) { $out.Add($raw); continue }

        $noComment = ($raw -replace '#.*$', '').Trim()
        $hasMatch = $false
        if (-not [string]::IsNullOrWhiteSpace($noComment)) {
            $tokens = $noComment -split '\s+'
            if ($tokens.Count -ge 2) {
                for ($j = 1; $j -lt $tokens.Count; $j++) {
                    if ($targetSet.Contains($tokens[$j])) { $hasMatch = $true; break }
                }
            }
        }
        if ($hasMatch) {
            $out.Add("# [ytimg-fix disabled duplicate] $raw")
            $disabledLines.Add($raw.Trim())
        } else {
            $out.Add($raw)
        }
    }
    return [PSCustomObject]@{
        Lines         = $out.ToArray()
        DisabledCount = $disabledLines.Count
        DisabledLines = $disabledLines.ToArray()
    }
}

function Test-Win11SystemDoh {
    try {
        $base = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters'
        if (-not (Test-Path -LiteralPath $base)) { return $false }
        $ifKeys = Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue
        foreach ($k in $ifKeys) {
            $dohRoot = Join-Path $k.PSPath 'DohInterfaceSettings\Doh'
            if (Test-Path -LiteralPath $dohRoot) {
                $servers = Get-ChildItem -LiteralPath $dohRoot -ErrorAction SilentlyContinue
                foreach ($s in $servers) {
                    $props = Get-ItemProperty -LiteralPath $s.PSPath -ErrorAction SilentlyContinue
                    if ($props) {
                        $flags = 0
                        if ($null -ne $props.DohFlags) { $flags = [int]$props.DohFlags }
                        if ((($flags -band 1) -ne 0) -or -not [string]::IsNullOrWhiteSpace($props.DohTemplate)) {
                            return $true
                        }
                    }
                }
            }
        }
    } catch {}
    return $false
}

function Merge-PortTokenList {
    param([string]$Existing, [string[]]$RequiredTokens)
    if ([string]::IsNullOrWhiteSpace($Existing) -or $Existing.Trim() -eq '12') {
        return ($RequiredTokens -join ',')
    }

    $intervals = New-Object System.Collections.Generic.List[object]
    $rawTokens = @()
    foreach ($tok in ($Existing -split ',')) {
        $t = $tok.Trim()
        if ($t -and $t -ne '12') { $rawTokens += $t }
    }
    foreach ($tok in $RequiredTokens) {
        $t = $tok.Trim()
        if ($t -and $t -ne '12') { $rawTokens += $t }
    }

    foreach ($t in $rawTokens) {
        if ($t -match '^(\d+)$') {
            $p = [int]$Matches[1]
            $intervals.Add([PSCustomObject]@{ Lo = $p; Hi = $p })
        } elseif ($t -match '^(\d+)-(\d+)$') {
            $lo = [int]$Matches[1]; $hi = [int]$Matches[2]
            if ($lo -gt $hi) { $tmp = $lo; $lo = $hi; $hi = $tmp }
            $intervals.Add([PSCustomObject]@{ Lo = $lo; Hi = $hi })
        }
    }
    if ($intervals.Count -eq 0) { return ($RequiredTokens -join ',') }

    $sorted = $intervals | Sort-Object Lo, Hi
    $merged = New-Object System.Collections.Generic.List[object]
    $curLo = $sorted[0].Lo
    $curHi = $sorted[0].Hi
    for ($i = 1; $i -lt $sorted.Count; $i++) {
        $next = $sorted[$i]
        if ($next.Lo -le ($curHi + 1)) {
            if ($next.Hi -gt $curHi) { $curHi = $next.Hi }
        } else {
            $merged.Add([PSCustomObject]@{ Lo = $curLo; Hi = $curHi })
            $curLo = $next.Lo
            $curHi = $next.Hi
        }
    }
    $merged.Add([PSCustomObject]@{ Lo = $curLo; Hi = $curHi })

    $outTokens = foreach ($m in $merged) {
        if ($m.Lo -eq $m.Hi) { "$($m.Lo)" } else { "$($m.Lo)-$($m.Hi)" }
    }
    return ($outTokens -join ',')
}

function Update-ZapretServiceImagePathForWarp {
    param([string]$ImagePath)
    $updated = $ImagePath
    $reqTcp = @('853')
    $reqUdp = @('500', '854-995', '1002-7559')

    $updated = [regex]::Replace($updated, '(--wf-tcp(?:-out)?=)([^\s]+)', {
        param($m)
        $merged = Merge-PortTokenList -Existing $m.Groups[2].Value -RequiredTokens $reqTcp
        return $m.Groups[1].Value + $merged
    })

    $updated = [regex]::Replace($updated, '(--wf-udp(?:-out)?=)([^\s]+)', {
        param($m)
        $merged = Merge-PortTokenList -Existing $m.Groups[2].Value -RequiredTokens $reqUdp
        return $m.Groups[1].Value + $merged
    })

    if ($updated -match '--name="GameFilter TCP"\s+--filter-tcp=') {
        $updated = [regex]::Replace($updated, '(--name="GameFilter TCP"\s+--filter-tcp=)([^\s]+)', {
            param($m)
            $merged = Merge-PortTokenList -Existing $m.Groups[2].Value -RequiredTokens $reqTcp
            return $m.Groups[1].Value + $merged
        })
    } else {
        $updated = [regex]::Replace($updated, '(--filter-tcp=)(12)(?=\s|$)', {
            param($m)
            return $m.Groups[1].Value + ($reqTcp -join ',')
        })
    }

    if ($updated -match '--name="GameFilter UDP"\s+--filter-udp=') {
        $updated = [regex]::Replace($updated, '(--name="GameFilter UDP"\s+--filter-udp=)([^\s]+)', {
            param($m)
            $merged = Merge-PortTokenList -Existing $m.Groups[2].Value -RequiredTokens $reqUdp
            return $m.Groups[1].Value + $merged
        })
    } else {
        $updated = [regex]::Replace($updated, '(--filter-udp=)(12)(?=\s|$)', {
            param($m)
            return $m.Groups[1].Value + ($reqUdp -join ',')
        })
    }

    return [PSCustomObject]@{
        Updated = $updated
        Changed = ($updated -ne $ImagePath)
    }
}

function Invoke-FixWarp {
    param([switch]$IsDryRun)

    $warpCli = Find-WarpCli
    $zapretRoot = Find-ZapretRoot
    if (-not $warpCli -and -not $zapretRoot) {
        throw 'Neither Cloudflare WARP (warp-cli.exe) nor zapret was detected.'
    }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    Write-Host '[1/3] Checking Cloudflare WARP & zapret...'
    Write-Host "  WARP CLI : $(if ($warpCli) { $warpCli } else { 'not installed' })"
    Write-Host "  zapret   : $(if ($zapretRoot) { $zapretRoot } else { 'not detected' })"

    if ($warpCli) {
        $info = Get-WarpSettingsInfo -WarpCli $warpCli
        Write-Host '[2/3] Configuring Cloudflare WARP (WireGuard + warp+doh, keeping disconnected)...'
        Write-Host "  Current  : status=$($info.Status), protocol=$($info.Protocol), mode=$($info.Mode)"
        if ($IsDryRun) {
            Write-Host '  [DryRun] Would run: warp-cli tunnel protocol set WireGuard'
            Write-Host '  [DryRun] Would run: warp-cli mode warp+doh'
            Write-Host '  [DryRun] Would run: warp-cli tunnel endpoint reset'
            Write-Host '  [DryRun] Would run: warp-cli tunnel masque-options reset'
        } else {
            $cmds = @(
                @('tunnel', 'protocol', 'set', 'WireGuard'),
                @('mode', 'warp+doh'),
                @('tunnel', 'endpoint', 'reset'),
                @('tunnel', 'masque-options', 'reset')
            )
            foreach ($c in $cmds) {
                $r = Invoke-WarpCli -WarpCli $warpCli -Arguments $c
                if ($r.ExitCode -ne 0) {
                    Write-Warning "  warp-cli $($c -join ' ') returned exit code $($r.ExitCode): $($r.Output -join ' ')"
                }
            }
            $after = Get-WarpSettingsInfo -WarpCli $warpCli
            Write-Host "  Applied  : protocol=$($after.Protocol), mode=$($after.Mode)" -ForegroundColor Green
        }
    } else {
        Write-Host '[2/3] Skipping warp-cli configuration (warp-cli.exe not found).'
    }

    Write-Host '[3/3] Updating zapret rules for Cloudflare WARP (WireGuard UDP + DoT 853)...'
    if ($zapretRoot) {
        $ipsetPath = Join-Path $zapretRoot 'lists\ipset-all.txt'
        $warpIps = @('162.159.192.0/20', '188.114.96.0/22', '162.159.36.1', '162.159.46.1', '1.1.1.1', '1.0.0.1')
        $curIpset = @(Get-Content -LiteralPath $ipsetPath -ErrorAction SilentlyContinue | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
        $missingIps = @($warpIps | Where-Object { $curIpset -notcontains $_ })
        if ($missingIps.Count -gt 0) {
            if ($IsDryRun) {
                Write-Host "  [DryRun] Would append to ipset-all.txt: $($missingIps -join ', ')"
            } else {
                Copy-Item -LiteralPath $ipsetPath -Destination "$ipsetPath.bak-$stamp"
                Write-AsciiLines -Path $ipsetPath -Lines ($curIpset + $missingIps)
                Write-Host "  Added to ipset-all.txt: $($missingIps -join ', ') (backup: $ipsetPath.bak-$stamp)"
            }
        } else {
            Write-Host '  WARP & Cloudflare DNS IPs already present in ipset-all.txt.'
        }

        $utilsDir = Join-Path $zapretRoot 'utils'
        $gfPath = Join-Path $utilsDir 'game_filter.enabled'
        $gfBak = Join-Path $utilsDir 'game_filter.enabled.warp-bak'
        $gfAbsent = Join-Path $utilsDir 'game_filter.enabled.warp-absent'

        $curTcp = ''; $curUdp = ''
        if (Test-Path -LiteralPath $gfPath) {
            foreach ($line in (Get-Content -LiteralPath $gfPath -ErrorAction SilentlyContinue)) {
                if ($line -match '^\s*tcp\s*=\s*(.+)$') { $curTcp = $Matches[1].Trim() }
                elseif ($line -match '^\s*udp\s*=\s*(.+)$') { $curUdp = $Matches[1].Trim() }
            }
        }
        $newTcp = Merge-PortTokenList -Existing $curTcp -RequiredTokens @('853')
        $newUdp = Merge-PortTokenList -Existing $curUdp -RequiredTokens @('500', '854-995', '1002-7559')
        $gfLines = @('mode=all', "tcp=$newTcp", "udp=$newUdp")

        if ($IsDryRun) {
            Write-Host "  [DryRun] Would set $gfPath -> $($gfLines -join '; ')"
        } else {
            if (-not (Test-Path -LiteralPath $utilsDir)) {
                [void](New-Item -ItemType Directory -Path $utilsDir -Force)
            }
            if ((Test-Path -LiteralPath $gfPath) -and -not (Test-Path -LiteralPath $gfBak) -and -not (Test-Path -LiteralPath $gfAbsent)) {
                Copy-Item -LiteralPath $gfPath -Destination $gfBak
            } elseif (-not (Test-Path -LiteralPath $gfPath) -and -not (Test-Path -LiteralPath $gfBak) -and -not (Test-Path -LiteralPath $gfAbsent)) {
                Write-AsciiLines -Path $gfAbsent -Lines @('absent')
            }
            Write-AsciiLines -Path $gfPath -Lines $gfLines
            Write-Host "  Updated game_filter.enabled (tcp=$newTcp; udp=$newUdp)."
        }

        $regPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\zapret'
        $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
        if ($svc -and (Test-Path -LiteralPath $regPath)) {
            $curImg = (Get-ItemProperty -LiteralPath $regPath -Name 'ImagePath' -ErrorAction SilentlyContinue).ImagePath
            if ($curImg) {
                $imgRes = Update-ZapretServiceImagePathForWarp -ImagePath $curImg
                if ($imgRes.Changed) {
                    $imgBak = Join-Path $utilsDir 'zapret-warp-imagepath.bak.txt'
                    if ($IsDryRun) {
                        Write-Host "  [DryRun] Would update zapret service ImagePath (save backup to $imgBak) and restart zapret."
                    } else {
                        if (-not (Test-Path -LiteralPath $imgBak)) {
                            [System.IO.File]::WriteAllText($imgBak, $curImg, [System.Text.Encoding]::UTF8)
                        }
                        Set-ItemProperty -LiteralPath $regPath -Name 'ImagePath' -Value $imgRes.Updated
                        Write-Host "  Updated zapret service ImagePath (backup: $imgBak)."

                        if (-not $NoRestart -and $svc.Status -eq 'Running') {
                            try {
                                Restart-Service -Name 'zapret' -Force -ErrorAction Stop
                                Start-Sleep -Seconds 2
                                $afterSvc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
                                if (-not $afterSvc -or $afterSvc.Status -ne 'Running') {
                                    throw 'zapret service did not stay Running after restart.'
                                }
                                Write-Host '  Restarted zapret service cleanly.' -ForegroundColor Green
                            } catch {
                                Write-Warning "zapret restart check failed ($($_.Exception.Message)). Rolling back ImagePath..."
                                $origImg = [System.IO.File]::ReadAllText($imgBak, [System.Text.Encoding]::UTF8)
                                Set-ItemProperty -LiteralPath $regPath -Name 'ImagePath' -Value $origImg
                                Restart-Service -Name 'zapret' -Force -ErrorAction SilentlyContinue
                                throw 'Rolled back zapret service ImagePath after restart failure.'
                            }
                        }
                    }
                } else {
                    Write-Host '  zapret service ImagePath already covers WARP ports.'
                }
            }
        } else {
            Write-Host '  Note: zapret is not installed as a Windows service. If you launch zapret via .bat, enable GameFilter (TCP 853, UDP 500,854-995,1002-7559) and restart its window.' -ForegroundColor Yellow
        }
    } else {
        Write-Host '  Skipped zapret rules (zapret folder not detected).'
    }

    Write-Host ''
    if (-not $IsDryRun) {
        Write-Host 'Done! To test Cloudflare WARP:' -ForegroundColor Green
        Write-Host '  1. Disconnect any other VPN first.'
        Write-Host '  2. Wait ~15-20s if you use an auto VPN/zapret switcher so zapret is Running.'
        Write-Host '  3. Connect in Cloudflare WARP (mode is set to 1.1.1.1 with WARP / HTTPS).'
        Write-Host '  Tip: If default WARP server is still blocked by your ISP, try: warp-cli tunnel endpoint set 162.159.193.1:2408 (or AmneziaWG).'
    }
}

function Invoke-UndoWarp {
    param([switch]$IsDryRun)

    $warpCli = Find-WarpCli
    $zapretRoot = Find-ZapretRoot

    if ($warpCli) {
        Write-Host '[1/2] Resetting Cloudflare WARP protocol/mode overrides...'
        if ($IsDryRun) {
            Write-Host '  [DryRun] Would run: warp-cli tunnel protocol reset, mode warp, tunnel endpoint reset, tunnel masque-options reset'
        } else {
            foreach ($c in @(
                @('tunnel', 'protocol', 'reset'),
                @('mode', 'warp'),
                @('tunnel', 'endpoint', 'reset'),
                @('tunnel', 'masque-options', 'reset')
            )) {
                [void](Invoke-WarpCli -WarpCli $warpCli -Arguments $c)
            }
            Write-Host '  Cloudflare WARP settings reset to defaults.'
        }
    } else {
        Write-Host '[1/2] warp-cli.exe not found; skipping WARP reset.'
    }

    Write-Host '[2/2] Restoring zapret service & GameFilter backups (if any)...'
    if ($zapretRoot) {
        $utilsDir = Join-Path $zapretRoot 'utils'
        $gfPath = Join-Path $utilsDir 'game_filter.enabled'
        $gfBak = Join-Path $utilsDir 'game_filter.enabled.warp-bak'
        $gfAbsent = Join-Path $utilsDir 'game_filter.enabled.warp-absent'
        $imgBak = Join-Path $utilsDir 'zapret-warp-imagepath.bak.txt'
        if (-not (Test-Path -LiteralPath $imgBak)) {
            $altImgBak = Join-Path $utilsDir 'zapret-imagepath.bak.txt'
            if (Test-Path -LiteralPath $altImgBak) { $imgBak = $altImgBak }
        }

        if ($IsDryRun) {
            if (Test-Path -LiteralPath $imgBak) { Write-Host "  [DryRun] Would restore ImagePath from $imgBak" }
            if (Test-Path -LiteralPath $gfBak)  { Write-Host "  [DryRun] Would restore $gfPath from $gfBak" }
            if (Test-Path -LiteralPath $gfAbsent) { Write-Host "  [DryRun] Would remove $gfPath" }
            return
        }

        if (Test-Path -LiteralPath $gfBak) {
            Copy-Item -LiteralPath $gfBak -Destination $gfPath -Force
            Remove-Item -LiteralPath $gfBak -Force
            Write-Host '  Restored utils\game_filter.enabled from backup.'
        } elseif (Test-Path -LiteralPath $gfAbsent) {
            if (Test-Path -LiteralPath $gfPath) { Remove-Item -LiteralPath $gfPath -Force }
            Remove-Item -LiteralPath $gfAbsent -Force
            Write-Host '  Removed utils\game_filter.enabled.'
        }

        $regPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\zapret'
        $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
        if ($svc -and (Test-Path -LiteralPath $imgBak) -and (Test-Path -LiteralPath $regPath)) {
            $origImg = [System.IO.File]::ReadAllText($imgBak, [System.Text.Encoding]::UTF8)
            Set-ItemProperty -LiteralPath $regPath -Name 'ImagePath' -Value $origImg
            Remove-Item -LiteralPath $imgBak -Force
            Write-Host '  Restored zapret service ImagePath from backup.'
            if (-not $NoRestart -and $svc.Status -eq 'Running') {
                Restart-Service -Name 'zapret' -Force
                Write-Host '  Restarted zapret service.'
            }
        }
    } else {
        Write-Host '  zapret folder not detected; nothing to restore.'
    }
}

function Read-YesNo {
    param([string]$Prompt, [switch]$DefaultYes)
    if ($AutoHeal) { return $false }
    try {
        if ([Console]::IsInputRedirected -or -not [Environment]::UserInteractive) { return $false }
    } catch {
        return $false
    }
    $suffix = if ($DefaultYes) { '[Y/N] (Enter = Y)' } else { '[Y/N] (Enter = N)' }
    $ans = ''
    try { $ans = [string](Read-Host "$Prompt $suffix") } catch { return $false }
    if ([string]::IsNullOrWhiteSpace($ans)) { return [bool]$DefaultYes }
    $a = $ans.Trim().ToLower()
    $yes = @('y', 'yes', ([string][char]0x0434), ([string][char]0x0434 + [char]0x0430))
    return ($yes -contains $a)
}

function Get-BlockHostEntries {
    param([string[]]$Lines)
    $entries = @()
    $inOwn = $false
    foreach ($raw in $Lines) {
        if ($raw -eq $beginMark) { $inOwn = $true; continue }
        if ($raw -eq $endMark)   { $inOwn = $false; continue }
        if (-not $inOwn) { continue }
        $tokens = (($raw -replace '#.*$', '').Trim() -split '\s+')
        if ($tokens.Count -ge 2) {
            $entries += [PSCustomObject]@{ Ip = $tokens[0]; Host = $tokens[1] }
        }
    }
    return $entries
}

function Get-RunningBrowsers {
    $found = New-Object System.Collections.Generic.List[string]
    try {
        $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $browserProcessNames -contains ("$($_.ProcessName)").ToLower() })
        foreach ($g in ($procs | Group-Object ProcessName)) { $found.Add(("$($g.Name)").ToLower()) }
    } catch {}
    return ,($found.ToArray())
}

function Close-BrowsersGracefully {
    param([string[]]$Names)
    $targets = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        ($Names -contains ("$($_.ProcessName)").ToLower()) -and ($_.MainWindowHandle -ne [IntPtr]::Zero)
    })
    foreach ($p in $targets) {
        try { [void]$p.CloseMainWindow() } catch {}
    }
    $left = $targets
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 12000) {
        Start-Sleep -Milliseconds 500
        $left = @($targets | Where-Object { try { -not $_.HasExited } catch { $false } })
        if ($left.Count -eq 0) { break }
    }
    $still = @($left | ForEach-Object { ("$($_.ProcessName)").ToLower() } | Select-Object -Unique)
    return ,$still
}

function Get-StateValue {
    param([string]$Name)
    try {
        if (Test-Path -LiteralPath $stateRegPath) {
            $v = (Get-ItemProperty -LiteralPath $stateRegPath -Name $Name -ErrorAction SilentlyContinue).$Name
            return [string]$v
        }
    } catch {}
    return ''
}

function Set-StateValue {
    param([string]$Name, [string]$Value)
    if (-not (Test-Path -LiteralPath $stateRegPath)) { [void](New-Item -Path $stateRegPath -Force) }
    if ([string]::IsNullOrEmpty($Value)) {
        Remove-ItemProperty -LiteralPath $stateRegPath -Name $Name -ErrorAction SilentlyContinue
    } else {
        [void](New-ItemProperty -Path $stateRegPath -Name $Name -Value $Value -PropertyType String -Force)
    }
}

function Invoke-IPv4Only {
    param([switch]$Disable, [switch]$IsDryRun)

    if ($Disable) {
        $saved = Get-StateValue -Name 'IPv6DisabledOn'
        $names = @($saved -split ';' | Where-Object { $_ } | ForEach-Object { $_.Trim() })
        if ($names.Count -eq 0) {
            $names = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
            Write-Host 'No ytimg-fix state found; re-enabling IPv6 on all physical adapters.' -ForegroundColor Yellow
        }
        if ($IsDryRun) {
            Write-Host "[DryRun] Would re-enable IPv6 (ms_tcpip6 binding) on: $($names -join ', ')"
            return
        }
        foreach ($n in $names) {
            try {
                Enable-NetAdapterBinding -Name $n -ComponentID 'ms_tcpip6' -Confirm:$false -ErrorAction Stop
                Write-Host "  Re-enabled IPv6 on '$n'" -ForegroundColor Green
            } catch {
                Write-Warning "  Could not enable IPv6 on '${n}': $($_.Exception.Message)"
            }
        }
        Set-StateValue -Name 'IPv6DisabledOn' -Value ''
        ipconfig /flushdns | Out-Null
        Write-Host 'Done: IPv4-only mode is OFF.'
        return
    }

    $targets = @()
    foreach ($ad in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
        $b = Get-NetAdapterBinding -Name $ad.Name -ComponentID 'ms_tcpip6' -ErrorAction SilentlyContinue
        if ($b -and $b.Enabled) { $targets += $ad }
    }
    if ($targets.Count -eq 0) {
        Write-Host 'IPv6 is already disabled on all active physical adapters (IPv4-only mode is on).'
        return
    }
    if ($IsDryRun) {
        Write-Host "[DryRun] Would disable IPv6 (ms_tcpip6 binding) on: $(($targets | ForEach-Object { $_.Name }) -join ', ')"
        return
    }
    $done = @()
    foreach ($ad in $targets) {
        try {
            Disable-NetAdapterBinding -Name $ad.Name -ComponentID 'ms_tcpip6' -Confirm:$false -ErrorAction Stop
            $done += $ad.Name
            Write-Host "  Disabled IPv6 on '$($ad.Name)' ($($ad.InterfaceDescription))" -ForegroundColor Green
        } catch {
            Write-Warning "  Could not disable IPv6 on '$($ad.Name)': $($_.Exception.Message)"
        }
    }
    if ($done.Count -gt 0) {
        $prev = Get-StateValue -Name 'IPv6DisabledOn'
        $merged = @((@($prev -split ';' | Where-Object { $_ }) + $done) | Select-Object -Unique)
        Set-StateValue -Name 'IPv6DisabledOn' -Value ($merged -join ';')
        ipconfig /flushdns | Out-Null
        Write-Host "Done: IPv4-only mode is ON ($($done -join ', ')). Undo any time: ytimg-fix.bat ipv4-remove" -ForegroundColor Green
    }
}

function Resolve-DohAddresses {
    param([string]$Name)
    $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
    if (-not $curl) { return @() }
    $urls = @("https://cloudflare-dns.com/dns-query?name=$Name&type=A", "https://dns.google/resolve?name=$Name&type=A")
    foreach ($u in $urls) {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $raw = & $curl.Source -4 -s --ssl-no-revoke --connect-timeout 4 --max-time 8 -H 'accept: application/dns-json' $u 2>$null
            $exit = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevEap
        }
        if ($exit -eq 0 -and "$raw") {
            try {
                $j = ("$raw" | ConvertFrom-Json)
                $ips = @($j.Answer | Where-Object { $_.type -eq 1 } | ForEach-Object { "$($_.data)".Trim() })
                if ($ips.Count -gt 0) { return $ips }
            } catch {}
        }
    }
    return @()
}

function Invoke-HttpProbe {
    param([string]$HostName, [string]$Ip, [string]$Url, [int]$MaxTimeSec = 10, [switch]$Insecure)
    $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
    if (-not $curl) { return $null }
    $a = @('-4', '-s', '--ssl-no-revoke', '-A', $userAgent, '--connect-timeout', '5', '--max-time', "$MaxTimeSec", '-r', '0-299', '-i', '--resolve', "${HostName}:443:${Ip}")
    if ($Insecure) { $a += '-k' }
    $a += @('-w', "`n__YTF__%{http_code}|%{time_connect}|%{time_appconnect}|%{time_total}", $Url)
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $rawLines = & $curl.Source @a 2>$null
        $exit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $text = (@($rawLines | ForEach-Object { "$_" }) -join "`n")
    $idx = $text.LastIndexOf('__YTF__')
    $head = ''
    $stat = $text
    if ($idx -ge 0) {
        $head = $text.Substring(0, $idx)
        $stat = $text.Substring($idx + 7)
    }
    $p = ($stat.Trim() -split '\|')
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $code = if ($p.Count -ge 1 -and $p[0]) { $p[0] } else { '000' }
    $conn = [double]0; $tls = [double]0; $total = [double]0
    if ($p.Count -ge 2) { [void][double]::TryParse(($p[1] -replace ',', '.'), [System.Globalization.NumberStyles]::Float, $inv, [ref]$conn) }
    if ($p.Count -ge 3) { [void][double]::TryParse(($p[2] -replace ',', '.'), [System.Globalization.NumberStyles]::Float, $inv, [ref]$tls) }
    if ($p.Count -ge 4) { [void][double]::TryParse(($p[3] -replace ',', '.'), [System.Globalization.NumberStyles]::Float, $inv, [ref]$total) }
    return [PSCustomObject]@{ Code = $code; Exit = $exit; Conn = $conn; Tls = $tls; Total = $total; Head = $head }
}

function Test-TcpPortOpen {
    param([string]$Ip, [int]$Port = 443, [int]$TimeoutMs = 3500)
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($Ip, $Port, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne($TimeoutMs, $false) -and $c.Connected) { $c.EndConnect($ar); return $true }
        return $false
    } catch {
        return $false
    } finally {
        $c.Close()
    }
}

function Add-ZapretListsForHost {
    param([string]$ZapretRoot, [string]$HostName, [string[]]$Ips, [string]$Stamp, [switch]$IsDryRun)
    $changes = @()
    $listsDir = Join-Path $ZapretRoot 'lists'
    $lgu = Join-Path $listsDir 'list-general-user.txt'
    $existing = @()
    if (Test-Path -LiteralPath $lgu) {
        $existing = @(Get-Content -LiteralPath $lgu -ErrorAction SilentlyContinue | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    }
    $toAdd = @($HostName.ToLower() | Where-Object { $existing -notcontains $_ })
    if ($toAdd.Count -gt 0) {
        if ($IsDryRun) {
            $changes += "list-general-user.txt: would add $($toAdd -join ', ')"
        } else {
            if (Test-Path -LiteralPath $lgu) { Copy-Item -LiteralPath $lgu -Destination "$lgu.bak-$Stamp" }
            Write-AsciiLines -Path $lgu -Lines ($existing + $toAdd)
            $changes += "list-general-user.txt: added $($toAdd -join ', ')"
        }
    }
    $ipset = Join-Path $listsDir 'ipset-all.txt'
    $cur = @()
    if (Test-Path -LiteralPath $ipset) {
        $cur = @(Get-Content -LiteralPath $ipset -ErrorAction SilentlyContinue | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    }
    $ipsAdd = @($Ips | Where-Object { $_ -and ($cur -notcontains $_) })
    if ($ipsAdd.Count -gt 0) {
        if ($IsDryRun) {
            $changes += "ipset-all.txt: would add $($ipsAdd -join ', ')"
        } else {
            if (Test-Path -LiteralPath $ipset) { Copy-Item -LiteralPath $ipset -Destination "$ipset.bak-$Stamp" }
            Write-AsciiLines -Path $ipset -Lines ($cur + $ipsAdd)
            $changes += "ipset-all.txt: added $($ipsAdd -join ', ')"
        }
    }
    return ,$changes
}

function Restart-ZapretServiceIfRunning {
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq 'Running') {
        try {
            Restart-Service -Name 'zapret' -Force -ErrorAction Stop
            Start-Sleep -Seconds 2
            return $true
        } catch {
            Write-Warning "Could not restart the zapret service (admin rights?): $($_.Exception.Message). Restart zapret manually so the new lists take effect."
            return $false
        }
    }
    return $false
}

function Invoke-SiteDoctor {
    param([string]$Target, [switch]$IsDryRun)

    $t = ("$Target").Trim().Trim([char[]]@('"', "'"))
    if ([string]::IsNullOrWhiteSpace($t)) { throw 'Usage: ytimg-fix.bat site <domain or URL>' }
    $path = '/'
    if ($t -match '^https?://') {
        try { $u = New-Object System.Uri($t) } catch { throw "Invalid URL: $Target" }
        $hostName = $u.DnsSafeHost
        $path = $u.AbsolutePath
    } else {
        $hostName = ($t -split '/')[0]
    }
    $hostName = $hostName.Trim().Trim('.').ToLower()
    if ($hostName -match '[^\x00-\x7F]') {
        $hostName = (New-Object System.Globalization.IdnMapping).GetAscii($hostName)
    }
    if ($hostName -notmatch '^(?=.{1,253}$)[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?(\.[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?)+$') {
        throw "Not a valid domain name: '$Target' (example: ytimg-fix.bat site example.com)"
    }
    $url = 'https://' + $hostName + $path

    Write-Host "Site Doctor $scriptVersion : $hostName"
    Write-Host ''
    Write-Host '[1/4] DNS...'
    $sysIps = @(Get-DomainIPv4s -Domain $hostName | Select-Object -Unique)
    $dohIps = @(Resolve-DohAddresses -Name $hostName | Select-Object -Unique)
    Write-Host "  system DNS       : $(if ($sysIps.Count -gt 0) { $sysIps -join ', ' } else { 'no answer' })"
    Write-Host "  encrypted DNS    : $(if ($dohIps.Count -gt 0) { $dohIps -join ', ' } else { 'no answer' })"
    $dnsPoisoned = ($dohIps.Count -gt 0 -and $sysIps.Count -gt 0 -and @($sysIps | Where-Object { $dohIps -notcontains $_ }).Count -eq $sysIps.Count)
    if ($dnsPoisoned) {
        Write-Warning '  System DNS returns OTHER IPs than encrypted DNS - your DNS answers are substituted (DNS hijack).'
    }
    $candidates = Merge-UniqueIps -RawIps ($dohIps + $sysIps)
    $candidates = @($candidates | Select-Object -First 6)
    if ($candidates.Count -eq 0) { throw "No IPv4 addresses found for $hostName (site down or DNS blocked)." }
    Write-Host "  IPs to test      : $($candidates -join ', ')"

    $zapretRoot = Find-ZapretRoot
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    $zapretOn = [bool]($svc -and $svc.Status -eq 'Running') -or [bool](Get-Process -Name 'winws2', 'winws' -ErrorAction SilentlyContinue)
    Write-Host "  zapret           : $(if ($zapretOn) { 'running' } else { 'NOT running (DPI results will show raw ISP blocking)' })"

    $probeAll = {
        Write-Host '[2/4] TCP connect + HTTPS through every IP...'
        $res = @()
        foreach ($ip in $candidates) {
            $tcpOpen = Test-TcpPortOpen -Ip $ip -Port 443 -TimeoutMs 3500
            if (-not $tcpOpen) {
                $res += [PSCustomObject]@{ Ip = $ip; Tcp = $false; Code = '-'; Exit = -1; Conn = 0; Tls = 0; Total = 0; Head = '' }
                Write-Host "  $ip  TCP 443: TIMEOUT" -ForegroundColor DarkGray
                continue
            }
            $p = Invoke-HttpProbe -HostName $hostName -Ip $ip -Url $url -MaxTimeSec 10
            if (-not $p) { continue }
            $res += [PSCustomObject]@{ Ip = $ip; Tcp = $true; Code = $p.Code; Exit = $p.Exit; Conn = $p.Conn; Tls = $p.Tls; Total = $p.Total; Head = $p.Head }
            $tlsState = if ($p.Tls -gt 0) { 'TLS ok' } else { 'TLS cut' }
            $color = if ($p.Tls -gt 0) { 'Green' } else { 'Red' }
            Write-Host ("  {0}  TCP ok, {1}, HTTP {2} (curl={3}, {4:0.00}s)" -f $ip, $tlsState, $p.Code, $p.Exit, $p.Total) -ForegroundColor $color
        }
        return $res
    }
    $results = @(& $probeAll)

    $anyTcp = @($results | Where-Object { $_.Tcp })
    $answered = @($results | Where-Object { $_.Tcp -and $_.Tls -gt 0 -and $_.Code -ne '000' })
    $okOnes = @($answered | Where-Object { $_.Code -match '^[23]' })
    $refused = @($answered | Where-Object { $_.Code -eq '403' -or $_.Code -eq '451' })
    $challenge = @($answered | Where-Object { $_.Head -match '(?i)cf-mitigated|just a moment|__ddg|challenge-form' })
    $verdict = 'IP'
    if ($okOnes.Count -gt 0) { $verdict = 'OK' }
    elseif ($refused.Count -gt 0) { $verdict = 'REFUSED' }
    elseif ($answered.Count -gt 0) { $verdict = 'HTTP' }
    elseif ($anyTcp.Count -gt 0) { $verdict = 'TLS' }
    $vpnsNow = Find-ActiveVpnAdapters

    $sniSensitive = $null
    if ($verdict -eq 'TLS') {
        Write-Host ''
        Write-Host 'Checking whether the cut is specific to this hostname (neutral test name -> same server)...'
        $d = Invoke-HttpProbe -HostName 'example.com' -Ip $anyTcp[0].Ip -Url 'https://example.com/' -MaxTimeSec 8 -Insecure
        if ($d) { $sniSensitive = ($d.Exit -ne 28 -and $d.Exit -ne 7) }
    }

    Write-Host ''
    Write-Host '[3/4] Verdict:'
    switch ($verdict) {
        'OK' {
            Write-Host '  [OK] The site answers right now from this PC (through the current zapret setup).' -ForegroundColor Green
            Write-Host '       If it still fails in the browser, the problem is inside the browser (cache/extension/Secure DNS)' -ForegroundColor Green
            Write-Host '       or in OTHER hostnames the page loads. Find them: F12 -> Network -> reload page -> look for red rows,' -ForegroundColor Green
            Write-Host '       then run: ytimg-fix.bat site <that hostname>' -ForegroundColor Green
        }
        'REFUSED' {
            Write-Host "  [REFUSED] The server answers, but refuses this request (HTTP $($refused[0].Code))." -ForegroundColor Yellow
            if ($challenge.Count -gt 0) {
                Write-Host '       The answer is an anti-bot check page (challenge): browsers normally pass it, command-line tools do not.' -ForegroundColor Yellow
            }
            Write-Host '       Two possible reasons:' -ForegroundColor Yellow
            Write-Host '        a) this exact URL is closed for everyone (typical for the root of a CDN/API host) -' -ForegroundColor Yellow
            Write-Host '           then nothing is blocked: test the real page URL instead;' -ForegroundColor Yellow
            Write-Host '        b) the site refuses YOUR ADDRESS (geo-block / anti-VPN / anti-bot) - then only another exit IP helps' -ForegroundColor Yellow
            Write-Host '           (a VPN server in an allowed country; Cloudflare WARP: ytimg-fix.bat warp).' -ForegroundColor Yellow
            Write-Host '       zapret and hosts never change an HTTP 403/451 answer.' -ForegroundColor Yellow
        }
        'HTTP' {
            Write-Host "  [SERVER] The server is reachable and answered HTTP $($answered[0].Code) - the network path is NOT blocked." -ForegroundColor Green
            Write-Host '       If the page looks broken, other hostnames (video/image CDNs) are probably blocked - check them with F12 -> Network.' -ForegroundColor Green
        }
        'IP' {
            Write-Host '  [IP BLOCK] TCP connection to every IP of the site times out.' -ForegroundColor Red
            if ($vpnsNow.Count -gt 0) {
                Write-Host '       A VPN is active: its exit address (or the VPN route) is refused by the site. Try another VPN server.' -ForegroundColor Red
            } else {
                Write-Host '       Your provider blocks the server ADDRESS itself (or the site is down).' -ForegroundColor Red
                Write-Host '       zapret only hides DPI-visible handshakes; it cannot bypass an IP block. Only a VPN helps' -ForegroundColor Red
                Write-Host '       (Cloudflare WARP: run "ytimg-fix.bat warp", then connect WARP).' -ForegroundColor Red
            }
        }
        'TLS' {
            if ($vpnsNow.Count -gt 0) {
                Write-Host "  [TLS CUT, VPN ACTIVE] A VPN is on ($($vpnsNow -join ', ')), so your ISP CANNOT filter this hostname." -ForegroundColor Yellow
                Write-Host '       The site itself silently refuses the VPN exit address (anti-VPN / geo-block).' -ForegroundColor Yellow
                Write-Host '       zapret lists will not help: try another VPN server, or turn the VPN off and run this test again.' -ForegroundColor Yellow
            } elseif ($sniSensitive) {
                Write-Host '  [DPI / SNI BLOCK] TLS to this server is cut for THIS hostname, while a neutral test name passes to the same server.' -ForegroundColor Yellow
                Write-Host '       Classic ISP DPI filtering by hostname (SNI) - exactly the block type zapret can bypass.' -ForegroundColor Yellow
            } else {
                Write-Host '  [TLS CUT] The server accepts TCP but never answers TLS - even for a neutral test name.' -ForegroundColor Yellow
                Write-Host '       Either the ISP filters this server by ADDRESS, or the site itself silently ignores your IP (geo/VPN block).' -ForegroundColor Yellow
            }
            if ($dnsPoisoned) { Write-Host '        Note: DNS answers are also substituted on your system.' -ForegroundColor Yellow }
            if ($vpnsNow.Count -gt 0) {
                Write-Host '       (zapret lists were NOT changed: this block is on the site side, not on the ISP side.)' -ForegroundColor DarkGray
            } elseif (-not $zapretRoot) {
                Write-Warning '  zapret folder not detected - cannot add the hostname to zapret lists automatically.'
            } else {
                Write-Host '[4/4] Adding the hostname to zapret lists (hostlist + ipset)...'
                $chg = Add-ZapretListsForHost -ZapretRoot $zapretRoot -HostName $hostName -Ips $candidates -Stamp (Get-Date -Format 'yyyyMMdd-HHmmss') -IsDryRun:$IsDryRun
                if ($chg.Count -eq 0) { Write-Host '  Already present in zapret lists.' }
                foreach ($c in $chg) { Write-Host "  $c" }
                if ($chg.Count -gt 0) { Write-Host '  (The lists are backed up as *.bak-<date> next to them; delete the added lines to undo.)' -ForegroundColor DarkGray }
                if (-not $IsDryRun) {
                    [void](Restart-ZapretServiceIfRunning)
                    Write-Host '  Retesting with the updated zapret lists...'
                    $results = @(& $probeAll)
                    $okNow = @($results | Where-Object { $_.Tcp -and $_.Tls -gt 0 -and $_.Code -match '^[2345]' })
                    if ($okNow.Count -gt 0) {
                        Write-Host '  [FIXED] The site now opens with zapret.' -ForegroundColor Green
                    } else {
                        Write-Host '  [STILL BLOCKED] The current zapret strategy does not fool the DPI for this hostname.' -ForegroundColor Yellow
                        Write-Host '  Next steps: 1) run "ytimg-fix.bat strategy" to find a working strategy;' -ForegroundColor Yellow
                        Write-Host '              2) if zapret runs from a .bat window - close and reopen it; 3) otherwise use a VPN (ytimg-fix.bat warp).' -ForegroundColor Yellow
                    }
                }
            }
        }
    }
    if ($IsDryRun) { Write-Host '[DryRun] No files were modified.' -ForegroundColor Cyan }
}

function Invoke-Diagnostics {
    param([string]$DetectedZapretRoot)

    Write-Host ''
    Write-Host 'Diagnostics:' -ForegroundColor Cyan

    $chromiumBrowsers = @(
        @('Google Chrome',   "$env:LOCALAPPDATA\Google\Chrome\User Data\Local State"),
        @('Microsoft Edge',  "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Local State"),
        @('Brave',           "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data\Local State"),
        @('Yandex Browser',  "$env:LOCALAPPDATA\Yandex\YandexBrowser\User Data\Local State"),
        @('Opera',           "$env:APPDATA\Opera Software\Opera Stable\Local State")
    )
    $dohWarnings = 0
    foreach ($b in $chromiumBrowsers) {
        $bName = $b[0]; $bPath = $b[1]
        if (Test-Path $bPath) {
            try {
                $json = Get-Content -Path $bPath -Raw -ErrorAction Stop | ConvertFrom-Json
                $doh = $json.dns_over_https
                if ($doh -and ($doh.mode -eq 'secure' -or -not [string]::IsNullOrWhiteSpace($doh.templates))) {
                    Write-Host "  [INFO] [$bName] Custom Secure DNS (DoH) is active (mode=$($doh.mode)). hosts entries are normally still respected; if images keep failing - set Secure DNS to the OS default and clear the browser host cache." -ForegroundColor Yellow
                    $dohWarnings++
                }
            } catch {}
        }
    }

    $ffProfiles = "$env:APPDATA\Mozilla\Firefox\Profiles"
    if (Test-Path $ffProfiles) {
        $prefsFiles = Get-ChildItem -Path $ffProfiles -Filter 'prefs.js' -Recurse -ErrorAction SilentlyContinue
        foreach ($pf in $prefsFiles) {
            try {
                $content = Get-Content -Path $pf.FullName -Raw -ErrorAction SilentlyContinue
                if ($content -match 'network\.trr\.mode",\s*(2|3)') {
                    Write-Host "  [INFO] [Firefox] DoH (network.trr.mode=$($Matches[1])) is enabled in $($pf.Directory.Name). hosts entries are normally still respected; if images keep failing - turn it off." -ForegroundColor Yellow
                    $dohWarnings++
                }
            } catch {}
        }
    }
    if ($dohWarnings -eq 0) {
        Write-Host '  [OK]   No custom browser Secure DNS (DoH) overrides detected.' -ForegroundColor Green
    }

    if (Test-Win11SystemDoh) {
        Write-Host '  [INFO] Windows 11 system DNS-over-HTTPS (DoH) is enabled on a network adapter (hosts entries are still respected).' -ForegroundColor Yellow
    }

    if (Test-Path -LiteralPath $hostsPath) {
        $allTrackedHosts = $ytCoreHosts + @('yt3.ggpht.com', 'yt4.ggpht.com', 'yt3.googleusercontent.com', 's.ytimg.com', 'i2.ytimg.com', 'i3.ytimg.com') + $discordHosts
        $conflicts = Get-ConflictingHostsEntries -Lines (Get-Content -LiteralPath $hostsPath -ErrorAction SilentlyContinue) -TargetHosts $allTrackedHosts
        if ($conflicts.Count -gt 0) {
            Write-Host "  [WARN] Found $($conflicts.Count) conflicting entry(ies) OUTSIDE ytimg-fix block in hosts (Windows uses the FIRST match top-down!):" -ForegroundColor Yellow
            foreach ($c in ($conflicts | Select-Object -First 5)) {
                Write-Host "         Line $($c.LineNumber): $($c.Line)" -ForegroundColor Yellow
            }
            Write-Host '         Run option 1 (Fix YouTube + Discord) to auto-disable duplicates, or remove them manually.' -ForegroundColor Yellow
        }
    }

    $activeVpns = Find-ActiveVpnAdapters
    if ($activeVpns.Count -gt 0) {
        Write-Host "  [WARN] Active VPN adapter(s) detected: $($activeVpns -join ', '). Turn off VPN while applying/testing zapret fixes." -ForegroundColor Yellow
    }

    try {
        $upAdapters = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' }
        $v6Enabled = $false
        foreach ($ad in $upAdapters) {
            $b = Get-NetAdapterBinding -Name $ad.Name -ComponentID 'ms_tcpip6' -ErrorAction SilentlyContinue
            if ($b -and $b.Enabled) { $v6Enabled = $true; break }
        }
        if ($v6Enabled) {
            $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
            if ($curl) {
                $prevEap = $ErrorActionPreference
                $ErrorActionPreference = 'Continue'
                try {
                    $v6Code = & $curl.Source -6 --ssl-no-revoke -I --connect-timeout 2 --max-time 2 -s -o NUL -w '%{http_code}' 'https://www.google.com/' 2>$null
                    $v6Ok = ($LASTEXITCODE -eq 0 -and "$v6Code".Trim() -eq '200')
                } finally {
                    $ErrorActionPreference = $prevEap
                }
                if (-not $v6Ok) {
                    $script:DiagIpv6Broken = $true
                    Write-Host '  [WARN] IPv6 is enabled on the adapter, but IPv6 internet is unreachable ("broken IPv6").' -ForegroundColor Yellow
                    Write-Host '         Typical results: stalled images, Discord voice with a huge ping while nobody hears you.' -ForegroundColor Yellow
                    Write-Host '         One-key fix: ytimg-fix.bat ipv4   (undo: ytimg-fix.bat ipv4-remove)' -ForegroundColor Yellow
                } else {
                    Write-Host '  [OK]   IPv6 connectivity works.' -ForegroundColor Green
                }
            }
        }
    } catch {}

    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    $winwsProc = Get-Process -Name 'winws2', 'winws' -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq 'Running') {
        Write-Host '  [OK]   zapret service is Running.' -ForegroundColor Green
    } elseif ($winwsProc) {
        Write-Host '  [INFO] zapret is running via .bat process (not Windows service). Restart its window manually after changes.' -ForegroundColor Yellow
    } else {
        Write-Host '  [WARN] zapret does not appear to be running right now.' -ForegroundColor Yellow
    }
    $curStrategy = Get-CurrentStrategyName
    if ($svc -and $curStrategy) { Write-Host "  [INFO] zapret strategy (service): $curStrategy" }

    try {
        $lanVpns = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'Radmin|Hamachi|LogMeIn' } | ForEach-Object { $_.Name })
    } catch { $lanVpns = @() }
    if ($lanVpns.Count -gt 0) {
        Write-Host "  [TIP]  LAN-gaming VPN adapter is active: $($lanVpns -join ', '). If Discord voice is broken (huge ping, no sound), disable it for the duration of the call." -ForegroundColor Yellow
    }
    if ($DetectedZapretRoot -and (Test-Path -LiteralPath $hostsPath)) {
        $ownEntries = @(Get-BlockHostEntries -Lines (Get-Content -LiteralPath $hostsPath -ErrorAction SilentlyContinue))
        $dcIps = @($ownEntries | Where-Object { $discordHosts -contains $_.Host } | ForEach-Object { $_.Ip } | Select-Object -Unique)
        $ipsetFile = Join-Path $DetectedZapretRoot 'lists\ipset-all.txt'
        if ($dcIps.Count -gt 0 -and (Test-Path -LiteralPath $ipsetFile)) {
            $ipsetLines = @(Get-Content -LiteralPath $ipsetFile -ErrorAction SilentlyContinue | ForEach-Object { $_.Trim() })
            $legacyDc = @($dcIps | Where-Object { $ipsetLines -contains $_ })
            if ($legacyDc.Count -gt 0) {
                Write-Host "  [INFO] Discord IP(s) $($legacyDc -join ', ') are still in lists\ipset-all.txt (added by an older version). Re-run the fix (menu 1 or 3) to make it voice-safe." -ForegroundColor Yellow
            }
        }
    }
    Write-Host '  [TIP]  More tools: ytimg-fix.bat strategy (test zapret strategies) | ytimg-fix.bat site <domain> (diagnose any site) | ytimg-fix-menu.bat' -ForegroundColor DarkGray

    $warpCli = Find-WarpCli
    if ($warpCli) {
        try {
            $wInfo = Get-WarpSettingsInfo -WarpCli $warpCli
            Write-Host "  [INFO] Cloudflare WARP: status=$($wInfo.Status), protocol=$($wInfo.Protocol), mode=$($wInfo.Mode)"
            if ($wInfo.Protocol -eq 'MASQUE') {
                Write-Host '  [TIP]  WARP uses MASQUE (often blocked by ISP -> CF_HAPPY_EYEBALLS_MITM_FAILURE). Run "ytimg-fix.bat warp" (menu option 4) to switch to WireGuard + configure zapret.' -ForegroundColor Yellow
            }
        } catch {}
    }

    if ($DetectedZapretRoot) {
        $listsDir = Join-Path $DetectedZapretRoot 'lists'
        $combined = ''
        foreach ($lf in @('list-google.txt', 'list-general.txt', 'list-general-user.txt')) {
            $lp = Join-Path $listsDir $lf
            if (Test-Path $lp) {
                $combined += "`n" + (Get-Content -Path $lp -Raw -ErrorAction SilentlyContinue)
            }
        }
        if ($combined -notmatch 'ytimg\.com') {
            Write-Warning "  ytimg.com was not found in zapret hostlists ($listsDir). Consider adding ytimg.com to list-general-user.txt."
        }
        if ($combined -notmatch 'discordapp\.net' -and $combined -notmatch 'discord\.com') {
            Write-Warning "  discord domains were not found in zapret hostlists ($listsDir)."
        }
    }
}

$strategyTargets = @(
    @{ Label = 'i.ytimg.com';   Url = 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg';                 MinBytes = 1000;   Codes = @('200') },
    @{ Label = 'i1.ytimg.com';  Url = 'https://i1.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg';                MinBytes = 1000;   Codes = @('200') },
    @{ Label = 'youtube.com';   Url = 'https://www.youtube.com/';                                     MinBytes = 1000;   Codes = @('200') },
    @{ Label = 'discord.com';   Url = 'https://discord.com/api/v9/experiments';                         MinBytes = 100;    Codes = @('200') },
    @{ Label = 'discord.media'; Url = 'https://media.discordapp.net/assets/og_img_discord_home.png';     MinBytes = 100000; Codes = @('200') }
)

function Get-ZapretStrategyFiles {
    param([string]$ZapretRoot)
    $files = @(Get-ChildItem -LiteralPath $ZapretRoot -Filter '*.bat' -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike 'service*' -and $_.Name -notlike 'ytimg-fix*' })
    return @($files | Sort-Object { [Regex]::Replace($_.Name, '(\d+)', { $args[0].Value.PadLeft(8, '0') }) } | ForEach-Object { $_ })
}

function Get-CurrentStrategyName {
    try {
        if (Test-Path -LiteralPath $svcRegPath) {
            $n = (Get-ItemProperty -LiteralPath $svcRegPath -Name 'zapret-discord-youtube' -ErrorAction SilentlyContinue).'zapret-discord-youtube'
            return [string]$n
        }
    } catch {}
    return ''
}

function Get-ZapretRuntimeVars {
    param([string]$ZapretRoot)
    $svcBat = Join-Path $ZapretRoot 'service.bat'
    if (-not (Test-Path -LiteralPath $svcBat)) { return $null }
    if (([System.IO.File]::ReadAllText($svcBat)) -notmatch 'load_game_filter') { return $null }
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) 'ytimg-fix-work'
    if (-not (Test-Path -LiteralPath $workDir)) { [void](New-Item -ItemType Directory -Path $workDir -Force) }
    $wrapper = Join-Path $workDir 'ytf-vars.cmd'
    $outFile = Join-Path $workDir 'ytf-vars.txt'
    $wLines = @(
        '@echo off',
        'set "NO_UPDATE_CHECK=1"',
        'call "%~1\service.bat" load_game_filter >nul 2>&1',
        'call "%~1\service.bat" load_youtube_ws >nul 2>&1',
        'echo :GF=%GameFilter%',
        'echo :GFTCP=%GameFilterTCP%',
        'echo :GFUDP=%GameFilterUDP%',
        'echo :YSWO=%YoutubeWSOptions%',
        'echo :YSWP=%YoutubeWSProfile%'
    )
    [System.IO.File]::WriteAllLines($wrapper, [string[]]$wLines, [System.Text.Encoding]::ASCII)
    if (Test-Path -LiteralPath $outFile) { Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue }
    try {
        $p = Start-Process -FilePath $env:ComSpec -ArgumentList ('/c ""{0}" "{1}""' -f $wrapper, $ZapretRoot) -WindowStyle Hidden -PassThru -RedirectStandardOutput $outFile
        [void]$p.WaitForExit(20000)
        if (-not $p.HasExited) { try { $p.Kill() } catch {} }
    } catch {
        return $null
    }
    $vars = @{}
    if (Test-Path -LiteralPath $outFile) {
        foreach ($l in [System.IO.File]::ReadAllLines($outFile)) {
            if ($l -match '^:([A-Z]+)=(.*)$') { $vars[$Matches[1]] = $Matches[2].Trim() }
        }
    }
    Remove-Item -LiteralPath $wrapper, $outFile -Force -ErrorAction SilentlyContinue
    if (-not $vars.ContainsKey('GFTCP') -or [string]::IsNullOrWhiteSpace([string]$vars['GF'])) { return $null }
    return $vars
}

function Get-StrategyArgs {
    param([string]$BatPath, [hashtable]$Vars)
    if (-not (Test-Path -LiteralPath $BatPath)) { return $null }
    if (-not $Vars) { $Vars = @{} }
    $map = [ordered]@{
        '%BIN%'              = '.\'
        '%LISTS%'            = '..\lists\'
        '%LUA%'              = '..\lua\'
        '%GameFilter%'       = [string]$Vars['GF']
        '%GameFilterTCP%'    = [string]$Vars['GFTCP']
        '%GameFilterUDP%'    = [string]$Vars['GFUDP']
        '%YoutubeWSOptions%' = [string]$Vars['YSWO']
        '%YoutubeWSProfile%' = [string]$Vars['YSWP']
    }
    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add('--chdir')
    $capture = 0
    foreach ($raw in [System.IO.File]::ReadAllLines($BatPath)) {
        $line = $raw
        if ($capture -eq 0) {
            if ($line.Length -ge 6 -and $line.Substring(0, 6) -ieq 'start ' -and $line.IndexOf('winws2.exe"') -ge 0) {
                $line = $line.Substring($line.IndexOf('winws2.exe"') + 11)
                $capture = 1
            }
        }
        if ($capture -eq 1) {
            if ($line.Trim().Length -eq 0) { continue }
            if ($line.EndsWith('^')) { $line = $line.Substring(0, $line.Length - 1) } else { $capture = 2 }
            if ($line.StartsWith(' ')) { $line = $line.Substring(1) }
            if ($line.EndsWith(' ')) { $line = $line.Substring(0, $line.Length - 1) }
            foreach ($k in $map.Keys) { $line = $line.Replace($k, $map[$k]) }
            $parts.Add($line)
        }
    }
    if ($capture -ne 2) { return $null }
    $joined = ($parts -join ' ')
    if ($joined -match '%[A-Za-z]') { return $null }
    return $joined
}

function Invoke-UrlChecksParallel {
    param([object[]]$Targets, [int]$MaxTimeSec = 8)
    $results = @{}
    $fail = { param($u) [PSCustomObject]@{ Url = $u; Ok = $false; Code = '000'; Bytes = [long]0; TimeSec = [double]999; Exit = -1 } }
    $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
    if (-not $curl) {
        foreach ($t in $Targets) { $results[$t.Label] = & $fail $t.Url }
        return $results
    }
    $worker = {
        param($CurlPath, $Url, $MinBytes, $Codes, $TimeoutSec)
        $ErrorActionPreference = 'Continue'
        $raw = & $CurlPath -4 -s --ssl-no-revoke --connect-timeout 5 --max-time $TimeoutSec -o NUL -w '%{http_code}|%{size_download}|%{time_total}' $Url 2>$null
        $exit = $LASTEXITCODE
        $p = ("$raw".Trim() -split '\|')
        $code = if ($p.Count -ge 1 -and $p[0]) { $p[0] } else { '000' }
        $bytes = [long]0
        if ($p.Count -ge 2) { [void][long]::TryParse($p[1], [ref]$bytes) }
        $sec = [double]999.0
        if ($p.Count -ge 3) {
            [void][double]::TryParse(($p[2] -replace ',', '.'), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$sec)
        }
        [PSCustomObject]@{
            Url = $Url; Ok = ($exit -eq 0 -and ($Codes -contains $code) -and $bytes -ge $MinBytes)
            Code = $code; Bytes = $bytes; TimeSec = $sec; Exit = $exit
        }
    }
    $pool = [runspacefactory]::CreateRunspacePool(1, [Math]::Max(2, $Targets.Count))
    $pool.Open()
    $jobs = @()
    try {
        foreach ($t in $Targets) {
            $ps = [powershell]::Create()
            $ps.RunspacePool = $pool
            [void]$ps.AddScript($worker).AddArgument($curl.Source).AddArgument([string]$t.Url).AddArgument([int]$t.MinBytes).AddArgument([string[]]$t.Codes).AddArgument($MaxTimeSec)
            $jobs += [PSCustomObject]@{ Label = [string]$t.Label; Url = [string]$t.Url; Pipe = $ps; Handle = $ps.BeginInvoke() }
        }
        foreach ($j in $jobs) {
            $r = $null
            try {
                $r = $j.Pipe.EndInvoke($j.Handle)
            } catch {}
            finally { $j.Pipe.Dispose() }
            if (-not $r) { $r = & $fail $j.Url }
            $results[$j.Label] = $r
        }
    } finally {
        $pool.Close()
        $pool.Dispose()
    }
    return $results
}

function Stop-ZapretRuntime {
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne 'Stopped') {
        try { Stop-Service -Name 'zapret' -Force -ErrorAction Stop } catch {}
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 15000) {
            $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
            if (-not $svc -or $svc.Status -eq 'Stopped') { break }
            Start-Sleep -Milliseconds 300
        }
    }
    $procs = @(Get-Process -Name 'winws2', 'winws' -ErrorAction SilentlyContinue)
    if ($procs.Count -gt 0) {
        $procs | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 800
    }
}

function Start-ZapretServiceAndWait {
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if (-not $svc) { return $false }
    if ($svc.Status -ne 'Running') {
        try { Start-Service -Name 'zapret' -ErrorAction Stop } catch { return $false }
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $seenAt = -1
    while ($sw.ElapsedMilliseconds -lt 15000) {
        $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
        if (-not $svc -or $svc.Status -ne 'Running') { return $false }
        if ($seenAt -lt 0 -and @(Get-Process -Name 'winws2', 'winws' -ErrorAction SilentlyContinue).Count -gt 0) { $seenAt = $sw.ElapsedMilliseconds }
        if ($seenAt -ge 0 -and ($sw.ElapsedMilliseconds - $seenAt) -ge 4000) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return $false
}

function Start-StrategyForTest {
    param([string]$BatPath, [string]$ZapretRoot)
    $env:NO_UPDATE_CHECK = '1'
    $proc = Start-Process -FilePath $env:ComSpec -ArgumentList ('/c ""{0}""' -f $BatPath) -WorkingDirectory $ZapretRoot -WindowStyle Minimized -PassThru
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 12000) {
        if (@(Get-Process -Name 'winws2', 'winws' -ErrorAction SilentlyContinue).Count -gt 0) {
            Start-Sleep -Milliseconds 3000
            return $true
        }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Get-WinwsSnapshot {
    try {
        return @(Get-CimInstance Win32_Process -Filter "Name='winws2.exe' OR Name='winws.exe'" -ErrorAction SilentlyContinue | Select-Object ProcessId, ExecutablePath, CommandLine)
    } catch {
        return @()
    }
}

function Restore-WinwsSnapshot {
    param($Snapshot)
    if (-not $Snapshot -or @($Snapshot).Count -eq 0) { return $false }
    $ok = $false
    foreach ($p in $Snapshot) {
        if (-not $p.ExecutablePath) { continue }
        $cmd = [string]$p.CommandLine
        $procArgs = $null
        if ($cmd -match '(?s)^\s*"[^"]*"\s*(.*)$') { $procArgs = $Matches[1].Trim() }
        elseif ($cmd -and $cmd.StartsWith($p.ExecutablePath, [StringComparison]::OrdinalIgnoreCase)) { $procArgs = $cmd.Substring($p.ExecutablePath.Length).Trim() }
        if (-not $procArgs) { continue }
        try {
            Start-Process -FilePath $p.ExecutablePath -ArgumentList $procArgs -WorkingDirectory (Split-Path $p.ExecutablePath -Parent) -WindowStyle Minimized | Out-Null
            $ok = $true
        } catch {}
    }
    return $ok
}

function Register-SafetyNet {
    if (-not (Get-Service -Name 'zapret' -ErrorAction SilentlyContinue)) { return }
    $at = (Get-Date).AddMinutes(35).ToString('HH:mm')
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        [void](& schtasks.exe /Create /TN $safetyNetTask /SC ONCE /ST $at /RL HIGHEST /F /TR 'net.exe start zapret' 2>&1 | Out-Null)
    } finally {
        $ErrorActionPreference = $prevEap
    }
}

function Unregister-SafetyNet {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        [void](& schtasks.exe /Delete /TN $safetyNetTask /F 2>&1 | Out-Null)
    } finally {
        $ErrorActionPreference = $prevEap
    }
}

function Set-ZapretServiceStrategy {
    param([string]$Name, [string]$ZapretRoot, [hashtable]$Vars)
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if (-not $svc -or -not (Test-Path -LiteralPath $svcRegPath)) {
        throw "zapret is not installed as a Windows service. Apply manually: service.bat -> 1. Reinstall Service -> choose '$Name'."
    }
    $bat = Join-Path $ZapretRoot ($Name + '.bat')
    $argsStr = Get-StrategyArgs -BatPath $bat -Vars $Vars
    if (-not $argsStr) { throw "Could not read the winws2 command from '$bat'. Apply manually: service.bat -> 1. Reinstall Service -> choose '$Name'." }
    $binDir = Join-Path $ZapretRoot 'bin'
    if (-not (Test-Path -LiteralPath (Join-Path $binDir 'winws2.exe'))) { throw "winws2.exe not found in $binDir" }
    $newImg = '"' + (Join-Path $binDir 'winws2.exe') + '" ' + $argsStr
    $oldImg = [string](Get-ItemProperty -LiteralPath $svcRegPath -Name 'ImagePath').ImagePath
    $oldName = Get-CurrentStrategyName

    $utilsDir = Join-Path $ZapretRoot 'utils'
    if (-not (Test-Path -LiteralPath $utilsDir)) { [void](New-Item -ItemType Directory -Path $utilsDir -Force) }
    $bak = Join-Path $utilsDir 'zapret-strategy-imagepath.bak.txt'
    if (-not (Test-Path -LiteralPath $bak)) { [System.IO.File]::WriteAllText($bak, $oldImg, [System.Text.Encoding]::UTF8) }

    # same safety check as service.bat: desync tricks need TCP timestamps
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $ts = (& netsh.exe interface tcp show global 2>$null | Out-String)
        if ("$ts" -notmatch '(?im)^\s*Timestamps\s*:\s*enabled') {
            [void](& netsh.exe interface tcp set global timestamps=enabled 2>&1 | Out-Null)
        }
    } finally {
        $ErrorActionPreference = $prevEap
    }

    Write-Host "  Stopping zapret and switching the service to '$Name'..."
    Stop-ZapretRuntime
    try {
        Set-ItemProperty -LiteralPath $svcRegPath -Name 'ImagePath' -Value $newImg
        [void](New-ItemProperty -Path $svcRegPath -Name 'zapret-discord-youtube' -Value $Name -PropertyType String -Force)
        if (-not (Start-ZapretServiceAndWait)) { throw 'service did not stay Running' }
        Write-Host "  zapret service now runs '$Name'." -ForegroundColor Green
    } catch {
        Write-Warning "  The new strategy failed to start as a service ($($_.Exception.Message)). Rolling back..."
        Set-ItemProperty -LiteralPath $svcRegPath -Name 'ImagePath' -Value $oldImg
        [void](New-ItemProperty -Path $svcRegPath -Name 'zapret-discord-youtube' -Value $oldName -PropertyType String -Force)
        [void](Start-ZapretServiceAndWait)
        throw "Could not switch the strategy; the previous configuration ($oldName) was restored."
    }
}

function Invoke-StrategyTester {
    param([switch]$IsDryRun, [switch]$All)

    $root = Find-ZapretRoot
    if (-not $root) { throw 'zapret folder was not auto-detected. Put the script into the zapret folder or pass -ZapretDir.' }
    $files = @(Get-ZapretStrategyFiles -ZapretRoot $root)
    if ($files.Count -eq 0) { throw "No strategy files (general*.bat) found in $root" }
    $current = Get-CurrentStrategyName
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    $vars = Get-ZapretRuntimeVars -ZapretRoot $root
    if (-not $vars) { $vars = @{} }
    $svcText = if ($svc) { "yes ($($svc.Status))" } else { 'no (zapret runs from a .bat window)' }

    Write-Host "Strategy tester $scriptVersion"
    Write-Host "  zapret folder     : $root"
    Write-Host "  strategies found  : $($files.Count)"
    Write-Host "  installed service : $svcText"
    Write-Host "  installed strategy: $(if ($current) { $current } else { 'unknown' })"
    if ($root -match '[^\x00-\x7F]' -or $root -match '\s') {
        Write-Warning '  The zapret path contains spaces or non-ASCII characters: zapret own .bat files may fail from such a path (Flowseal recommends e.g. C:\zapret).'
    }

    $parsed = @{}
    foreach ($f in $files) { $parsed[$f.BaseName] = Get-StrategyArgs -BatPath $f.FullName -Vars $vars }
    $unparseable = @($files | Where-Object { -not $parsed[$_.BaseName] } | ForEach-Object { $_.BaseName })
    if ($unparseable.Count -gt 0) {
        Write-Host "  NOTE: automatic apply is unavailable for: $($unparseable -join ', ') (they are still tested; apply them via service.bat -> 1)." -ForegroundColor Yellow
    }
    Write-Host '  Test targets      : i.ytimg.com, i1.ytimg.com, youtube.com, discord.com, discord.media'
    Write-Host "  Mode              : $(if ($All) { 'test ALL strategies and show a table' } else { 'stop at the first strategy that passes all tests' })"

    $order = @($files | Where-Object { $_.BaseName -eq $current }) + @($files | Where-Object { $_.BaseName -ne $current })
    if ($IsDryRun) {
        Write-Host ''
        Write-Host '[DryRun] Order of testing (nothing was stopped or changed):' -ForegroundColor Cyan
        $i = 0
        foreach ($f in $order) { $i++; Write-Host ("  {0,2}. {1}{2}" -f $i, $f.BaseName, $(if ($parsed[$f.BaseName]) { '' } else { '  [manual apply only]' })) }
        return
    }

    $vpns = Find-ActiveVpnAdapters
    if ($vpns.Count -gt 0) {
        Write-Warning "  Active VPN adapter(s) detected: $($vpns -join ', '). VPN breaks zapret testing - turn it OFF first."
        if (-not (Read-YesNo -Prompt '  Continue anyway? (results may be wrong)')) {
            Write-Host 'Cancelled: zapret was not touched.' -ForegroundColor Yellow
            return
        }
    }
    Write-Host ''
    Write-Host 'The test temporarily STOPS zapret several times (YouTube/Discord go offline until it ends, usually 3-10 min).' -ForegroundColor Yellow
    Write-Host 'Do NOT close this window while it runs. If it gets closed anyway, zapret is restored automatically within 35 minutes.' -ForegroundColor Yellow
    if (-not (Read-YesNo -Prompt '  Start testing now?' -DefaultYes)) {
        Write-Host 'Cancelled: zapret was not touched.' -ForegroundColor Yellow
        return
    }

    $snapshot = @()
    if (-not $svc) { $snapshot = @(Get-WinwsSnapshot) }
    if ($svc) { Register-SafetyNet }
    $rows = New-Object System.Collections.Generic.List[object]
    $found = ''
    try {
        $n = 0
        foreach ($f in $order) {
            $n++
            $name = $f.BaseName
            Write-Host ''
            Write-Host "[$n/$($order.Count)] $name" -ForegroundColor Cyan
            Stop-ZapretRuntime
            if (-not (Start-StrategyForTest -BatPath $f.FullName -ZapretRoot $root)) {
                Write-Host '  FAILED TO START (winws2.exe did not appear) - check the zapret path.' -ForegroundColor Red
                $rows.Add([PSCustomObject]@{ Name = $name; Started = $false; AllOk = $false; Passed = 0; Detail = 'failed to start' })
                continue
            }
            $res = Invoke-UrlChecksParallel -Targets $strategyTargets -MaxTimeSec 8
            $passed = 0
            $failedDetail = @()
            foreach ($t in $strategyTargets) {
                $r = $res[$t.Label]
                if (-not $r) { $r = [PSCustomObject]@{ Ok = $false; Code = '000'; TimeSec = [double]999; Exit = -1 } }
                if ($r.Ok) {
                    $passed++
                    Write-Host ("    [OK] {0,-14} HTTP {1}  ({2:0.00}s)" -f $t.Label, $r.Code, $r.TimeSec) -ForegroundColor Green
                } else {
                    $failedDetail += "$($t.Label)=HTTP $($r.Code)/curl $($r.Exit)"
                    Write-Host ("    [--] {0,-14} HTTP {1}  (curl={2}, {3:0.00}s)" -f $t.Label, $r.Code, $r.Exit, $r.TimeSec) -ForegroundColor Red
                }
            }
            $allOk = ($passed -eq $strategyTargets.Count)
            $rows.Add([PSCustomObject]@{ Name = $name; Started = $true; AllOk = $allOk; Passed = $passed; Detail = ($failedDetail -join '; ') })
            if ($allOk) {
                Write-Host '  => ALL TESTS PASSED' -ForegroundColor Green
                if (-not $found) { $found = $name }
                if (-not $All) { break }
            }
        }
    } finally {
        Write-Host ''
        Write-Host 'Restoring your zapret...'
        Stop-ZapretRuntime
        if ($svc) {
            if (Start-ZapretServiceAndWait) {
                Write-Host '  zapret service is Running again.' -ForegroundColor Green
            } else {
                Write-Warning '  zapret service did NOT start! Open service.bat -> 3. Check Status, or reboot (the service starts automatically at boot).'
            }
        } elseif ($snapshot.Count -gt 0) {
            [void](Restore-WinwsSnapshot -Snapshot $snapshot)
            Write-Host '  Previous zapret .bat instance was restarted (check its window).' -ForegroundColor Green
        }
        Unregister-SafetyNet
    }

    Write-Host ''
    Write-Host '=================== SUMMARY ===================' -ForegroundColor Cyan
    foreach ($r in $rows) {
        $mark = if ($r.AllOk) { 'PASS' } elseif (-not $r.Started) { '----' } else { 'fail' }
        $color = if ($r.AllOk) { 'Green' } elseif ($r.Started) { 'Yellow' } else { 'DarkGray' }
        $suffix = if ($r.Name -eq $current) { ' (installed)' } else { '' }
        $detail = if ($r.AllOk) { '' } else { $r.Detail }
        Write-Host ("  [{0}] {1}{2,-8}  {3}" -f $mark, $r.Name, $suffix, $detail) -ForegroundColor $color
    }
    Write-Host '===============================================' -ForegroundColor Cyan

    $curRow = @($rows | Where-Object { $_.Name -eq $current })
    if ($curRow.Count -gt 0 -and $curRow[0].AllOk) {
        Write-Host ''
        Write-Host "Your installed strategy ($current) passes ALL tests: i.ytimg.com is NOT DPI-blocked for you right now." -ForegroundColor Green
        Write-Host 'If thumbnails are still missing in the browser, the cause is in the browser itself:' -ForegroundColor Green
        Write-Host '  1) fully close and reopen the browser (it keeps old IPs/connections in memory);' -ForegroundColor Green
        Write-Host '  2) disable QUIC: chrome://flags/#enable-quic -> Disabled  (edge://flags/... for Edge);' -ForegroundColor Green
        Write-Host '  3) turn off broken IPv6: ytimg-fix.bat ipv4;' -ForegroundColor Green
        Write-Host '  4) check VPN/proxy extensions and ad blockers.' -ForegroundColor Green
        return
    }
    if ($found) {
        Write-Host ''
        Write-Host "Working strategy found: $found" -ForegroundColor Green
        if (-not $svc) {
            Write-Host "You run zapret from a .bat window: close it and start '$found.bat' instead." -ForegroundColor Yellow
            return
        }
        if (-not $parsed[$found]) {
            Write-Host "Apply it manually: run service.bat -> 1. Reinstall Service -> choose '$found'." -ForegroundColor Yellow
            return
        }
        if (Read-YesNo -Prompt "Switch the zapret service to '$found' now?" -DefaultYes) {
            Set-ZapretServiceStrategy -Name $found -ZapretRoot $root -Vars $vars
            $res = Invoke-UrlChecksParallel -Targets $strategyTargets -MaxTimeSec 8
            $okCount = @($strategyTargets | Where-Object { $res[$_.Label] -and $res[$_.Label].Ok }).Count
            if ($okCount -eq $strategyTargets.Count) {
                Write-Host "Verification with the service: $okCount/$($strategyTargets.Count) OK. Now run the fix again: ytimg-fix.bat" -ForegroundColor Green
            } else {
                Write-Warning "Verification with the service: $okCount/$($strategyTargets.Count) OK. If the fix still fails, re-run the tester with: ytimg-fix.bat strategy all"
            }
        }
        return
    }
    Write-Host ''
    Write-Host 'NO strategy passed all tests.' -ForegroundColor Red
    if (@($rows | Where-Object { $_.Detail -match 'i\.ytimg\.com=' -and $_.Detail -notmatch 'i1\.ytimg\.com=' }).Count -gt 0) {
        Write-Host 'Your ISP cuts the SNI "i.ytimg.com" on every strategy while i1/i4/i9.ytimg.com work.' -ForegroundColor Yellow
        Write-Host 'Use the userscript fallback (ytimg-fallback.user.js - see README) or a VPN (ytimg-fix.bat warp).' -ForegroundColor Yellow
    } else {
        Write-Host 'zapret alone does not bypass your ISP blocking: use a VPN (ytimg-fix.bat warp).' -ForegroundColor Yellow
    }
}

function Test-MediaEndpoints {
    param(
        [string[]]$YouTubeHostsToCheck = @('i.ytimg.com', 'i1.ytimg.com', 'i4.ytimg.com', 'i9.ytimg.com'),
        [switch]$SkipYouTube,
        [switch]$SkipDiscord
    )

    $allOk = $true
    $iYtimgFailed = $false
    $subYtimgOk = $false
    $dcAllOk = $true
    $script:LastDiscordOk = $null
    if (-not $SkipYouTube) {
        $ytTests = @(
            @('https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg', 1000),
            @('https://i.ytimg.com/vi_webp/dQw4w9WgXcQ/mqdefault.webp', 1000)
        )
        foreach ($h in $YouTubeHostsToCheck) {
            if ($h -eq 'i.ytimg.com') { continue }
            if ($h -like '*.ggpht.com' -or $h -like '*.googleusercontent.com') {
                $ytTests += ,@("https://$h/favicon.ico", 100)
            } elseif ($h -eq 's.ytimg.com') {
                $ytTests += ,@('https://s.ytimg.com/yts/img/favicon-vfl8qSV2F.ico', 100)
            } else {
                $ytTests += ,@("https://$h/vi/dQw4w9WgXcQ/mqdefault.jpg", 1000)
            }
        }

        foreach ($t in $ytTests) {
            $u = $t[0]; $minB = $t[1]
            $r = Invoke-CurlCheck -Url $u -MinBytes $minB -AcceptedCodes @('200') -MaxTimeSec 6
            if ($r.Ok) {
                $kb = [math]::Round($r.Bytes / 1024, 1)
                Write-Host "  [OK]   $u -> HTTP $($r.Code) ($($r.Ip), ${kb} KB, $($r.TimeSec)s)" -ForegroundColor Green
                if ($u -notlike 'https://i.ytimg.com/*') { $subYtimgOk = $true }
            } else {
                Write-Host "  [FAIL] $u -> HTTP $($r.Code) ($($r.Ip), $($r.Bytes) B, $($r.TimeSec)s, curl=$($r.ExitCode))" -ForegroundColor Red
                $allOk = $false
                if ($u -like 'https://i.ytimg.com/*') { $iYtimgFailed = $true }
            }
        }

        if ($iYtimgFailed -and $subYtimgOk) {
            Write-Host ''
            Write-Host '  [ACTION REQUIRED] i1/i4/i9.ytimg.com work, but i.ytimg.com is still cut by ISP DPI (SNI block).' -ForegroundColor Yellow
            Write-Host '  Changing the IP will NOT help. Automatic fix: run  ytimg-fix.bat strategy  (menu option 10) -' -ForegroundColor Yellow
            Write-Host '  it tests every zapret strategy and switches to one that passes i.ytimg.com.' -ForegroundColor Yellow
            Write-Host '  If no strategy passes: use the userscript fallback (ytimg-fallback.user.js, see README) or a VPN (ytimg-fix.bat warp).' -ForegroundColor Yellow
        }
    }

    if (-not $SkipDiscord) {
        $rMedia = Invoke-CurlCheck -Url 'https://media.discordapp.net/assets/og_img_discord_home.png' -MinBytes 100000 -AcceptedCodes @('200') -MaxTimeSec 8
        $rCdn   = Invoke-CurlCheck -Url 'https://cdn.discordapp.com/assets/og_img_discord_home.png' -MinBytes 100000 -AcceptedCodes @('200') -MaxTimeSec 8
        $rExt1  = Invoke-CurlCheck -Url 'https://images-ext-1.discordapp.net/' -HeadOnly -MinBytes 0 -AcceptedCodes @('200', '401', '403', '404') -MaxTimeSec 6
        $rApi   = Invoke-CurlCheck -Url 'https://discord.com/api/v9/experiments' -MinBytes 100 -AcceptedCodes @('200') -MaxTimeSec 6

        $dcResults = @(
            @('https://media.discordapp.net/assets/og_img_discord_home.png', $rMedia, $true),
            @('https://cdn.discordapp.com/assets/og_img_discord_home.png',   $rCdn,   $true),
            @('https://images-ext-1.discordapp.net/',                        $rExt1,  $false),
            @('https://discord.com/api/v9/experiments',                      $rApi,   $true)
        )
        foreach ($item in $dcResults) {
            $u = $item[0]; $r = $item[1]; $showKb = $item[2]
            if ($r.Ok) {
                $sizeStr = if ($showKb) { "$([math]::Round($r.Bytes / 1024, 1)) KB, " } else { '' }
                Write-Host "  [OK]   $u -> HTTP $($r.Code) ($($r.Ip), ${sizeStr}$($r.TimeSec)s)" -ForegroundColor Green
            } else {
                Write-Host "  [FAIL] $u -> HTTP $($r.Code) ($($r.Ip), $($r.Bytes) B, $($r.TimeSec)s, curl=$($r.ExitCode))" -ForegroundColor Red
                $allOk = $false
                $dcAllOk = $false
            }
        }
        $script:LastDiscordOk = $dcAllOk
    }

    return $allOk
}

if (-not (Test-Path -LiteralPath $hostsPath)) {
    throw "hosts file not found: $hostsPath"
}

function Remove-AutoHealTask {
    if (Get-Command 'Unregister-ScheduledTask' -ErrorAction SilentlyContinue) {
        try {
            $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            if ($existing) {
                Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
            }
            return
        } catch {}
    }
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & schtasks.exe /Delete /TN $taskName /F 2>$null | Out-Null
    } finally {
        $ErrorActionPreference = $prevEap
    }
}

if ($InstallTask) {
    $psExe = (Get-Process -Id $PID).Path
    $argStr = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$scriptPath`" -AutoHeal"
    if (Get-Command 'Register-ScheduledTask' -ErrorAction SilentlyContinue) {
        $action    = New-ScheduledTaskAction -Execute $psExe -Argument $argStr
        $trigger   = New-ScheduledTaskTrigger -AtLogOn
        $principal = New-ScheduledTaskPrincipal -UserId ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
        $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
        [void](Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force)
    } else {
        $cmd = "`"$psExe`" $argStr"
        & schtasks.exe /Create /TN $taskName /SC ONLOGON /RL HIGHEST /F /TR $cmd
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to create scheduled task $taskName"
        }
    }
    Write-Host "Scheduled task '$taskName' installed (runs at logon to auto-heal broken media IPs)." -ForegroundColor Green
    exit 0
}

if ($RemoveTask) {
    Remove-AutoHealTask
    Write-Host "Scheduled task '$taskName' removed (if it existed)."
    exit 0
}

if ($FixWarp) {
    Invoke-FixWarp -IsDryRun:$DryRun
    exit 0
}

if ($UndoWarp) {
    Invoke-UndoWarp -IsDryRun:$DryRun
    exit 0
}

if ($Site) {
    Invoke-SiteDoctor -Target $Site -IsDryRun:$DryRun
    exit 0
}

if ($IPv4Only) {
    Invoke-IPv4Only -IsDryRun:$DryRun
    exit 0
}

if ($IPv4OnlyRemove) {
    Invoke-IPv4Only -Disable -IsDryRun:$DryRun
    exit 0
}

if ($TestStrategies) {
    Invoke-StrategyTester -IsDryRun:$DryRun -All:$All
    exit 0
}

if ($Check) {
    $zapretRoot = Find-ZapretRoot
    $hasBlock = (Get-Content -LiteralPath $hostsPath -ErrorAction SilentlyContinue) -contains $beginMark
    Write-Host "Zapret folder : $(if ($zapretRoot) { $zapretRoot } else { 'not detected' })"
    Write-Host "hosts block   : $(if ($hasBlock) { 'present' } else { 'absent' })"
    Write-Host ''
    Write-Host 'Checking YouTube & Discord media endpoints...'
    $ok = Test-MediaEndpoints -SkipYouTube:$DiscordOnly -SkipDiscord:$YouTubeOnly
    Invoke-Diagnostics -DetectedZapretRoot $zapretRoot
    if ($ok) { exit 0 } else { exit 1 }
}

if ($AutoHeal) {
    $ytOk = Invoke-CurlCheck -Url 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg' -MinBytes 1000 -AcceptedCodes @('200') -MaxTimeSec 4
    $dcOk = Invoke-CurlCheck -Url 'https://media.discordapp.net/assets/og_img_discord_home.png' -MinBytes 100000 -AcceptedCodes @('200') -MaxTimeSec 5
    if ($ytOk.Ok -and $dcOk.Ok) {
        Write-Host 'AutoHeal check: YouTube & Discord media are healthy. Nothing to change.'
        exit 0
    }
    Write-Host 'AutoHeal check detected broken media endpoint(s); refreshing fix...'
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

if ($Remove) {
    $hostsLines = @(Get-Content -LiteralPath $hostsPath -ErrorAction SilentlyContinue)
    $cur = Remove-FixBlock -Lines $hostsLines
    $blockIps = @(Get-BlockHostEntries -Lines $hostsLines | ForEach-Object { $_.Ip } | Select-Object -Unique)
    $removeRoot = Find-ZapretRoot
    $ipv4State = Get-StateValue -Name 'IPv6DisabledOn'
    if ($DryRun) {
        Write-Host '[DryRun] Would remove ytimg-fix block from hosts and flush DNS.'
        if ($removeRoot -and $blockIps.Count -gt 0) { Write-Host "[DryRun] Would remove our IP entries ($($blockIps -join ', ')) from lists\ipset-all.txt (if present)." }
        if ($ipv4State) { Write-Host "[DryRun] Would re-enable IPv6 on: $ipv4State" }
        exit 0
    }
    Copy-Item -LiteralPath $hostsPath -Destination "$hostsPath.bak-$stamp"
    Write-Host "hosts backup: $hostsPath.bak-$stamp"
    Write-AsciiLines -Path $hostsPath -Lines $cur
    Write-Host 'ytimg-fix block removed from hosts.'

    if ($removeRoot -and $blockIps.Count -gt 0) {
        $ipsetPath = Join-Path $removeRoot 'lists\ipset-all.txt'
        if (Test-Path -LiteralPath $ipsetPath) {
            $txt = @(Get-Content -LiteralPath $ipsetPath -ErrorAction SilentlyContinue)
            $stale = @($txt | Where-Object { $blockIps -contains $_.Trim() })
            if ($stale.Count -gt 0) {
                Copy-Item -LiteralPath $ipsetPath -Destination "$ipsetPath.bak-$stamp"
                Write-AsciiLines -Path $ipsetPath -Lines @($txt | Where-Object { $blockIps -notcontains $_.Trim() })
                Write-Host "Removed $($stale.Count) IP entry(ies) added by ytimg-fix from lists\ipset-all.txt (backup: $ipsetPath.bak-$stamp)."
            }
        }
    }
    if ($ipv4State) {
        Invoke-IPv4Only -Disable
    }
    ipconfig /flushdns | Out-Null
    if (-not $NoRestart) { [void](Restart-ZapretServiceIfRunning) }

    Remove-AutoHealTask

    Write-Host 'Everything is rolled back: hosts, lists\ipset-all.txt, IPv4-only mode and the auto-heal task.' -ForegroundColor Green
    exit 0
}

Write-Host '[1/6] Detecting zapret & pre-flight environment...'
$zapretRoot = Find-ZapretRoot
if ($zapretRoot) {
    Write-Host "  Found zapret: $zapretRoot"
} else {
    Write-Warning '  zapret folder was not auto-detected. hosts will still be updated, but ipset-all.txt will be skipped (pass -ZapretDir or put script in zapret root).'
}

$preVpns = Find-ActiveVpnAdapters
if ($preVpns.Count -gt 0) {
    Write-Warning "  Active VPN adapter(s) detected: $($preVpns -join ', '). IP probes through a VPN pick VPN-side IPs that may fail without VPN! Turn off VPN first if results look wrong."
}

$preSvc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
$preWinws = Get-Process -Name 'winws2', 'winws' -ErrorAction SilentlyContinue
$runningBatOnly = ((-not $preSvc -or $preSvc.Status -ne 'Running') -and ($null -ne $preWinws))
if ((-not $preSvc -or $preSvc.Status -ne 'Running') -and -not $preWinws) {
    Write-Warning '  zapret is NOT running right now! Start zapret (service.bat or general*.bat) first, otherwise blocked CDN IPs may fail all probes.'
}

$ytSelected = $null
$ytHostsToFix = @()
if (-not $DiscordOnly) {
    Write-Host '[2/6] Finding fastest IPv4 for YouTube thumbnails/media (parallel)...'
    $ytDns    = Get-DomainIPv4s -Domain 'www.youtube.com'
    $ytimgDns = Get-DomainIPv4s -Domain 'i.ytimg.com'
    $imgDns   = Get-DomainIPv4s -Domain 'img.youtube.com'
    $ggphtDns = Get-DomainIPv4s -Domain 'yt3.ggpht.com'
    $ytFallbacks = @('142.251.154.13', '142.251.151.4', '142.251.155.4', '142.251.153.4', '172.217.194.102', '142.250.74.110', '142.250.185.78', '173.194.73.119', '173.194.222.132', '64.233.165.119', '74.125.131.119')

    $ytCandidates = Merge-UniqueIps -RawIps ($ytDns + ($ytimgDns | Select-Object -First 4) + $imgDns + $ggphtDns + $ytFallbacks)
    $bestYt = Find-FastestIp -Candidates $ytCandidates -TestHost 'i.ytimg.com' -TestUrl 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg' -MinBytes 1000
    if (-not $bestYt) {
        if ($YouTubeOnly) {
            throw 'No working IPv4 found for YouTube thumbnails (i.ytimg.com). Make sure zapret is running, disconnect VPN, and try another zapret strategy.'
        }
        Write-Warning 'No working IPv4 found for YouTube thumbnails (i.ytimg.com). Will still try Discord.'
    } else {
        $ytSelected = $bestYt.Ip
        $ytHostsToFix = @($ytCoreHosts)

        Write-Host '  Checking optional YouTube avatar/asset hosts...'
        foreach ($pair in $ytOptionalChecks) {
            $optHost = $pair[0]; $optUrl = $pair[1]
            $optRes = Invoke-CurlCheck -Url $optUrl -MinBytes 100 -AcceptedCodes @('200') -MaxTimeSec 3
            if (-not $optRes.Ok) {
                Write-Host "    $optHost is unreachable -> will add to hosts" -ForegroundColor Yellow
                $ytHostsToFix += $optHost
            }
        }
        Write-Host "  Selected YouTube IP: $ytSelected ($([int][math]::Round($bestYt.TimeSec * 1000)) ms)" -ForegroundColor Cyan
    }
} else {
    Write-Host '[2/6] Skipping YouTube (-DiscordOnly).'
}

$discordSelected = $null
if (-not $YouTubeOnly) {
    Write-Host '[3/6] Finding fastest IPv4 for Discord media (parallel, >100KB check)...'
    $dcPool = @('162.159.129.233', '162.159.130.233', '162.159.133.233', '162.159.128.233', '162.159.134.233', '162.159.135.233', '162.159.136.233', '162.159.137.233', '162.159.138.233', '162.159.138.232', '162.159.137.232', '162.159.135.232', '162.159.136.232')
    $dcCdnDns = Get-DomainIPv4s -Domain 'cdn.discordapp.com'
    $dcMainDns = Get-DomainIPv4s -Domain 'discord.com'
    $dcCandidates = Merge-UniqueIps -RawIps ($dcPool + $dcCdnDns + $dcMainDns)

    $bestDc = Find-FastestIp -Candidates $dcCandidates -TestHost 'media.discordapp.net' -TestUrl 'https://media.discordapp.net/assets/og_img_discord_home.png' -MinBytes 100000 -MaxTimeSec 10
    if (-not $bestDc) {
        if ($DiscordOnly) {
            throw 'No working IPv4 found for Discord media (media.discordapp.net).'
        }
        Write-Warning 'No working IPv4 found for Discord media (media.discordapp.net). Continuing with YouTube only.'
    } else {
        $discordSelected = $bestDc.Ip
        Write-Host "  Selected Discord IP: $discordSelected ($([int][math]::Round($bestDc.TimeSec * 1000)) ms)" -ForegroundColor Cyan
    }
} else {
    Write-Host '[3/6] Skipping Discord (-YouTubeOnly).'
}

if (-not $ytSelected -and -not $discordSelected) {
    throw 'Neither YouTube nor Discord found any working IPv4. Ensure zapret is running, disconnect any VPN, then run: ytimg-fix.bat strategy'
}

# entries of the previous ytimg-fix block (older versions also wrote the Discord IP into ipset-all.txt)
$oldEntries = @(Get-BlockHostEntries -Lines (Get-Content -LiteralPath $hostsPath -ErrorAction SilentlyContinue))
$oldDiscordIps = @($oldEntries | Where-Object { $discordHosts -contains $_.Host } | ForEach-Object { $_.Ip } | Select-Object -Unique)

$hostsPlanned = @()
if ($ytSelected)      { $hostsPlanned += $ytHostsToFix }
if ($discordSelected) { $hostsPlanned += $discordHosts }

$block = @($beginMark)
if ($ytSelected) {
    foreach ($h in $ytHostsToFix) { $block += "$ytSelected $h" }
}
if ($discordSelected) {
    foreach ($h in $discordHosts) { $block += "$discordSelected $h" }
}
$block += $endMark

# Only the YouTube IP goes to ipset-all.txt. Discord media is bypassed by zapret HOSTLISTS (by SNI), so the
# Discord/Cloudflare IP is deliberately NOT written to the ipset: IP-based packet mangling must never touch
# Discord voice (*.discord.media, UDP). Leftovers written by older versions are removed.
$ipsToAdd = @()
if ($ytSelected) { $ipsToAdd += $ytSelected }
$staleIpsetIps = @()
if ($discordSelected) {
    $staleIpsetIps = @($oldDiscordIps | Where-Object { $_ -and ($_ -ne $ytSelected) })
}

$needYtHostlistEnsure = $false
if ($zapretRoot -and -not $DiscordOnly) {
    $listsDir = Join-Path $zapretRoot 'lists'
    $combinedHl = ''
    foreach ($lf in @('list-google.txt', 'list-general.txt', 'list-general-user.txt')) {
        $lp = Join-Path $listsDir $lf
        if (Test-Path -LiteralPath $lp) {
            $combinedHl += "`n" + (Get-Content -LiteralPath $lp -Raw -ErrorAction SilentlyContinue)
        }
    }
    if ($combinedHl -notmatch 'ytimg\.com') {
        $needYtHostlistEnsure = $true
    }
}

if ($DryRun) {
    Write-Host ''
    Write-Host '[DryRun] Planned changes (no files were modified):' -ForegroundColor Cyan
    $dryConflicts = Get-ConflictingHostsEntries -Lines (Get-Content -LiteralPath $hostsPath -ErrorAction SilentlyContinue) -TargetHosts $hostsPlanned
    if ($dryConflicts.Count -gt 0) {
        Write-Host "  hosts duplicates: would comment out $($dryConflicts.Count) conflicting line(s) outside ytimg-fix block" -ForegroundColor Yellow
    }
    Write-Host "  hosts ($hostsPath):"
    foreach ($line in $block) { Write-Host "    $line" }
    if ($zapretRoot) {
        $ipsetPath = Join-Path $zapretRoot 'lists\ipset-all.txt'
        $txt = @(Get-Content -LiteralPath $ipsetPath -ErrorAction SilentlyContinue | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
        $missing = @($ipsToAdd | Where-Object { $txt -notcontains $_ })
        if ($missing.Count -gt 0) {
            Write-Host "  ipset-all.txt ($ipsetPath): would append $($missing -join ', ')"
        } else {
            Write-Host "  ipset-all.txt ($ipsetPath): all selected IPs already present"
        }
        $dryStale = @($txt | Where-Object { $staleIpsetIps -contains $_ })
        if ($dryStale.Count -gt 0) {
            Write-Host "  ipset-all.txt: would REMOVE Discord IP(s) $($dryStale -join ', ') (voice-safe: Discord is bypassed by zapret hostlists instead)"
        }
        if ($needYtHostlistEnsure) {
            Write-Host "  list-general-user.txt: would append ytimg.com, i.ytimg.com"
        }
    }
    exit 0
}

Write-Host '[4/6] Updating hosts...'
Copy-Item -LiteralPath $hostsPath -Destination "$hostsPath.bak-$stamp"
Write-Host "  Backup: $hostsPath.bak-$stamp"
$cur = Remove-FixBlock -Lines (Get-Content -LiteralPath $hostsPath)
$cleanRes = CommentOut-ConflictingHostsEntries -Lines $cur -TargetHosts $hostsPlanned
if ($cleanRes.DisabledCount -gt 0) {
    Write-Host "  Disabled $($cleanRes.DisabledCount) conflicting hosts line(s) above ytimg-fix block:" -ForegroundColor Yellow
    foreach ($dl in $cleanRes.DisabledLines) {
        Write-Host "    # [disabled] $dl" -ForegroundColor Yellow
    }
}
Write-AsciiLines -Path $hostsPath -Lines ($cleanRes.Lines + $block)
Write-Host "  hosts updated ($($block.Count - 2) entries)."

Write-Host '[5/6] Updating zapret lists, flushing DNS & restarting zapret...'
if ($zapretRoot) {
    $ipsetPath = Join-Path $zapretRoot 'lists\ipset-all.txt'
    $txt = @(Get-Content -LiteralPath $ipsetPath | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    $missing = @($ipsToAdd | Where-Object { $txt -notcontains $_ })
    $stale = @($txt | Where-Object { $staleIpsetIps -contains $_ })
    if (($missing.Count + $stale.Count) -gt 0) {
        Copy-Item -LiteralPath $ipsetPath -Destination "$ipsetPath.bak-$stamp"
        $newTxt = @($txt | Where-Object { $staleIpsetIps -notcontains $_ }) + $missing
        Write-AsciiLines -Path $ipsetPath -Lines $newTxt
        if ($missing.Count -gt 0) {
            Write-Host "  Added to ipset-all.txt: $($missing -join ', ') (backup: $ipsetPath.bak-$stamp)"
        }
        if ($stale.Count -gt 0) {
            Write-Host "  Removed Discord IP(s) from ipset-all.txt: $($stale -join ', ') (voice-safe: Discord media is bypassed by zapret hostlists)" -ForegroundColor Cyan
        }
    } else {
        Write-Host "  ipset-all.txt is up to date ($ipsetPath)"
    }

    if ($needYtHostlistEnsure) {
        $lguPath = Join-Path $zapretRoot 'lists\list-general-user.txt'
        $lguLines = @()
        if (Test-Path -LiteralPath $lguPath) {
            Copy-Item -LiteralPath $lguPath -Destination "$lguPath.bak-$stamp"
            $lguLines = @(Get-Content -LiteralPath $lguPath -ErrorAction SilentlyContinue | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        }
        $toEnsure = @('ytimg.com', 'i.ytimg.com') | Where-Object { $lguLines -notcontains $_ }
        if ($toEnsure.Count -gt 0) {
            Write-AsciiLines -Path $lguPath -Lines ($lguLines + $toEnsure)
            Write-Host "  Added missing domains to list-general-user.txt: $($toEnsure -join ', ')"
        }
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

Write-Host '[6/6] Verifying YouTube & Discord media...'
$verified = Test-MediaEndpoints -YouTubeHostsToCheck $ytHostsToFix -SkipYouTube:(-not $ytSelected) -SkipDiscord:(-not $discordSelected)

# Safety net: if Discord media broke after its IP left ipset-all.txt (unusual setup), restore the old behaviour for this PC.
if ($discordSelected -and $zapretRoot -and ($script:LastDiscordOk -eq $false) -and ($staleIpsetIps.Count -gt 0)) {
    Write-Warning 'Discord media failed after its IP was removed from ipset-all.txt. Restoring the previous behaviour for this PC...'
    $ipsetPath = Join-Path $zapretRoot 'lists\ipset-all.txt'
    $txt = @(Get-Content -LiteralPath $ipsetPath | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    if ($txt -notcontains $discordSelected) {
        Write-AsciiLines -Path $ipsetPath -Lines ($txt + @($discordSelected))
        if (-not $NoRestart) { [void](Restart-ZapretServiceIfRunning) }
        Write-Host '  Discord IP was re-added to ipset-all.txt (required on this setup).' -ForegroundColor Yellow
        Write-Host '  If Discord VOICE misbehaves (huge ping), run: ytimg-fix.bat strategy' -ForegroundColor Yellow
        Write-Host '  Re-verifying Discord media...'
        [void](Test-MediaEndpoints -SkipYouTube)
    }
}
Invoke-Diagnostics -DetectedZapretRoot $zapretRoot

Write-Host ''
if ($runningBatOnly) {
    Write-Host '[IMPORTANT] zapret is running from a .bat window, not a Windows service - close and re-open your zapret .bat window now so new lists take effect!' -ForegroundColor Yellow
}

if (-not $AutoHeal) {
    if ($script:DiagIpv6Broken) {
        if (Read-YesNo -Prompt '  Broken IPv6 detected - it breaks Discord voice and stalls images. Disable IPv6 on the active adapter now?') {
            Invoke-IPv4Only
        }
    }
    $browsers = Get-RunningBrowsers
    if ($browsers.Count -gt 0) {
        Write-Host "  NOTE: $($browsers -join ', ') is running and keeps the OLD IPs/connections in memory until a full restart." -ForegroundColor Yellow
        if (Read-YesNo -Prompt '  Close these browsers now (tabs can be restored later with Ctrl+Shift+T)?') {
            $stillRunning = Close-BrowsersGracefully -Names $browsers
            if ($stillRunning.Count -gt 0) {
                Write-Host "  Still running in background: $($stillRunning -join ', ') - quit it from the tray icon." -ForegroundColor Yellow
            } else {
                Write-Host '  Browsers closed. Open them again now.' -ForegroundColor Green
            }
        }
    }
}

Write-Host ''
if ($verified) {
    Write-Host 'Done! Refresh YouTube with Ctrl+F5 and Discord with Ctrl+R (or restart Discord from tray).' -ForegroundColor Green
} else {
    Write-Warning 'Some checks failed. Review Diagnostics / [ACTION REQUIRED] notices above.'
    Write-Host '  Next step for "i.ytimg.com still cut":  ytimg-fix.bat strategy   (tests all zapret strategies automatically).' -ForegroundColor Yellow
}
