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
function Show-Secrets([string]$label, [string]$dir) {
  Write-Host "ACL $label"
  icacls $dir | Where-Object { $_ -match 'Codex|Sandbox|\\' } | ForEach-Object { Write-Host "     $_" }
  $file = Join-Path $dir 'sandbox_users.json'
  if (Test-Path $file) { Turn 'S' @('cmd.exe', '/d', '/c', "type `"$file`" >nul && echo READABLE || echo DENIED") }
}
function Rounds([int]$n) { 1..$n | ForEach-Object { Turn 'A'; Turn 'B' } }

switch ($Case) {
  'separate' { Rounds 3; Turn 'S'; Turn 'A'; Turn 'S' }
  'separate-pair' { Start-Pair; Start-Pair; Rounds 1 }
  'link-new' { Add-Links 'A'; Add-Links 'B'; Rounds 3; Turn 'S'; Turn 'A'; Show-Secrets 'shared secrets' (Join-Path $sys '.sandbox-secrets') }
  'link-default-ready' { Turn 'S'; Add-Links 'A'; Add-Links 'B'; Rounds 3; Turn 'S' }
  'link-locked-out' { Turn 'S'; Turn 'A'; Turn 'B'; Write-Host '-- linked'; Add-Links 'A'; Add-Links 'B'; Rounds 3; Turn 'S' }
  'link-pair' { Add-Links 'A'; Add-Links 'B'; Start-Pair; Start-Pair; Rounds 2 }
  'link-secrets-only' { Add-Links 'A' '.sandbox-secrets'; Add-Links 'B' '.sandbox-secrets'; Rounds 3; Turn 'S'; Turn 'A' }
  'link-remove' {
    Add-Links 'A'; Add-Links 'B'; Rounds 1
    Write-Host '-- account A removed'
    node -e "require('fs').rmSync(process.argv[1],{recursive:true,force:true})" (Split-Path $a)
    Write-Host "A left: $(Test-Path $a)  shared files left: $(Test-Path (Join-Path $sys '.sandbox\setup_marker.json')) $(Test-Path (Join-Path $sys '.sandbox-secrets\sandbox_users.json'))"
    Turn 'B'; Turn 'S'
    Write-Host '-- account A added again'
    New-Item -ItemType Directory -Force $a | Out-Null
    Set-Content (Join-Path $a 'config.toml') "[windows]`nsandbox = `"elevated`"`n"
    Add-Links 'A'; Rounds 1
  }
  'copy-default-ready' {
    Turn 'S'; Copy-Setup 'A'; Copy-Setup 'B'; Rounds 2
    Write-Host '-- one more full setup in S, sessions A and B stay open (no new copy)'
    Remove-Item (Join-Path $sys '.sandbox\setup_marker.json') -Force
    Turn 'S'; Rounds 2; Turn 'S'
  }
  'copy-new' { Copy-Setup 'A'; Copy-Setup 'B'; Rounds 2; Turn 'S'; Copy-Setup 'A'; Turn 'A'; Turn 'B' }
}
Write-Host "RESULT case=$Case version=$Version passwordResets=$script:passwordSets"
exit 0
