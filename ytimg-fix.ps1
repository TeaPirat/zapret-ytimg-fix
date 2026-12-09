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

    $args = @('-4', '--ssl-no-revoke', '--connect-timeout', '4', '--max-time', "$MaxTimeSec", '-s', '-o', 'NUL', '-w', '%{http_code} %{remote_ip} %{size_download} %{time_total}')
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

    $parts = ("$raw".Trim() -split '\s+')
    $code  = if ($parts.Count -ge 1 -and $parts[0]) { $parts[0] } else { '000' }
    $ip    = if ($parts.Count -ge 2 -and $parts[1]) { $parts[1] } else { '-' }
    $bytes = [long]0
    $sec   = [double]0.0
    if ($parts.Count -ge 3) { [void][long]::TryParse($parts[2], [ref]$bytes) }
    if ($parts.Count -ge 4) {
        $timeNorm = $parts[3] -replace ',', '.'
        [void][double]::TryParse($timeNorm, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$sec)
    }

    $ok = ($exit -eq 0 -and ($AcceptedCodes -contains $code) -and $bytes -ge $MinBytes)
    return [PSCustomObject]@{ Ok = $ok; Code = $code; Ip = $ip; Bytes = $bytes; TimeSec = $sec; Missing = $false }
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

function Test-PortInRangeSpec {
    param([string]$RangeSpec, [int]$Port)
    if ([string]::IsNullOrWhiteSpace($RangeSpec)) { return $false }
    foreach ($tok in ($RangeSpec -split ',')) {
        $t = $tok.Trim()
        if ($t -match '^(\d+)$') {
            if ([int]$Matches[1] -eq $Port) { return $true }
        } elseif ($t -match '^(\d+)-(\d+)$') {
            $lo = [int]$Matches[1]; $hi = [int]$Matches[2]
            if ($Port -ge $lo -and $Port -le $hi) { return $true }
        }
    }
    return $false
}

function Merge-PortRangeSpec {
    param([string]$Existing, [int[]]$RequiredPorts)
    if ([string]::IsNullOrWhiteSpace($Existing) -or $Existing.Trim() -eq '12') {
        return ($RequiredPorts -join ',')
    }
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($tok in ($Existing -split ',')) {
        $t = $tok.Trim()
        if ($t -and $t -ne '12') {
            $parts.Add($t)
        }
    }
    $cleanExisting = $parts -join ','
    foreach ($p in $RequiredPorts) {
        if (-not (Test-PortInRangeSpec -RangeSpec $cleanExisting -Port $p)) {
            $parts.Add("$p")
        }
    }
    return ($parts -join ',')
}

function Update-ZapretServiceImagePathForWarp {
    param([string]$ImagePath)
    $updated = $ImagePath

    $updated = [regex]::Replace($updated, '(--wf-tcp(?:-out)?=)([^\s]+)', {
        param($m)
        $merged = Merge-PortRangeSpec -Existing $m.Groups[2].Value -RequiredPorts @(853)
        return $m.Groups[1].Value + $merged
    })

    $updated = [regex]::Replace($updated, '(--wf-udp(?:-out)?=)([^\s]+)', {
        param($m)
        $merged = Merge-PortRangeSpec -Existing $m.Groups[2].Value -RequiredPorts @(500, 1701, 2408, 4500)
        return $m.Groups[1].Value + $merged
    })

    if ($updated -match '--name="GameFilter TCP"\s+--filter-tcp=') {
        $updated = [regex]::Replace($updated, '(--name="GameFilter TCP"\s+--filter-tcp=)([^\s]+)', {
            param($m)
            $merged = Merge-PortRangeSpec -Existing $m.Groups[2].Value -RequiredPorts @(853)
            return $m.Groups[1].Value + $merged
        })
    } else {
        $updated = [regex]::Replace($updated, '(--filter-tcp=)(12)(?=\s|$)', {
            param($m)
            return $m.Groups[1].Value + '853'
        })
    }

    if ($updated -match '--name="GameFilter UDP"\s+--filter-udp=') {
        $updated = [regex]::Replace($updated, '(--name="GameFilter UDP"\s+--filter-udp=)([^\s]+)', {
            param($m)
            $merged = Merge-PortRangeSpec -Existing $m.Groups[2].Value -RequiredPorts @(500, 1701, 2408, 4500)
            return $m.Groups[1].Value + $merged
        })
    } else {
        $updated = [regex]::Replace($updated, '(--filter-udp=)(12)(?=\s|$)', {
            param($m)
            return $m.Groups[1].Value + '500,1701,2408,4500'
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
        $newTcp = Merge-PortRangeSpec -Existing $curTcp -RequiredPorts @(853)
        $newUdp = Merge-PortRangeSpec -Existing $curUdp -RequiredPorts @(500, 1701, 2408, 4500)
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
            Write-Host '  Note: zapret is not installed as a Windows service. If you launch zapret via .bat, enable GameFilter (TCP 853, UDP 500,1701,2408,4500) and restart its window.' -ForegroundColor Yellow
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
                    Write-Warning "  [$bName] Custom Secure DNS (DoH) is active (mode=$($doh.mode)). Browsers with custom DoH bypass Windows hosts! Switch Secure DNS to OS/provider default if images still fail."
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
                    Write-Warning "  [Firefox] DoH (network.trr.mode=$($Matches[1])) is enabled in $($pf.Directory.Name). It may bypass Windows hosts."
                    $dohWarnings++
                }
            } catch {}
        }
    }
    if ($dohWarnings -eq 0) {
        Write-Host '  [OK]   No custom browser Secure DNS (DoH) overrides detected.' -ForegroundColor Green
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
                    Write-Host '  [INFO] IPv6 is enabled on network adapter(s) but IPv6 internet seems unreachable. If images stall in browser, uncheck IPv6 in ncpa.cpl.' -ForegroundColor Yellow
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

function Test-MediaEndpoints {
    param(
        [string[]]$YouTubeHostsToCheck = @('i.ytimg.com', 'i1.ytimg.com', 'i4.ytimg.com', 'i9.ytimg.com'),
        [switch]$SkipYouTube,
        [switch]$SkipDiscord
    )

    $allOk = $true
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
            $r = Invoke-CurlCheck -Url $u -MinBytes $minB -AcceptedCodes @('200') -MaxTimeSec 5
            if ($r.Ok) {
                $kb = [math]::Round($r.Bytes / 1024, 1)
                Write-Host "  [OK]   $u -> HTTP $($r.Code) ($($r.Ip), ${kb} KB, $($r.TimeSec)s)" -ForegroundColor Green
            } else {
                Write-Host "  [FAIL] $u -> HTTP $($r.Code) ($($r.Ip), $($r.Bytes) B, $($r.TimeSec)s)" -ForegroundColor Red
                $allOk = $false
            }
        }
    }

    if (-not $SkipDiscord) {
        $rMedia = Invoke-CurlCheck -Url 'https://media.discordapp.net/assets/og_img_discord_home.png' -MinBytes 100000 -AcceptedCodes @('200') -MaxTimeSec 6
        $rCdn   = Invoke-CurlCheck -Url 'https://cdn.discordapp.com/assets/og_img_discord_home.png' -MinBytes 100000 -AcceptedCodes @('200') -MaxTimeSec 6
        $rExt1  = Invoke-CurlCheck -Url 'https://images-ext-1.discordapp.net/' -HeadOnly -MinBytes 0 -AcceptedCodes @('200', '401', '403', '404') -MaxTimeSec 5
        $rApi   = Invoke-CurlCheck -Url 'https://discord.com/api/v9/experiments' -MinBytes 100 -AcceptedCodes @('200') -MaxTimeSec 5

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
                Write-Host "  [FAIL] $u -> HTTP $($r.Code) ($($r.Ip), $($r.Bytes) B, $($r.TimeSec)s)" -ForegroundColor Red
                $allOk = $false
            }
        }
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
    $cur = Remove-FixBlock -Lines (Get-Content -LiteralPath $hostsPath)
    if ($DryRun) {
        Write-Host '[DryRun] Would remove ytimg-fix block from hosts and flush DNS.'
        exit 0
    }
    Copy-Item -LiteralPath $hostsPath -Destination "$hostsPath.bak-$stamp"
    Write-Host "hosts backup: $hostsPath.bak-$stamp"
    Write-AsciiLines -Path $hostsPath -Lines $cur
    ipconfig /flushdns | Out-Null

    Remove-AutoHealTask

    Write-Host 'ytimg-fix block removed from hosts and DNS cache flushed.'
    Write-Host 'Note: lists\ipset-all.txt was not modified (restore from ipset-all.txt.bak-* if needed).'
    exit 0
}

Write-Host '[1/6] Detecting zapret...'
$zapretRoot = Find-ZapretRoot
if ($zapretRoot) {
    Write-Host "  Found zapret: $zapretRoot"
} else {
    Write-Warning '  zapret folder was not auto-detected. hosts will still be updated, but ipset-all.txt will be skipped (pass -ZapretDir or put script in zapret root).'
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
        throw 'No working IPv4 found for YouTube thumbnails (i.ytimg.com).'
    }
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
} else {
    Write-Host '[2/6] Skipping YouTube (-DiscordOnly).'
}

$discordSelected = $null
if (-not $YouTubeOnly) {
    Write-Host '[3/6] Finding fastest IPv4 for Discord media (parallel, >100KB check)...'
    $dcPool = @('162.159.133.233', '162.159.128.233', '162.159.135.233', '162.159.134.233', '162.159.138.232', '162.159.137.232', '162.159.135.232', '162.159.136.232')
    $dcCdnDns = Get-DomainIPv4s -Domain 'cdn.discordapp.com'
    $dcMainDns = Get-DomainIPv4s -Domain 'discord.com'
    $dcCandidates = Merge-UniqueIps -RawIps ($dcPool + $dcCdnDns + $dcMainDns)

    $bestDc = Find-FastestIp -Candidates $dcCandidates -TestHost 'media.discordapp.net' -TestUrl 'https://media.discordapp.net/assets/og_img_discord_home.png' -MinBytes 100000 -MaxTimeSec 5
    if (-not $bestDc) {
        throw 'No working IPv4 found for Discord media (media.discordapp.net).'
    }
    $discordSelected = $bestDc.Ip
    Write-Host "  Selected Discord IP: $discordSelected ($([int][math]::Round($bestDc.TimeSec * 1000)) ms)" -ForegroundColor Cyan
} else {
    Write-Host '[3/6] Skipping Discord (-YouTubeOnly).'
}

$block = @($beginMark)
if ($ytSelected) {
    foreach ($h in $ytHostsToFix) { $block += "$ytSelected $h" }
}
if ($discordSelected) {
    foreach ($h in $discordHosts) { $block += "$discordSelected $h" }
}
$block += $endMark

$ipsToAdd = @()
if ($ytSelected)      { $ipsToAdd += $ytSelected }
if ($discordSelected) { $ipsToAdd += $discordSelected }

if ($DryRun) {
    Write-Host ''
    Write-Host '[DryRun] Planned changes (no files were modified):' -ForegroundColor Cyan
    Write-Host "  hosts ($hostsPath):"
    foreach ($line in $block) { Write-Host "    $line" }
    if ($zapretRoot) {
        $ipsetPath = Join-Path $zapretRoot 'lists\ipset-all.txt'
        $txt = @(Get-Content -LiteralPath $ipsetPath -ErrorAction SilentlyContinue | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $missing = @($ipsToAdd | Where-Object { $txt -notcontains $_ })
        if ($missing.Count -gt 0) {
            Write-Host "  ipset-all.txt ($ipsetPath): would append $($missing -join ', ')"
        } else {
            Write-Host "  ipset-all.txt ($ipsetPath): all selected IPs already present"
        }
    }
    exit 0
}

Write-Host '[4/6] Updating hosts...'
Copy-Item -LiteralPath $hostsPath -Destination "$hostsPath.bak-$stamp"
Write-Host "  Backup: $hostsPath.bak-$stamp"
$cur = Remove-FixBlock -Lines (Get-Content -LiteralPath $hostsPath)
Write-AsciiLines -Path $hostsPath -Lines ($cur + $block)
Write-Host "  hosts updated ($($block.Count - 2) entries)."

Write-Host '[5/6] Updating ipset-all.txt, flushing DNS & restarting zapret...'
if ($zapretRoot) {
    $ipsetPath = Join-Path $zapretRoot 'lists\ipset-all.txt'
    $txt = @(Get-Content -LiteralPath $ipsetPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $missing = @($ipsToAdd | Where-Object { $txt -notcontains $_ })
    if ($missing.Count -gt 0) {
        Copy-Item -LiteralPath $ipsetPath -Destination "$ipsetPath.bak-$stamp"
        Write-AsciiLines -Path $ipsetPath -Lines ($txt + $missing)
        Write-Host "  Added to ipset-all.txt: $($missing -join ', ') (backup: $ipsetPath.bak-$stamp)"
    } else {
        Write-Host "  Selected IPs already in $ipsetPath"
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
$verified = Test-MediaEndpoints -YouTubeHostsToCheck $ytHostsToFix -SkipYouTube:$DiscordOnly -SkipDiscord:$YouTubeOnly
Invoke-Diagnostics -DetectedZapretRoot $zapretRoot

Write-Host ''
if ($verified) {
    Write-Host 'Done! Refresh YouTube with Ctrl+F5 and Discord with Ctrl+R (or restart Discord from tray).' -ForegroundColor Green
} else {
    Write-Warning 'Some checks failed. Review Diagnostics above (especially browser Secure DNS / DoH).'
}
