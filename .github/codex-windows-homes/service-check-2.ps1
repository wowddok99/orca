$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
winget install --id 9PLM9XGG6VKS -s msstore --accept-source-agreements --accept-package-agreements --silent 2>&1 | Out-Null
$pkg = Get-AppxPackage OpenAI.Codex
Get-Service *Codex* | ForEach-Object { Write-Host "SERVICE $($_.Name) $($_.Status)" }
$bundled = Join-Path $pkg.InstallLocation 'app\resources\codex.exe'
$cli = Join-Path $env:RUNNER_TEMP 'cli'
New-Item -ItemType Directory -Force $cli | Out-Null
npm install --prefix $cli --no-audit --no-fund --silent '@openai/codex@0.180.0' | Out-Null
$npm = (Get-ChildItem $cli -Recurse -Filter codex.exe | Select-Object -First 1).FullName
$sys = Join-Path $env:USERPROFILE '.codex'
$root = Join-Path $env:APPDATA 'app-data\codex-accounts'
$homes = @{ S = $sys; A = "$root\a\home"; B = "$root\b\home"; P = "$root\p\home" }
$work = Join-Path $env:USERPROFILE 'work'
New-Item -ItemType Directory -Force $work | Out-Null
foreach ($h in $homes.Values) { New-Item -ItemType Directory -Force $h | Out-Null; Set-Content "$h\config.toml" "[windows]`nsandbox = `"elevated`"`n" }
Add-Type -Namespace Pkg -Name Id -MemberDefinition '[DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern int GetPackageFamilyName(IntPtr p, ref int len, System.Text.StringBuilder name);'

function Identity([string]$exe) {
  Write-Host "VERSION $(& $exe --version)"
  $p = Start-Process $exe -ArgumentList 'app-server' -PassThru -WindowStyle Hidden -RedirectStandardOutput "$env:RUNNER_TEMP\i.out"
  $len = 256; $sb = [Text.StringBuilder]::new(256)
  $r = [Pkg.Id]::GetPackageFamilyName($p.Handle, [ref]$len, $sb)
  Write-Host "IDENTITY $exe result=$r name=$sb"
  if (-not $p.HasExited) { Stop-Process -Id $p.Id }
}
function Turn([string]$exe, [string]$label, [string]$name, [bool]$packaged = $false) {
  $out = "$work\turn.out"; Remove-Item $out -ErrorAction SilentlyContinue
  $script = "$work\turn.cmd"
  Set-Content $script "@echo off`r`nset CODEX_HOME=$($homes[$name])`r`ncd /d $work`r`n`"$exe`" sandbox -- cmd.exe /d /c whoami > `"$out`" 2>&1`r`necho exit=%ERRORLEVEL%>> `"$out`""
  if ($packaged) {
    Invoke-CommandInDesktopPackage -PackageFamilyName $pkg.PackageFamilyName -AppId App -Command cmd.exe -Args "/d /c `"$script`"" -PreventBreakaway
    foreach ($i in 1..60) { Start-Sleep 1; if ((Get-Content $out -ErrorAction SilentlyContinue) -match '^exit=') { break } }
  } else { cmd.exe /d /c $script }
  $set = (Get-LocalUser CodexSandbox* | ForEach-Object { $_.PasswordLastSet.ToString('HH:mm:ss.fff') }) -join '/'
  Write-Host "TURN $label $name set=$set out=$((Get-Content $out -ErrorAction SilentlyContinue) -join ' | ')"
}
function Link([string]$name) {
  foreach ($d in '.sandbox', '.sandbox-secrets') {
    New-Item -ItemType Directory -Force "$sys\$d" | Out-Null
    New-Item -ItemType Junction "$($homes[$name])\$d" -Target "$sys\$d" | Out-Null
  }
}
Identity $npm
Identity $bundled
if ($env:FIRST -eq 'service') { Turn $bundled 'packaged' 'S' $true }
Link 'A'; Link 'B'
1..2 | ForEach-Object { Turn $npm 'npm' 'A'; Turn $npm 'npm' 'B' }
Turn $bundled 'bundled-by-path' 'A'
Turn $bundled 'bundled-by-path' 'B'
Turn $bundled 'packaged' 'S' $true
Turn $npm 'npm' 'A'
Write-Host '-- force a full setup in each way'
Remove-Item "$sys\.sandbox\setup_marker.json" -Force; Turn $npm 'npm' 'A'
Remove-Item "$sys\.sandbox\setup_marker.json" -Force; Turn $bundled 'bundled-by-path' 'A'
Remove-Item "$sys\.sandbox\setup_marker.json" -Force; Turn $bundled 'packaged' 'A' $true
Turn $npm 'npm' 'A'
Write-Host '-- packaged with an unlinked account home, for comparison'
Turn $bundled 'packaged' 'P' $true
Write-Host 'ACL shared secrets'
icacls "$sys\.sandbox-secrets" | Where-Object { $_ -match ':\(' } | ForEach-Object { Write-Host "     $($_.Trim())" }
exit 0
