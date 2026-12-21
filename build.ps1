# =============================================================================
# Blume Build Script (Swift Frontend + Kotlin Middle-end/Backend + Assembly RT)
# Strict Policy: 0% C, 0% C++, 0% Clang, 0% libc.
# =============================================================================
$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$buildDir = Join-Path $root 'build'
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null

Write-Host "=== [1/4] C-Free CI Gate ===" -ForegroundColor Cyan
& (Join-Path $root 'tooling\ci\cfree-gate.ps1') -Root $root
if ($LASTEXITCODE -ne 0) { exit 1 }

Write-Host "=== [2/4] Building Swift Frontend & Unified blume CLI (direct swiftc, no symlink issues) ===" -ForegroundColor Cyan
$swiftObjDir = Join-Path $buildDir 'swift_obj'
New-Item -ItemType Directory -Force -Path $swiftObjDir | Out-Null
$coreFiles = Get-ChildItem (Join-Path $root 'frontend\Sources\BlumeCore') -Filter '*.swift' | ForEach-Object { $_.FullName }
$cliFile = Join-Path $root 'frontend\Sources\blume\main.swift'
$blumeExe = Join-Path $buildDir 'blume.exe'

swiftc -module-name BlumeCore -emit-module -emit-library `
    -emit-module-path (Join-Path $swiftObjDir 'BlumeCore.swiftmodule') `
    -o (Join-Path $swiftObjDir 'BlumeCore.dll') $coreFiles
if ($LASTEXITCODE -ne 0) {
    Write-Error "Swift BlumeCore build failed with exit code $LASTEXITCODE"
    exit $LASTEXITCODE
}

swiftc -I $swiftObjDir -L $swiftObjDir -lBlumeCore -o $blumeExe $cliFile
if ($LASTEXITCODE -ne 0) {
    Write-Error "Swift blume CLI build failed with exit code $LASTEXITCODE"
    exit $LASTEXITCODE
}
Copy-Item (Join-Path $swiftObjDir 'BlumeCore.dll') (Join-Path $buildDir 'BlumeCore.dll') -Force
Write-Host "  -> Built $blumeExe" -ForegroundColor Green

Write-Host "=== [3/4] Building Kotlin Middle-end & Native Backend JAR ===" -ForegroundColor Cyan
$kotlinc = 'C:\Users\soist\AppData\Local\Programs\IntelliJ IDEA\plugins\Kotlin\kotlinc\bin\kotlinc.bat'
if (-not (Test-Path $kotlinc)) {
    $cmd = Get-Command kotlinc -ErrorAction SilentlyContinue
    if ($cmd) { $kotlinc = $cmd.Source }
}
$ktSrc = Join-Path $root 'middleend\src\main\kotlin'
$ktJar = Join-Path $root 'middleend\build\blume-middleend.jar'
New-Item -ItemType Directory -Force -Path (Split-Path $ktJar) | Out-Null
$ktFiles = Get-ChildItem $ktSrc -Recurse -Filter '*.kt' | ForEach-Object { $_.FullName }
& $kotlinc $ktFiles -include-runtime -d $ktJar
if ($LASTEXITCODE -ne 0) {
    Write-Error "Kotlin middle-end build failed"
    exit $LASTEXITCODE
}
Write-Host "  -> Built $ktJar" -ForegroundColor Green

Write-Host "=== [4/4] Assembling Pure Win64 Assembly Runtime (llvm-ml64) ===" -ForegroundColor Cyan
$ml64 = 'C:\Program Files\LLVM\bin\llvm-ml64.exe'
$asmSrc = Join-Path $root 'backend\asm\x86_64_win64_rt.asm'
$asmObj = Join-Path $buildDir 'x86_64_win64_rt.obj'
Remove-Item (Join-Path $root 'backend\asm\x86_64_win64_rt.obj') -ErrorAction SilentlyContinue
if (Test-Path $ml64) {
    & $ml64 /c /Fo $asmObj $asmSrc
    if ($LASTEXITCODE -ne 0) { Write-Error "llvm-ml64 failed"; exit $LASTEXITCODE }
    Write-Host "  -> Assembled $asmObj" -ForegroundColor Green
}

Write-Host "`nBlume toolchain build complete!" -ForegroundColor Green
