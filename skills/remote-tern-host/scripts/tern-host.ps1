<#
tern-host.ps1 - prepare and look after a Tern remote host on Windows (PowerShell 5.1+).
Run it ON the Windows machine other computers should reach:
  powershell -NoProfile -ExecutionPolicy Bypass -File tern-host.ps1 info
or straight from the web as a script block (no file, no execution-policy change):
  $rt = [scriptblock]::Create((iwr <raw-url>/tern-host.ps1 -UseBasicParsing).Content); & $rt info
`help` lists the commands. Only `enable-ssh` needs an elevated (administrator) PowerShell.
#>
param(
  [Parameter(Position = 0)][string]$Command = 'help',
  [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]]$Rest = @()
)

# 'Continue': under 'Stop', PowerShell 5.1 turns a native command's stderr into a terminating error.
$ErrorActionPreference = 'Continue'

# sshx (and some other remote terminals) start Windows shells with an empty environment: no
# USERPROFILE, LOCALAPPDATA or PATH. Rebuild this process's environment from the registry.
function Repair-Environment {
  if ($env:LOCALAPPDATA -and $env:USERPROFILE -and $env:Path) { return }
  $set = { param($n, $v) if ($v -and -not [Environment]::GetEnvironmentVariable($n, 'Process')) { [Environment]::SetEnvironmentVariable($n, [string]$v, 'Process') } }
  # First the per-session values (the machine scope holds USERNAME=SYSTEM).
  & $set 'USERNAME' ([Environment]::UserName)
  & $set 'COMPUTERNAME' ([Environment]::MachineName)
  $vol = Get-ItemProperty 'HKCU:\Volatile Environment' -ErrorAction SilentlyContinue
  if ($vol) { foreach ($p in $vol.PSObject.Properties) { if ($p.Name -notlike 'PS*') { & $set $p.Name $p.Value } } }
  # System folders Windows derives at logon rather than storing as variables.
  $root = if ($env:SystemRoot) { $env:SystemRoot } else { 'C:\Windows' }
  & $set 'SystemRoot' $root
  & $set 'windir' $root
  & $set 'SystemDrive' $root.Substring(0, 2)
  $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion' -ErrorAction SilentlyContinue
  if ($cv) {
    & $set 'ProgramFiles' $cv.ProgramFilesDir
    & $set 'ProgramFiles(x86)' $cv.'ProgramFilesDir (x86)'
    & $set 'CommonProgramFiles' $cv.CommonFilesDir
  }
  $pl = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue
  if ($pl) {
    & $set 'ProgramData' $pl.ProgramData
    & $set 'ALLUSERSPROFILE' $pl.ProgramData
    & $set 'PUBLIC' $pl.Public
  }
  foreach ($scope in 'Machine', 'User') {
    $vars = [Environment]::GetEnvironmentVariables($scope)
    foreach ($k in $vars.Keys) { if ($k -ne 'Path') { & $set $k $vars[$k] } }
  }
  $path = @([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) -join ';'
  [Environment]::SetEnvironmentVariable('Path', $path, 'Process')
  foreach ($k in @([Environment]::GetEnvironmentVariables('Process').Keys)) {
    $v = [Environment]::GetEnvironmentVariable($k, 'Process')
    if ($v -match '%') { [Environment]::SetEnvironmentVariable($k, [Environment]::ExpandEnvironmentVariables($v), 'Process') }
  }
}
Repair-Environment

$Label = 'so.stencil.tern.remote'
$DataDir = Join-Path $env:LOCALAPPDATA 'remote-tern'
$AuthKeys = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Say([string]$s) { Write-Output $s }
# throw, not exit: run as a script block inside someone's session, exit would close their shell.
function Die([string]$s) { throw $s }

function Find-Tern {
  if ($env:TERN_BIN -and (Test-Path $env:TERN_BIN)) { return $env:TERN_BIN }
  # tern.exe is a GUI-subsystem binary whose output PowerShell can't capture; tern.com is its console twin.
  foreach ($n in 'tern.com', 'tern.exe') {
    $p = Join-Path $env:LOCALAPPDATA "Programs\Tern\$n"
    if (Test-Path $p) { return $p }
  }
  $c = Get-Command tern -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($c) { return $c.Source }
  return $null
}

function Need-Tern {
  $t = Find-Tern
  if (-not $t) { Die 'Tern is not installed here. Install the Tern app (https://stencil.so/tern), open it once, then rerun.' }
  return $t
}

function Get-ServiceProcess {
  Get-CimInstance Win32_Process -Filter "Name='tern.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -match 'remote serve' } | Select-Object -First 1
}

function Get-RelayConns([int]$ProcessId) {
  @(Get-NetTCPConnection -OwningProcess $ProcessId -State Established -ErrorAction SilentlyContinue |
      Where-Object { $_.RemotePort -eq 443 }).Count
}

function Get-TailscaleIp {
  $exe = $null
  $ts = Get-Command tailscale -ErrorAction SilentlyContinue
  if ($ts) { $exe = $ts.Source }
  else {
    $exe = @("$env:ProgramFiles\Tailscale\tailscale.exe", 'C:\Program Files\Tailscale\tailscale.exe') |
      Where-Object { Test-Path $_ } | Select-Object -First 1
  }
  if (-not $exe) { return $null }
  $ip = & $exe ip -4 2>$null | Select-Object -First 1
  if ($LASTEXITCODE -ne 0) { return $null }
  return $ip
}

function Get-AuthorizedLines {
  if (-not (Test-Path $AuthKeys)) { return @() }
  @(Get-Content $AuthKeys | Where-Object { $_ -match '^[^#\s]' })
}

function Cmd-Info {
  $t = Need-Tern
  $ver = (& $t --version 2>$null | Select-Object -First 1)
  $eid = $null; $fp = $null
  try {
    $k = (& $t remote host-key --user 2>$null) -join '' | ConvertFrom-Json
    $eid = $k.endpoint_id; $fp = $k.fingerprint
  } catch { }
  $proc = Get-ServiceProcess
  if ($proc) {
    $svc = "running(pid $($proc.ProcessId))"
    $relay = if ((Get-RelayConns $proc.ProcessId) -gt 0) { 'linked' } else { 'down' }
  } else { $svc = 'stopped'; $relay = 'down' }
  $tsip = Get-TailscaleIp
  $keys = Get-AuthorizedLines
  $runEntry = (Get-ItemProperty $RunKey -ErrorAction SilentlyContinue).$Label
  Say ("user          {0}" -f $env:USERNAME)
  Say ("hostname      {0}" -f $env:COMPUTERNAME)
  Say ("os            Windows {0}" -f [Environment]::OSVersion.Version)
  Say ("tern          {0} ({1})" -f $t, $ver)
  Say ("service       {0}" -f $svc)
  Say ("starts at     {0}" -f $(if ($runEntry) { 'sign-in (HKCU Run)' } else { 'not registered' }))
  Say ("relay link    {0}" -f $relay)
  Say ("endpoint id   {0}" -f $(if ($eid) { $eid } else { 'unknown' }))
  Say ("fingerprint   {0}" -f $(if ($fp) { $fp } else { 'unknown' }))
  Say ("tailscale ip  {0}" -f $(if ($tsip) { $tsip } else { 'none' }))
  Say ("authorized    {0} key(s) in {1}" -f $keys.Count, $AuthKeys)
  foreach ($l in $keys) { $f = $l -split '\s+'; Say ("  - {0} ... {1}" -f $f[0], $f[-1]) }
  if ($svc -eq 'stopped') { Say 'next: tern-host.ps1 install   (and turn on Tern > Settings > Hosts > Sharing > Share sessions)' }
  $svcWord = ($svc -split '\(')[0]
  Say ("REMOTE-TERN-HOST user={0} endpoint_id={1} fingerprint={2} tailscale_ip={3} service={4} relay={5}" -f `
      $env:USERNAME, $eid, $fp, $(if ($tsip) { $tsip } else { 'none' }), $svcWord, $relay)
}

function Show-Logs([int]$N = 40) {
  $f = Join-Path $env:LOCALAPPDATA 'Tern\remote.log'
  if (Test-Path $f) { Get-Content $f -Tail $N } else { Say "no log at $f" }
}

function Cmd-Status {
  Cmd-Info
  $t = Find-Tern
  Say '--- tern remote doctor --host'
  & $t remote doctor --host 2>&1 | ForEach-Object { "$_" }
  Say '--- recent service log'
  Show-Logs 15
}

function Cmd-Install {
  $t = Need-Tern
  & $t remote install --user
  if ($LASTEXITCODE -ne 0) { Die 'tern remote install --user failed. Is Tern > Settings > Hosts > Sharing > Share sessions on?' }
  Start-Sleep -Seconds 4
  Cmd-Info
}

function Cmd-Restart {
  $t = Need-Tern
  $proc = Get-ServiceProcess
  if ($proc) { Stop-Process -Id $proc.ProcessId -Force; Start-Sleep -Seconds 2 }
  # `install --user` starts the service at once and keeps the sign-in entry.
  & $t remote install --user | Out-Null
  Start-Sleep -Seconds 6
  $proc = Get-ServiceProcess
  if (-not $proc) { Die 'service is not running after restart; see: tern-host.ps1 logs' }
  Say ("service running (pid {0}), relay connections: {1}" -f $proc.ProcessId, (Get-RelayConns $proc.ProcessId))
}

function Cmd-StopService {
  $proc = Get-ServiceProcess
  if ($proc) { Stop-Process -Id $proc.ProcessId -Force; Say "stopped pid $($proc.ProcessId)" } else { Say 'service was not running' }
  Say 'Also turn off Tern > Settings > Hosts > Sharing > Share sessions here, or it starts again at sign-in.'
}

function Test-KeyLine([string]$k) {
  return $k -match '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp\d+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+/=]+( .*)?$'
}

function Cmd-Authorize([string[]]$Parts) {
  $key = (($Parts -join ' ') -replace "`r", '').Trim()
  if (-not (Test-KeyLine $key)) { Die 'not an OpenSSH public key line (expected: ssh-ed25519 AAAA... comment)' }
  $blob = ($key -split '\s+')[1]
  $dir = Split-Path $AuthKeys
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
  $text = if (Test-Path $AuthKeys) { [IO.File]::ReadAllText($AuthKeys) } else { '' }
  if ($text.Contains($blob)) { Say 'already authorized'; return }
  if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $text += "`n" }
  [IO.File]::WriteAllText($AuthKeys, $text + $key + "`n", $Utf8NoBom)
  Say "authorized in $AuthKeys"
  $kg = Get-Command ssh-keygen -ErrorAction SilentlyContinue
  if ($kg) {
    $tmp = [IO.Path]::GetTempFileName()
    [IO.File]::WriteAllText($tmp, $key + "`n", $Utf8NoBom)
    & $kg.Source -lf $tmp
    Remove-Item $tmp -Force
  }
}

function Cmd-Unauthorize([string]$Pattern) {
  if (-not $Pattern) { Die 'usage: unauthorize PATTERN   (a comment like tern@PC, or part of the key)' }
  if (-not (Test-Path $AuthKeys)) { Die "no $AuthKeys" }
  $lines = [IO.File]::ReadAllLines($AuthKeys)
  $keep = @($lines | Where-Object { -not $_.Contains($Pattern) })
  $n = $lines.Count - $keep.Count
  if ($n -eq 0) { Say "no line matches '$Pattern'"; return }
  Copy-Item $AuthKeys "$AuthKeys.bak-remote-tern" -Force
  $out = if ($keep.Count) { ($keep -join "`n") + "`n" } else { '' }
  [IO.File]::WriteAllText($AuthKeys, $out, $Utf8NoBom)
  Say "removed $n line(s); backup: $AuthKeys.bak-remote-tern"
}

function Get-StandbySeconds {
  # Current scheme's "Sleep after" (AC, DC) in seconds.
  $q = powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE
  $ac = ($q | Select-String 'Current AC Power Setting Index: 0x([0-9a-fA-F]+)').Matches.Groups[1].Value
  $dc = ($q | Select-String 'Current DC Power Setting Index: 0x([0-9a-fA-F]+)').Matches.Groups[1].Value
  return @([Convert]::ToInt32($ac, 16), [Convert]::ToInt32($dc, 16))
}

function Cmd-KeepAwake([string[]]$A) {
  if (-not (Test-Path $DataDir)) { New-Item -ItemType Directory -Path $DataDir | Out-Null }
  $pidf = Join-Path $DataDir 'keep-awake.pid'
  $sub = if ($A.Count) { $A[0] } else { 'status' }
  switch ($sub) {
    'on' {
      $hours = if ($A.Count -gt 1) { [int]$A[1] } else { 3 }
      Cmd-KeepAwake @('off') | Out-Null
      $secs = if ($hours -eq 0) { [int]::MaxValue } else { $hours * 3600 }
      $code = @"
Add-Type -Namespace RT -Name P -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);'
[RT.P]::SetThreadExecutionState([uint32]2147483649) | Out-Null
Start-Sleep -Seconds $secs
"@
      $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
      $p = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList '-NoProfile', '-EncodedCommand', $enc
      Set-Content -Path $pidf -Value $p.Id
      if ($hours -eq 0) { Say "kept awake until 'keep-awake off' or sign-out (pid $($p.Id)); closing the lid follows its own setting" }
      else { Say "kept awake for $hours h (pid $($p.Id)); closing the lid follows its own setting" }
    }
    'off' {
      if (Test-Path $pidf) {
        $id = [int](Get-Content $pidf)
        Stop-Process -Id $id -Force -ErrorAction SilentlyContinue
        Remove-Item $pidf -Force
        Say 'keep-awake stopped'
      } else { Say 'no keep-awake running' }
    }
    'status' {
      if ((Test-Path $pidf) -and (Get-Process -Id ([int](Get-Content $pidf)) -ErrorAction SilentlyContinue)) { Say "keep-awake: running (pid $(Get-Content $pidf))" } else { Say 'keep-awake: not running' }
      $s = Get-StandbySeconds
      Say ("sleep after: plugged in {0} min, on battery {1} min (0 = never)" -f [int]($s[0] / 60), [int]($s[1] / 60))
    }
    'permanent' {
      $before = Join-Path $DataDir 'standby-before.txt'
      if (-not (Test-Path $before)) { (Get-StandbySeconds) -join ',' | Set-Content $before }
      powercfg /change standby-timeout-ac 0
      powercfg /change standby-timeout-dc 0
      Say "never sleeps on its own now (saved old values to $before); the lid follows its own setting"
    }
    'restore' {
      $before = Join-Path $DataDir 'standby-before.txt'
      if (-not (Test-Path $before)) { Die "nothing saved: 'keep-awake permanent' was not used here" }
      $v = (Get-Content $before) -split ','
      powercfg /change standby-timeout-ac ([int]([int]$v[0] / 60))
      powercfg /change standby-timeout-dc ([int]([int]$v[1] / 60))
      Remove-Item $before -Force
      Say 'restored the previous sleep timeouts'
    }
    default { Die 'usage: keep-awake on [HOURS, 0=until off]|off|status|permanent|restore' }
  }
}

function Cmd-EnableSsh {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { Die 'run this from an elevated PowerShell (Run as administrator)' }
  $cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' | Select-Object -First 1
  if ($cap.State -ne 'Installed') { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }
  Set-Service sshd -StartupType Automatic
  Start-Service sshd
  Say 'OpenSSH Server is running and starts at boot. Other computers can now run: tern remote setup USER@THIS-PC'
  Say 'Note: for administrator accounts, sshd reads C:\ProgramData\ssh\administrators_authorized_keys, not ~/.ssh/authorized_keys.'
}

function Show-Usage {
  @'
tern-host.ps1 - prepare and look after a Tern remote host (Windows)

  info                          tern, service, relay link, endpoint id, fingerprint, tailscale ip, authorized keys
  status                        info + tern remote doctor --host + recent log
  install                       start Tern's per-user remote service (needs Share sessions on in Tern)
  authorize 'ssh-ed25519 AAAA... comment'
                                let that client key log in (%USERPROFILE%\.ssh\authorized_keys)
  unauthorize PATTERN           remove matching key lines (backup kept)
  restart                       restart the service
  logs [N]                      last N lines of %LOCALAPPDATA%\Tern\remote.log
  keep-awake on [HOURS]|off|status|permanent|restore
                                stop idle sleep; permanent/restore change the power plan's sleep timeouts
  enable-ssh                    (admin) install and start OpenSSH Server so others can use `tern remote setup`
  stop-service                  stop serving (also turn off Share sessions in Tern)
'@
}

switch ($Command) {
  'info' { Cmd-Info }
  'status' { Cmd-Status }
  'install' { Cmd-Install }
  'authorize' { Cmd-Authorize $Rest }
  'unauthorize' { Cmd-Unauthorize ($Rest -join ' ') }
  'restart' { Cmd-Restart }
  'logs' { Show-Logs $(if ($Rest.Count) { [int]$Rest[0] } else { 40 }) }
  'keep-awake' { Cmd-KeepAwake $Rest }
  'enable-ssh' { Cmd-EnableSsh }
  'stop-service' { Cmd-StopService }
  default { Show-Usage }
}
