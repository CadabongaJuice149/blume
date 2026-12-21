// ============================================================================
// Blume C-Free Policy YARA Signature (Stage 3 — Enforces 0% C Rule)
// ============================================================================

rule Blume_C_Header_Include_Detected {
    meta:
        description = "Detects C preprocessor standard library header inclusion"
        severity = "critical"
    strings:
        $inc1 = "#include <stdio.h>"
        $inc2 = "#include <stdlib.h>"
        $inc3 = "#include <stdint.h>"
    condition:
        any of them
}
