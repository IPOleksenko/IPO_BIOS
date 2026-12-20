; INT 13h disk services (ATA PIO, multi-controller SATA AHCI/ATAPI, NVMe, USB EHCI/xHCI BOT)

BITS 16

int13h_handler:
    sti
    cmp     ah, 0x00
    je      .fn_reset
    cmp     ah, 0x02
    je      .fn_chs_read
    cmp     ah, 0x41
    je      .fn_extensions_check
    cmp     ah, 0x42
    je      .fn_extended_read
    cmp     ah, 0x08
    je      .fn_get_drive_params

    mov     ah, 0x01                        ; invalid function
    stc
    jmp     .exit

; AH=00h: reset disk
.fn_reset:
    xor     ah, ah
    clc
    jmp     .exit

; AH=41h: extensions check (BX=0x55AA -> BX=0xAA55, AH=0x21 EDD 1.1, CX=1 DAP)
.fn_extensions_check:
    cmp     bx, 0x55AA
    jne     .ext_fail
    cmp     dl, 0x80
    jb      .ext_fail
    push    ds
    xor     ax, ax
    mov     ds, ax
    mov     al, dl
    sub     al, 0x80
    cmp     al, [ds:SCRATCH_DRV_COUNT]
    pop     ds
    jae     .ext_fail

    mov     bx, 0xAA55
    mov     ax, 0x2100                      ; EDD 1.1 supported
    mov     cx, 0x0001                      ; extended disk access subset
    clc
    jmp     .exit

.ext_fail:
    mov     ah, 0x01
    stc
    jmp     .exit

; AH=08h: get drive geometry
.fn_get_drive_params:
    cmp     dl, 0x80
    jb      .no_drives
    push    ds
    xor     ax, ax
    mov     ds, ax
    mov     al, [ds:SCRATCH_DRV_COUNT]
    mov     ah, dl
    sub     ah, 0x80
    cmp     ah, al
    pop     ds
    jae     .no_drives
    mov     dl, al
    test    dl, dl
    jz      .no_drives
    xor     ah, ah
    mov     ch, 0xFF                        ; max cyl low (1023)
    mov     cl, 0xFF                        ; 63 sectors | cyl[9:8]
    mov     dh, 15                          ; 16 heads (0..15)
    clc
    jmp     .exit
.no_drives:
    mov     ah, 0x01
    stc
    jmp     .exit

; AH=02h: CHS sector read
; Input: AL=count (1..128), CH=cyl_lo, CL=sec[5:0]|cyl_hi[7:6], DH=head, DL=drv, ES:BX=buf
.fn_chs_read:
    test    cl, 0x3F
    jz      .chs_bad_param
    test    al, al
    jz      .chs_zero_ok
    call    validate_hd_dl
    jc      .chs_bad_param

    push    bx
    push    cx
    push    dx
    push    di
    push    ax                              ; save requested AL count

    mov     di, bx
    push    ax
    movzx   eax, ch
    movzx   ebx, cl
    shr     ebx, 6
    shl     ebx, 8
    or      eax, ebx
    shl     eax, 4
    movzx   edx, dh
    add     eax, edx
    mov     edx, eax
    shl     eax, 6
    sub     eax, edx
    movzx   edx, cl
    and     edx, 0x3F
    dec     edx
    add     eax, edx
    mov     ebx, eax                        ; EBX = LBA32
    pop     ax
    movzx   cx, al                          ; CX = count
    mov     bp, sp
    mov     dl, [bp + 4]                    ; original DL in saved DX ([sp+4])

    call    dispatch_drive_read
    jc      .chs_err
    pop     ax                              ; AL = requested/read sector count
    pop     di
    pop     dx
    pop     cx
    pop     bx
    xor     ah, ah
    clc
    jmp     .exit
.chs_err:
    add     sp, 2
    pop     di
    pop     dx
    pop     cx
    pop     bx
    xor     al, al
    stc
    jmp     .exit
.chs_zero_ok:
    xor     ah, ah
    clc
    jmp     .exit
.chs_bad_param:
    xor     al, al
    mov     ah, 0x01
    stc
    jmp     .exit

; AH=42h: extended read using DAP (DL=drive, DS:SI=DAP)
.fn_extended_read:
    call    validate_hd_dl
    jc      .dap_bad_drive
    cmp     byte [ds:si], 16
    jb      .dap_bad_drive

    push    es
    push    di
    push    cx
    push    bx

    mov     cx, [ds:si + 2]
    test    cx, cx
    jz      .dap_ok
    mov     di, [ds:si + 4]
    mov     ax, [ds:si + 6]
    mov     es, ax
    mov     ebx, [ds:si + 8]                ; LBA[31:0]
    cmp     dword [ds:si + 12], 0           ; reject LBAs >= 2 TiB (upper 32 bits unsupported)
    jne     .dap_err

    call    dispatch_drive_read
    jc      .dap_err
.dap_ok:
    pop     bx
    pop     cx
    pop     di
    pop     es
    xor     ah, ah
    clc
    jmp     .exit
.dap_err:
    pop     bx
    pop     cx
    pop     di
    pop     es
    stc
    jmp     .exit
.dap_bad_drive:
    mov     ah, 0x01
    stc
    jmp     .exit

.exit:
    push    bp
    mov     bp, sp
    jc      .set_cf
    and     byte [bp + 6], 0xFE             ; clear caller CF
    pop     bp
    iret
.set_cf:
    or      byte [bp + 6], 0x01             ; set caller CF
    pop     bp
    iret

; Validate DL against discovered drive registry. Returns CF=0 if valid.
validate_hd_dl:
    cmp     dl, 0x80
    jb      .vhd_bad
    push    ds
    push    bx
    push    ax
    xor     bx, bx
    mov     ds, bx
    mov     al, dl
    sub     al, 0x80
    cmp     al, [ds:SCRATCH_DRV_COUNT]
    jae     .vhd_bad_pop
    movzx   bx, al
    mov     ax, EBDA_RSVD_SEG
    mov     ds, ax
    cmp     byte [ds:EBDA_DRV_TYPE_OFF + bx], DRV_TYPE_NONE
    je      .vhd_bad_pop
    pop     ax
    pop     bx
    pop     ds
    clc
    ret
.vhd_bad_pop:
    pop     ax
    pop     bx
    pop     ds
.vhd_bad:
    stc
    ret

; Shared read dispatcher for all storage classes.
; Inputs: DL=BIOS drive (0x80..0xFF), EBX=LBA32, CX=sector count (>0), ES:DI=dst buffer.
; Output: CF=0 on success, CF=1 with AH=error code.
dispatch_drive_read:
    push    ds
    push    es
    push    bp
    push    si
    push    di
    push    dx
    push    cx
    push    bx

    mov     ax, EBDA_RSVD_SEG
    mov     ds, ax
    movzx   bp, dl
    sub     bp, 0x80                        ; BP = drv_slot (0..127)
    mov     al, [ds:EBDA_DRV_TYPE_OFF + bp]
    mov     ah, [ds:EBDA_DRV_UNIT_OFF + bp]
    mov     dh, [ds:EBDA_DRV_CTRL_OFF + bp] ; DH = ctrl_idx
    mov     si, bp
    shl     si, 2
    mov     esi, [ds:EBDA_DRV_ARG_OFF + si] ; ESI = arg (NVMe NSID)

    cmp     al, DRV_TYPE_SATA_AHCI
    je      .disp_ahci
    cmp     al, DRV_TYPE_SATA_ATAPI
    je      .disp_atapi
    cmp     al, DRV_TYPE_NVME
    je      .disp_nvme
    cmp     al, DRV_TYPE_USB_BOT
    je      .disp_ehci
    cmp     al, DRV_TYPE_USB_XHCI
    je      .disp_xhci
    cmp     al, DRV_TYPE_ATA_PIO
    jne     .disp_bad_param

    ; Legacy ATA PIO
    mov     bp, ATA_PRI_DATA
    test    ah, 0x02
    jz      .disp_ata_ok
    mov     bp, ATA_SEC_DATA
.disp_ata_ok:
    mov     dl, ah
.disp_ata_loop:
    push    cx
    push    di
    call    ata_read_one_sector
    pop     ax
    jc      .disp_ata_fail
    add     ax, 512
    jnc     .disp_ata_next
    mov     ax, es
    add     ax, 0x1000
    mov     es, ax
.disp_ata_next:
    inc     ebx
    pop     cx
    loop    .disp_ata_loop
    jmp     .disp_ok
.disp_ata_fail:
    pop     cx
    jmp     .disp_fail_preserve_ah

.disp_ahci:
    xor     si, si
    mov     ds, si
    mov     [ds:SCRATCH_AHCI_CUR_CTRL], dh
    mov     al, ah                          ; port#
    call    ahci_read_sectors
    jc      .disp_fail_04
    jmp     .disp_ok

.disp_atapi:
    xor     si, si
    mov     ds, si
    mov     [ds:SCRATCH_AHCI_CUR_CTRL], dh
    mov     al, ah                          ; port#
    call    ahci_atapi_read_sectors
    jc      .disp_fail_04
    jmp     .disp_ok

.disp_nvme:
    xor     ax, ax
    mov     ds, ax
    mov     [ds:SCRATCH_NVME_NSID], esi
    mov     dl, dh                          ; DL = ctrl_idx
    call    nvme_read_sectors
    jc      .disp_fail_04
    jmp     .disp_ok

.disp_ehci:
    ; DX = (ctrl_idx << 8) | slot -> swap to DL=ctrl_idx, DH=slot
    mov     ax, bp
    mov     dl, dh                          ; DL = ctrl_idx
    mov     dh, al                          ; DH = drv_slot
.disp_ehci_loop:
    push    cx
    push    dx
    mov     cx, 1
    call    usb_read_sectors
    pop     dx
    jc      .disp_usb_fail
    inc     ebx
    add     di, 512
    jnc     .disp_ehci_nowrap
    mov     ax, es
    add     ax, 0x1000
    mov     es, ax
.disp_ehci_nowrap:
    pop     cx
    loop    .disp_ehci_loop
    jmp     .disp_ok

.disp_xhci:
    mov     ax, bp
    mov     dl, dh                          ; DL = ctrl_idx
    mov     dh, al                          ; DH = drv_slot
.disp_xhci_loop:
    push    cx
    push    dx
    mov     cx, 1
    call    xhci_read_sectors
    pop     dx
    jc      .disp_usb_fail
    inc     ebx
    add     di, 512
    jnc     .disp_xhci_nowrap
    mov     ax, es
    add     ax, 0x1000
    mov     es, ax
.disp_xhci_nowrap:
    pop     cx
    loop    .disp_xhci_loop
    jmp     .disp_ok

.disp_usb_fail:
    pop     cx
.disp_fail_04:
    mov     ah, 0x04
.disp_fail_preserve_ah:
    pop     bx
    pop     cx
    pop     dx
    pop     di
    pop     si
    pop     bp
    pop     es
    pop     ds
    stc
    ret

.disp_bad_param:
    mov     ah, 0x01
    jmp     .disp_fail_preserve_ah

.disp_ok:
    pop     bx
    pop     cx
    pop     dx
    pop     di
    pop     si
    pop     bp
    pop     es
    pop     ds
    xor     ah, ah
    clc
    ret

; Dynamic INT 13h drive registry helpers (supports full 0x80..0xFF = 128 drives)
drv_registry_init:
    push    es
    push    di
    push    cx
    push    ax
    xor     ax, ax
    mov     es, ax
    mov     byte [es:SCRATCH_DRV_COUNT], 0
    mov     byte [es:0x0475], 0
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    xor     ax, ax
    mov     di, EBDA_DRV_TYPE_OFF
    mov     cx, (0x0400 / 2)                ; clear type(128)+unit(128)+ctrl(128)+rsvd+arg(512)
    cld
    rep     stosw
    mov     di, EBDA_DRV_STATE_OFF
    mov     cx, (0x0400 / 2)                ; clear per-drive state table (1024 B)
    rep     stosw
    pop     ax
    pop     cx
    pop     di
    pop     es
    ret

; Register one discovered drive with extended controller & argument metadata.
; Input: AL=DRV_TYPE_*, AH=unit (ATA ch/drv, AHCI/ATAPI port, USB port),
;        BH=ctrl_idx (0..127), ECX=arg (e.g., 32-bit NVMe NSID).
; Output: CF=0 with DL=assigned INT 13h ID (0x80..0xFF), or CF=1 if full (128).
register_drive_ex:
    push    es
    push    ebx
    push    si
    push    ax

    xor     si, si
    mov     es, si
    movzx   si, byte [es:SCRATCH_DRV_COUNT]
    cmp     si, INT13_MAX_HD
    jae     .reg_full

    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    pop     ax                              ; peek AL=type, AH=unit
    push    ax
    mov     [es:EBDA_DRV_TYPE_OFF + si], al
    mov     [es:EBDA_DRV_UNIT_OFF + si], ah
    mov     [es:EBDA_DRV_CTRL_OFF + si], bh
    mov     bx, si
    shl     bx, 2
    mov     [es:EBDA_DRV_ARG_OFF + bx], ecx

    xor     ax, ax
    mov     es, ax
    inc     byte [es:SCRATCH_DRV_COUNT]
    mov     al, [es:SCRATCH_DRV_COUNT]
    mov     [es:0x0475], al

    mov     dx, si
    or      dl, 0x80
    pop     ax
    pop     si
    pop     ebx
    pop     es
    clc
    ret
.reg_full:
    pop     ax
    pop     si
    pop     ebx
    pop     es
    stc
    ret

; Legacy wrapper for ATA PIO (ctrl_idx=0, arg=0).
register_drive:
    push    ebx
    push    ecx
    xor     bh, bh
    xor     ecx, ecx
    call    register_drive_ex
    pop     ecx
    pop     ebx
    ret

; Probe both legacy IDE channels (Primary 0x1F0/0x3F6, Secondary 0x170/0x376),
; Master & Slave, using IDENTIFY DEVICE (0xEC). Registers only real ATA disks.
ata_probe_legacy_drives:
    pushad
    mov     bp, ATA_PRI_DATA
    xor     ch, ch
.probe_chan:
    mov     dx, bp
    add     dx, 6
    mov     al, 0xA0
    out     dx, al
    inc     dx
    in      al, dx
    cmp     al, 0xFF
    je      .next_chan

    xor     cl, cl
.probe_dev:
    mov     dx, bp
    add     dx, 6
    mov     al, 0xA0
    test    cl, 1
    jz      .id_sel_ok
    mov     al, 0xB0
.id_sel_ok:
    out     dx, al

    mov     dx, bp
    add     dx, 0x206
    in      al, dx
    in      al, dx
    in      al, dx
    in      al, dx

    xor     al, al
    mov     dx, bp
    add     dx, 2
    out     dx, al
    inc     dx
    out     dx, al
    inc     dx
    out     dx, al
    inc     dx
    out     dx, al

    mov     dx, bp
    add     dx, 7
    mov     al, 0xEC
    out     dx, al

    in      al, dx
    test    al, al
    jz      .next_dev
    cmp     al, 0xFF
    je      .next_dev

    call    ata_wait_not_busy
    jc      .next_dev

    mov     dx, bp
    add     dx, 4
    in      al, dx
    test    al, al
    jnz     .next_dev
    inc     dx
    in      al, dx
    test    al, al
    jnz     .next_dev

    mov     dx, bp
    add     dx, 7
    call    ata_wait_drq
    jc      .next_dev

    push    cx
    mov     dx, bp
    mov     cx, 256
.id_drain:
    in      ax, dx
    loop    .id_drain
    pop     cx

    mov     ah, ch
    shl     ah, 1
    or      ah, cl
    mov     al, DRV_TYPE_ATA_PIO
    call    register_drive

.next_dev:
    inc     cl
    cmp     cl, 2
    jb      .probe_dev

.next_chan:
    inc     ch
    cmp     ch, 2
    jae     .probe_done
    mov     bp, ATA_SEC_DATA
    jmp     .probe_chan
.probe_done:
    popad
    ret

; Read one LBA28 sector using legacy ATA PIO (primary 0x1F0 or secondary 0x170).
; Inputs: EBX=LBA28, BP=data port (0x1F0/0x170), DL=unit bit 0 (0=master / 1=slave), ES:DI=512 B buf.
ata_read_one_sector:
    push    ebx
    push    si
    push    dx
    push    ax
    push    cx
    push    bp
    mov     si, bp
    mov     bp, sp

    mov     dx, si
    add     dx, 7
    call    ata_wait_not_busy
    jc      .ata_err_1

    mov     eax, ebx
    shr     eax, 24
    and     al, 0x0F
    mov     ah, 0xE0
    test    byte [bp + 6], 0x01
    jz      .drive_select_ok
    mov     ah, 0xF0
.drive_select_ok:
    or      al, ah
    mov     dx, si
    add     dx, 6
    out     dx, al

    mov     dx, si
    add     dx, 0x206
    in      al, dx
    in      al, dx
    in      al, dx
    in      al, dx

    mov     dx, si
    add     dx, 7
    call    ata_wait_ready
    jc      .ata_err_4

    mov     dx, si
    add     dx, 2
    mov     al, 1
    out     dx, al
    inc     dx
    mov     al, bl
    out     dx, al
    inc     dx
    mov     al, bh
    out     dx, al
    inc     dx
    shr     ebx, 16
    mov     al, bl
    out     dx, al

    mov     dx, si
    add     dx, 7
    mov     al, 0x20
    out     dx, al

    call    ata_wait_drq
    jc      .ata_err_8

    mov     dx, si
    mov     cx, 256
    cld
.ata_read_word:
    in      ax, dx
    stosw
    loop    .ata_read_word

    pop     bp
    pop     cx
    pop     ax
    pop     dx
    pop     si
    pop     ebx
    clc
    ret

.ata_err_1:
    mov     ah, 0x11
    jmp     .ata_err
.ata_err_4:
    mov     ah, 0x14
    jmp     .ata_err
.ata_err_8:
    mov     ah, 0x18
    jmp     .ata_err

.ata_err:
    mov     al, ah
    pop     bp
    pop     cx
    pop     dx
    pop     dx
    pop     si
    pop     ebx
    mov     ah, al
    stc
    ret

ata_wait_not_busy:
    push    bx
    push    cx
    mov     bx, 32
.outer_bsy:
    mov     cx, 0xFFFF
.loop_bsy:
    in      al, dx
    test    al, 0x80
    jz      .not_busy_ok
    loop    .loop_bsy
    dec     bx
    jnz     .outer_bsy
    pop     cx
    pop     bx
    stc
    ret
.not_busy_ok:
    pop     cx
    pop     bx
    clc
    ret

ata_wait_ready:
    push    ebx
    push    ecx
    push    es
    mov     cx, 0x8000
.fast_loop:
    in      al, dx
    test    al, 0x80
    jnz     .fast_next
    test    al, 0x40
    jnz     .rdy_ok
.fast_next:
    dec     cx
    jnz     .fast_loop
    cmp     al, 0xFF
    je      .timeout_early
    test    al, 0x80
    jnz     .spinup_wait
.timeout_early:
    pop     es
    pop     ecx
    pop     ebx
    stc
    ret
.spinup_wait:
    mov     al, POST_DISK_SPINUP_WAIT
    out     POST_PORT, al
    sti
    xor     ax, ax
    mov     es, ax
    mov     ebx, [es:0x046C]
    add     ebx, 273
    mov     ecx, 5000000
.spinup_loop:
    in      al, dx
    test    al, 0x80
    jnz     .check_deadline
    test    al, 0x40
    jnz     .rdy_ok
.check_deadline:
    push    eax
    mov     eax, [es:0x046C]
    sub     eax, ebx                        ; wrap-safe signed delta across midnight rollover
    test    eax, eax
    pop     eax
    jns     .timeout
    dec     ecx
    jnz     .spinup_loop
.timeout:
    pop     es
    pop     ecx
    pop     ebx
    stc
    ret
.rdy_ok:
    pop     es
    pop     ecx
    pop     ebx
    clc
    ret

ata_wait_drq:
    push    bx
    push    cx
    mov     bx, 32
.outer_drq:
    mov     cx, 0xFFFF
.loop_drq:
    in      al, dx
    test    al, 0x80
    jnz     .next_drq
    test    al, 0x21
    jnz     .drq_err
    test    al, 0x08
    jnz     .drq_ok
.next_drq:
    loop    .loop_drq
    dec     bx
    jnz     .outer_drq
.drq_err:
    pop     cx
    pop     bx
    stc
    ret
.drq_ok:
    pop     cx
    pop     bx
    clc
    ret
