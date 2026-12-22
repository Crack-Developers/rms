$ErrorActionPreference = "Stop"
$RootDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$AppVersion = "1.0.0"
$DistDir = Join-Path $RootDir "dist"
$StageDir = Join-Path $DistDir "CampBeeRMS"

Write-Host "==> Checking Windows build prerequisites"

foreach ($cmd in @("node", "npm", "flutter")) {
  if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
    throw "Required tool '$cmd' was not found on PATH."
  }
}

$HasVsCpp = $false
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (Test-Path $vswhere) {
  $found = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
  if ($found) { $HasVsCpp = $true }
} elseif ((Test-Path "${env:ProgramFiles}\Microsoft Visual Studio") -or (Test-Path "${env:ProgramFiles(x86)}\Microsoft Visual Studio")) {
  $HasVsCpp = $true
}

if (-not $HasVsCpp) {
  throw @"
Visual Studio C++ Build Tools (MSVC) not found.
Install Visual Studio 2022 Build Tools with the 'Desktop development with C++' workload:
  winget install Microsoft.VisualStudio.2022.BuildTools --override "--quiet --wait --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
Then re-run this script.
"@
}

$cscCandidates = @(
  "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe",
  "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe"
)
$CscExe = $cscCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $CscExe) {
  throw ".NET Framework C# compiler (csc.exe) not found."
}

Write-Host "==> Building CampBee RMS Backend"
Set-Location "$RootDir\backend"
npm ci
if ($LASTEXITCODE -ne 0) { throw "Backend npm ci failed." }
npm run build
if ($LASTEXITCODE -ne 0) { throw "Backend TypeScript build failed." }
npm test
if ($LASTEXITCODE -ne 0) { throw "Backend tests failed." }

Write-Host "==> Building CampBee RMS Flutter Windows Release"
Set-Location "$RootDir\frontend"
flutter pub get
if ($LASTEXITCODE -ne 0) { throw "Flutter pub get failed." }
flutter test
if ($LASTEXITCODE -ne 0) { throw "Flutter tests failed." }
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw "Flutter Windows release build failed." }

Write-Host "==> Staging self-contained desktop + backend bundle"
if (Test-Path $StageDir) {
  Remove-Item -Recurse -Force $StageDir
}
New-Item -ItemType Directory -Force -Path "$StageDir\app", "$StageDir\backend\data", "$StageDir\database\migrations", "$StageDir\runtime" | Out-Null

# 1. Flutter Windows desktop app
Copy-Item -Recurse -Force "$RootDir\frontend\build\windows\x64\runner\Release\*" "$StageDir\app\"

# 2. Backend compiled JS, production Windows dependencies (incl. better-sqlite3), and clean .env.example
# (Note: local developer backend\data\campbee.db is intentionally excluded so downloads start clean.)
Copy-Item -Recurse -Force "$RootDir\backend\dist" "$StageDir\backend\dist"
Copy-Item -Force "$RootDir\backend\package.json" "$StageDir\backend\package.json"
Copy-Item -Force "$RootDir\backend\package-lock.json" "$StageDir\backend\package-lock.json"
Copy-Item -Force "$RootDir\.env.example" "$StageDir\backend\.env.example"

Push-Location "$StageDir\backend"
npm ci --omit=dev
if ($LASTEXITCODE -ne 0) { throw "Staging backend npm ci --omit=dev failed." }
Pop-Location

# 3. SQLite migrations (001, 002, 003_stock_management.sql, ...)
Copy-Item -Recurse -Force "$RootDir\database\migrations\*" "$StageDir\database\migrations\"

# 4. Portable Node.js runtime (users do not need Node.js installed separately)
$NodeExe = (Get-Command node).Source
Copy-Item -Force $NodeExe "$StageDir\runtime\node.exe"

# 5. Compile single-click Windows launcher CampBeeRMS.exe
Write-Host "==> Compiling CampBeeRMS.exe launcher"
$IconPath = "$RootDir\frontend\windows\runner\resources\app_icon.ico"
$LauncherSrc = "$RootDir\scripts\windows\CampBeeLauncher.cs"
$LauncherOut = "$StageDir\CampBeeRMS.exe"
& $CscExe /nologo /target:winexe /optimize+ "/win32icon:$IconPath" "/out:$LauncherOut" /r:System.Windows.Forms.dll $LauncherSrc
if ($LASTEXITCODE -ne 0) {
  throw "Failed to compile CampBeeRMS.exe launcher."
}

# 6. Always produce a downloadable portable ZIP
$ZipPath = Join-Path $DistDir "CampBeeRMS-$AppVersion-win64.zip"
if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }
Write-Host "==> Creating portable ZIP: $ZipPath"
Compress-Archive -Path "$StageDir\*" -DestinationPath $ZipPath -CompressionLevel Optimal

# 7. If Inno Setup 6 is installed, also compile single installer .exe
$IsccCandidates = @(
  "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
  "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
  "${env:ProgramFiles}\Inno Setup 6\ISCC.exe"
)
$IsccExe = $IsccCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($IsccExe) {
  Write-Host "==> Building Windows installer .exe with Inno Setup"
  & $IsccExe "/DAppVersion=$AppVersion" "/DStageDir=$StageDir" "/DOutputDir=$DistDir" "$RootDir\scripts\windows\CampBeeRMS.iss"
  if ($LASTEXITCODE -ne 0) {
    throw "Inno Setup compilation failed."
  }
  Write-Host "Installer EXE ready at: $DistDir\CampBeeRMS-Setup-$AppVersion.exe"
} else {
  Write-Host ""
  Write-Host "Inno Setup 6 not found — skipping single installer .exe."
  Write-Host "To also generate CampBeeRMS-Setup-$AppVersion.exe, install Inno Setup 6 and re-run:"
  Write-Host "  winget install JRSoftware.InnoSetup"
}

Write-Host ""
Write-Host "Build complete!"
Write-Host "  Single-click app folder : $StageDir  (run CampBeeRMS.exe)"
Write-Host "  Downloadable ZIP        : $ZipPath"
if ($IsccExe) {
  Write-Host "  Downloadable Installer  : $DistDir\CampBeeRMS-Setup-$AppVersion.exe"
}
