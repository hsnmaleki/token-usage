# One-line installer for Windows: downloads the latest Token Usage NSIS/setup exe and installs it silently.
$ErrorActionPreference = "Stop"
$Repo = "hsnmaleki/token-usage"
$Api = "https://api.github.com/repos/$Repo/releases/latest"

Write-Host "==> Finding latest release of $Repo ..."
$release = Invoke-RestMethod -Uri $Api -Headers @{ "User-Agent" = "token-usage-installer" }
$asset = $release.assets | Where-Object { $_.name -match '\.(exe|msi)$' } | Select-Object -First 1
if (-not $asset) {
  Write-Error "No .exe/.msi found. Download manually: https://github.com/$Repo/releases"
}

$tmp = Join-Path $env:TEMP "token-usage-setup.exe"
Write-Host "==> Downloading $($asset.name) ..."
Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $tmp

Write-Host "==> Installing ..."
if ($asset.name -like "*.msi") {
  Start-Process msiexec.exe -ArgumentList "/i `"$tmp`" /quiet /norestart" -Wait
} else {
  # NSIS silent install
  Start-Process $tmp -ArgumentList "/S" -Wait
}

Write-Host "Done. Launch 'Token Usage' from your Start menu."
