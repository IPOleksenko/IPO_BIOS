; VirtIO-MMIO block boot driver (supports legacy v1 and modern v2 transports).
; Reuses the shared E820 ring buffer helper from virtio_blk.asm and flat FS access.

BITS 16

VMMIO_BASE_SCAN   equ 0xFEB00000
VMMIO_STRIDE      equ 0x00000200
VMMIO_MAX_SLOTS   equ 32
VMMIO_MAGIC       equ 0x74726976

VMMIO_OFF_MAGIC   equ 0x000
VMMIO_OFF_VER     equ 0x004
VMMIO_OFF_DEVID   equ 0x008
VMMIO_OFF_DFEAT   equ 0x010
VMMIO_OFF_DFSEL   equ 0x014
VMMIO_OFF_GFEAT   equ 0x020
VMMIO_OFF_GFSEL   equ 0x024
VMMIO_OFF_PGSZ    equ 0x028
VMMIO_OFF_QSEL    equ 0x030
VMMIO_OFF_QMAX    equ 0x034
VMMIO_OFF_QNUM    equ 0x038
VMMIO_OFF_QALIGN  equ 0x03C
VMMIO_OFF_QPFN    equ 0x040
VMMIO_OFF_QREADY  equ 0x044
VMMIO_OFF_QNOTIFY equ 0x050
VMMIO_OFF_STATUS  equ 0x070
VMMIO_OFF_QDESC_L equ 0x080
VMMIO_OFF_QDESC_H equ 0x084
VMMIO_OFF_QDRV_L  equ 0x090
VMMIO_OFF_QDRV_H  equ 0x094
VMMIO_OFF_QDEV_L  equ 0x0A0
VMMIO_OFF_QDEV_H  equ 0x0A4
VMMIO_OFF_CONFIG  equ 0x100

VMMIO_RING_BYTES  equ 0x4000
VMMIO_USED_OFF    equ 0x1000
VMMIO_HDR_OFF     equ 0x2000
VMMIO_STAT_OFF    equ 0x2040
VMMIO_BOUNCE_OFF  equ 0x3000

; EBDA_VMMIO_STATE_OFF (20 B @ 0x93FE4..0x93FF7):
VMMIO_ST_BASE     equ EBDA_VMMIO_STATE_OFF + 0   ; dword: active MMIO base (0 = none)
VMMIO_ST_VER      equ EBDA_VMMIO_STATE_OFF + 4   ; byte:  1 = legacy, 2 = modern
VMMIO_ST_RSVD     equ EBDA_VMMIO_STATE_OFF + 5   ; byte
VMMIO_ST_QSZ      equ EBDA_VMMIO_STATE_OFF + 6   ; word:  queue size (power of 2, 4..16)
VMMIO_ST_LASTUSED equ EBDA_VMMIO_STATE_OFF + 8   ; word
VMMIO_ST_AVAILIDX equ EBDA_VMMIO_STATE_OFF + 10  ; word
VMMIO_ST_BLKSZ    equ EBDA_VMMIO_STATE_OFF + 12  ; dword: logical sector size

; Probe and initialize a VirtIO-MMIO block device at ESI.
; Returns CF=0, EAX=logical block size (512/1024/2048/4096) on success.
vmmio_setup_dev:
    push    ebx
    push    ecx
    push    edx
    push    edi
    push    es
    push    fs

    call    enable_unreal_mode
    a32 mov eax, [fs:esi + VMMIO_OFF_MAGIC]
    cmp     eax, VMMIO_MAGIC
    jne     .vms_fail
    a32 mov eax, [fs:esi + VMMIO_OFF_DEVID]
    cmp     eax, 2
    jne     .vms_fail
    a32 mov ebx, [fs:esi + VMMIO_OFF_VER]
    cmp     ebx, 1
    je      .vms_ver_ok
    cmp     ebx, 2
    jne     .vms_fail
.vms_ver_ok:
    ; Reset previously active MMIO or PCI VirtIO device before reusing the ring buffer
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     edx, [es:VMMIO_ST_BASE]
    test    edx, edx
    jz      .vms_no_old_m
    a32 mov dword [fs:edx + VMMIO_OFF_STATUS], 0
    mov     dword [es:VMMIO_ST_BASE], 0
.vms_no_old_m:
    mov     dword [es:VBLK_ST_ACT_PCI], 0xFFFFFFFF

    ; Reset target device and wait until status reads 0
    a32 mov dword [fs:esi + VMMIO_OFF_STATUS], 0
.vms_rst_wait:
    a32 mov eax, [fs:esi + VMMIO_OFF_STATUS]
    cmp     eax, 0xFFFFFFFF
    je      .vms_fail
    test    eax, eax
    jnz     .vms_rst_wait

    ; Acknowledge and claim device
    a32 mov dword [fs:esi + VMMIO_OFF_STATUS], 3

    ; Read feature word 0 and negotiate logical block size if advertised
    a32 mov dword [fs:esi + VMMIO_OFF_DFSEL], 0
    a32 mov edx, [fs:esi + VMMIO_OFF_DFEAT]
    xor     ecx, ecx
    test    edx, (1 << 6)
    jz      .vms_no_bs_feat
    or      ecx, (1 << 6)
.vms_no_bs_feat:
    a32 mov dword [fs:esi + VMMIO_OFF_GFSEL], 0
    a32 mov [fs:esi + VMMIO_OFF_GFEAT], ecx

    ; Validate and default logical block size
    mov     edi, 512
    test    ecx, (1 << 6)
    jz      .vms_bs_done
    a32 mov eax, [fs:esi + VMMIO_OFF_CONFIG + 0x14]
    cmp     eax, 512
    je      .vms_bs_set
    cmp     eax, 1024
    je      .vms_bs_set
    cmp     eax, 2048
    je      .vms_bs_set
    cmp     eax, 4096
    jne     .vms_bs_done
.vms_bs_set:
    mov     edi, eax
.vms_bs_done:
    cmp     ebx, 2
    jne     .vms_v1_prep

    ; Modern v2 requires VERSION_1 feature bit and FEATURES_OK handshake
    a32 mov dword [fs:esi + VMMIO_OFF_DFSEL], 1
    a32 mov eax, [fs:esi + VMMIO_OFF_DFEAT]
    test    eax, 1
    jz      .vms_fail_dev
    a32 mov dword [fs:esi + VMMIO_OFF_GFSEL], 1
    a32 mov dword [fs:esi + VMMIO_OFF_GFEAT], 1
    a32 mov dword [fs:esi + VMMIO_OFF_STATUS], 11
    a32 mov eax, [fs:esi + VMMIO_OFF_STATUS]
    test    eax, 8
    jz      .vms_fail_dev
    jmp     .vms_cfg_cap

.vms_v1_prep:
    a32 mov dword [fs:esi + VMMIO_OFF_PGSZ], 4096

.vms_cfg_cap:
    ; Ensure device reports non-zero capacity
    a32 mov eax, [fs:esi + VMMIO_OFF_CONFIG + 0]
    a32 mov edx, [fs:esi + VMMIO_OFF_CONFIG + 4]
    or      eax, edx
    jz      .vms_fail_dev

    ; Select queue 0 and choose power-of-2 size in [4, 16]
    a32 mov dword [fs:esi + VMMIO_OFF_QSEL], 0
    a32 mov ecx, [fs:esi + VMMIO_OFF_QMAX]
    cmp     ecx, 4
    jb      .vms_fail_dev
    cmp     ecx, 16
    jbe     .vms_q_clamp
    mov     ecx, 16
.vms_q_clamp:
    ; Round down to power of 2
    mov     eax, 16
.vms_q_pow2:
    cmp     eax, ecx
    jbe     .vms_q_ok
    shr     eax, 1
    jmp     .vms_q_pow2
.vms_q_ok:
    mov     ecx, eax                        ; ECX = qsz (4, 8, or 16)

    ; Allocate/zero shared 16 KiB ring + request + bounce buffer
    push    ebx
    push    ecx
    push    edi
    mov     eax, VMMIO_RING_BYTES
    call    vblk_ensure_buf
    pop     edi
    pop     ecx
    pop     ebx
    jc      .vms_fail_dev
    mov     edx, eax                        ; EDX = ring_pa

    a32 mov [fs:esi + VMMIO_OFF_QNUM], ecx

    ; Mark avail ring NO_INT (avail_off = qsz * 16)
    push    ebx
    mov     ebx, ecx
    shl     ebx, 4
    add     ebx, edx
    a32 mov word [fs:ebx + 0], 1
    pop     ebx

    cmp     ebx, 2
    je      .vms_v2_queue

    ; Legacy v1 queue setup via alignment + PFN
    a32 mov dword [fs:esi + VMMIO_OFF_QALIGN], 4096
    mov     eax, edx
    shr     eax, 12
    a32 mov [fs:esi + VMMIO_OFF_QPFN], eax
    a32 mov dword [fs:esi + VMMIO_OFF_STATUS], 7
    jmp     .vms_save_state

.vms_v2_queue:
    a32 mov [fs:esi + VMMIO_OFF_QDESC_L], edx
    a32 mov dword [fs:esi + VMMIO_OFF_QDESC_H], 0
    mov     eax, ecx
    shl     eax, 4
    add     eax, edx
    a32 mov [fs:esi + VMMIO_OFF_QDRV_L], eax
    a32 mov dword [fs:esi + VMMIO_OFF_QDRV_H], 0
    mov     eax, edx
    add     eax, VMMIO_USED_OFF
    a32 mov [fs:esi + VMMIO_OFF_QDEV_L], eax
    a32 mov dword [fs:esi + VMMIO_OFF_QDEV_H], 0
    a32 mov dword [fs:esi + VMMIO_OFF_QREADY], 1
    a32 mov dword [fs:esi + VMMIO_OFF_STATUS], 15

.vms_save_state:
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     [es:VMMIO_ST_BASE], esi
    mov     [es:VMMIO_ST_VER], bl
    mov     [es:VMMIO_ST_QSZ], cx
    mov     word [es:VMMIO_ST_LASTUSED], 0
    mov     word [es:VMMIO_ST_AVAILIDX], 0
    mov     [es:VMMIO_ST_BLKSZ], edi
    mov     eax, edi
    pop     fs
    pop     es
    pop     edi
    pop     edx
    pop     ecx
    pop     ebx
    clc
    ret

.vms_fail_dev:
    a32 mov dword [fs:esi + VMMIO_OFF_STATUS], 0x80
.vms_fail:
    pop     fs
    pop     es
    pop     edi
    pop     edx
    pop     ecx
    pop     ebx
    stc
    ret

; Scan MMIO transport slots and register block devices into INT 13h.
; Returns CF=0 if at least one block device was registered.
vmmio_init:
    pushad
    push    ds
    push    es
    push    fs

    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     dword [es:VMMIO_ST_BASE], 0

    xor     ebp, ebp                        ; registered count
    mov     esi, VMMIO_BASE_SCAN
    mov     cx, VMMIO_MAX_SLOTS
.vmi_loop:
    push    cx
    call    vmmio_setup_dev
    jc      .vmi_next
    mov     edi, eax                        ; EDI = blk_size
    mov     al, DRV_TYPE_VIRTIO_MMIO
    xor     ah, ah
    xor     bh, bh
    mov     ecx, esi                        ; EBDA_DRV_ARG_OFF = MMIO base
    call    register_drive_ex
    jc      .vmi_full
    movzx   bx, dl
    sub     bx, 0x80
    shl     bx, 3
    add     bx, EBDA_DRV_STATE_OFF
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     [es:bx + 0], edi
    inc     ebp
.vmi_next:
    pop     cx
    add     esi, VMMIO_STRIDE
    dec     cx
    jnz     .vmi_loop

    pop     fs
    pop     es
    pop     ds
    test    ebp, ebp
    jz      .vmi_none
    popad
    clc
    ret
.vmi_full:
    pop     cx
    pop     fs
    pop     es
    pop     ds
    test    ebp, ebp
    jz      .vmi_none
    popad
    clc
    ret
.vmi_none:
    popad
    stc
    ret

; Read CX 512-byte virtual sectors starting at LBA512=EBX into ES:DI.
; Inputs: DH=drv_slot, ESI=mmio_base. Returns CF=0 on success.
vmmio_read_sectors:
    test    cx, cx
    jnz     .vmr_start
    xor     ah, ah
    clc
    ret
.vmr_start:
    pushad
    push    ds
    push    es

    mov     ax, EBDA_RSVD_SEG
    mov     ds, ax
    ; Reinitialize if active device changed
    cmp     [ds:VMMIO_ST_BASE], esi
    je      .vmr_active
    push    ebx
    push    cx
    push    di
    call    vmmio_setup_dev
    pop     di
    pop     cx
    pop     ebx
    jc      .vmr_fail
.vmr_active:
    mov     ebp, [ds:VBLK_ST_RING_PA]
    test    ebp, ebp
    jz      .vmr_fail
    cmp     dword [ds:VMMIO_ST_BLKSZ], 0
    jne     .vmr_bs_ok
    mov     dword [ds:VMMIO_ST_BLKSZ], 512
.vmr_bs_ok:

.vmr_sec_loop:
    ; Compute aligned native base LBA512 and slice offset within bounce buffer
    push    ecx
    push    edi
    mov     ecx, [ds:VMMIO_ST_BLKSZ]
    shr     ecx, 9                          ; ratio = blk_size / 512 (1, 2, 4, or 8)
    mov     eax, ebx
    xor     edx, edx
    div     ecx                             ; EAX = native_idx, EDX = slice
    imul    eax, ecx                        ; EAX = aligned base LBA512
    push    edx                             ; save slice

    ; Fill request header at ring_pa + VMMIO_HDR_OFF
    mov     edi, ebp
    add     edi, VMMIO_HDR_OFF
    a32 mov dword [fs:edi + 0], 0           ; VIRTIO_BLK_T_IN
    a32 mov dword [fs:edi + 4], 0           ; reserved
    a32 mov [fs:edi + 8], eax               ; sector low32
    a32 mov dword [fs:edi + 12], 0          ; sector high32
    a32 mov byte [fs:ebp + VMMIO_STAT_OFF], 0xFF

    ; Build 3-descriptor chain at ring_pa + 0
    mov     eax, ebp
    add     eax, VMMIO_HDR_OFF
    a32 mov [fs:ebp + 0], eax
    a32 mov dword [fs:ebp + 4], 0
    a32 mov dword [fs:ebp + 8], 16
    a32 mov word  [fs:ebp + 12], 1          ; NEXT
    a32 mov word  [fs:ebp + 14], 1

    mov     eax, ebp
    add     eax, VMMIO_BOUNCE_OFF
    a32 mov [fs:ebp + 16], eax
    a32 mov dword [fs:ebp + 20], 0
    mov     eax, [ds:VMMIO_ST_BLKSZ]
    a32 mov [fs:ebp + 24], eax
    a32 mov word  [fs:ebp + 28], 3          ; NEXT | WRITE
    a32 mov word  [fs:ebp + 30], 2

    mov     eax, ebp
    add     eax, VMMIO_STAT_OFF
    a32 mov [fs:ebp + 32], eax
    a32 mov dword [fs:ebp + 36], 0
    a32 mov dword [fs:ebp + 40], 1
    a32 mov word  [fs:ebp + 44], 2          ; WRITE
    a32 mov word  [fs:ebp + 46], 0

    ; Submit descriptor 0 into avail ring
    movzx   ecx, word [ds:VMMIO_ST_QSZ]
    mov     eax, ecx
    shl     eax, 4
    add     eax, ebp                        ; EAX = avail_base
    movzx   edx, word [ds:VMMIO_ST_AVAILIDX]
    push    eax
    mov     eax, edx
    dec     ecx
    and     eax, ecx
    shl     eax, 1
    pop     ecx                             ; ECX = avail_base
    push    ebx
    mov     ebx, ecx
    add     ebx, 4
    add     ebx, eax
    a32 mov word [fs:ebx], 0
    pop     ebx
    inc     dx
    mov     [ds:VMMIO_ST_AVAILIDX], dx
    a32 mov [fs:ecx + 2], dx

    ; Notify queue 0
    a32 mov dword [fs:esi + VMMIO_OFF_QNOTIFY], 0

    ; Poll used ring index until updated or device reports reset/unplug
    mov     cx, [ds:VMMIO_ST_LASTUSED]
.vmr_poll:
    a32 mov ax, [fs:ebp + VMMIO_USED_OFF + 2]
    cmp     ax, cx
    jne     .vmr_done_io
    a32 mov eax, [fs:esi + VMMIO_OFF_STATUS]
    cmp     eax, 0xFFFFFFFF
    je      .vmr_io_err_pop
    test    eax, 0x40
    jnz     .vmr_io_err_pop
    pause
    jmp     .vmr_poll

.vmr_done_io:
    mov     [ds:VMMIO_ST_LASTUSED], ax
    a32 mov al, [fs:ebp + VMMIO_STAT_OFF]
    test    al, al
    jnz     .vmr_io_err_pop

    ; Copy 512 bytes from bounce_pa + slice*512 to ES:DI
    pop     eax                             ; slice
    shl     eax, 9
    add     eax, ebp
    add     eax, VMMIO_BOUNCE_OFF           ; EAX = src phys
    pop     edi                             ; dst ES:DI
    mov     cx, 512
.vmr_copy:
    a32 mov dl, [fs:eax]
    mov     [es:di], dl
    inc     eax
    inc     di
    dec     cx
    jnz     .vmr_copy

    pop     ecx
    inc     ebx
    dec     cx
    jnz     .vmr_sec_loop

    pop     es
    pop     ds
    popad
    xor     ah, ah
    clc
    ret

.vmr_io_err_pop:
    add     sp, 12                          ; drop slice, edi, ecx
.vmr_fail:
    pop     es
    pop     ds
    popad
    mov     ah, 0x04
    stc
    ret
