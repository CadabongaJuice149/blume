; =============================================================================
; Blume Direct LLVM IR Runtime Module (Stage 1/2 — 10% LLVM IR Policy)
; Strict policy: LLVM is used ONLY as IR. No Clang, no C, no C headers, no libc.
; =============================================================================

%BlumeArcHeader = type { i64, i64 }  ; { strong_rc, flags_and_gc_color }
%BlumeArena     = type { ptr, i64, i64 } ; { base_ptr, offset, capacity }

declare ptr @blume_alloc(i64)
declare void @blume_print_str(ptr, i64)
declare void @blume_print_i64(i64)
declare void @blume_contract_fail(ptr, i64)

; Fast inlineable Swift-style ARC retain in pure LLVM IR
define void @blume_ir_arc_retain(ptr %obj) {
entry:
  %is_null = icmp eq ptr %obj, null
  br i1 %is_null, label %done, label %inc
inc:
  %rc_ptr = getelementptr inbounds %BlumeArcHeader, ptr %obj, i64 0, i32 0
  %old = atomicrmw add ptr %rc_ptr, i64 1 monotonic
  br label %done
done:
  ret void
}

; Fast inlineable Swift-style ARC release returning 1 if refcount dropped to zero
define i1 @blume_ir_arc_release_check(ptr %obj) {
entry:
  %is_null = icmp eq ptr %obj, null
  br i1 %is_null, label %alive, label %dec
dec:
  %rc_ptr = getelementptr inbounds %BlumeArcHeader, ptr %obj, i64 0, i32 0
  %old = atomicrmw sub ptr %rc_ptr, i64 1 acq_rel
  %dead = icmp eq i64 %old, 1
  ret i1 %dead
alive:
  ret i1 false
}

; Bump arena allocation in pure LLVM IR (O(1), zero libc)
define ptr @blume_ir_arena_alloc(ptr %arena, i64 %size) {
entry:
  %aligned_tmp = add i64 %size, 15
  %aligned = and i64 %aligned_tmp, -16
  %off_ptr = getelementptr inbounds %BlumeArena, ptr %arena, i64 0, i32 1
  %cap_ptr = getelementptr inbounds %BlumeArena, ptr %arena, i64 0, i32 2
  %off = load i64, ptr %off_ptr
  %cap = load i64, ptr %cap_ptr
  %next = add i64 %off, %aligned
  %fits = icmp ule i64 %next, %cap
  br i1 %fits, label %ok, label %oom
ok:
  store i64 %next, ptr %off_ptr
  %base_ptr = getelementptr inbounds %BlumeArena, ptr %arena, i64 0, i32 0
  %base = load ptr, ptr %base_ptr
  %res = getelementptr inbounds i8, ptr %base, i64 %off
  ret ptr %res
oom:
  %fallback = call ptr @blume_alloc(i64 %aligned)
  ret ptr %fallback
}

; Checked signed addition (used when overflow safety is not statically Ω-discharged)
define i64 @blume_ir_checked_add(i64 %a, i64 %b) {
entry:
  %res = call { i64, i1 } @llvm.sadd.with.overflow.i64(i64 %a, i64 %b)
  %val = extractvalue { i64, i1 } %res, 0
  ret i64 %val
}

declare { i64, i1 } @llvm.sadd.with.overflow.i64(i64, i64)
