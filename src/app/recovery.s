# Unsaved and untitled document recovery across restarts (issue #140).
# Debounced persistence to <state_dir>/<project>.rec (or default.rec when no project is open),
# keeping recovery data separate from source files and cleaning up on save or explicit discard.
.include "rhun.inc"

.equ REC_MAGIC, 0x43455252      # "RREC"
.equ REC_VERSION, 1
.equ REC_DEBOUNCE_MS, 500
.equ REC_HDR_SIZE, 16
.equ REC_ENT_HDR, 56

.equ REC_ACTIVE, 1
.equ REC_PINNED, 2
.equ REC_DIRTY, 4
.equ REC_CRLF, 8

.bss
.p2align 3
.globl rec_suppress
rec_suppress: .long 0           # 1 while closing all tabs for a project switch
rec_restoring: .long 0          # 1 during recovery_restore
rec_saved_sig: .quad 0
rec_seen_sig: .quad 0
rec_change_at: .quad 0
rec_sb: .zero SB_SIZE
rec_path_sb: .zero SB_SIZE
rec_tmp_path: .zero 4096

.text

# recovery_file() -> cstr path in static buffer, or 0
recovery_file:
    PROLOGUE
    cmp qword ptr [rip + g_project], 0
    je 1f
    lea rdi, [rip + .Lrec_ext]
    call session_project_file
    EPILOGUE
1:  lea rdi, [rip + rec_path_sb]
    call session_state_dir
    test eax, eax
    jz 8f
    lea rdi, [rip + rec_path_sb]
    lea rsi, [rip + .Lrec_default]
    call sb_push_cstr
    mov rax, [rip + rec_path_sb + SB_ptr]
    EPILOGUE
8:  xor eax, eax
    EPILOGUE

# doc_is_recoverable(doc) -> eax 1 if untitled with content/dirty, or saved file that is dirty
doc_is_recoverable:
    push rbx
    mov rbx, rdi
    test rbx, rbx
    jz 8f
    test dword ptr [rbx + DOC_flags], DF_READONLY
    jnz 8f
    cmp qword ptr [rbx + DOC_path], 0
    jne 1f
    # untitled: recoverable if dirty or non-empty
    call doc_dirty
    test eax, eax
    jnz 9f
    mov rdi, rbx
    call doc_len
    test rax, rax
    jnz 9f
    jmp 8f
1:  mov rdi, rbx
    call doc_dirty
    test eax, eax
    jnz 9f
8:  xor eax, eax
    pop rbx
    ret
9:  mov eax, 1
    pop rbx
    ret

# recovery_sig() -> rax 64-bit signature of current recoverable state (non-zero when recoverable docs exist, 1 if none)
recovery_sig:
    PROLOGUE 16
    mov r15, 0xcbf29ce484222325
    mov r13, 0x100000001b3
    xor r14d, r14d              # recoverable count
    xor ebx, ebx
1:  cmp rbx, [rip + g_tabs + VEC_len]
    jae 9f
    mov rdi, rbx
    call tab_at
    cmp qword ptr [rax + TAB_kind], TAB_DOC
    jne 2f
    mov r12, [rax + TAB_doc]
    mov rdi, r12
    call doc_is_recoverable
    test eax, eax
    jz 2f
    inc r14d
    # mix tab index, active flag, doc id, version, cur, scrolly, scrollx, pinned
    xor r15, rbx
    imul r15, r13
    cmp rbx, [rip + g_tab_cur]
    sete al
    movzx eax, al
    xor r15, rax
    imul r15, r13
    xor r15, [r12 + DOC_id]
    imul r15, r13
    xor r15, [r12 + DOC_version]
    imul r15, r13
    xor r15, [r12 + DOC_cur]
    imul r15, r13
    xor r15, [r12 + DOC_scrolly]
    imul r15, r13
    xor r15, [r12 + DOC_scrollx]
    imul r15, r13
    mov rdi, rbx
    call tab_pinned
    xor r15, rax
    imul r15, r13
2:  inc rbx
    jmp 1b
9:  test r14d, r14d
    jnz 10f
    mov eax, 1
    EPILOGUE
10: test r15, r15
    jnz 11f
    mov r15d, 2
11: mov rax, r15
    EPILOGUE

# FN recovery_save_now(): write current recoverable documents to .rec, or unlink if none
FN recovery_save_now
    PROLOGUE 32
    cmp dword ptr [rip + g_started], 0
    je .Lrsn_done
    cmp dword ptr [rip + rec_restoring], 0
    jne .Lrsn_done
    cmp dword ptr [rip + cfg_restore_session], 0
    je .Lrsn_done
    cmp dword ptr [rip + g_project_adopted], 0
    jne .Lrsn_done
    cmp dword ptr [rip + g_git_paused], 0
    jne .Lrsn_done
    call recovery_file
    test rax, rax
    jz .Lrsn_done
    mov [rsp], rax              # .rec path

    # count recoverable tabs
    xor r13d, r13d
    xor ebx, ebx
1:  cmp rbx, [rip + g_tabs + VEC_len]
    jae 2f
    mov rdi, rbx
    call tab_at
    cmp qword ptr [rax + TAB_kind], TAB_DOC
    jne 11f
    mov rdi, [rax + TAB_doc]
    call doc_is_recoverable
    add r13d, eax
11: inc rbx
    jmp 1b

2:  test r13d, r13d
    jnz .Lrsn_write
    # no recoverable docs: unlink .rec if present
    mov rdi, [rsp]
    SYS SYS_unlink
    jmp .Lrsn_sig

.Lrsn_write:
    lea rdi, [rip + rec_sb]
    call sb_clear
    lea rdi, [rip + rec_sb]
    mov esi, REC_HDR_SIZE
    call sb_reserve
    mov dword ptr [rax], REC_MAGIC
    mov dword ptr [rax + 4], REC_VERSION
    mov dword ptr [rax + 8], r13d
    mov dword ptr [rax + 12], 0
    add qword ptr [rip + rec_sb + SB_len], REC_HDR_SIZE

    xor ebx, ebx
.Lrsn_loop:
    cmp rbx, [rip + g_tabs + VEC_len]
    jae .Lrsn_flush
    mov rdi, rbx
    call tab_at
    cmp qword ptr [rax + TAB_kind], TAB_DOC
    jne .Lrsn_next
    mov r12, [rax + TAB_doc]
    mov rdi, r12
    call doc_is_recoverable
    test eax, eax
    jz .Lrsn_next

    # compute path_len, flags, content_len
    xor r14d, r14d              # path_len
    mov rdi, [r12 + DOC_path]
    test rdi, rdi
    jz 3f
    call strlen
    mov r14, rax
3:  mov rdi, r12
    call doc_len
    mov r15, rax                # content_len

    # reserve entry header + path + content
    lea rsi, [r14 + r15 + REC_ENT_HDR]
    mov [rsp + 24], rsi
    lea rdi, [rip + rec_sb]
    call sb_reserve
    mov [rsp + 8], rax          # entry ptr
    mov rsi, [rsp + 24]
    add [rip + rec_sb + SB_len], rsi

    # fill entry header
    mov [rax], r14d             # path_len
    mov [rax + 8], ebx          # tab_index
    mov dword ptr [rax + 12], 0
    mov rcx, [r12 + DOC_cur]
    mov [rax + 16], rcx
    mov rcx, [r12 + DOC_anchor]
    mov [rax + 24], rcx
    mov rcx, [r12 + DOC_scrolly]
    mov [rax + 32], rcx
    mov rcx, [r12 + DOC_scrollx]
    mov [rax + 40], rcx
    mov [rax + 48], r15

    # flags
    xor r13d, r13d
    cmp rbx, [rip + g_tab_cur]
    jne 4f
    or r13d, REC_ACTIVE
4:  mov rdi, rbx
    call tab_pinned
    test eax, eax
    jz 5f
    or r13d, REC_PINNED
5:  mov rdi, r12
    call doc_dirty
    test eax, eax
    jz 6f
    or r13d, REC_DIRTY
6:  cmp dword ptr [r12 + DOC_crlf], 0
    je 7f
    or r13d, REC_CRLF
7:  mov rax, [rsp + 8]
    mov [rax + 4], r13d

    # copy path if any
    add rax, REC_ENT_HDR
    mov [rsp + 16], rax
    test r14, r14
    jz 8f
    mov rdi, rax
    mov rsi, [r12 + DOC_path]
    mov rdx, r14
    call memcpy
    add [rsp + 16], r14
8:  # copy document content
    test r15, r15
    jz .Lrsn_next
    mov rdi, r12
    xor esi, esi
    mov rdx, r15
    mov rcx, [rsp + 16]
    call doc_copy

.Lrsn_next:
    inc rbx
    jmp .Lrsn_loop

.Lrsn_flush:
    mov rdi, [rsp]
    mov rsi, [rip + rec_sb + SB_ptr]
    mov rdx, [rip + rec_sb + SB_len]
    call file_write_all

.Lrsn_sig:
    call recovery_sig
    mov [rip + rec_saved_sig], rax
    mov [rip + rec_seen_sig], rax
    mov qword ptr [rip + rec_change_at], 0

.Lrsn_done:
    EPILOGUE

# FN recovery_timeout() -> ms until debounced recovery save, or -1
FN recovery_timeout
    PROLOGUE
    cmp dword ptr [rip + g_started], 0
    je .Lrt_none
    cmp dword ptr [rip + cfg_restore_session], 0
    je .Lrt_none
    call recovery_sig
    cmp rax, [rip + rec_saved_sig]
    je .Lrt_none
    cmp rax, [rip + rec_seen_sig]
    je 1f
    mov [rip + rec_seen_sig], rax
    call time_ms
    mov [rip + rec_change_at], rax
    mov eax, REC_DEBOUNCE_MS
    EPILOGUE
1:  call time_ms
    sub rax, [rip + rec_change_at]
    cmp rax, REC_DEBOUNCE_MS
    jge .Lrt_zero
    mov ecx, REC_DEBOUNCE_MS
    sub rcx, rax
    mov eax, ecx
    EPILOGUE
.Lrt_zero:
    xor eax, eax
    EPILOGUE
.Lrt_none:
    mov eax, -1
    EPILOGUE

# FN recovery_tick(): flush debounced recovery snapshot when due
FN recovery_tick
    PROLOGUE
    cmp dword ptr [rip + g_started], 0
    je 9f
    cmp dword ptr [rip + cfg_restore_session], 0
    je 9f
    call recovery_sig
    cmp rax, [rip + rec_saved_sig]
    je 9f
    cmp rax, [rip + rec_seen_sig]
    je 1f
    mov [rip + rec_seen_sig], rax
    call time_ms
    mov [rip + rec_change_at], rax
    jmp 9f
1:  call time_ms
    sub rax, [rip + rec_change_at]
    cmp rax, REC_DEBOUNCE_MS
    jl 9f
    call recovery_save_now
9:  EPILOGUE

# FN recovery_restore(): restore untitled and unsaved documents from .rec
FN recovery_restore
    PROLOGUE 48
    cmp dword ptr [rip + cfg_restore_session], 0
    je .Lrr_ret
    mov dword ptr [rip + rec_restoring], 1
    call recovery_file
    test rax, rax
    jz .Lrr_done
    mov rdi, rax
    call file_read_all
    test rax, rax
    jz .Lrr_done
    mov r12, rax                # buf
    mov r13, rdx                # len
    cmp r13, REC_HDR_SIZE
    jb .Lrr_free
    cmp dword ptr [r12], REC_MAGIC
    jne .Lrr_free
    cmp dword ptr [r12 + 4], REC_VERSION
    jne .Lrr_free

    mov eax, [r12 + 8]          # count
    mov [rsp], eax
    mov dword ptr [rsp + 4], 0  # i
    mov qword ptr [rsp + 8], REC_HDR_SIZE   # pos
    mov qword ptr [rsp + 16], 0 # active_doc

.Lrr_loop:
    mov eax, [rsp + 4]
    cmp eax, [rsp]
    jae .Lrr_activate
    mov r14, [rsp + 8]          # pos
    lea rcx, [r14 + REC_ENT_HDR]
    cmp rcx, r13
    ja .Lrr_activate
    lea r15, [r12 + r14]        # entry header ptr
    mov eax, [r15]              # path_len
    cmp rax, 4095
    ja .Lrr_activate
    mov rdx, [r15 + 48]         # content_len
    add rcx, rax
    jc .Lrr_activate
    add rcx, rdx
    jc .Lrr_activate
    cmp rcx, r13
    ja .Lrr_activate
    mov [rsp + 24], rcx         # next pos
    mov [rsp + 32], r15         # entry ptr

    test eax, eax
    jnz .Lrr_saved_file

    # Untitled document
    call doc_new
    mov rbx, rax
    test rbx, rbx
    jz .Lrr_next
    mov rdi, rbx
    mov esi, TAB_DOC
    call app_add_tab
    test rax, rax
    js .Lrr_next
    mov r14, rax                # tab_idx
    jmp .Lrr_apply

.Lrr_saved_file:
    # Copy null-terminated path to rec_tmp_path
    lea rdi, [rip + rec_tmp_path]
    lea rsi, [r15 + REC_ENT_HDR]
    mov edx, eax
    push rax
    call memcpy
    pop rax
    lea rdi, [rip + rec_tmp_path]
    mov byte ptr [rdi + rax], 0
    call app_find_tab
    test rax, rax
    jns 1f
    lea rdi, [rip + rec_tmp_path]
    call app_open_file
    test rax, rax
    js .Lrr_next
1:  mov r14, rax                # tab_idx
    mov rdi, r14
    call tab_at
    mov rbx, [rax + TAB_doc]
    test rbx, rbx
    jz .Lrr_next

.Lrr_apply:
    mov r15, [rsp + 32]
    mov eax, [r15]              # path_len
    lea rsi, [r15 + REC_ENT_HDR]
    add rsi, rax                # content ptr
    mov rdx, [r15 + 48]         # content_len
    test rdx, rdx
    jz 2f
    mov rdi, rbx
    call doc_set_text
    jmp 3f
2:  test dword ptr [r15 + 4], REC_DIRTY
    jz 3f
    mov qword ptr [rbx + DOC_savepoint], -1
3:  xor eax, eax
    test dword ptr [r15 + 4], REC_CRLF
    setnz al
    mov [rbx + DOC_crlf], eax

    # restore cursor, anchor, scroll (clamped to doc_len)
    mov rdi, rbx
    call doc_len
    mov rcx, [r15 + 16]         # cur
    cmp rcx, rax
    cmova rcx, rax
    mov [rbx + DOC_cur], rcx
    mov rcx, [r15 + 24]         # anchor
    cmp rcx, rax
    cmova rcx, rax
    mov [rbx + DOC_anchor], rcx
    mov rcx, [r15 + 32]         # scrolly
    mov [rbx + DOC_scrolly], rcx
    mov rcx, [r15 + 40]         # scrollx
    mov [rbx + DOC_scrollx], rcx

    # restore tab order for untitled docs
    cmp dword ptr [r15], 0
    jne 4f
    mov esi, [r15 + 8]          # target tab_index
    mov rcx, [rip + g_tabs + VEC_len]
    test rcx, rcx
    jz 4f
    dec rcx
    cmp rsi, rcx
    cmova rsi, rcx
    mov rdi, r14
    cmp rdi, rsi
    je 4f
    push rsi
    call tab_move
    pop r14
4:  test dword ptr [r15 + 4], REC_PINNED
    jz 5f
    mov rdi, r14
    mov esi, 1
    call app_pin_tab
5:  test dword ptr [r15 + 4], REC_ACTIVE
    jz .Lrr_next
    mov [rsp + 16], rbx         # active_doc

.Lrr_next:
    mov rax, [rsp + 24]
    mov [rsp + 8], rax
    inc dword ptr [rsp + 4]
    jmp .Lrr_loop

.Lrr_activate:
    mov rdi, [rsp + 16]
    test rdi, rdi
    jz .Lrr_free
    call doc_tab
    test rax, rax
    js .Lrr_free
    mov rdi, rax
    call app_activate_tab

.Lrr_free:
    mov rdi, r12
    call mem_free

.Lrr_done:
    call recovery_sig
    mov [rip + rec_saved_sig], rax
    mov [rip + rec_seen_sig], rax
    mov qword ptr [rip + rec_change_at], 0
    mov dword ptr [rip + rec_restoring], 0
.Lrr_ret:
    EPILOGUE

.section .rodata
.Lrec_ext: .asciz ".rec"
.Lrec_default: .asciz "/default.rec"
