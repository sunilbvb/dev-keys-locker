$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path "$PSScriptRoot\..").Path
$InstallBinDir = if ($env:DKL_BIN_DIR) { $env:DKL_BIN_DIR } else { "$env:LOCALAPPDATA\dev-keys-locker\bin" }
$InstallWebDir = "$env:USERPROFILE\.dev-keys-locker\web"

Write-Host "==> Resolving Dart/Flutter workspace dependencies..."
Push-Location $RootDir
try {
  flutter pub get
} finally {
  Pop-Location
}

Write-Host "==> Building Flutter Web dashboard..."
Push-Location "$RootDir\apps\dkl_web"
try {
  flutter build web --release
} finally {
  Pop-Location
}

Write-Host "==> Compiling native dkl.exe CLI binary..."
New-Item -ItemType Directory -Force -Path "$RootDir\bin" | Out-Null
dart compile exe "$RootDir\packages\dkl_cli\bin\dkl.dart" -o "$RootDir\bin\dkl.exe"

Write-Host "==> Installing to $InstallBinDir and $InstallWebDir..."
New-Item -ItemType Directory -Force -Path $InstallBinDir | Out-Null
Copy-Item -Force "$RootDir\bin\dkl.exe" "$InstallBinDir\dkl.exe"

if (Test-Path $InstallWebDir) {
  Remove-Item -Recurse -Force $InstallWebDir
}
New-Item -ItemType Directory -Force -Path (Split-Path $InstallWebDir) | Out-Null
Copy-Item -Recurse -Force "$RootDir\apps\dkl_web\build\web" $InstallWebDir

Write-Host ""
Write-Host "Installed Dev Keys Locker!"
Write-Host "  Binary: $InstallBinDir\dkl.exe"
Write-Host "  Web UI: $InstallWebDir"
Write-Host "Add $InstallBinDir to your Windows User PATH to run 'dkl' from any terminal."
