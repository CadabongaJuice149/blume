// =============================================================================
// Blume Pure Assembly Runtime — Embedded Bare-Metal MCU (AArch64 Freestanding)
// NO OS, NO Cycle GC, NO M:N Scheduler, NO libc.
// Deterministic static SRAM bump arena + direct MMIO access.
// =============================================================================
.section .bss
.align 4
_blume_sram_arena:
    .space 16384                // 16 KB static deterministic SRAM arena
_blume_sram_cursor:
    .quad 0

.section .text.boot
.global _blume_reset
.global blume_arena_alloc
.global blume_arena_reset
.global blume_mmio_write
.global blume_mmio_read

_blume_reset:
    // Initialize deterministic bump arena cursor
    adrp    x0, _blume_sram_arena
    add     x0, x0, :lo12:_blume_sram_arena
    adrp    x1, _blume_sram_cursor
    add     x1, x1, :lo12:_blume_sram_cursor
    str     x0, [x1]
    bl      blume_main
1:  wfi
    b       1b

// O(1) deterministic bump allocator: blume_arena_alloc(x0 = bytes) -> x0
blume_arena_alloc:
    add     x0, x0, #15
    and     x0, x0, #-16        // 16-byte align
    adrp    x1, _blume_sram_cursor
    add     x1, x1, :lo12:_blume_sram_cursor
    ldr     x2, [x1]
    add     x3, x2, x0
    str     x3, [x1]
    mov     x0, x2
    ret

blume_arena_reset:
    adrp    x0, _blume_sram_arena
    add     x0, x0, :lo12:_blume_sram_arena
    adrp    x1, _blume_sram_cursor
    add     x1, x1, :lo12:_blume_sram_cursor
    str     x0, [x1]
    ret

// Direct memory-mapped I/O register access for bare-metal peripherals
blume_mmio_write:
    str     w1, [x0]
    dsb     sy
    ret

blume_mmio_read:
    ldr     w0, [x0]
    dsb     sy
    ret
