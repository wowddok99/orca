$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
Write-Host "session: $((Get-Process -Id $PID).SessionId)  user: $(whoami)"
winget --version
winget search codex -s msstore --accept-source-agreements 2>&1 | Select-Object -Last 15 | ForEach-Object { Write-Host $_ }
winget install --id 9PLM9XGG6VKS -s msstore --accept-source-agreements --accept-package-agreements --silent 2>&1 | Select-Object -Last 15 | ForEach-Object { Write-Host $_ }
Get-AppxPackage *OpenAI* | ForEach-Object { Write-Host "PKG $($_.PackageFullName) $($_.Status) $($_.InstallLocation)" }
Get-Service *Codex* -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "SERVICE $($_.Name) $($_.Status) $($_.StartType)" }
foreach ($p in Get-AppxPackage *OpenAI.Codex*) {
  $m = [xml](Get-Content (Join-Path $p.InstallLocation 'AppxManifest.xml') -Raw)
  $m.Package.Applications.Application | ForEach-Object { Write-Host "APP $($_.Id) $($_.Executable)" }
  Get-ChildItem $p.InstallLocation -Recurse -Filter codex*.exe -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "EXE $($_.FullName)" }
}
Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WindowsApps" -Recurse -Filter *codex* -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "ALIAS $($_.FullName)" }
exit 0
