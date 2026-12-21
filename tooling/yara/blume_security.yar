// ============================================================================
// Blume Built-in YARA Security Signatures (Stage 3 — Build, Install & CI Scans)
// ============================================================================

rule Blume_Suspicious_Shell_Dropper {
    meta:
        description = "Detects suspicious obfuscated shell download/execute patterns in Blume packages"
        severity = "critical"
    strings:
        $a = "Invoke-Expression" nocase
        $b = "DownloadString" nocase
        $c = "curl | sh" nocase
    condition:
        ($a and $b) or $c
}

rule Blume_Embedded_Private_Key_Leak {
    meta:
        description = "Detects accidentally committed PEM private keys inside packages"
        severity = "high"
    strings:
        $k1 = "-----BEGIN RSA PRIVATE KEY-----"
        $k2 = "-----BEGIN OPENSSH PRIVATE KEY-----"
    condition:
        any of them
}

rule Blume_Forbidden_ELF_Libc_Dynamic_Link {
    meta:
        description = "Detects forbidden glibc/libc dynamic references in compiled binaries"
        severity = "high"
    strings:
        $libc = "libc.so.6"
        $ucrt = "ucrtbase.dll" nocase
        $msvc = "msvcrt.dll" nocase
    condition:
        any of them
}
