; VirtIO-Blk PCI boot driver (16-bit Real Mode + Unreal FS flat 4 GiB).
; Supports both VirtIO 1.0 modern (1AF4:1042 / transitional 1AF4:1001 with PCI caps)
; and legacy I/O BAR0 (1AF4:1001), plus 512/1024/2048/4096-byte logical sectors.

BITS 16

; EBDA_VBLK_STATE_OFF (32 B @ 0x93FC4) layout:
VBLK_ST_RING_PA   equ EBDA_VBLK_STATE_OFF + 0   ; dword: E820-carved contiguous queue+data base
VBLK_ST_RING_SZ   equ EBDA_VBLK_STATE_OFF + 4   ; dword: allocated bytes
VBLK_ST_ACT_PCI   equ EBDA_VBLK_STATE_OFF + 8   ; dword: active pci_addr (0xFFFFFFFF = none)
VBLK_ST_MODERN    equ EBDA_VBLK_STATE_OFF + 12  ; byte:  1 = modern MMIO, 0 = legacy I/O
VBLK_ST_RSVD      equ EBDA_VBLK_STATE_OFF + 13  ; byte
VBLK_ST_QSZ       equ EBDA_VBLK_STATE_OFF + 14  ; word:  active queue size (power of 2, >= 4)
VBLK_ST_LAST_USED equ EBDA_VBLK_STATE_OFF + 16  ; word
VBLK_ST_AVAIL_IDX equ EBDA_VBLK_STATE_OFF + 18  ; word
VBLK_ST_BASE      equ EBDA_VBLK_STATE_OFF + 20  ; dword: common_cfg MMIO (modern) or io_base (legacy)
VBLK_ST_NOTIFY    equ EBDA_VBLK_STATE_OFF + 24  ; dword: queue 0 notify MMIO ptr (modern)
VBLK_ST_USED_OFF  equ EBDA_VBLK_STATE_OFF + 28  ; dword: offset of used ring inside ring_pa

; Ensure VBLK_ST_RING_PA holds at least EAX bytes (page-aligned), carving from E820 low RAM if needed.
; Returns CF=0, EAX=ring_pa. Zeroes the allocated buffer.
vblk_ensure_buf:
    push    ebx
    push    ecx
    push    edx
    push    esi
    push    edi
    push    es

    add     eax, 4095
    and     eax, 0xFFFFF000
    mov     ecx, eax                        ; ECX = required bytes

    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     eax, [es:VBLK_ST_RING_PA]
    test    eax, eax
    jz      .veb_carve
    cmp     [es:VBLK_ST_RING_SZ], ecx
    jae     .veb_zero

.veb_carve:
    push    ecx
    xor     bx, bx
    mov     es, bx
    movzx   esi, word [es:SCRATCH_E820_COUNT]
    cmp     esi, EBDA_E820_MAX_ENTRIES
    jae     .veb_fail_pop

    mov     bx, EBDA_RSVD_SEG
    mov     es, bx
    mov     edi, EBDA_E820_OFF
    xor     ebx, ebx
.veb_scan:
    cmp     ebx, esi
    jae     .veb_fail_pop
    cmp     dword [es:edi + 16], 1          ; usable
    jne     .veb_next
    cmp     dword [es:edi + 4], 0           ; < 4 GiB
    jne     .veb_next
    cmp     dword [es:edi + 0], 0x00100000  ; extended low RAM
    jne     .veb_next
    cmp     dword [es:edi + 12], 0
    jne     .veb_next
    mov     edx, [es:edi + 8]
    mov     eax, ecx
    add     eax, 0x00400000                 ; keep >= 4 MiB usable RAM
    cmp     edx, eax
    jb      .veb_fail_pop
    sub     edx, ecx
    and     edx, 0xFFFFF000
    mov     [es:edi + 8], edx
    add     edx, 0x00100000                 ; EDX = carved phys base

    push    esi
    push    edi
    push    edx
    push    ecx
    mov     ecx, esi
    sub     ecx, ebx
    dec     ecx
    jz      .veb_shifted
    imul    esi, esi, 20
    add     esi, EBDA_E820_OFF
.veb_shift_loop:
    push    ecx
    mov     ecx, 5
.veb_shift_dw:
    sub     esi, 4
    mov     eax, [es:esi]
    mov     [es:esi + 20], eax
    loop    .veb_shift_dw
    pop     ecx
    loop    .veb_shift_loop
.veb_shifted:
    pop     ecx
    pop     edx
    pop     edi
    pop     esi
    add     edi, 20
    mov     dword [es:edi + 0], edx
    mov     dword [es:edi + 4], 0
    mov     dword [es:edi + 8], ecx
    mov     dword [es:edi + 12], 0
    mov     dword [es:edi + 16], 2          ; Reserved
    mov     [es:VBLK_ST_RING_PA], edx
    mov     [es:VBLK_ST_RING_SZ], ecx
    xor     bx, bx
    mov     es, bx
    inc     word [es:SCRATCH_E820_COUNT]
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    pop     ecx
    mov     eax, edx
    jmp     .veb_zero
.veb_next:
    add     edi, 20
    inc     ebx
    jmp     .veb_scan
.veb_fail_pop:
    add     sp, 4
    pop     es
    pop     edi
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    stc
    ret

.veb_zero:
    push    eax
    mov     edi, eax
    shr     ecx, 2
.veb_zloop:
    a32 mov dword [fs:edi], 0
    add     edi, 4
    dec     ecx
    jnz     .veb_zloop
    pop     eax
    pop     es
    pop     edi
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    clc
    ret

; Read 32-bit BAR index AL on PCI base ESI into EAX (returns CF=1 if I/O or >= 4 GiB or 0).
vblk_read_mmio_bar:
    push    ebx
    push    edx
    movzx   ebx, al
    cmp     bl, 6
    jae     .vmb_bad
    shl     bl, 2
    add     bl, 0x10
    mov     eax, esi
    or      eax, ebx
    call    pci_read_dword
    test    al, 0x01                        ; reject I/O BAR
    jnz     .vmb_bad
    mov     edx, eax
    and     al, 0x06
    cmp     al, 0x04                        ; 64-bit BAR: require high dword == 0
    jne     .vmb_ok
    cmp     bl, 0x24
    jae     .vmb_bad
    mov     eax, esi
    or      eax, ebx
    add     eax, 4
    call    pci_read_dword
    test    eax, eax
    jnz     .vmb_bad
.vmb_ok:
    and     edx, 0xFFFFFFF0
    test    edx, edx
    jz      .vmb_bad
    mov     eax, edx
    pop     edx
    pop     ebx
    clc
    ret
.vmb_bad:
    pop     edx
    pop     ebx
    stc
    ret

; Compute ring layout for queue size AX (power of 2, >= 4):
; Returns EDX = used_off, EAX = total_bytes (used_off + ALIGN_UP(6+8*qsz,4096) + 8192 for hdr+sts+4K bounce).
vblk_calc_layout:
    push    ebx
    movzx   eax, ax
    mov     ebx, eax
    shl     ebx, 4                          ; desc = qsz * 16
    shl     eax, 1                          ; avail ring = qsz * 2
    add     eax, ebx
    add     eax, 6 + 4095
    and     eax, 0xFFFFF000
    mov     edx, eax                        ; EDX = used_off
    movzx   eax, word [es:VBLK_ST_QSZ]
    shl     eax, 3                          ; used ring = qsz * 8
    add     eax, 6 + 4095
    and     eax, 0xFFFFF000
    add     eax, edx
    add     eax, 0x2000                     ; data page (hdr/sts) + 4 KiB bounce page
    pop     ebx
    ret

; Initialize virtio-blk-pci device at PCI base ESI (bus<<16 | devfn<<8).
; Returns CF=0, EAX=logical block size (512/1024/2048/4096). Sets VBLK_ST_* active state.
vblk_setup_ctrl:
    push    ebx
    push    ecx
    push    edx
    push    edi
    push    ebp
    push    es
    push    fs

    call    enable_unreal_mode
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     dword [es:EBDA_VMMIO_STATE_OFF], 0

    ; Enable I/O, Memory, and Bus Mastering (bits 0..2)
    mov     eax, esi
    or      eax, 0x04
    call    pci_read_dword
    or      eax, 0x0007
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x04
    call    pci_write_dword

    ; Probe VirtIO 1.0 modern PCI capabilities (COMMON=1, NOTIFY=2, DEVICE=4)
    ; Temp stack slots: [bp-4]=common, [bp-8]=notify_base, [bp-12]=notify_mult, [bp-16]=dev_cfg
    xor     eax, eax
    push    eax                             ; common
    push    eax                             ; notify_base
    push    eax                             ; notify_mult
    push    eax                             ; dev_cfg
    mov     bp, sp

    mov     eax, esi
    or      eax, 0x04
    call    pci_read_dword
    test    eax, 0x00100000                 ; Status bit 4 (Capabilities List)
    jz      .vsc_try_legacy

    mov     eax, esi
    or      eax, 0x34
    call    pci_read_dword
    and     eax, 0xFC
    mov     cx, 64                          ; bounded walk
.vsc_cap_loop:
    test    al, al
    jz      .vsc_caps_done
    cmp     al, 0x40
    jb      .vsc_caps_done
    cmp     al, 0xEC
    ja      .vsc_caps_done
    dec     cx
    jz      .vsc_caps_done

    mov     bl, al                          ; BL = cap_off
    mov     eax, esi
    movzx   edx, bl
    or      eax, edx
    call    pci_read_dword                  ; [7:0]=id, [15:8]=next, [23:16]=len, [31:24]=cfg_type
    push    eax                             ; save cap dword0
    cmp     al, 0x09                        ; VirtIO vendor-specific cap
    jne     .vsc_cap_next
    shr     eax, 16
    cmp     al, 16
    jb      .vsc_cap_next
    mov     bh, ah                          ; BH = cfg_type

    cmp     bh, 1
    je      .vsc_cap_common
    cmp     bh, 2
    je      .vsc_cap_notify
    cmp     bh, 4
    je      .vsc_cap_device
    jmp     .vsc_cap_next

.vsc_cap_common:
    cmp     dword [ss:bp + 12], 0
    jne     .vsc_cap_next
    call    .vsc_read_cap_addr
    jc      .vsc_cap_next
    mov     [ss:bp + 12], eax
    jmp     .vsc_cap_next

.vsc_cap_notify:
    cmp     dword [ss:bp + 8], 0
    jne     .vsc_cap_next
    cmp     al, 20
    jb      .vsc_cap_next
    cmp     bl, 0xE8
    ja      .vsc_cap_next
    call    .vsc_read_cap_addr
    jc      .vsc_cap_next
    mov     [ss:bp + 8], eax
    mov     eax, esi
    movzx   edx, bl
    add     edx, 16
    or      eax, edx
    call    pci_read_dword
    mov     [ss:bp + 4], eax                ; notify_off_multiplier
    jmp     .vsc_cap_next

.vsc_cap_device:
    cmp     dword [ss:bp + 0], 0
    jne     .vsc_cap_next
    call    .vsc_read_cap_addr
    jc      .vsc_cap_next
    mov     [ss:bp + 0], eax

.vsc_cap_next:
    pop     eax
    mov     al, ah
    and     al, 0xFC
    jmp     .vsc_cap_loop

.vsc_read_cap_addr:
    push    ebx
    push    edx
    mov     eax, esi
    movzx   edx, bl
    add     edx, 4
    or      eax, edx
    call    pci_read_dword                  ; AL = bar_idx
    call    vblk_read_mmio_bar
    jc      .vrca_bad
    mov     edx, eax                        ; EDX = bar_base
    mov     eax, esi
    movzx   ebx, bl
    add     ebx, 8
    or      eax, ebx
    call    pci_read_dword                  ; EAX = offset inside BAR
    add     eax, edx
    pop     edx
    pop     ebx
    clc
    ret
.vrca_bad:
    pop     edx
    pop     ebx
    stc
    ret

.vsc_caps_done:
    mov     edi, [ss:bp + 12]               ; EDI = common
    test    edi, edi
    jz      .vsc_try_legacy
    cmp     dword [ss:bp + 8], 0
    je      .vsc_try_legacy
    cmp     dword [ss:bp + 0], 0
    je      .vsc_try_legacy

    ; --- Modern VirtIO 1.0 initialization ---
    a32 mov byte [fs:edi + 0x14], 0         ; reset
.vsc_m_rst:
    a32 mov al, [fs:edi + 0x14]
    cmp     al, 0xFF
    je      .vsc_fail
    test    al, al
    jnz     .vsc_m_rst

    a32 mov byte [fs:edi + 0x14], 0x03      ; ACK | DRIVER
    a32 mov dword [fs:edi + 0x00], 0
    a32 mov eax, [fs:edi + 0x04]            ; device_feature[31:0]
    and     eax, (1 << 6)                   ; VIRTIO_BLK_F_BLK_SIZE
    mov     ebx, eax                        ; remember negotiated BLK_SIZE bit
    a32 mov dword [fs:edi + 0x08], 0
    a32 mov [fs:edi + 0x0C], eax

    a32 mov dword [fs:edi + 0x00], 1
    a32 mov eax, [fs:edi + 0x04]            ; device_feature[63:32]
    test    al, 1                           ; require VIRTIO_F_VERSION_1
    jz      .vsc_fail
    a32 mov dword [fs:edi + 0x08], 1
    a32 mov dword [fs:edi + 0x0C], 1

    a32 mov byte [fs:edi + 0x14], 0x0B      ; ACK | DRIVER | FEATURES_OK
    a32 mov al, [fs:edi + 0x14]
    test    al, 0x08
    jz      .vsc_fail

    ; Logical block size (512 default, or dev_cfg + 0x14 if F_BLK_SIZE negotiated)
    mov     ecx, 512
    test    ebx, ebx
    jz      .vsc_m_bs_ok
    mov     edx, [ss:bp + 0]                ; dev_cfg
    a32 mov eax, [fs:edx + 0x14]
    call    usb_validate_blk_size
    jc      .vsc_fail
    mov     ecx, eax
.vsc_m_bs_ok:
    push    ecx                             ; save blk_size

    ; Select queue 0 and negotiate queue_size <= 16
    a32 mov word [fs:edi + 0x16], 0
    a32 movzx eax, word [fs:edi + 0x18]
    cmp     ax, 4
    jb      .vsc_fail_bs
    cmp     ax, 16
    jbe     .vsc_m_qsz_ok
    mov     ax, 16
.vsc_m_qsz_ok:
    mov     dx, ax
    dec     dx
    test    ax, dx
    jnz     .vsc_fail_bs                    ; must be power of 2
    a32 mov [fs:edi + 0x18], ax
    mov     [es:VBLK_ST_QSZ], ax

    a32 movzx ebx, word [fs:edi + 0x1E]     ; queue_notify_off
    imul    ebx, [ss:bp + 4]                ; * notify_off_multiplier
    add     ebx, [ss:bp + 8]                ; + notify_base
    mov     [es:VBLK_ST_NOTIFY], ebx

    call    vblk_calc_layout                ; EDX = used_off, EAX = total_bytes
    mov     [es:VBLK_ST_USED_OFF], edx
    call    vblk_ensure_buf                 ; EAX = ring_pa
    jc      .vsc_fail_bs
    mov     ebx, eax                        ; EBX = desc_pa

    a32 mov [fs:edi + 0x20], ebx            ; queue_desc lo
    a32 mov dword [fs:edi + 0x24], 0
    movzx   eax, word [es:VBLK_ST_QSZ]
    shl     eax, 4
    add     eax, ebx                        ; avail_pa = desc_pa + qsz*16
    a32 mov [fs:edi + 0x28], eax            ; queue_driver lo
    a32 mov dword [fs:edi + 0x2C], 0
    mov     eax, ebx
    add     eax, edx                        ; used_pa = desc_pa + used_off
    a32 mov [fs:edi + 0x30], eax            ; queue_device lo
    a32 mov dword [fs:edi + 0x34], 0
    a32 mov word [fs:edi + 0x1C], 1         ; queue_enable = 1
    a32 mov byte [fs:edi + 0x14], 0x0F      ; ACK | DRIVER | FEATURES_OK | DRIVER_OK

    mov     byte [es:VBLK_ST_MODERN], 1
    mov     [es:VBLK_ST_BASE], edi
    jmp     .vsc_common_done

.vsc_try_legacy:
    ; --- Legacy VirtIO 0.9 I/O BAR0 initialization ---
    mov     eax, esi
    or      eax, 0x10
    call    pci_read_dword
    test    al, 0x01                        ; must be I/O BAR
    jz      .vsc_fail
    and     eax, 0xFFFC
    jz      .vsc_fail
    mov     dx, ax                          ; DX = io_base

    xor     al, al
    add     dx, 0x12
    out     dx, al                          ; reset
    mov     al, 0x03
    out     dx, al                          ; ACK | DRIVER
    sub     dx, 0x12

    in      eax, dx                         ; device_features
    and     eax, (1 << 6)                   ; F_BLK_SIZE
    mov     ebx, eax
    add     dx, 0x04
    out     dx, eax                         ; guest_features
    sub     dx, 0x04

    mov     ecx, 512
    test    ebx, ebx
    jz      .vsc_l_bs_ok
    add     dx, 0x28
    in      eax, dx
    sub     dx, 0x28
    call    usb_validate_blk_size
    jc      .vsc_fail
    mov     ecx, eax
.vsc_l_bs_ok:
    push    ecx                             ; save blk_size

    xor     ax, ax
    add     dx, 0x0E
    out     dx, ax                          ; queue_sel = 0
    sub     dx, 0x02
    in      ax, dx                          ; queue_num (read-only)
    sub     dx, 0x0C
    cmp     ax, 4
    jb      .vsc_fail_bs
    mov     cx, ax
    dec     cx
    test    ax, cx
    jnz     .vsc_fail_bs
    mov     [es:VBLK_ST_QSZ], ax

    push    dx
    call    vblk_calc_layout                ; EDX = used_off, EAX = total_bytes
    mov     [es:VBLK_ST_USED_OFF], edx
    call    vblk_ensure_buf                 ; EAX = ring_pa
    pop     dx
    jc      .vsc_fail_bs

    shr     eax, 12                         ; PFN = ring_pa >> 12
    add     dx, 0x08
    out     dx, eax                         ; QUEUE_PFN
    add     dx, 0x0A
    mov     al, 0x07                        ; ACK | DRIVER | DRIVER_OK
    out     dx, al
    sub     dx, 0x12

    mov     byte [es:VBLK_ST_MODERN], 0
    movzx   eax, dx
    mov     [es:VBLK_ST_BASE], eax
    mov     dword [es:VBLK_ST_NOTIFY], 0

.vsc_common_done:
    pop     eax                             ; EAX = blk_size
    mov     [es:VBLK_ST_ACT_PCI], esi
    mov     word [es:VBLK_ST_LAST_USED], 0
    mov     word [es:VBLK_ST_AVAIL_IDX], 0
    add     sp, 16
    pop     fs
    pop     es
    pop     ebp
    pop     edi
    pop     edx
    pop     ecx
    pop     ebx
    clc
    ret

.vsc_fail_bs:
    add     sp, 4
.vsc_fail:
    add     sp, 16
    pop     fs
    pop     es
    pop     ebp
    pop     edi
    pop     edx
    pop     ecx
    pop     ebx
    stc
    ret

; Submit one VirtIO-Blk read request and wait for completion by hardware used->idx.
; Inputs: EAX=sector512 (lo32), EBX=dst_phys, ECX=byte_len, ES=EBDA_RSVD_SEG, FS=flat 4G.
; Returns CF=0 on success.
vblk_submit_read:
    push    eax
    push    ebx
    push    ecx
    push    edx
    push    esi
    push    edi

    mov     esi, [es:VBLK_ST_RING_PA]
    mov     edx, [es:VBLK_ST_USED_OFF]
    movzx   edi, word [es:VBLK_ST_QSZ]
    shl     edi, 3
    add     edi, 6 + 4095
    and     edi, 0xFFFFF000
    add     edi, edx
    add     edi, esi                        ; EDI = data_pa (hdr @ +0, status @ +0x20)

    ; Fill virtio_blk_req_hdr (type=0 IN, reserved=0, sector=EAX)
    a32 mov dword [fs:edi + 0x00], 0
    a32 mov dword [fs:edi + 0x04], 0
    a32 mov [fs:edi + 0x08], eax
    a32 mov dword [fs:edi + 0x0C], 0
    a32 mov byte  [fs:edi + 0x20], 0xFF     ; status byte

    ; desc[0]: hdr (16 B, NEXT)
    a32 mov [fs:esi + 0x00], edi
    a32 mov dword [fs:esi + 0x04], 0
    a32 mov dword [fs:esi + 0x08], 16
    a32 mov dword [fs:esi + 0x0C], 0x00010001 ; next=1 | flags=NEXT(1)

    ; desc[1]: data (ECX B, NEXT|WRITE)
    a32 mov [fs:esi + 0x10], ebx
    a32 mov dword [fs:esi + 0x14], 0
    a32 mov [fs:esi + 0x18], ecx
    a32 mov dword [fs:esi + 0x1C], 0x00020003 ; next=2 | flags=NEXT(1)|WRITE(2)

    ; desc[2]: status (1 B, WRITE)
    mov     eax, edi
    add     eax, 0x20
    a32 mov [fs:esi + 0x20], eax
    a32 mov dword [fs:esi + 0x24], 0
    a32 mov dword [fs:esi + 0x28], 1
    a32 mov dword [fs:esi + 0x2C], 0x00000002 ; next=0 | flags=WRITE(2)

    ; avail->ring[avail_idx & (qsz-1)] = 0; avail->idx = avail_idx + 1
    movzx   ebx, word [es:VBLK_ST_QSZ]
    mov     eax, ebx
    shl     eax, 4
    add     eax, esi                        ; EAX = avail_pa
    movzx   ecx, word [es:VBLK_ST_AVAIL_IDX]
    push    ecx
    dec     ebx
    and     ecx, ebx
    a32 mov word [fs:eax + 4 + ecx * 2], 0
    pop     ecx
    inc     cx
    mov     [es:VBLK_ST_AVAIL_IDX], cx
    a32 mov [fs:eax + 2], cx

    ; Notify queue 0
    cmp     byte [es:VBLK_ST_MODERN], 1
    jne     .vsr_kick_leg
    mov     ebx, [es:VBLK_ST_NOTIFY]
    a32 mov word [fs:ebx], 0
    jmp     .vsr_wait
.vsr_kick_leg:
    mov     dx, word [es:VBLK_ST_BASE]
    add     dx, 0x10
    xor     ax, ax
    out     dx, ax

.vsr_wait:
    mov     ebx, [es:VBLK_ST_USED_OFF]
    add     ebx, esi
    mov     cx, [es:VBLK_ST_LAST_USED]
.vsr_poll:
    a32 mov ax, [fs:ebx + 2]                ; used->idx
    cmp     ax, cx
    jne     .vsr_done
    cmp     byte [es:VBLK_ST_MODERN], 1
    jne     .vsr_chk_leg
    mov     eax, [es:VBLK_ST_BASE]
    a32 mov al, [fs:eax + 0x14]
    jmp     .vsr_chk_st
.vsr_chk_leg:
    push    dx
    mov     dx, word [es:VBLK_ST_BASE]
    add     dx, 0x12
    in      al, dx
    pop     dx
.vsr_chk_st:
    cmp     al, 0xFF
    je      .vsr_fail
    test    al, 0x40                        ; DEVICE_NEEDS_RESET
    jnz     .vsr_fail
    pause
    jmp     .vsr_poll

.vsr_done:
    mov     [es:VBLK_ST_LAST_USED], ax
    a32 mov al, [fs:edi + 0x20]
    test    al, al
    jnz     .vsr_fail
    pop     edi
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    pop     eax
    clc
    ret
.vsr_fail:
    pop     edi
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    pop     eax
    stc
    ret

; Scan all visited PCI buses for virtio-blk-pci (1AF4:1001 legacy, 1AF4:1042 modern).
; Registers each working device into INT 13h (0x80..0xFF).
vblk_init:
    pushad
    push    ds
    push    es
    push    fs

    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     dword [es:VBLK_ST_RING_PA], 0
    mov     dword [es:VBLK_ST_RING_SZ], 0
    mov     dword [es:VBLK_ST_ACT_PCI], 0xFFFFFFFF

    xor     ebp, ebp                        ; registered drive count
    xor     bx, bx                          ; BX = bus (0..255)
.vi_bus_loop:
    cmp     bx, PCI_MAX_BUS
    jae     .vi_done
    xor     ax, ax
    mov     ds, ax
    movzx   eax, bx
    bt      [ds:SCRATCH_PCI_BUS_VISITED], eax
    jnc     .vi_next_bus

    xor     cx, cx                          ; CL = slot (0..31)
.vi_dev_loop:
    cmp     cl, PCI_MAX_DEV
    jae     .vi_next_bus
    xor     ch, ch                          ; CH = fn (0..7)
.vi_fn_loop:
    cmp     ch, PCI_MAX_FN
    jae     .vi_next_dev

    movzx   eax, bx
    shl     eax, 16
    movzx   edx, cl
    shl     edx, 11
    or      eax, edx
    movzx   edx, ch
    shl     edx, 8
    or      eax, edx
    mov     esi, eax                        ; ESI = PCI base addr

    call    pci_read_dword
    cmp     ax, 0xFFFF
    je      .vi_fn_skip
    cmp     ax, 0x1AF4                      ; Red Hat / VirtIO
    jne     .vi_fn_chk_mf
    shr     eax, 16
    cmp     ax, 0x1001                      ; legacy/transitional virtio-blk-pci
    je      .vi_found
    cmp     ax, 0x1042                      ; modern virtio-blk-pci
    jne     .vi_fn_chk_mf

.vi_found:
    push    bx
    push    cx
    call    vblk_setup_ctrl                 ; EAX = logical blk_size
    jc      .vi_setup_fail
    mov     edi, eax                        ; save blk_size
    mov     al, DRV_TYPE_VIRTIO_BLK
    xor     ah, ah
    xor     bh, bh
    mov     ecx, esi                        ; EBDA_DRV_ARG_OFF = pci_addr
    call    register_drive_ex
    jc      .vi_reg_full
    movzx   si, dl
    sub     si, 0x80
    shl     si, 3
    add     si, EBDA_DRV_STATE_OFF
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     [es:si + 0], edi                ; store blk_size in EBDA_DRV_STATE_OFF + slot*8
    inc     ebp
.vi_setup_fail:
    pop     cx
    pop     bx
    jmp     .vi_fn_chk_mf
.vi_reg_full:
    pop     cx
    pop     bx
    jmp     .vi_done

.vi_fn_skip:
    test    ch, ch
    jz      .vi_next_dev
    jmp     .vi_next_fn
.vi_fn_chk_mf:
    test    ch, ch
    jnz     .vi_next_fn
    mov     eax, esi
    or      eax, 0x0C
    call    pci_read_dword
    test    eax, 0x00800000                 ; Header Type multi-function bit
    jz      .vi_next_dev
.vi_next_fn:
    inc     ch
    jmp     .vi_fn_loop
.vi_next_dev:
    inc     cl
    jmp     .vi_dev_loop
.vi_next_bus:
    inc     bx
    jmp     .vi_bus_loop

.vi_done:
    test    ebp, ebp
    jz      .vi_none
    pop     fs
    pop     es
    pop     ds
    popad
    clc
    ret
.vi_none:
    pop     fs
    pop     es
    pop     ds
    popad
    stc
    ret

; Read sectors from virtio-blk-pci drive.
; Inputs: EBX=LBA512, CX=count, ES:DI=dst, DH=drv_slot, ESI=pci_addr.
vblk_read_sectors:
    test    cx, cx
    jnz     .vr_cnt_ok
    xor     ah, ah
    clc
    ret
.vr_cnt_ok:
    pushad
    push    ds
    push    es
    push    fs

    call    enable_unreal_mode

    mov     ax, es
    movzx   eax, ax
    shl     eax, 4
    movzx   ebp, di
    add     eax, ebp
    mov     ebp, eax                        ; EBP = linear dst phys

    mov     ax, EBDA_RSVD_SEG
    mov     es, ax

    ; Re-init queue only if switching to a different VirtIO-Blk PCI device
    cmp     [es:VBLK_ST_ACT_PCI], esi
    je      .vr_active_ok
    call    vblk_setup_ctrl
    jc      .vr_fail
.vr_active_ok:
    movzx   si, dh
    shl     si, 3
    add     si, EBDA_DRV_STATE_OFF
    mov     edi, [es:si + 0]                ; EDI = blk_size (512/1024/2048/4096)
    test    edi, edi
    jnz     .vr_bs_ok
    mov     edi, 512
.vr_bs_ok:
    ; Compute bounce_pa = ring_pa + used_off + ALIGN_UP(6+8*qsz, 4096) + 0x1000
    mov     eax, [es:VBLK_ST_USED_OFF]
    movzx   edx, word [es:VBLK_ST_QSZ]
    shl     edx, 3
    add     edx, 6 + 4095
    and     edx, 0xFFFFF000
    add     eax, edx
    add     eax, [es:VBLK_ST_RING_PA]
    add     eax, 0x1000                     ; EAX = bounce_pa
    push    edi                             ; [sp+4] = blk_size
    push    eax                             ; [sp]   = bounce_pa

.vr_loop:
    test    cx, cx
    jz      .vr_done
    pop     eax                             ; bounce_pa
    pop     edi                             ; blk_size
    push    edi
    push    eax

    cmp     edi, 512
    ja      .vr_non512

    ; Fast 512 B path: read up to 8 sectors (4 KiB) directly into EBP
    push    cx
    mov     dx, cx
    cmp     dx, 8
    jbe     .vr_c512_ok
    mov     dx, 8
.vr_c512_ok:
    mov     eax, ebx                        ; sector512
    push    ebx
    mov     ebx, ebp                        ; dst_phys
    movzx   ecx, dx
    shl     ecx, 9                          ; byte_len
    call    vblk_submit_read
    pop     ebx
    pop     cx
    jc      .vr_fail_pop
    movzx   esi, dx
    add     ebx, esi
    shl     esi, 9
    add     ebp, esi
    sub     cx, dx
    jmp     .vr_loop

.vr_non512:
    ; Non-512 B path: read 1 native block (blk_size B) aligned to block boundary into bounce_pa
    push    cx
    push    ebx
    push    ebp
    mov     esi, eax                        ; ESI = bounce_pa
    mov     eax, edi                        ; EAX = blk_size
    push    edi
    call    usb_blk_geom                    ; CL = shift, EDI = mask
    mov     edx, ebx
    and     edx, edi                        ; EDX = slice_idx
    not     edi
    and     ebx, edi                        ; EBX = aligned 512 B sector
    pop     edi                             ; EDI = blk_size
    push    edx                             ; save slice_idx
    mov     eax, ebx                        ; sector512 (aligned!)
    mov     ebx, esi                        ; dst = bounce_pa
    mov     ecx, edi                        ; byte_len = blk_size
    call    vblk_submit_read
    pop     edx                             ; slice_idx
    pop     ebp                             ; dst phys
    pop     ebx                             ; cur 512 B LBA
    pop     cx                              ; remaining 512 B sectors
    jc      .vr_fail_pop

    mov     eax, edi
    shr     eax, 9                          ; ratio
    sub     eax, edx                        ; slices available
    movzx   edi, cx
    cmp     eax, edi
    jbe     .vr_n512_cnt_ok
    mov     eax, edi
.vr_n512_cnt_ok:
    push    ax                              ; copied slice count
    push    ebx
    shl     edx, 9
    add     esi, edx                        ; src = bounce_pa + slice * 512
    mov     edx, eax
    shl     edx, 7                          ; dwords
.vr_cp:
    a32 mov ebx, [fs:esi]
    a32 mov [fs:ebp], ebx
    add     esi, 4
    add     ebp, 4
    dec     edx
    jnz     .vr_cp
    pop     ebx
    pop     ax
    movzx   esi, ax
    add     ebx, esi
    sub     cx, si
    jmp     .vr_loop

.vr_done:
    add     sp, 8
    pop     fs
    pop     es
    pop     ds
    popad
    xor     ah, ah
    clc
    ret
.vr_fail_pop:
    add     sp, 8
.vr_fail:
    pop     fs
    pop     es
    pop     ds
    popad
    mov     ah, 0x04
    stc
    ret
