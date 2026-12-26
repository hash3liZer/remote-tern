<#
install.ps1 - copy the remote-tern-host skill into your agent's skills folder(s).
  .\install.ps1                      -> every existing one of ~\.claude\skills, ~\.agents\skills
  .\install.ps1 -Dest C:\path\skills -> that folder (created if missing)
#>
param([string[]]$Dest = @())
$ErrorActionPreference = 'Stop'
$src = Join-Path $PSScriptRoot 'skills\remote-tern-host'
if (-not (Test-Path (Join-Path $src 'SKILL.md'))) { throw 'run this from a clone of remote-tern' }

if (-not $Dest.Count) {
  $Dest = @((Join-Path $HOME '.claude\skills'), (Join-Path $HOME '.agents\skills')) | Where-Object { Test-Path $_ }
  if (-not $Dest.Count) { $Dest = @(Join-Path $HOME '.claude\skills') }
}

foreach ($d in $Dest) {
  New-Item -ItemType Directory -Force -Path $d | Out-Null
  $target = Join-Path $d 'remote-tern-host'
  if (Test-Path $target) { Remove-Item -Recurse -Force $target }
  Copy-Item -Recurse $src $target
  Write-Output "installed: $target"
}
