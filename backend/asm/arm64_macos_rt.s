// =============================================================================
// Blume Pure Assembly Runtime — macOS ARM64 (Apple Silicon)
// Documented Platform-ABI Exception: interfaces with /usr/lib/libSystem.B.dylib
// Strict No-C Policy: ZERO C source, ZERO Clang, ZERO C headers.
// =============================================================================
.text
.align 2
.global _blume_start
.global _blume_print_str
.global _blume_arc_retain
.global _blume_arc_release
.global _blume_fiber_switch

_blume_start:
    bl      _blume_main
    mov     x16, #1             // Darwin SYS_exit
    svc     #0x80

// _blume_print_str(x0 = buf, x1 = len)
_blume_print_str:
    mov     x2, x1
    mov     x1, x0
    mov     x0, #1              // stdout
    mov     x16, #4             // Darwin SYS_write
    svc     #0x80
    ret

// Atomic ARC retain(x0 = obj_ptr)
_blume_arc_retain:
    cbz     x0, 2f
1:  ldaxr   x1, [x0]
    add     x1, x1, #1
    stlxr   w2, x1, [x0]
    cbnz    w2, 1b
2:  ret

// Atomic ARC release(x0 = obj_ptr)
_blume_arc_release:
    cbz     x0, 2f
1:  ldaxr   x1, [x0]
    sub     x1, x1, #1
    stlxr   w2, x1, [x0]
    cbnz    w2, 1b
2:  ret

// M:N Fiber Context Switch(x0 = old_ctx, x1 = new_ctx)
_blume_fiber_switch:
    stp     x19, x20, [x0, #0]
    stp     x21, x22, [x0, #16]
    stp     x23, x24, [x0, #32]
    stp     x25, x26, [x0, #48]
    stp     x27, x28, [x0, #64]
    stp     x29, x30, [x0, #80]
    mov     x2, sp
    str     x2, [x0, #96]

    ldp     x19, x20, [x1, #0]
    ldp     x21, x22, [x1, #16]
    ldp     x23, x24, [x1, #32]
    ldp     x25, x26, [x1, #48]
    ldp     x27, x28, [x1, #64]
    ldp     x29, x30, [x1, #80]
    ldr     x2, [x1, #96]
    mov     sp, x2
    ret
