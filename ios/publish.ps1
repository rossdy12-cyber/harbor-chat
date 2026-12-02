# Copy a built HarborChat.ipa into the Stark Store when the store is a plain folder
# (NAS share or a static site root). Skips the HTTP upload entirely, so no tokens.
#
#   .\publish.ps1 -Ipa ..\HarborChat.ipa -Store Z:\stark-store\apps\harbor
param(
  [Parameter(Mandatory)][string]$Ipa,
  [Parameter(Mandatory)][string]$Store,
  [string]$BaseUrl = "https://stark.store/apps/harbor"
)
$ErrorActionPreference = "Stop"
if (-not (Test-Path $Ipa)) { throw "ipa not found: $Ipa" }
New-Item -ItemType Directory -Force -Path $Store | Out-Null

Copy-Item $Ipa (Join-Path $Store "HarborChat.ipa") -Force
Copy-Item "store\icon.png" (Join-Path $Store "icon.png") -Force

$version = "1.0"
$manifest = (Get-Content "store\manifest.plist.template" -Raw).
  Replace("__IPA_URL__", "$BaseUrl/HarborChat.ipa").
  Replace("__MANIFEST_ICON__", "$BaseUrl/icon.png")
Set-Content (Join-Path $Store "manifest.plist") $manifest -Encoding UTF8

$install = (Get-Content "store\install.html.template" -Raw).
  Replace("__MANIFEST_URL__", "$BaseUrl/manifest.plist")
Set-Content (Join-Path $Store "install.html") $install -Encoding UTF8

$hash = (Get-FileHash $Ipa -Algorithm SHA256).Hash.ToLower()
Set-Content (Join-Path $Store "HarborChat.ipa.sha256") "$hash  HarborChat.ipa"
Write-Host "published to $Store"
Write-Host "  install page: $BaseUrl/install.html"
Write-Host "  sha256:       $hash"
