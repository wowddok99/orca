param([string]$Case, [string]$Version)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$cli = Join-Path $env:RUNNER_TEMP 'cli'
New-Item -ItemType Directory -Force $cli | Out-Null
npm install --prefix $cli --no-audit --no-fund --silent "@openai/codex@$Version" | Out-Null
$codex = (Get-ChildItem $cli -Recurse -Filter codex.exe | Select-Object -First 1).FullName
Write-Host "codex: $(& $codex --version)  case: $Case  build: $([Environment]::OSVersion.Version)"

$sys = Join-Path $env:USERPROFILE '.codex'
$accounts = Join-Path $env:APPDATA 'app-data\codex-accounts'
$a = Join-Path $accounts 'a\home'
$b = Join-Path $accounts 'b\home'
$work = Join-Path $env:USERPROFILE 'work'
New-Item -ItemType Directory -Force $work | Out-Null
$homes = [ordered]@{ S = $sys; A = $a; B = $b }
foreach ($h in $homes.Values) {
  New-Item -ItemType Directory -Force $h | Out-Null
  Set-Content (Join-Path $h 'config.toml') "[windows]`nsandbox = `"elevated`"`n"
}
$script:passwordSets = 0
$script:lastSet = ''
$script:logCounts = @{}

function Get-SetTimes {
  $parts = foreach ($n in 'CodexSandboxOffline', 'CodexSandboxOnline') {
    $u = Get-LocalUser $n -ErrorAction SilentlyContinue
    if ($u) { $u.PasswordLastSet.ToString('HH:mm:ss.fff') } else { 'none' }
  }
  $parts -join '/'
}
function Get-LogLines([string]$h) {
  $dir = Join-Path $h '.sandbox'
  if (-not (Test-Path $dir)) { return @() }
  @(Get-ChildItem $dir -Filter *.log* -File -ErrorAction SilentlyContinue | Sort-Object Name |
      ForEach-Object { Get-Content $_.FullName -ErrorAction SilentlyContinue })
}
function Show-Turn([string]$label, [string]$h, $code, $out, $ms) {
  $now = Get-SetTimes
  $reset = $now -ne $script:lastSet
  if ($reset) { $script:passwordSets++ }
  $script:lastSet = $now
  $lines = Get-LogLines $h
  $key = (Get-Item (Join-Path $h '.sandbox') -Force -ErrorAction SilentlyContinue)
  $id = if ($key -and $key.LinkType) { [string]$key.Target } else { Join-Path $h '.sandbox' }
  $seen = [int]$script:logCounts[$id]
  $new = @($lines | Select-Object -Skip $seen)
  $script:logCounts[$id] = $lines.Count
  $required = @($new | Select-String 'sandbox setup required')
  $refresh = @($new | Select-String 'setup refresh: spawning').Count
  $failed = @($new | Select-String 'login failed').Count
  Write-Host ("TURN {0,-12} exit={1} ms={2,-6} set={3} RESET={4,-5} setupRequired={5} refresh={6} loginFailed={7} out={8}" -f `
      $label, $code, $ms, $now, $reset, $required.Count, $refresh, $failed, (($out | Select-Object -First 3) -join ' | '))
  foreach ($r in $required) { Write-Host "     $($r.Line)" }
}
function Turn([string]$name, [string[]]$command = @('cmd.exe', '/d', '/c', 'whoami')) {
  $h = $homes[$name]
  $env:CODEX_HOME = $h
  Push-Location $work
  $t = [Diagnostics.Stopwatch]::StartNew()
  $out = & $codex sandbox -- @command 2>&1 | ForEach-Object { "$_" }
  $code = $LASTEXITCODE
  Pop-Location
  Show-Turn $name $h $code $out $t.ElapsedMilliseconds
}
function Start-Pair {
  Push-Location $work
  $ps = foreach ($name in 'A', 'B') {
    $env:CODEX_HOME = $homes[$name]
    $p = Start-Process $codex -ArgumentList 'sandbox', '--', 'cmd.exe', '/d', '/c', 'whoami' -PassThru -NoNewWindow `
      -RedirectStandardOutput "$env:RUNNER_TEMP\$name.out" -RedirectStandardError "$env:RUNNER_TEMP\$name.err"
    $null = $p.Handle
    @{ name = $name; p = $p }
  }
  Pop-Location
  foreach ($x in $ps) {
    $x.p.WaitForExit()
    Show-Turn "$($x.name) (pair)" $homes[$x.name] $x.p.ExitCode (@(Get-Content "$env:RUNNER_TEMP\$($x.name).out", "$env:RUNNER_TEMP\$($x.name).err")) 0
  }
}
function Add-Links([string]$name, [string[]]$dirs = @('.sandbox', '.sandbox-secrets')) {
  foreach ($d in $dirs) {
    $target = Join-Path $sys $d
    $link = Join-Path $homes[$name] $d
    New-Item -ItemType Directory -Force $target | Out-Null
    if (Test-Path $link) { Rename-Item $link "$d.old" }
    New-Item -ItemType Junction -Path $link -Target $target | Out-Null
  }
}
function Copy-Setup([string]$name) {
  foreach ($f in '.sandbox\setup_marker.json', '.sandbox-secrets\sandbox_users.json') {
    $from = Join-Path $sys $f
    $to = Join-Path $homes[$name] $f
    if (Test-Path $from) {
      New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
      Copy-Item $from $to -Force
    } else { Write-Host "  copy: $from does not exist" }
  }
}
function Show-Secrets([string]$label, [string]$name) {
  $dir = Join-Path $homes[$name] '.sandbox-secrets'
  $real = [string](Get-Item $dir -Force).Target; if (-not $real) { $real = $dir }
  Write-Host "ACL $label ($real)"
  icacls $real | Where-Object { $_ -match ':\(' } | ForEach-Object { Write-Host "     $($_.Trim())" }
  Set-Content (Join-Path $work 'read.cmd') "@type `"$real\sandbox_users.json`" >nul 2>nul && echo READABLE || echo NOT-READABLE"
  Turn $name @('cmd.exe', '/d', '/c', (Join-Path $work 'read.cmd'))
}
function Protect-New {
  foreach ($d in '.sandbox', '.sandbox-secrets') {
    $target = Join-Path $sys $d
    if (-not (Test-Path $target)) {
      New-Item -ItemType Directory -Force $target | Out-Null
      if ($d -eq '.sandbox-secrets') {
        icacls $target /inheritance:r /grant:r "$(whoami):(OI)(CI)F" '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
        Write-Host "protect exit=$LASTEXITCODE"
      }
    }
  }
}
function Rounds([int]$n) { 1..$n | ForEach-Object { Turn 'A'; Turn 'B' } }

switch ($Case) {
  'secrets-separate' { Turn 'S'; Turn 'A'; Start-Sleep 20; Turn 'S'; Show-Secrets 'default home, own setup' 'S'; Show-Secrets 'account home, own setup' 'A' }
  'secrets-link-new' { Add-Links 'A'; Add-Links 'B'; Turn 'A'; Start-Sleep 20; Rounds 1; Show-Secrets 'set up through a link' 'A' }
  'secrets-link-default-ready' {
    Turn 'S'; Start-Sleep 20; Add-Links 'A'; Add-Links 'B'; Rounds 1; Show-Secrets 'before a setup through a link' 'A'
    Remove-Item (Join-Path $sys '.sandbox\setup_marker.json') -Force; Turn 'A'; Turn 'B'; Turn 'S'; Show-Secrets 'after a setup through a link' 'A'
  }
  'secrets-link-protected' {
    Protect-New; Add-Links 'A'; Add-Links 'B'; Turn 'A'; Start-Sleep 20; Rounds 2; Turn 'S'; Show-Secrets 'protected, set up through a link' 'A'
    Remove-Item (Join-Path $sys '.sandbox\setup_marker.json') -Force; Turn 'S'; Rounds 1; Show-Secrets 'protected, then set up by the default home' 'A'
  }
  'pair-protected' { Protect-New; Add-Links 'A'; Add-Links 'B'; Start-Pair; Start-Sleep 20; Start-Pair; Rounds 2; Turn 'S' }
}
Write-Host "RESULT case=$Case version=$Version passwordResets=$script:passwordSets"
exit 0
