# Document word-based completion (issue #139): scans the current document for identifiers
# and words when no language server / extension provider handles completion.
.include "rhun.inc"
.include "app/complete.inc"

.equ WC_MAX_WORDS, 4096
.equ WC_HASH_SIZE, 8192         # power of 2
.equ WC_HASH_MASK, WC_HASH_SIZE - 1
.equ WC_BUF_CAP, 131072         # 128 KB for unique word bytes
.equ WC_HALF_WINDOW, 1048576    # 1 MB before and 1 MB after cursor
.equ WC_MIN_LEN, 2
.equ WC_MAX_LEN, 255

STRUCT
F WCE_off, 4                    # offset in wc_buf
F WCE_len, 4                    # byte length
F WCE_pos, 8                    # byte offset in doc
F WCE_flags, 4                  # CF_WC_BEFORE or 0
F WCE_pad, 4
ENDSTRUCT WCE_SIZE

.section .rodata
# 256-byte lookup table: 1 for [0-9A-Za-z_] and UTF-8 multibyte (>= 0x80), 0 otherwise
wc_word_tbl:
    .zero 48                    # 0..47
    .fill 10, 1, 1              # '0'..'9' (48..57)
    .zero 7                     # 58..64
    .fill 26, 1, 1              # 'A'..'Z' (65..90)
    .zero 4                     # 91..94
    .byte 1                     # '_' (95)
    .zero 1                     # 96
    .fill 26, 1, 1              # 'a'..'z' (97..122)
    .zero 5                     # 123..127
    .fill 128, 1, 1             # 128..255 (UTF-8 multibyte)

.bss
.p2align 3
wc_ht: .zero 4 * WC_HASH_SIZE
wc_entries: .zero WCE_SIZE * WC_MAX_WORDS
wc_nwords: .long 0
wc_buf_len: .long 0
wc_buf: .zero WC_BUF_CAP

.text

# wc_hash_insert(wbuf, wlen, wpos, is_before)
wc_hash_insert:
    PROLOGUE 32
    mov r12, rdi                # wbuf
    mov r13d, esi               # wlen
    mov r14, rdx                # wpos
    mov r15d, ecx               # is_before

    # FNV-1a 32-bit hash
    mov eax, 2166136261
    xor ecx, ecx
1:  cmp ecx, r13d
    jae 2f
    movzx edx, byte ptr [r12 + rcx]
    xor eax, edx
    imul eax, eax, 16777619
    inc ecx
    jmp 1b
2:  and eax, WC_HASH_MASK
    mov ebx, eax                # probe index

.Lwhi_probe:
    lea rcx, [rip + wc_ht]
    mov eax, [rcx + rbx*4]
    test eax, eax
    jz .Lwhi_insert
    dec eax
    imul rdx, rax, WCE_SIZE
    lea rax, [rip + wc_entries]
    add rdx, rax
    cmp [rdx + WCE_len], r13d
    jne .Lwhi_next
    # compare bytes
    mov [rsp], rdx
    mov edi, [rdx + WCE_off]
    lea rsi, [rip + wc_buf]
    add rdi, rsi
    mov rsi, r12
    mov edx, r13d
    call memeq
    test eax, eax
    jz .Lwhi_next
    # found existing entry
    mov rdx, [rsp]
    test r15d, r15d
    jz .Lwhi_done
    or dword ptr [rdx + WCE_flags], CF_WC_BEFORE
    mov [rdx + WCE_pos], r14
    jmp .Lwhi_done

.Lwhi_next:
    inc ebx
    and ebx, WC_HASH_MASK
    jmp .Lwhi_probe

.Lwhi_insert:
    mov eax, [rip + wc_nwords]
    cmp eax, WC_MAX_WORDS
    jae .Lwhi_done
    mov ecx, [rip + wc_buf_len]
    lea edx, [rcx + r13]
    cmp edx, WC_BUF_CAP
    ja .Lwhi_done
    # copy bytes to wc_buf
    mov [rsp], eax              # new entry index
    mov [rsp + 8], ecx          # new offset
    lea rdi, [rip + wc_buf]
    add rdi, rcx
    mov rsi, r12
    mov edx, r13d
    call memcpy
    mov eax, [rsp]
    mov ecx, [rsp + 8]
    lea edx, [rcx + r13]
    mov [rip + wc_buf_len], edx
    lea edx, [rax + 1]
    mov [rip + wc_nwords], edx
    # fill WCE
    imul rsi, rax, WCE_SIZE
    lea rdi, [rip + wc_entries]
    add rsi, rdi
    mov [rsi + WCE_off], ecx
    mov [rsi + WCE_len], r13d
    mov [rsi + WCE_pos], r14
    xor eax, eax
    test r15d, r15d
    jz 3f
    mov eax, CF_WC_BEFORE
3:  mov [rsi + WCE_flags], eax
    # store index + 1 in hash table
    lea rcx, [rip + wc_ht]
    mov [rcx + rbx*4], edx

.Lwhi_done:
    EPILOGUE

# wc_scan_range(doc, lo, hi, is_before)
wc_scan_range:
    PROLOGUE 288
    mov rbx, rdi                # doc
    mov r12, rsi                # pos = lo
    mov r13, rdx                # hi
    mov r14d, ecx               # is_before
    mov r15, [rbx + DOC_gs]
    mov rax, [rbx + DOC_buf]
    mov [rsp + 256], rax
    mov rax, [rbx + DOC_ge]
    sub rax, r15
    mov [rsp + 264], rax        # gap

.Lws_loop:
    cmp r12, r13
    jae .Lws_done
    mov rax, [rsp + 256]
    mov rcx, r12
    cmp rcx, r15
    jb 1f
    add rcx, [rsp + 264]
1:  movzx eax, byte ptr [rax + rcx]
    lea rdx, [rip + wc_word_tbl]
    cmp byte ptr [rdx + rax], 0
    jne .Lws_word
    inc r12
    jmp .Lws_loop

.Lws_word:
    # skip words starting with an ASCII digit
    lea ecx, [rax - '0']
    cmp ecx, 10
    jb .Lws_skip_word
    mov [rsp + 272], r12        # wstart
    xor ecx, ecx                # wlen
.Lws_wloop:
    cmp r12, r13
    jae .Lws_wend
    mov rax, [rsp + 256]
    mov rdx, r12
    cmp rdx, r15
    jb 2f
    add rdx, [rsp + 264]
2:  movzx eax, byte ptr [rax + rdx]
    lea rdx, [rip + wc_word_tbl]
    cmp byte ptr [rdx + rax], 0
    je .Lws_wend
    cmp ecx, WC_MAX_LEN
    jae 3f
    mov [rsp + rcx], al
3:  inc ecx
    inc r12
    jmp .Lws_wloop

.Lws_wend:
    cmp ecx, WC_MIN_LEN
    jb .Lws_loop
    cmp ecx, WC_MAX_LEN
    ja .Lws_loop
    mov rdi, rsp
    mov esi, ecx
    mov rdx, [rsp + 272]
    mov ecx, r14d
    call wc_hash_insert
    jmp .Lws_loop

.Lws_skip_word:
    inc r12
    cmp r12, r13
    jae .Lws_done
    mov rax, [rsp + 256]
    mov rcx, r12
    cmp rcx, r15
    jb 4f
    add rcx, [rsp + 264]
4:  movzx eax, byte ptr [rax + rcx]
    lea rdx, [rip + wc_word_tbl]
    cmp byte ptr [rdx + rax], 0
    jne .Lws_skip_word
    jmp .Lws_loop

.Lws_done:
    EPILOGUE

# wc_push_entries(want_flag, doc, start, cur, word_end)
wc_push_entries:
    PROLOGUE 48
    mov [rsp], edi              # want_flag
    mov [rsp + 8], rsi          # doc
    mov [rsp + 16], rdx         # start
    mov [rsp + 24], rcx         # cur
    mov [rsp + 32], r8          # word_end
    xor ebx, ebx
    mov r12d, [rip + wc_nwords]
1:  cmp ebx, r12d
    jae 9f
    imul r13, rbx, WCE_SIZE
    lea rax, [rip + wc_entries]
    add r13, rax
    mov eax, [r13 + WCE_flags]
    and eax, CF_WC_BEFORE
    cmp eax, [rsp]
    jne 2f
    lea rdi, [rip + cp_items]
    mov esi, CI_SIZE
    call vec_push
    mov r14, rax
    mov rdi, rax
    xor esi, esi
    mov edx, CI_SIZE
    call memset
    mov rax, [rsp + 16]
    mov [r14 + CI_o1], rax
    mov rax, [rsp + 24]
    mov [r14 + CI_o2], rax
    mov [r14 + CI_req], rax
    mov rcx, [rsp + 32]
    cmp rcx, rax
    jbe 3f
    mov [r14 + CI_r2], rcx
    or dword ptr [r14 + CI_flags], CF_REPLACE
    jmp 4f
3:  mov qword ptr [r14 + CI_r2], -1
4:  mov eax, [r13 + WCE_flags]
    or [r14 + CI_flags], eax
    mov rax, [rsp + 8]
    mov rax, [rax + DOC_version]
    mov [r14 + CI_ver], rax
    mov rax, [rip + cp_bytes + SB_len]
    mov [r14 + CI_off], rax
    mov eax, [r13 + WCE_len]
    mov [r14 + CI_llen], eax
    mov [r14 + CI_ilen], eax
    mov dword ptr [r14 + CI_kind], 0
    # push label and insert text (identical)
    mov r15d, [r13 + WCE_off]
    lea rax, [rip + wc_buf]
    add r15, rax
    lea rdi, [rip + cp_bytes]
    mov rsi, r15
    mov edx, [r13 + WCE_len]
    call sb_push
    lea rdi, [rip + cp_bytes]
    mov rsi, r15
    mov edx, [r13 + WCE_len]
    call sb_push
2:  inc ebx
    jmp 1b
9:  EPILOGUE

# FN wc_populate(): populate cp_items with unique words from cp_doc and filter them
FN wc_populate
    PROLOGUE 32
    mov rbx, [rip + cp_doc]
    test rbx, rbx
    jz .Lwcp_close
    mov r12, [rbx + DOC_cur]
    mov r13, [rip + cp_start]
    # find word_end after cursor
    mov rdi, rbx
    call doc_len
    mov [rsp], rax              # total_len
    mov r14, r12                # word_end
1:  cmp r14, [rsp]
    jae 2f
    mov rdi, rbx
    mov rsi, r14
    call doc_byte
    mov edi, eax
    call is_word
    test eax, eax
    jz 2f
    inc r14
    jmp 1b
2:  # compute scan_lo = max(0, cp_start - WC_HALF_WINDOW), aligned to word boundary
    xor r15d, r15d
    cmp r13, WC_HALF_WINDOW
    jbe 4f
    lea r15, [r13 - WC_HALF_WINDOW]
3:  cmp r15, r13
    jae 4f
    mov rdi, rbx
    mov rsi, r15
    call doc_byte
    mov edi, eax
    call is_word
    test eax, eax
    jz 4f
    inc r15
    jmp 3b
4:  mov [rsp + 8], r15          # scan_lo
    # compute scan_hi = min(total_len, word_end + WC_HALF_WINDOW), aligned to word boundary
    mov r15, [rsp]
    lea rax, [r14 + WC_HALF_WINDOW]
    cmp r15, rax
    jbe 6f
    mov r15, rax
5:  cmp r15, r14
    jbe 6f
    mov rdi, rbx
    lea rsi, [r15 - 1]
    call doc_byte
    mov edi, eax
    call is_word
    test eax, eax
    jz 6f
    dec r15
    jmp 5b
6:  mov [rsp + 16], r15         # scan_hi

    # clear hash table and counters
    mov dword ptr [rip + wc_nwords], 0
    mov dword ptr [rip + wc_buf_len], 0
    lea rdi, [rip + wc_ht]
    xor esi, esi
    mov edx, 4 * WC_HASH_SIZE
    call memset

    # scan before cursor [scan_lo, cp_start)
    mov rdi, rbx
    mov rsi, [rsp + 8]
    mov rdx, r13
    mov ecx, 1
    call wc_scan_range

    # scan after current word [word_end, scan_hi)
    mov rdi, rbx
    mov rsi, r14
    mov rdx, [rsp + 16]
    xor ecx, ecx
    call wc_scan_range

    cmp dword ptr [rip + wc_nwords], 0
    je .Lwcp_close

    mov dword ptr [rip + cp_source], CP_WORDS
    mov qword ptr [rip + cp_items + VEC_len], 0
    lea rdi, [rip + cp_bytes]
    call sb_clear

    # push words seen before cursor first, then words seen after
    mov edi, CF_WC_BEFORE
    mov rsi, rbx
    mov rdx, r13
    mov rcx, r12
    mov r8, r14
    call wc_push_entries

    xor edi, edi
    mov rsi, rbx
    mov rdx, r13
    mov rcx, r12
    mov r8, r14
    call wc_push_entries

    call cp_filter
    cmp qword ptr [rip + cp_items + VEC_len], 0
    je .Lwcp_close
    cmp dword ptr [rip + cp_nshown], 0
    jne 9f
    cmp qword ptr [rip + cp_qlen], 0
    je .Lwcp_close
9:  EPILOGUE

.Lwcp_close:
    call cp_close
    EPILOGUE
