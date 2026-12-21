// =============================================================================
// Blume Pure Assembly Runtime — Linux ARM64 / AArch64 (Raw Syscalls, Zero libc)
// =============================================================================
.text
.global _blume_start
.global blume_print_str
.global blume_alloc
.global blume_arc_retain
.global blume_arc_release
.global blume_fiber_switch

_blume_start:
    bl      blume_main
    mov     x8, #93             // SYS_exit (AArch64)
    svc     #0

// blume_print_str(x0 = buf, x1 = len)
blume_print_str:
    mov     x2, x1              // count
    mov     x1, x0              // buf
    mov     x0, #1              // stdout
    mov     x8, #64             // SYS_write
    svc     #0
    ret

// blume_alloc(x0 = size) -> x0
blume_alloc:
    mov     x1, x0              // length
    mov     x0, #0              // addr = NULL
    mov     x2, #3              // PROT_READ | PROT_WRITE
    mov     x3, #0x22           // MAP_PRIVATE | MAP_ANONYMOUS
    mov     x4, #-1             // fd
    mov     x5, #0              // offset
    mov     x8, #222            // SYS_mmap
    svc     #0
    ret

// Atomic Swift-style ARC retain(x0 = obj_ptr) using LL/SC
blume_arc_retain:
    cbz     x0, 2f
1:  ldaxr   x1, [x0]
    add     x1, x1, #1
    stlxr   w2, x1, [x0]
    cbnz    w2, 1b
2:  ret

// Atomic Swift-style ARC release(x0 = obj_ptr)
blume_arc_release:
    cbz     x0, 2f
1:  ldaxr   x1, [x0]
    sub     x1, x1, #1
    stlxr   w2, x1, [x0]
    cbnz    w2, 1b
2:  ret

// M:N Fiber Context Switch(x0 = old_ctx, x1 = new_ctx)
blume_fiber_switch:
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
