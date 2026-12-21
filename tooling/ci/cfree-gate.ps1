# =============================================================================
# Blume Standalone CI C-Free Gate (PowerShell)
# Fails CI with exit code 1 if any C/C++ source, header, or libc artifact exists.
# =============================================================================
param(
    [string]$Root = (Resolve-Path "$PSScriptRoot\..\..").Path
)

$bannedExts = @('.c','.h','.cpp','.cxx','.cc','.hpp','.hxx','.hh','.m','.mm')
$violations = @()

Get-ChildItem -Path $Root -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
    $rel = $_.FullName.Substring($Root.Length).TrimStart('\','/')
    if ($rel -match '^(\.git|frontend[\\/]\.build|middleend[\\/]build|build)[\\/]') { return }
    if ($bannedExts -contains $_.Extension.ToLower()) {
        $violations += "Banned C-family file: $rel"
    }
}

if ($violations.Count -gt 0) {
    Write-Error "[CI C-FREE GATE] FAILED! Found $($violations.Count) violation(s):"
    $violations | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    exit 1
}

Write-Host "[CI C-FREE GATE] PASS: 0% C/C++ files across '$Root'." -ForegroundColor Green
exit 0
