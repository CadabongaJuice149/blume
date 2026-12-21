; =============================================================================
; Blume Pure Assembly Runtime — Windows x86_64 (Win64 ABI)
; Strict No-C Policy: ZERO C, ZERO libc (msvcrt/ucrt).
; Uses ONLY Windows OS system-library binary interface (kernel32.dll / ntdll.dll).
; Assembleable with llvm-ml64.exe or Blume's built-in x86_64 assembler.
; =============================================================================

EXTRN GetStdHandle:PROC
EXTRN WriteFile:PROC
EXTRN ExitProcess:PROC
EXTRN GetProcessHeap:PROC
EXTRN HeapAlloc:PROC
EXTRN HeapFree:PROC
EXTRN blume_main:PROC

.data
blume_nl        BYTE 10
blume_panic_pfx BYTE "BLUME PANIC: ", 0

.code

; --- Entry point: invokes blume_main and exits cleanly via kernel32!ExitProcess ---
PUBLIC _blume_start
_blume_start PROC
    sub     rsp, 40                 ; 32-byte Win64 shadow space + 16-byte stack alignment
    call    blume_main
    mov     rcx, rax                ; exit code from blume_main
    call    ExitProcess
_blume_start ENDP

; --- blume_print_str(rcx = ptr, rdx = len) ---
PUBLIC blume_print_str
blume_print_str PROC
    push    rbp
    mov     rbp, rsp
    push    r12
    push    r13
    sub     rsp, 64
    mov     r12, rcx                ; save ptr
    mov     r13, rdx                ; save len

    mov     rcx, -11                ; STD_OUTPUT_HANDLE
    call    GetStdHandle
    mov     rcx, rax                ; hStdout
    mov     rdx, r12                ; lpBuffer
    mov     r8, r13                 ; nNumberOfBytesToWrite
    lea     r9, [rsp + 48]          ; lpNumberOfBytesWritten
    mov     qword ptr [rsp + 32], 0 ; lpOverlapped = NULL
    call    WriteFile

    add     rsp, 64
    pop     r13
    pop     r12
    pop     rbp
    ret
blume_print_str ENDP

; --- blume_print_i64(rcx = signed 64-bit integer) ---
PUBLIC blume_print_i64
blume_print_i64 PROC
    push    rbp
    mov     rbp, rsp
    push    rbx
    push    r12
    push    r13
    push    r14
    sub     rsp, 80

    mov     rax, rcx
    lea     r12, [rbp - 40]         ; end of local ASCII digit buffer
    mov     r13, r12
    dec     r13
    mov     byte ptr [r13], 10      ; trailing newline

    xor     r14, r14                ; is_neg = 0
    cmp     rax, 0
    jge     @non_neg
    mov     r14, 1
    neg     rax
@non_neg:
    cmp     rax, 0
    jne     @digit_loop
    dec     r13
    mov     byte ptr [r13], '0'
    jmp     @emit_sign
@digit_loop:
    mov     rbx, 10
@loop_body:
    cmp     rax, 0
    je      @emit_sign
    cqo
    idiv    rbx
    add     dl, '0'
    dec     r13
    mov     byte ptr [r13], dl
    jmp     @loop_body
@emit_sign:
    cmp     r14, 0
    je      @do_write
    dec     r13
    mov     byte ptr [r13], '-'
@do_write:
    mov     rcx, r13
    mov     rdx, r12
    sub     rdx, r13
    call    blume_print_str

    add     rsp, 80
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    pop     rbp
    ret
blume_print_i64 ENDP

; --- blume_alloc(rcx = byte_size) -> rax (zeroed memory from OS heap) ---
PUBLIC blume_alloc
blume_alloc PROC
    push    rbp
    mov     rbp, rsp
    push    r12
    sub     rsp, 40
    mov     r12, rcx
    call    GetProcessHeap
    mov     rcx, rax                ; hHeap
    mov     rdx, 8                  ; HEAP_ZERO_MEMORY
    mov     r8, r12                 ; dwBytes
    call    HeapAlloc
    add     rsp, 40
    pop     r12
    pop     rbp
    ret
blume_alloc ENDP

; --- Swift-style ARC retain: blume_arc_retain(rcx = obj_ptr) ---
; Object header: [rcx + 0] = strong_rc (i64), [rcx + 8] = flags_and_gc_color (i64)
PUBLIC blume_arc_retain
blume_arc_retain PROC
    test    rcx, rcx
    jz      @retain_done
    lock inc qword ptr [rcx]
@retain_done:
    ret
blume_arc_retain ENDP

; --- Swift-style ARC release: blume_arc_release(rcx = obj_ptr) ---
PUBLIC blume_arc_release
blume_arc_release PROC
    test    rcx, rcx
    jz      @release_done
    lock dec qword ptr [rcx]
    jnz     @release_done
    push    rbp
    mov     rbp, rsp
    push    r12
    sub     rsp, 40
    mov     r12, rcx
    call    GetProcessHeap
    mov     rcx, rax
    xor     rdx, rdx
    mov     r8, r12
    call    HeapFree
    add     rsp, 40
    pop     r12
    pop     rbp
@release_done:
    ret
blume_arc_release ENDP

; --- M:N Scheduler Cooperative Fiber Context Switch ---
; blume_fiber_switch(rcx = old_ctx_ptr, rdx = new_ctx_ptr)
; Context layout (64 bytes): [rsp, rbp, rbx, r12, r13, r14, r15, rsi]
PUBLIC blume_fiber_switch
blume_fiber_switch PROC
    mov     [rcx + 0],  rsp
    mov     [rcx + 8],  rbp
    mov     [rcx + 16], rbx
    mov     [rcx + 24], r12
    mov     [rcx + 32], r13
    mov     [rcx + 40], r14
    mov     [rcx + 48], r15
    mov     [rcx + 56], rsi

    mov     rsp, [rdx + 0]
    mov     rbp, [rdx + 8]
    mov     rbx, [rdx + 16]
    mov     r12, [rdx + 24]
    mov     r13, [rdx + 32]
    mov     r14, [rdx + 40]
    mov     r15, [rdx + 48]
    mov     rsi, [rdx + 56]
    ret
blume_fiber_switch ENDP

; --- Λ/Ω Residual Contract Failure Trap: blume_contract_fail(rcx = msg, rdx = len) ---
PUBLIC blume_contract_fail
blume_contract_fail PROC
    sub     rsp, 40
    call    blume_print_str
    mov     rcx, 1
    call    ExitProcess
blume_contract_fail ENDP

END
