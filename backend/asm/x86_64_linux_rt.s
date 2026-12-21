# =============================================================================
# Blume Pure Assembly Runtime — Linux x86_64 (Raw Kernel Syscalls)
# Strict No-C Policy: ZERO libc, ZERO dynamic linker dependency.
# =============================================================================
.intel_syntax noprefix
.text

.global _blume_start
.global blume_print_str
.global blume_alloc
.global blume_free_pages
.global blume_arc_retain
.global blume_arc_release
.global blume_fiber_switch
.global blume_contract_fail

_blume_start:
    call    blume_main
    mov     rdi, rax        # exit code
    mov     rax, 60         # SYS_exit
    syscall

# blume_print_str(rdi = buf, rsi = len)
blume_print_str:
    mov     rdx, rsi        # count
    mov     rsi, rdi        # buf
    mov     rdi, 1          # fd = stdout
    mov     rax, 1          # SYS_write
    syscall
    ret

# blume_alloc(rdi = size) -> rax (anonymous RW mmap page)
blume_alloc:
    mov     rsi, rdi        # length
    xor     rdi, rdi        # addr = NULL
    mov     rdx, 3          # PROT_READ | PROT_WRITE
    mov     r10, 0x22       # MAP_PRIVATE | MAP_ANONYMOUS
    mov     r8, -1          # fd = -1
    xor     r9, r9          # offset = 0
    mov     rax, 9          # SYS_mmap
    syscall
    ret

# blume_free_pages(rdi = addr, rsi = len)
blume_free_pages:
    mov     rax, 11         # SYS_munmap
    syscall
    ret

# Swift-style ARC retain(rdi = obj_ptr)
blume_arc_retain:
    test    rdi, rdi
    jz      1f
    lock inc qword ptr [rdi]
1:  ret

# Swift-style ARC release(rdi = obj_ptr, rsi = alloc_size)
blume_arc_release:
    test    rdi, rdi
    jz      1f
    lock dec qword ptr [rdi]
    jnz     1f
    mov     rax, 11         # SYS_munmap
    syscall
1:  ret

# M:N Scheduler Fiber Context Switch(rdi = old_ctx, rsi = new_ctx)
blume_fiber_switch:
    mov     [rdi + 0],  rsp
    mov     [rdi + 8],  rbp
    mov     [rdi + 16], rbx
    mov     [rdi + 24], r12
    mov     [rdi + 32], r13
    mov     [rdi + 40], r14
    mov     [rdi + 48], r15

    mov     rsp, [rsi + 0]
    mov     rbp, [rsi + 8]
    mov     rbx, [rsi + 16]
    mov     r12, [rsi + 24]
    mov     r13, [rsi + 32]
    mov     r14, [rsi + 40]
    mov     r15, [rsi + 48]
    ret

# Residual contract failure trap(rdi = msg, rsi = len)
blume_contract_fail:
    call    blume_print_str
    mov     rdi, 1
    mov     rax, 60         # SYS_exit(1)
    syscall
