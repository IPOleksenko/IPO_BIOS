; Real-mode multi-controller NVMe driver (all controllers & all active namespaces via CNS=2)
; Uses FS 4 GiB unreal mode and a shared 16 KiB Admin/IO queue set switched lazily per controller.

BITS 16

%include "boot_constants.inc"

; Load NVMe BAR0 for controller index BH into ESI. Returns CF=1 if invalid.
nvme_get_ctrl_bar:
    push    es
    push    bx
    xor     ax, ax
    mov     es, ax
    cmp     bh, [es:SCRATCH_NVME_COUNT]
    jae     .nv_bad_ctrl
    movzx   bx, bh
    shl     bx, 2
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     esi, [es:EBDA_NVME_BARS_OFF + bx]
    test    esi, esi
    jz      .nv_bad_ctrl
    pop     bx
    pop     es
    clc
    ret
.nv_bad_ctrl:
    pop     bx
    pop     es
    stc
    ret

; Reset and bring up Admin + IO SQ1/CQ1 queues for NVMe controller index BH.
; Returns CF=0 with SCRATCH_NVME_CUR_CTRL=BH, SCRATCH_NVME_BAR0=BAR0, SCRATCH_NVME_DSTRD set.
nvme_activate_ctrl:
    pushad
    push    es
    push    fs

    xor     ax, ax
    mov     es, ax

    cmp     byte [es:SCRATCH_NVME_INIT_OK], 1
    jne     .do_activate
    cmp     byte [es:SCRATCH_NVME_CUR_CTRL], bh
    je      .already_active

.do_activate:
    call    enable_unreal_mode
    ; Disable previously active controller before reusing shared 0x94000..0x97FFF queues
    mov     al, [es:SCRATCH_NVME_CUR_CTRL]
    cmp     al, 0xFF
    je      .no_prev_ctrl
    cmp     al, bh
    je      .no_prev_ctrl
    mov     esi, [es:SCRATCH_NVME_BAR0]
    test    esi, esi
    jz      .no_prev_ctrl
    a32 mov eax, [fs:esi + 0x14]
    and     eax, ~0x00000001
    a32 mov [fs:esi + 0x14], eax
    mov     ecx, 0x0007FFFF
.wait_prev_off:
    a32 mov eax, [fs:esi + 0x1C]
    test    al, 0x01
    jz      .no_prev_ctrl
    dec     ecx
    jnz     .wait_prev_off
.no_prev_ctrl:
    call    nvme_get_ctrl_bar
    jc      .act_fail

    mov     [es:SCRATCH_NVME_BAR0], esi
    mov     byte [es:SCRATCH_NVME_INIT_OK], 0

    ; Read CAP_LO (+0x00): MQES[15:0] and TO[31:24] (500 ms units)
    a32 mov eax, [fs:esi + 0x00]
    push    eax
    and     eax, 0xFFFF
    inc     eax
    cmp     eax, 16
    jbe     .nv_mqes_ok
    mov     eax, 16
.nv_mqes_ok:
    mov     [es:SCRATCH_NVME_QSIZE], al
    pop     eax
    shr     eax, 24
    test    al, al
    jnz     .nv_to_ok
    mov     al, 10
.nv_to_ok:
    mov     [es:SCRATCH_NVME_TO_500MS], al

    ; Read CAP_HI (+0x04): DSTRD[3:0], MPSMIN[19:16] (must be 0 for fixed 4 KiB queues)
    a32 mov eax, [fs:esi + 0x04]
    test    eax, 0x000F0000
    jnz     .act_fail
    and     eax, 0x0F
    mov     cl, al
    mov     eax, 4
    shl     eax, cl
    mov     [es:SCRATCH_NVME_DSTRD], eax

    ; Disable controller (CC.EN = 0) and wait for CSTS.RDY == 0
    a32 mov eax, [fs:esi + 0x14]
    and     eax, ~0x00000001
    a32 mov [fs:esi + 0x14], eax

    mov     ecx, 0x001FFFFF
.wait_reset:
    a32 mov eax, [fs:esi + 0x1C]
    test    al, 0x01
    jz      .controller_reset_ok
    dec     ecx
    jnz     .wait_reset
    jmp     .act_fail

.controller_reset_ok:
    ; Zero 16 KiB queue region (0x94000..0x97FFF)
    push    di
    xor     di, di
    mov     ax, NVME_ADMIN_SQ_ADDR / 16
    mov     es, ax
    xor     eax, eax
    mov     cx, 4096
    cld
    rep     stosd
    pop     di

    xor     ax, ax
    mov     es, ax

    movzx   eax, byte [es:SCRATCH_NVME_QSIZE]
    dec     eax
    mov     ecx, eax
    shl     ecx, 16
    or      eax, ecx
    a32 mov [fs:esi + 0x24], eax
    a32 mov dword [fs:esi + 0x28], NVME_ADMIN_SQ_ADDR
    a32 mov dword [fs:esi + 0x2C], 0x00000000
    a32 mov dword [fs:esi + 0x30], NVME_ADMIN_CQ_ADDR
    a32 mov dword [fs:esi + 0x34], 0x00000000

    ; Enable controller: CC.IOCQES=4 (16 B), CC.IOSQES=6 (64 B), CC.EN=1
    a32 mov dword [fs:esi + 0x14], 0x00460001

    mov     ecx, 0x001FFFFF
.wait_ready:
    a32 mov eax, [fs:esi + 0x1C]
    test    al, 0x01
    jnz     .controller_enabled
    dec     ecx
    jnz     .wait_ready
    jmp     .act_fail

.controller_enabled:
    ; Create IO CQ (opcode 0x05, QID=1, QSIZE=15, PC=1) in Admin SQ slot 0
    mov     edi, NVME_ADMIN_SQ_ADDR
    a32 mov dword [fs:edi + 0x00], 0x00000005
    a32 mov dword [fs:edi + 0x04], 0
    a32 mov dword [fs:edi + 0x18], NVME_IO_CQ_ADDR
    movzx   eax, byte [es:SCRATCH_NVME_QSIZE]
    dec     eax
    shl     eax, 16
    or      eax, 1
    a32 mov [fs:edi + 0x28], eax
    a32 mov dword [fs:edi + 0x2C], 0x00000001

    mov     ebp, [es:SCRATCH_NVME_DSTRD]
    a32 mov dword [fs:esi + 0x1000], 1

    mov     ecx, 0x001FFFFF
.wait_admin_cq0:
    a32 mov ax, [fs:NVME_ADMIN_CQ_ADDR + 14]
    test    al, 0x01
    jnz     .admin_cq0_done
    dec     ecx
    jnz     .wait_admin_cq0
    jmp     .act_fail
.admin_cq0_done:
    test    ax, 0xFFFE
    jnz     .act_fail
    a32 mov dword [fs:esi + ebp + 0x1000], 1

    ; Create IO SQ (opcode 0x01, QID=1, CQID=1, QSIZE=15, PC=1) in Admin SQ slot 1
    mov     edi, NVME_ADMIN_SQ_ADDR + 64
    a32 mov dword [fs:edi + 0x00], 0x00010001
    a32 mov dword [fs:edi + 0x04], 0
    a32 mov dword [fs:edi + 0x18], NVME_IO_SQ_ADDR
    movzx   eax, byte [es:SCRATCH_NVME_QSIZE]
    dec     eax
    shl     eax, 16
    or      eax, 1
    a32 mov [fs:edi + 0x28], eax
    a32 mov dword [fs:edi + 0x2C], 0x00010001

    a32 mov dword [fs:esi + 0x1000], 2

    mov     ecx, 0x001FFFFF
.wait_admin_cq1:
    a32 mov ax, [fs:NVME_ADMIN_CQ_ADDR + 16 + 14]
    test    al, 0x01
    jnz     .admin_cq1_done
    dec     ecx
    jnz     .wait_admin_cq1
    jmp     .act_fail
.admin_cq1_done:
    test    ax, 0xFFFE
    jnz     .act_fail
    a32 mov dword [fs:esi + ebp + 0x1000], 2

    mov     byte [es:SCRATCH_NVME_CUR_CTRL], bh
    mov     byte [es:SCRATCH_NVME_INIT_OK], 1
    mov     byte [es:SCRATCH_NVME_SQ_TAIL], 0
    mov     byte [es:SCRATCH_NVME_CQ_HEAD], 0
    mov     byte [es:SCRATCH_NVME_CQ_PHASE], 1

.already_active:
    pop     fs
    pop     es
    popad
    clc
    ret
.act_fail:
    pop     fs
    pop     es
    popad
    stc
    ret

; Enumerate ALL discovered NVMe controllers and ALL active namespaces (Identify CNS=2)
; on each controller, registering each namespace dynamically in INT 13h (0x80..0xFF).
nvme_init:
    pushad
    push    es
    push    fs

    xor     ax, ax
    mov     es, ax
    mov     byte [es:SCRATCH_NVME_FOUND_DRV], 0

    cmp     byte [es:SCRATCH_NVME_COUNT], 0
    je      .nvme_none

    xor     ebp, ebp                        ; total registered namespaces
    xor     bh, bh
.nctrl_loop:
    cmp     bh, [es:SCRATCH_NVME_COUNT]
    jae     .nctrl_done

    call    nvme_activate_ctrl
    jc      .nctrl_next

    call    enable_unreal_mode
    mov     esi, [es:SCRATCH_NVME_BAR0]
    mov     edx, [es:SCRATCH_NVME_DSTRD]

    ; Clear temporary 4 KiB NVMe Identify page (0x98000..0x98FFF)
    push    di
    mov     ax, NVME_ID_PAGE_ADDR / 16
    mov     es, ax
    xor     di, di
    xor     eax, eax
    mov     cx, 1024
    cld
    rep     stosd
    pop     di
    xor     ax, ax
    mov     es, ax

    ; Issue Admin Identify Active Namespace ID List (opcode 0x06, CNS=2, NSID=0) in SQ slot 2
    mov     edi, NVME_ADMIN_SQ_ADDR + 128
    a32 mov dword [fs:edi + 0x00], 0x00020006
    a32 mov dword [fs:edi + 0x04], 0x00000000
    a32 mov dword [fs:edi + 0x08], 0
    a32 mov dword [fs:edi + 0x0C], 0
    a32 mov dword [fs:edi + 0x10], 0
    a32 mov dword [fs:edi + 0x14], 0
    a32 mov dword [fs:edi + 0x18], NVME_ID_PAGE_ADDR
    a32 mov dword [fs:edi + 0x1C], 0
    a32 mov dword [fs:edi + 0x20], 0
    a32 mov dword [fs:edi + 0x24], 0
    a32 mov dword [fs:edi + 0x28], 0x00000002 ; CNS = 2 (Active Namespace ID List)
    a32 mov dword [fs:edi + 0x2C], 0

    a32 mov dword [fs:esi + 0x1000], 3      ; Admin SQ0 tail doorbell = 3

    mov     ecx, 0x001FFFFF
.wait_cns2:
    a32 mov ax, [fs:NVME_ADMIN_CQ_ADDR + 32 + 14]
    test    al, 0x01
    jnz     .cns2_done
    dec     ecx
    jnz     .wait_cns2
    jmp     .cns2_fallback_ns1

.cns2_done:
    a32 mov dword [fs:esi + edx + 0x1000], 3
    test    ax, 0xFFFE
    jnz     .cns2_fallback_ns1

    ; Walk up to 1024 uint32 NSIDs until 0
    movzx   eax, byte [es:SCRATCH_DRV_COUNT]
    push    eax                             ; [sp] = first drive slot for this controller
    xor     edi, edi                        ; byte offset in NVME_ID_PAGE_ADDR
    xor     bl, bl                          ; namespaces registered on this controller
.ns_loop:
    cmp     edi, 4096
    jae     .ns_chk_empty
    a32 mov ecx, [fs:NVME_ID_PAGE_ADDR + edi]
    test    ecx, ecx
    jz      .ns_chk_empty

    mov     al, DRV_TYPE_NVME
    mov     ah, 0
    ; BH already holds ctrl_idx, ECX holds full 32-bit NSID
    call    register_drive_ex
    jc      .ns_done_ctrl_id
    mov     [es:SCRATCH_NVME_NSID], ecx
    inc     bl
    inc     ebp
    add     edi, 4
    jmp     .ns_loop

.ns_chk_empty:
    test    bl, bl
    jnz     .ns_done_ctrl_id
    add     sp, 4

.cns2_fallback_ns1:
    ; Fallback for minimal controllers without CNS=2: register NSID=1 and query CNS=0!
    movzx   eax, byte [es:SCRATCH_DRV_COUNT]
    push    eax
    mov     al, DRV_TYPE_NVME
    mov     ah, 0
    mov     ecx, 1
    call    register_drive_ex
    jc      .cns2_fb_full
    mov     dword [es:SCRATCH_NVME_NSID], 1
    inc     ebp
    jmp     .ns_done_ctrl_id
.cns2_fb_full:
    add     sp, 4
    jmp     .ns_done_ctrl

.ns_done_ctrl_id:
    ; Query Identify Namespace (CNS=0) for each registered NSID to detect 4Kn/1K/2K sector sizes.
    pop     edi                             ; EDI = first drive slot
    push    ebp
    push    ebx
    mov     ebp, 3                          ; Admin SQ tail (slots 0..2 already used)
    mov     bh, 1                           ; Admin CQ expected phase
.id_ns_loop:
    movzx   eax, byte [es:SCRATCH_DRV_COUNT]
    cmp     edi, eax
    jae     .id_ns_done

    push    es
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     ecx, edi
    shl     ecx, 2
    mov     eax, [es:EBDA_DRV_ARG_OFF + ecx] ; ECX = NSID
    pop     es

    push    edi
    mov     edi, ebp
    shl     edi, 6
    add     edi, NVME_ADMIN_SQ_ADDR
    a32 mov dword [fs:edi + 0x00], 0x00000006 | (3 << 16) ; Identify (0x06), CID=3 (reused)
    a32 mov dword [fs:edi + 0x04], eax      ; NSID
    a32 mov dword [fs:edi + 0x08], 0
    a32 mov dword [fs:edi + 0x0C], 0
    a32 mov dword [fs:edi + 0x10], 0
    a32 mov dword [fs:edi + 0x14], 0
    a32 mov dword [fs:edi + 0x18], NVME_ID_PAGE_ADDR
    a32 mov dword [fs:edi + 0x1C], 0
    a32 mov dword [fs:edi + 0x20], 0
    a32 mov dword [fs:edi + 0x24], 0
    a32 mov dword [fs:edi + 0x28], 0x00000000 ; CNS = 0 (Namespace)
    a32 mov dword [fs:edi + 0x2C], 0

    mov     eax, ebp
    inc     eax
    movzx   ecx, byte [es:SCRATCH_NVME_QSIZE]
    cmp     eax, ecx
    jb      .id_sq_wrap_ok
    xor     eax, eax
.id_sq_wrap_ok:
    a32 mov dword [fs:esi + 0x1000], eax    ; ring Admin SQ0 tail DB

    push    eax
    mov     edi, ebp
    shl     edi, 4
    add     edi, NVME_ADMIN_CQ_ADDR
    mov     ecx, 0x001FFFFF
.wait_id_ns:
    a32 mov ax, [fs:edi + 14]
    mov     dl, al
    and     dl, 0x01
    cmp     dl, bh
    je      .id_ns_got
    dec     ecx
    jnz     .wait_id_ns
    pop     eax
    pop     edi
    jmp     .id_ns_done                     ; timed out; leave remaining drives at default 512 B

.id_ns_got:
    pop     ebp                             ; next Admin SQ/CQ index (0..15)
    push    eax                             ; save CQ status word
    mov     eax, [es:SCRATCH_NVME_DSTRD]
    a32 mov dword [fs:esi + eax + 0x1000], ebp ; ring Admin CQ0 head DB
    test    ebp, ebp
    jnz     .id_ns_phase_ok
    xor     bh, 1
.id_ns_phase_ok:
    pop     eax
    pop     edi
    test    ax, 0xFFFE
    jnz     .id_ns_next

    a32 movzx eax, byte [fs:NVME_ID_PAGE_ADDR + 26] ; FLBAS
    and     eax, 0x0F
    a32 mov eax, [fs:NVME_ID_PAGE_ADDR + 128 + eax * 4] ; LBAF[FLBAS]
    shr     eax, 16
    and     eax, 0xFF                       ; LBADS (power of 2 sector size)
    cmp     al, 9
    jb      .id_ns_next
    cmp     al, 12
    ja      .id_ns_next
    mov     cl, al
    mov     eax, 1
    shl     eax, cl                         ; 512, 1024, 2048, or 4096

    push    es
    push    ebx
    mov     bx, EBDA_RSVD_SEG
    mov     es, bx
    mov     ebx, edi
    shl     ebx, 3
    mov     word [es:EBDA_DRV_STATE_OFF + ebx], ax
    pop     ebx
    pop     es

.id_ns_next:
    inc     edi
    jmp     .id_ns_loop

.id_ns_done:
    pop     ebx
    pop     ebp

.ns_done_ctrl:
.nctrl_next:
    inc     bh
    jmp     .nctrl_loop

.nctrl_done:
    test    ebp, ebp
    jz      .nvme_none
    mov     byte [es:SCRATCH_NVME_FOUND_DRV], 1
    pop     fs
    pop     es
    popad
    clc
    ret

.nvme_none:
    pop     fs
    pop     es
    popad
    stc
    ret

; Read sectors using NVMe IO SQ 1 (opcode 0x02).
; Inputs: EBX=LBA32, CX=count, ES:DI=dst buffer, SCRATCH_NVME_CUR_CTRL=target?
;   Caller sets desired ctrl in DL and NSID in SCRATCH_NVME_NSID (from int13.asm).
nvme_read_sectors:
    test    cx, cx
    jnz     .nvme_cnt_ok
    clc
    ret
.nvme_cnt_ok:
    pushad
    push    ds
    push    es
    push    fs

    mov     ax, es
    movzx   eax, ax
    shl     eax, 4
    push    dx                              ; preserve DL = target ctrl_idx
    movzx   edx, di
    add     eax, edx
    mov     ebp, eax                        ; physical PRP1
    pop     dx

    xor     ax, ax
    mov     ds, ax

    ; Lazily activate target controller passed in DL by int13.asm (preserve EBX=LBA32!)
    push    ebx
    mov     bh, dl
    call    nvme_activate_ctrl
    pop     ebx
    jc      .read_error

    call    enable_unreal_mode
    mov     esi, [ds:SCRATCH_NVME_BAR0]
    test    esi, esi
    jz      .read_error

    ; Use bounce-sliced 512 B reads for non-512 B logical sectors (e.g., 4Kn / 1K / 2K).
    mov     ax, [ds:SCRATCH_NVME_SEC_SIZE]
    cmp     ax, 1024
    je      .non512_loop
    cmp     ax, 2048
    je      .non512_loop
    cmp     ax, 4096
    je      .non512_loop

    ; Bounce dword-unaligned destination buffers (NVMe PRP1 bits [1:0] are reserved = 0)
    test    ebp, 3
    jz      .sector_loop
    mov     eax, 1
    push    eax
    push    cx
    push    ebx
    movzx   edx, byte [ds:SCRATCH_NVME_SQ_TAIL]
    mov     edi, edx
    shl     edi, 6
    add     edi, NVME_IO_SQ_ADDR
    a32 mov dword [fs:edi + 0x00], 0x00000002
    mov     eax, [ds:SCRATCH_NVME_NSID]
    a32 mov dword [fs:edi + 0x04], eax
    a32 mov dword [fs:edi + 0x08], 0
    a32 mov dword [fs:edi + 0x0C], 0
    a32 mov dword [fs:edi + 0x10], 0
    a32 mov dword [fs:edi + 0x14], 0
    a32 mov dword [fs:edi + 0x18], IO_SECTOR_BOUNCE_ADDR
    a32 mov dword [fs:edi + 0x1C], 0
    a32 mov dword [fs:edi + 0x20], 0
    a32 mov dword [fs:edi + 0x24], 0
    mov     ebx, [esp]
    a32 mov dword [fs:edi + 0x28], ebx
    a32 mov dword [fs:edi + 0x2C], 0
    a32 mov dword [fs:edi + 0x30], 0
    a32 mov dword [fs:edi + 0x34], 0
    a32 mov dword [fs:edi + 0x38], 0
    a32 mov dword [fs:edi + 0x3C], 0
    inc     edx
    movzx   eax, byte [ds:SCRATCH_NVME_QSIZE]
    cmp     edx, eax
    jb      .nv_ub_ok
    xor     edx, edx
.nv_ub_ok:
    mov     [ds:SCRATCH_NVME_SQ_TAIL], dl
    mov     eax, [ds:SCRATCH_NVME_DSTRD]
    add     eax, eax
    a32 mov dword [fs:esi + eax + 0x1000], edx
    movzx   ebx, byte [ds:SCRATCH_NVME_CQ_HEAD]
    mov     edi, ebx
    shl     edi, 4
    add     edi, NVME_IO_CQ_ADDR
    mov     bl, [ds:SCRATCH_NVME_CQ_PHASE]
    mov     ecx, 0x00FFFFFF
.nv_ub_poll:
    a32 mov ax, [fs:edi + 14]
    mov     dl, al
    and     dl, 1
    cmp     dl, bl
    je      .nv_ub_done
    pause
    dec     ecx
    jnz     .nv_ub_poll
    pop     ebx
    pop     cx
    add     sp, 4
    jmp     .read_error
.nv_ub_done:
    mov     dx, ax
    and     dx, 0xFFFE
    movzx   eax, byte [ds:SCRATCH_NVME_CQ_HEAD]
    inc     eax
    movzx   ecx, byte [ds:SCRATCH_NVME_QSIZE]
    cmp     eax, ecx
    jb      .nv_ub_hd_ok
    xor     eax, eax
    xor     byte [ds:SCRATCH_NVME_CQ_PHASE], 1
.nv_ub_hd_ok:
    mov     [ds:SCRATCH_NVME_CQ_HEAD], al
    mov     ebx, [ds:SCRATCH_NVME_DSTRD]
    lea     ebx, [ebx + ebx * 2]
    a32 mov dword [fs:esi + ebx + 0x1000], eax
    test    dx, dx
    pop     ebx
    pop     cx
    pop     eax
    jnz     .read_error
    push    cx
    mov     esi, IO_SECTOR_BOUNCE_ADDR
    mov     ecx, 512
.nv_ub_copy:
    a32 mov al, [fs:esi]
    a32 mov [fs:ebp], al
    inc     esi
    inc     ebp
    dec     ecx
    jnz     .nv_ub_copy
    pop     cx
    mov     esi, [ds:SCRATCH_NVME_BAR0]
    inc     ebx
    dec     cx
    jnz     .sector_loop
    pop     fs
    pop     es
    pop     ds
    popad
    clc
    ret

    ; Batch up to 8 sectors (4 KiB) per command using PRP1+PRP2 (512 B sectors).
.sector_loop:
    movzx   eax, cx
    cmp     eax, 8
    jbe     .batch_chk_page
    mov     eax, 8
.batch_chk_page:
    push    eax
    mov     edx, ebp
    and     edx, 0x0FFF
    mov     eax, 0x2000
    sub     eax, edx
    shr     eax, 9
    pop     edx
    cmp     eax, edx
    jb      .batch_ok
    mov     eax, edx
.batch_ok:
    test    eax, eax
    jnz     .batch_nz
    mov     eax, 1
.batch_nz:
    push    eax                             ; [sp] = batch sector count
    push    cx
    push    ebx

    movzx   edx, byte [ds:SCRATCH_NVME_SQ_TAIL]
    mov     edi, edx
    shl     edi, 6
    add     edi, NVME_IO_SQ_ADDR

    a32 mov dword [fs:edi + 0x00], 0x00000002 ; Read (0x02)
    mov     eax, [ds:SCRATCH_NVME_NSID]
    a32 mov dword [fs:edi + 0x04], eax
    a32 mov dword [fs:edi + 0x08], 0
    a32 mov dword [fs:edi + 0x0C], 0
    a32 mov dword [fs:edi + 0x10], 0
    a32 mov dword [fs:edi + 0x14], 0
    a32 mov dword [fs:edi + 0x18], ebp
    a32 mov dword [fs:edi + 0x1C], 0

    mov     eax, [esp + 6]                  ; batch sectors (above saved EBX:4 + CX:2)
    shl     eax, 9
    mov     ebx, ebp
    and     ebx, 0x0FFF
    add     ebx, eax
    xor     eax, eax
    cmp     ebx, 0x1000
    jbe     .prp2_set
    mov     eax, ebp
    add     eax, 0x1000
    and     eax, 0xFFFFF000
.prp2_set:
    a32 mov dword [fs:edi + 0x20], eax
    a32 mov dword [fs:edi + 0x24], 0
    mov     ebx, [esp]
    a32 mov dword [fs:edi + 0x28], ebx
    a32 mov dword [fs:edi + 0x2C], 0
    mov     eax, [esp + 6]
    dec     eax
    a32 mov dword [fs:edi + 0x30], eax
    a32 mov dword [fs:edi + 0x34], 0
    a32 mov dword [fs:edi + 0x38], 0
    a32 mov dword [fs:edi + 0x3C], 0

    inc     edx
    movzx   eax, byte [ds:SCRATCH_NVME_QSIZE]
    cmp     edx, eax
    jb      .nv_sq_ok
    xor     edx, edx
.nv_sq_ok:
    mov     [ds:SCRATCH_NVME_SQ_TAIL], dl

    mov     eax, [ds:SCRATCH_NVME_DSTRD]
    add     eax, eax
    a32 mov dword [fs:esi + eax + 0x1000], edx

    movzx   ebx, byte [ds:SCRATCH_NVME_CQ_HEAD]
    mov     edi, ebx
    shl     edi, 4
    add     edi, NVME_IO_CQ_ADDR

    mov     bl, [ds:SCRATCH_NVME_CQ_PHASE]
    mov     ecx, 0x00FFFFFF
.poll_io_cq:
    a32 mov ax, [fs:edi + 14]
    mov     dl, al
    and     dl, 0x01
    cmp     dl, bl
    je      .cq_completed
    pause
    dec     ecx
    jnz     .poll_io_cq
    pop     ebx
    pop     cx
    add     sp, 4
    jmp     .read_error

.cq_completed:
    mov     dx, ax
    and     dx, 0xFFFE

    movzx   eax, byte [ds:SCRATCH_NVME_CQ_HEAD]
    inc     eax
    movzx   ecx, byte [ds:SCRATCH_NVME_QSIZE]
    cmp     eax, ecx
    jb      .cq_head_ok
    xor     eax, eax
    xor     byte [ds:SCRATCH_NVME_CQ_PHASE], 1
.cq_head_ok:
    mov     [ds:SCRATCH_NVME_CQ_HEAD], al

    push    ebx
    mov     ebx, [ds:SCRATCH_NVME_DSTRD]
    lea     ebx, [ebx + ebx * 2]
    a32 mov dword [fs:esi + ebx + 0x1000], eax
    pop     ebx

    test    dx, dx
    pop     ebx
    pop     cx
    pop     eax
    jnz     .read_error

    add     ebx, eax
    shl     eax, 9
    add     ebp, eax
    shr     eax, 9
    sub     cx, ax
    jnz     .sector_loop

    pop     fs
    pop     es
    pop     ds
    popad
    clc
    ret

.non512_loop:
    ; AX = logical sector size (1024, 2048, or 4096). Read 1 physical block into
    ; NVME_4K_BOUNCE_ADDR (4 KiB aligned) and copy the selected 512 B slice to EBP.
    push    cx
    push    ebx

    movzx   eax, word [ds:SCRATCH_NVME_SEC_SIZE]
    shr     eax, 9                          ; slices per physical block: 2, 4, or 8
    dec     eax                             ; slice mask: 1, 3, or 7
    mov     ecx, ebx
    and     ecx, eax                        ; slice index (0..ratio-1)
    push    ecx                             ; [sp] = slice_idx

    mov     cl, 1                           ; 1024 B -> >>1
    cmp     eax, 1
    je      .n512_shift_ok
    mov     cl, 2                           ; 2048 B -> >>2
    cmp     eax, 3
    je      .n512_shift_ok
    mov     cl, 3                           ; 4096 B -> >>3
.n512_shift_ok:
    shr     ebx, cl                         ; EBX = physical block LBA

    movzx   edx, byte [ds:SCRATCH_NVME_SQ_TAIL]
    mov     edi, edx
    shl     edi, 6
    add     edi, NVME_IO_SQ_ADDR

    a32 mov dword [fs:edi + 0x00], 0x00000002 ; Read (0x02)
    mov     eax, [ds:SCRATCH_NVME_NSID]
    a32 mov dword [fs:edi + 0x04], eax
    a32 mov dword [fs:edi + 0x08], 0
    a32 mov dword [fs:edi + 0x0C], 0
    a32 mov dword [fs:edi + 0x10], 0
    a32 mov dword [fs:edi + 0x14], 0
    a32 mov dword [fs:edi + 0x18], NVME_4K_BOUNCE_ADDR
    a32 mov dword [fs:edi + 0x1C], 0
    a32 mov dword [fs:edi + 0x20], 0        ; PRP2 = 0 (<=4 KiB, 4 KiB aligned)
    a32 mov dword [fs:edi + 0x24], 0
    a32 mov dword [fs:edi + 0x28], ebx
    a32 mov dword [fs:edi + 0x2C], 0
    a32 mov dword [fs:edi + 0x30], 0        ; NLB = 0 (1 physical block)
    a32 mov dword [fs:edi + 0x34], 0
    a32 mov dword [fs:edi + 0x38], 0
    a32 mov dword [fs:edi + 0x3C], 0

    inc     edx
    movzx   eax, byte [ds:SCRATCH_NVME_QSIZE]
    cmp     edx, eax
    jb      .n512_sq_ok
    xor     edx, edx
.n512_sq_ok:
    mov     [ds:SCRATCH_NVME_SQ_TAIL], dl

    mov     eax, [ds:SCRATCH_NVME_DSTRD]
    add     eax, eax
    a32 mov dword [fs:esi + eax + 0x1000], edx

    movzx   ebx, byte [ds:SCRATCH_NVME_CQ_HEAD]
    mov     edi, ebx
    shl     edi, 4
    add     edi, NVME_IO_CQ_ADDR

    mov     bl, [ds:SCRATCH_NVME_CQ_PHASE]
    mov     ecx, 0x00FFFFFF
.n512_poll_cq:
    a32 mov ax, [fs:edi + 14]
    mov     dl, al
    and     dl, 0x01
    cmp     dl, bl
    je      .n512_cq_done
    pause
    dec     ecx
    jnz     .n512_poll_cq
    add     sp, 4
    pop     ebx
    pop     cx
    jmp     .read_error

.n512_cq_done:
    mov     dx, ax
    and     dx, 0xFFFE

    movzx   eax, byte [ds:SCRATCH_NVME_CQ_HEAD]
    inc     eax
    movzx   ecx, byte [ds:SCRATCH_NVME_QSIZE]
    cmp     eax, ecx
    jb      .n512_head_ok
    xor     eax, eax
    xor     byte [ds:SCRATCH_NVME_CQ_PHASE], 1
.n512_head_ok:
    mov     [ds:SCRATCH_NVME_CQ_HEAD], al

    push    ebx
    mov     ebx, [ds:SCRATCH_NVME_DSTRD]
    lea     ebx, [ebx + ebx * 2]
    a32 mov dword [fs:esi + ebx + 0x1000], eax
    pop     ebx

    test    dx, dx
    pop     eax                             ; EAX = slice_idx
    pop     ebx
    pop     cx
    jnz     .read_error

    shl     eax, 9
    add     eax, NVME_4K_BOUNCE_ADDR
    push    cx
    mov     ecx, 128                        ; copy 512 B (128 dwords)
.n512_copy:
    a32 mov edx, [fs:eax]
    a32 mov [fs:ebp], edx
    add     eax, 4
    add     ebp, 4
    dec     ecx
    jnz     .n512_copy
    pop     cx

    inc     ebx
    dec     cx
    jnz     .non512_loop

    pop     fs
    pop     es
    pop     ds
    popad
    clc
    ret

.read_error:
    mov     byte [ds:SCRATCH_NVME_INIT_OK], 0
    pop     fs
    pop     es
    pop     ds
    popad
    stc
    ret
