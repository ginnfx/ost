# Build the WinUI 3 client for one architecture and stage the Python sidecar
# next to the exe, mirroring the macOS packaging scripts.
#
# Usage:
#   ./build.ps1 -Arch x64            # publish + stage runtime + backend
#   ./build.ps1 -Arch arm64 -Msix    # also produce an MSIX package
#
# Requires: .NET SDK 8, and for MSIX the Windows App SDK tooling on Windows.

param(
    [ValidateSet("x64", "arm64")]
    [string]$Arch = "x64",
    [switch]$Msix
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot                # clients/windows
$Proj = Join-Path $Root "OSTTracker\OSTTracker.csproj"
$Out = Join-Path $Root "out\app-$Arch"
$RuntimeDir = Join-Path $Root "runtime"                 # staging (gitignored)
$Version = if ($env:GITHUB_REF_NAME) { $env:GITHUB_REF_NAME -replace '^v', '' } else { "0.2.0" }

# 1) Publish the self-contained WinUI 3 app (Windows App SDK bundled).
# Use Visual Studio's MSBuild so the WinUI packaging tasks resolve from the
# installed Windows SDK/VS toolchain rather than the standalone dotnet SDK.
$VsWhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $VsWhere)) { throw "vswhere.exe not found; Visual Studio Build Tools are required." }
$VsInstall = & $VsWhere -latest -products '*' -requires Microsoft.Component.MSBuild -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $VsInstall) { throw "Visual Studio MSBuild was not found." }
$MSBuild = Join-Path $VsInstall "MSBuild\Current\Bin\MSBuild.exe"
if (-not (Test-Path $MSBuild)) { throw "MSBuild.exe not found at $MSBuild" }
& $MSBuild $Proj /restore /target:Publish `
    "/property:Configuration=Release" "/property:RuntimeIdentifier=win-$Arch" `
    "/property:SelfContained=true" "/property:PublishReadyToRun=false" `
    "/property:PublishDir=$Out\"
if ($LASTEXITCODE -ne 0) { throw "MSBuild publish failed for win-$Arch (exit $LASTEXITCODE)" }
if (-not (Test-Path (Join-Path $Out "OSTTracker.exe"))) {
    throw "dotnet publish did not produce OSTTracker.exe in $Out"
}

# 2) Stage the embedded CPython runtime next to the exe, like 01_fetch_runtime.sh.
#    python-build-standalone publishes windows-msvc assets for both archs.
$Tag = "20260623"
$Asset = if ($Arch -eq "arm64") { "cpython-3.11.15+$Tag-aarch64-pc-windows-msvc-install_only.tar.gz" }
         else                    { "cpython-3.11.15+$Tag-x86_64-pc-windows-msvc-install_only.tar.gz" }
$Sha256 = if ($Arch -eq "arm64") { "047ba6cc431f9ace9a8b2cb4d74546dd439118a7e9340fdec0b466ecb82c4cb5" }
          else                    { "7e0a8abfee952efc63dff290022a73f0185b586f522678ae7a757a56f23c289b" }
$Url = "https://github.com/astral-sh/python-build-standalone/releases/download/$Tag/$Asset"
$Archive = Join-Path $RuntimeDir $Asset
$RuntimeStaged = Join-Path $RuntimeDir "python-$Arch"

New-Item -ItemType Directory -Force -Path $RuntimeDir | Out-Null
if (-not (Test-Path $Archive)) {
    Write-Host "fetching $Asset"
    Invoke-WebRequest -Uri $Url -OutFile $Archive
}
if ((Get-FileHash -Algorithm SHA256 -Path $Archive).Hash -ne $Sha256) {
    Remove-Item -Force $Archive
    throw "Checksum mismatch for $Asset"
}
if (-not (Test-Path $RuntimeStaged)) {
    tar -xzf $Archive -C $RuntimeDir
    Move-Item (Join-Path $RuntimeDir "python") $RuntimeStaged
}

$AppRuntime = Join-Path $Out "python-runtime"
Remove-Item -Recurse -Force $AppRuntime -ErrorAction SilentlyContinue
Copy-Item -Recurse $RuntimeStaged $AppRuntime

# 3) Ship backend/ + ost_tracker/ (the sidecar contract) next to the exe.
Copy-Item -Recurse (Join-Path $Root "..\..\backend") (Join-Path $Out "backend")
Copy-Item -Recurse (Join-Path $Root "..\..\ost_tracker") (Join-Path $Out "ost_tracker")
Copy-Item (Join-Path $PSScriptRoot "INSTALL.txt") (Join-Path $Out "INSTALL.txt")

Write-Host "staged app at $Out"

# 3b) Zip the whole app folder so Windows users get one runnable download
# (the bare .exe can't run without the runtime + backend beside it).
$Zip = Join-Path $Root "out\OstTracker-windows-$Arch.zip"
Remove-Item -Force $Zip -ErrorAction SilentlyContinue
Compress-Archive -Path (Join-Path $Out "*") -DestinationPath $Zip
if (-not (Test-Path $Zip) -or (Get-Item $Zip).Length -eq 0) { throw "Failed to create $Zip" }
Write-Host "zip at $Zip"

# 4) Optional MSIX bundle. Needs the MSIX Packaging Tools / Windows SDK on
#    PATH (MakeAppx.exe) — run on a Windows box.
if ($Msix) {
    $MakeAppx = "MakeAppx.exe"
    if (Get-Command $MakeAppx -ErrorAction SilentlyContinue) {
        & $MakeAppx pack /d $Out /p (Join-Path $Root "out\OstTracker-$Arch.msix")
        Write-Host "msix at out\OstTracker-$Arch.msix"
    } else {
        Write-Host "MakeAppx.exe not found — skipped MSIX (install Windows SDK)"
    }
}

# 5) Optional NSIS installer (makensis on PATH).
$Makensis = Get-Command "makensis.exe" -ErrorAction SilentlyContinue
if (-not $Makensis) { throw "NSIS is required to create the Windows setup installer." }
$Setup = Join-Path $Root "out\OSTTracker-windows-$Arch-setup.exe"
& $Makensis.Source "/DARCH=$Arch" "/DOUT=$Out" "/DVERSION=$Version" "/DOUTFILE=$Setup" (Join-Path $PSScriptRoot "installer.nsi")
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $Setup)) { throw "NSIS failed to create $Setup" }
Write-Host "setup installer at $Setup"
