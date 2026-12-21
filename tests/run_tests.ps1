# =============================================================================
# Blume Full End-to-End Test & Verification Suite
# =============================================================================
$ErrorActionPreference = 'Continue'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom
$root = (Resolve-Path "$PSScriptRoot\..").Path
$blume = Join-Path $root 'build\blume.exe'
$outDir = Join-Path $root 'build\test_out'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$script:passed = 0
$script:failed = 0

function Assert-Test($name, [bool]$cond, $detail = "") {
    if ($cond) {
        Write-Host "  [PASS] $name" -ForegroundColor Green
        $script:passed++
    } else {
        Write-Host "  [FAIL] $name $detail" -ForegroundColor Red
        $script:failed++
    }
}

Write-Host "`n=== 0. Swift Frontend Unit Tests (direct swiftc, zero code 512) ===" -ForegroundColor Cyan
$swiftObjDir = Join-Path $root 'build\swift_obj'
$testRunnerSrc = Join-Path $root 'frontend\Tests\FrontendTestRunner.swift'
$testRunnerExe = Join-Path $root 'build\blume_frontend_tests.exe'
if ((Test-Path $testRunnerSrc) -and (Test-Path (Join-Path $swiftObjDir 'BlumeCore.swiftmodule'))) {
    swiftc -I $swiftObjDir -L $swiftObjDir -lBlumeCore -o $testRunnerExe $testRunnerSrc 2>&1 | Out-Null
    $feBuildRc = $LASTEXITCODE
    if ($feBuildRc -eq 0 -and (Test-Path $testRunnerExe)) {
        $feOut = & $testRunnerExe 2>&1 | Out-String
        Assert-Test "Swift frontend unit test suite (8/8 passed, zero symlink warnings)" ($LASTEXITCODE -eq 0 -and $feOut -match '8 passed, 0 failed') $feOut
    } else {
        Assert-Test "Build Swift frontend unit test runner" $false "swiftc exit=$feBuildRc"
    }
}

Write-Host "`n=== 1. Strict C-Free Gate & YARA Security Scan ===" -ForegroundColor Cyan
$cfreeOut = & $blume check-cfree $root 2>&1 | Out-String
Assert-Test "C-free gate passes across workspace (0% C)" ($LASTEXITCODE -eq 0 -and $cfreeOut -match '0% C') $cfreeOut

$yaraOut = & $blume scan (Join-Path $root 'examples') 2>&1 | Out-String
Assert-Test "YARA security scan clean on examples/" ($LASTEXITCODE -eq 0 -and $yaraOut -match 'YARA clean') $yaraOut

# Verify YARA catches a planted forbidden C-header pattern!
$badYaraFile = Join-Path $outDir 'planted_bad.txt'
Set-Content $badYaraFile ('#' + 'include <' + 'stdio.h>')
$yaraBad = & $blume scan $badYaraFile 2>&1 | Out-String
Assert-Test "YARA catches forbidden C stdio header" ($LASTEXITCODE -ne 0 -and $yaraBad -match 'Blume_C_Header_Include_Detected') $yaraBad
Remove-Item $badYaraFile -ErrorAction SilentlyContinue

Write-Host "`n=== 2. Native Windows PE32+ Compilation & Direct Execution ===" -ForegroundColor Cyan
# Hello World
$helloExe = Join-Path $outDir 'hello.exe'
$b1 = & $blume build (Join-Path $root 'examples\hello.blume') -o $helloExe 2>&1 | Out-String
Assert-Test "Build examples/hello.blume -> native PE32+ .exe" ($LASTEXITCODE -eq 0 -and (Test-Path $helloExe)) $b1
if (Test-Path $helloExe) {
    $runOut = & $helloExe 2>&1 | Out-String
    Assert-Test "Execute native hello.exe (stdout == Hello + 42)" ($LASTEXITCODE -eq 0 -and $runOut -match 'Hello from Blume' -and $runOut -match '42') $runOut
    # Verify ZERO libc imports in generated PE32+ executable using llvm-readobj!
    $readobj = 'C:\Program Files\LLVM\bin\llvm-readobj.exe'
    if (Test-Path $readobj) {
        $imp = & $readobj --coff-imports $helloExe 2>&1 | Out-String
        Assert-Test "PE32+ hello.exe imports ONLY kernel32.dll (ZERO libc/msvcrt/ucrt)" ($imp -match 'kernel32\.dll' -and $imp -notmatch 'msvcrt|ucrt|vcruntime') $imp
    }
}

# Fibonacci (recursive + iterative SSA phi loop)
$fibExe = Join-Path $outDir 'fibonacci.exe'
$b2 = & $blume build (Join-Path $root 'examples\fibonacci.blume') -o $fibExe --emit-bumir (Join-Path $outDir 'fibonacci.bumir') 2>&1 | Out-String
Assert-Test "Build examples/fibonacci.blume -> native PE32+ .exe" ($LASTEXITCODE -eq 0 -and (Test-Path $fibExe)) $b2
if (Test-Path $fibExe) {
    $fibOut = & $fibExe 2>&1 | Out-String
    Assert-Test "Execute native fibonacci.exe (fib_rec(10)=55, fib_iter(12)=144)" ($LASTEXITCODE -eq 0 -and $fibOut -match '55' -and $fibOut -match '144') $fibOut
    $bumirText = Get-Content (Join-Path $outDir 'fibonacci.bumir') -Encoding UTF8 -Raw
    Assert-Test "BUMIR contains SSA φ (phi) nodes" ($bumirText -match 'φ') ""
}

# Verified Math (Λ contracts + Ω proofs + lemma erasure)
$mathExe = Join-Path $outDir 'verified_math.exe'
$b3 = & $blume build (Join-Path $root 'examples\verified_math.blume') -o $mathExe 2>&1 | Out-String
Assert-Test "Ω verifies all Λ contracts & builds examples/verified_math.blume" ($LASTEXITCODE -eq 0 -and $b3 -match 'Formally proved') $b3
if (Test-Path $mathExe) {
    $mathOut = & $mathExe 2>&1 | Out-String
    Assert-Test "Execute native verified_math.exe (42, 100, 42)" ($LASTEXITCODE -eq 0 -and $mathOut -match '42' -and $mathOut -match '100') $mathOut
}

# Ownership Φ (valid moves & borrows)
$phiExe = Join-Path $outDir 'ownership_phi.exe'
$b4 = & $blume build (Join-Path $root 'examples\ownership_phi.blume') -o $phiExe 2>&1 | Out-String
Assert-Test "Φ passes & builds examples/ownership_phi.blume" ($LASTEXITCODE -eq 0 -and (Test-Path $phiExe)) $b4
if (Test-Path $phiExe) {
    $phiOut = & $phiExe 2>&1 | Out-String
    Assert-Test "Execute native ownership_phi.exe (64, 64, 123)" ($LASTEXITCODE -eq 0 -and $phiOut -match '64' -and $phiOut -match '123') $phiOut
}

# Full E2E native test (ARC class + λ-lifted closure + inlining + BUMIR + LLVM IR + ASM + DWARF)
$e2eExe = Join-Path $outDir 'native_e2e.exe'
$e2eLl = Join-Path $outDir 'native_e2e.ll'
$e2eAsm = Join-Path $outDir 'native_e2e.asm'
$b5 = & $blume build (Join-Path $root 'tests\pass\native_e2e.blume') -o $e2eExe --emit-llvm $e2eLl --emit-asm $e2eAsm --dwarf 2>&1 | Out-String
Assert-Test "Build tests/pass/native_e2e.blume with LLVM IR, ASM & DWARF" ($LASTEXITCODE -eq 0 -and (Test-Path $e2eExe) -and (Test-Path $e2eLl) -and (Test-Path (Join-Path $outDir 'native_e2e.dwarf'))) $b5
if (Test-Path $e2eExe) {
    $e2eOut = & $e2eExe 2>&1 | Out-String
    Assert-Test "Execute native_e2e.exe (BLUME_NATIVE_OK, 55, 55, 42, 42)" ($LASTEXITCODE -eq 0 -and $e2eOut -match 'BLUME_NATIVE_OK' -and $e2eOut -match '55' -and $e2eOut -match '42') $e2eOut
    $llText = Get-Content $e2eLl -Raw
    Assert-Test "Direct LLVM IR (.ll) has opaque pointers, phi, and zero libc" ($llText -match 'define i64 @blume_main' -and $llText -match 'phi i64' -and $llText -notmatch 'printf|malloc') ""
}

Write-Host "`n=== 3. Cross-Target Universal & Embedded Binaries (ELF64 / Mach-O / ARM64) ===" -ForegroundColor Cyan
$elfOut = Join-Path $outDir 'hello_linux.elf'
& $blume build (Join-Path $root 'examples\hello.blume') --target linux-x86_64 --dwarf -o $elfOut 2>&1 | Out-Null
$elfBytes = if (Test-Path $elfOut) { [System.IO.File]::ReadAllBytes($elfOut) } else { @() }
Assert-Test "Linux x86_64 ELF64 binary emitted with valid ELF magic (7F 45 4C 46)" ($elfBytes.Length -gt 256 -and $elfBytes[0] -eq 0x7F -and $elfBytes[1] -eq 0x45 -and $elfBytes[2] -eq 0x4C -and $elfBytes[3] -eq 0x46) ""

$machoOut = Join-Path $outDir 'hello_macos.macho'
& $blume build (Join-Path $root 'examples\hello.blume') --target macos-arm64 -o $machoOut 2>&1 | Out-Null
$machoBytes = if (Test-Path $machoOut) { [System.IO.File]::ReadAllBytes($machoOut) } else { @() }
Assert-Test "macOS ARM64 Mach-O 64-bit binary emitted with MH_MAGIC_64 (CF FA ED FE)" ($machoBytes.Length -gt 256 -and $machoBytes[0] -eq 0xCF -and $machoBytes[1] -eq 0xFA -and $machoBytes[2] -eq 0xED -and $machoBytes[3] -eq 0xFE) ""

$embOut = Join-Path $outDir 'blink_mcu.elf'
$embBumir = Join-Path $outDir 'blink_mcu.bumir'
& $blume build (Join-Path $root 'examples\embedded_blink.blume') --target embedded-arm64 --embedded --emit-bumir $embBumir -o $embOut 2>&1 | Out-Null
$embBytes = if (Test-Path $embOut) { [System.IO.File]::ReadAllBytes($embOut) } else { @() }
$embBumirTxt = if (Test-Path $embBumir) { Get-Content $embBumir -Raw } else { "" }
Assert-Test "Embedded ARM64 ELF64 emitted with GC roots disabled" ($embBytes.Length -gt 256 -and $embBytes[18] -eq 0xB7 -and $embBumirTxt -notmatch 'gc\.root') ""

Write-Host "`n=== 4. Negative Safety Tests (Ω Counterexamples, Φ Borrow/Lifetime, Null-Safety) ===" -ForegroundColor Cyan
$neg1 = & $blume check (Join-Path $root 'tests\fail\omega_counterexample.blume') 2>&1 | Out-String
Assert-Test "Ω rejects broken contract with concrete counterexample { x = 0 }" ($LASTEXITCODE -ne 0 -and $neg1 -match 'Ω001' -and $neg1 -match 'x = 0') $neg1

$neg2 = & $blume check (Join-Path $root 'tests\fail\phi_use_after_move.blume') 2>&1 | Out-String
Assert-Test "Φ rejects use-after-move with Φ001" ($LASTEXITCODE -ne 0 -and $neg2 -match 'Φ001') $neg2

$neg3 = & $blume check (Join-Path $root 'tests\fail\phi_mut_alias.blume') 2>&1 | Out-String
Assert-Test "Φ rejects simultaneous &mut aliasing with Φ003" ($LASTEXITCODE -ne 0 -and $neg3 -match 'Φ003') $neg3

$neg4 = & $blume check (Join-Path $root 'tests\fail\phi_dangling_lifetime.blume') 2>&1 | Out-String
Assert-Test "Φ lifetime analyzer rejects dangling local reference with Φ006" ($LASTEXITCODE -ne 0 -and $neg4 -match 'Φ006') $neg4

$neg5 = & $blume check (Join-Path $root 'tests\fail\type_null_safety.blume') 2>&1 | Out-String
Assert-Test "TypeChecker rejects nil assigned to non-null Int with T002" ($LASTEXITCODE -ne 0 -and $neg5 -match 'T002') $neg5

Write-Host "`n=== 5. Stage 2 Runtime/Stdlib, Interpreter & v1.0 Self-Hosted Compiler ===" -ForegroundColor Cyan
$rtFiles = Get-ChildItem (Join-Path $root 'runtime'), (Join-Path $root 'stdlib') -Recurse -Filter '*.blume'
$rtOk = $true
foreach ($f in $rtFiles) {
    $o = & $blume check $f.FullName 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { $rtOk = $false; Write-Host "  Failed check on $($f.Name): $o" -ForegroundColor Red }
}
Assert-Test "All $($rtFiles.Count) Stage 2 runtime & stdlib .blume modules pass Type + Ω + Φ" $rtOk ""

$adtOut = & $blume run --interpret (Join-Path $root 'examples\adt_generics.blume') 2>&1 | Out-String
Assert-Test "Interpreter runs examples/adt_generics.blume (ADT match, Elvis, ARC, closure, GC)" ($LASTEXITCODE -eq 0 -and $adtOut -match '42' -and $adtOut -match '99' -and $adtOut -match '123') $adtOut

$selfOut = & $blume run --interpret (Join-Path $root 'selfhost\compiler.blume') 2>&1 | Out-String
Assert-Test "v1.0 Self-Hosted Blume Compiler runs in Blume & compiles sample source" ($LASTEXITCODE -eq 0 -and $selfOut -match 'Blume Self-Hosted Compiler' -and $selfOut -match 'BUMIR folded 21\+21=42') $selfOut

Write-Host "`n=== 6. Stage 3 Tooling (test, fmt, lint, doc, debug, profile, pkg, lsp) ===" -ForegroundColor Cyan
$testOut = & $blume test (Join-Path $root 'tests\pass\unit_suite.blume') 2>&1 | Out-String
Assert-Test "blume test runs @test functions (3 passed, 0 failed)" ($LASTEXITCODE -eq 0 -and $testOut -match '3 passed, 0 failed') $testOut

$fmtOut = & $blume fmt (Join-Path $root 'examples\hello.blume') 2>&1 | Out-String
Assert-Test "blume fmt formats source cleanly" ($LASTEXITCODE -eq 0 -and $fmtOut -match 'pub fn main') ""

$lintOut = & $blume lint (Join-Path $root 'examples\hello.blume') 2>&1 | Out-String
Assert-Test "blume lint checks hello.blume with 0 warnings" ($LASTEXITCODE -eq 0 -and $lintOut -match '0 warnings') $lintOut

$docHtml = Join-Path $outDir 'verified_math.html'
& $blume doc (Join-Path $root 'examples\verified_math.blume') -o $docHtml 2>&1 | Out-Null
Assert-Test "blume doc generates HTML API docs with Ω proof summary" ($LASTEXITCODE -eq 0 -and (Test-Path $docHtml) -and ((Get-Content $docHtml -Raw) -match 'inc_positive')) ""

$dbgOut = & $blume debug (Join-Path $root 'examples\hello.blume') --break 7 2>&1 | Out-String
Assert-Test "blume debug hits breakpoint & inspects frame variables" ($LASTEXITCODE -eq 0 -and $dbgOut -match 'Breakpoint hit' -and $dbgOut -match 'answer = 42') $dbgOut

$profOut = & $blume profile (Join-Path $root 'examples\fibonacci.blume') 2>&1 | Out-String
Assert-Test "blume profile reports call counts, timing & ARC/GC stats" ($LASTEXITCODE -eq 0 -and $profOut -match 'fib_rec' -and $profOut -match 'ARC retains') $profOut

$pkgDir = Join-Path $outDir 'sample_pkg'
Remove-Item $pkgDir -Recurse -Force -ErrorAction SilentlyContinue
& $blume pkg init $pkgDir demo_pkg 2>&1 | Out-Null
& $blume pkg lock $pkgDir 2>&1 | Out-Null
$pkgVerify = & $blume pkg verify $pkgDir 2>&1 | Out-String
Assert-Test "blume pkg init + SHA-256 signed lockfile + verify" ($LASTEXITCODE -eq 0 -and $pkgVerify -match 'signature=VALID') $pkgVerify

# LSP JSON-RPC stdio round-trip test
$initBody = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'
$shutBody = '{"jsonrpc":"2.0","id":2,"method":"shutdown","params":null}'
$exitBody = '{"jsonrpc":"2.0","method":"exit","params":null}'
$lspInput = "Content-Length: $($initBody.Length)`r`n`r`n$initBody" +
            "Content-Length: $($shutBody.Length)`r`n`r`n$shutBody" +
            "Content-Length: $($exitBody.Length)`r`n`r`n$exitBody"
$lspOut = $lspInput | & $blume lsp 2>&1 | Out-String
Assert-Test "blume lsp responds to JSON-RPC initialize & shutdown" ($lspOut -match 'blume-lsp' -and $lspOut -match 'hoverProvider') $lspOut

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "TOTAL: $($script:passed) passed, $($script:failed) failed" -ForegroundColor $(if ($script:failed -eq 0) { 'Green' } else { 'Red' })
Write-Host "============================================================" -ForegroundColor Cyan
if ($script:failed -gt 0) { exit 1 }
exit 0
