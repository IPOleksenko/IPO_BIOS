; Multi-controller USB 1.1 OHCI (0x0C/0x03/0x10) Mass Storage BOT READ(10) driver.
; Uses FS 4 GiB unreal mode for MMIO BAR0 and writable EBDA RAM only (no writes to CS):
;   0x92000..0x927FF (HCCA/ED/TDs/setup/cbw/csw, state vars @ 0x92780..0x927BF)
;   0x9D000..0x9DFFF (bounce/descriptor buffer)
; Disables CLE/BLE and zeroes HcControlHeadED/HcBulkHeadED after every transfer.

BITS 16

OHCI_HCCA_PHYS      equ 0x00092000
OHCI_HCCA_OFF       equ 0x2000
OHCI_ED_PHYS        equ 0x00092100
OHCI_ED_OFF         equ 0x2100
OHCI_TD_PHYS        equ 0x00092140
OHCI_TD_OFF         equ 0x2140
OHCI_DUMMY_PHYS     equ 0x000921C0
OHCI_DUMMY_OFF      equ 0x21C0
OHCI_SETUP_PHYS     equ 0x00092200
OHCI_SETUP_OFF      equ 0x2200
OHCI_CBW_PHYS       equ 0x00092240
OHCI_CBW_OFF        equ 0x2240
OHCI_CSW_PHYS       equ 0x00092280
OHCI_CSW_OFF        equ 0x2280
OHCI_BOUNCE_PHYS    equ 0x0009D000
OHCI_BOUNCE_OFF     equ 0xD000

; Mutable state in writable EBDA (seg 0x9000, non-overlapping EBDA_OV_OFF = 0x3C80..0x3CBF)
OV_BAR              equ EBDA_OV_OFF + 0x00 ; dword
OV_ADDR             equ EBDA_OV_OFF + 0x04 ; byte
OV_EP_IN            equ EBDA_OV_OFF + 0x05 ; byte
OV_EP_OUT           equ EBDA_OV_OFF + 0x06 ; byte
OV_TOG_IN           equ EBDA_OV_OFF + 0x07 ; byte
OV_TOG_OUT          equ EBDA_OV_OFF + 0x08 ; byte
OV_MPS_IN           equ EBDA_OV_OFF + 0x09 ; byte
OV_MPS_OUT          equ EBDA_OV_OFF + 0x0A ; byte
OV_DIR              equ EBDA_OV_OFF + 0x0B ; byte
OV_NPORTS           equ EBDA_OV_OFF + 0x0C ; byte
OV_PORT_ADDR        equ EBDA_OV_OFF + 0x0D ; byte
OV_CFGVAL           equ EBDA_OV_OFF + 0x0E ; byte
OV_MPS0             equ EBDA_OV_OFF + 0x0F ; byte
OV_TAG              equ EBDA_OV_OFF + 0x10 ; dword

ohci_exec_ed:
    push    eax
    push    ebx
    push    edx
    push    esi
    push    ebp
    push    es

    mov     bp, ax
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     dword [es:OHCI_DUMMY_OFF + 0], 0xF0000000
    mov     dword [es:OHCI_DUMMY_OFF + 4], 0
    mov     dword [es:OHCI_DUMMY_OFF + 8], 0
    mov     dword [es:OHCI_DUMMY_OFF + 12], 0

    movzx   eax, cl
    shl     eax, 16
    movzx   edx, bl
    and     edx, 0x0F
    shl     edx, 7
    or      eax, edx
    movzx   edx, bh
    and     edx, 0x7F
    or      eax, edx
    mov     [es:OHCI_ED_OFF + 0], eax
    mov     dword [es:OHCI_ED_OFF + 4], OHCI_DUMMY_PHYS
    mov     eax, OHCI_TD_PHYS
    test    ch, 1
    jz      .oe_carry_ok
    or      eax, 2
.oe_carry_ok:
    mov     [es:OHCI_ED_OFF + 8], eax
    mov     dword [es:OHCI_ED_OFF + 12], 0

    mov     esi, [es:OV_BAR]
    mov     ax, bp
    test    al, al
    jz      .oe_bulk
    a32 mov dword [fs:esi + 0x20], OHCI_ED_PHYS
    a32 mov dword [fs:esi + 0x24], 0
    a32 mov eax, [fs:esi + 0x04]
    and     eax, ~0x30
    or      eax, 0x90
    a32 mov [fs:esi + 0x04], eax
    a32 mov dword [fs:esi + 0x08], 0x02
    jmp     .oe_poll_prep
.oe_bulk:
    a32 mov dword [fs:esi + 0x28], OHCI_ED_PHYS
    a32 mov dword [fs:esi + 0x2C], 0
    a32 mov eax, [fs:esi + 0x04]
    and     eax, ~0x30
    or      eax, 0xA0
    a32 mov [fs:esi + 0x04], eax
    a32 mov dword [fs:esi + 0x08], 0x04

.oe_poll_prep:
    mov     edx, 0x00FFFFFF
.oe_poll:
    mov     eax, [es:OHCI_ED_OFF + 8]
    test    eax, 1
    jnz     .oe_err
    and     eax, ~0x0F
    cmp     eax, OHCI_DUMMY_PHYS
    je      .oe_done
    pause
    dec     edx
    jnz     .oe_poll
.oe_err:
    stc
    jmp     .oe_stop
.oe_done:
    mov     eax, [es:OHCI_ED_OFF + 8]
    shr     eax, 1
    and     al, 1
    mov     ch, al
    clc
.oe_stop:
    pushf
    a32 mov eax, [fs:esi + 0x04]
    and     eax, ~0x30
    or      eax, 0x80
    a32 mov [fs:esi + 0x04], eax
    ; Wait 1 frame (SF bit 2 in HcInterruptStatus) before zeroing head ED regs (OHCI §6.4.2)
    a32 mov dword [fs:esi + 0x0C], 0x04
    mov     edx, 0x0003FFFF
.oe_wait_sf:
    a32 mov eax, [fs:esi + 0x0C]
    test    al, 0x04
    jnz     .oe_sf_ok
    pause
    dec     edx
    jnz     .oe_wait_sf
.oe_sf_ok:
    a32 mov dword [fs:esi + 0x20], 0
    a32 mov dword [fs:esi + 0x28], 0
    popf
    pop     es
    pop     ebp
    pop     esi
    pop     edx
    pop     ebx
    pop     eax
    ret

ohci_ctrl_xfer:
    pushad
    push    es
    mov     cx, EBDA_RSVD_SEG
    mov     es, cx
    mov     bp, ax
    mov     [es:OV_DIR], bl

    mov     dword [es:OHCI_TD_OFF + 0], 0xF2E40000
    mov     dword [es:OHCI_TD_OFF + 4], OHCI_SETUP_PHYS
    mov     dword [es:OHCI_TD_OFF + 12], OHCI_SETUP_PHYS + 7
    mov     dword [es:OHCI_TD_OFF + 8], OHCI_TD_PHYS + 16
    mov     di, OHCI_TD_OFF + 16

    test    bp, bp
    jz      .oc_status
    mov     eax, 0xF3F40000
    cmp     byte [es:OV_DIR], 1
    je      .oc_dp_ok
    mov     eax, 0xF3EC0000
.oc_dp_ok:
    mov     [es:di + 0], eax
    mov     dword [es:di + 4], OHCI_BOUNCE_PHYS
    movzx   edx, bp
    dec     edx
    add     edx, OHCI_BOUNCE_PHYS
    mov     [es:di + 12], edx
    mov     dword [es:di + 8], OHCI_TD_PHYS + 32
    add     di, 16

.oc_status:
    mov     eax, 0xF3F40000
    test    bp, bp
    jz      .oc_st_ok
    cmp     byte [es:OV_DIR], 1
    jne     .oc_st_ok
    mov     eax, 0xF3EC0000
.oc_st_ok:
    mov     [es:di + 0], eax
    mov     dword [es:di + 4], 0
    mov     dword [es:di + 8], OHCI_DUMMY_PHYS
    mov     dword [es:di + 12], 0

    mov     al, 1
    xor     bl, bl
    mov     bh, [es:OV_ADDR]
    mov     cl, [es:OV_MPS0]
    test    cl, cl
    jnz     .oc_m0_ok
    mov     cl, 8
.oc_m0_ok:
    xor     ch, ch
    call    ohci_exec_ed
    jc      .oc_fail
    pop     es
    popad
    clc
    ret
.oc_fail:
    pop     es
    popad
    stc
    ret

ohci_bulk_td:
    test    dx, dx
    jnz     .ob_nz
    clc
    ret
.ob_nz:
    push    eax
    push    ebx
    push    ecx
    push    edx
    push    es
    mov     cx, EBDA_RSVD_SEG
    mov     es, cx
    mov     ecx, 0xF0F40000
    test    bl, bl
    jnz     .ob_dp_ok
    mov     ecx, 0xF0EC0000
.ob_dp_ok:
    mov     [es:OHCI_TD_OFF + 0], ecx
    mov     [es:OHCI_TD_OFF + 4], eax
    mov     dword [es:OHCI_TD_OFF + 8], OHCI_DUMMY_PHYS
    movzx   edx, dx
    dec     edx
    add     edx, eax
    mov     [es:OHCI_TD_OFF + 12], edx

    test    bl, bl
    jz      .ob_out
    mov     bl, [es:OV_EP_IN]
    mov     cl, [es:OV_MPS_IN]
    mov     ch, [es:OV_TOG_IN]
    mov     bh, [es:OV_ADDR]
    xor     al, al
    call    ohci_exec_ed
    jc      .ob_fail
    mov     [es:OV_TOG_IN], ch
    jmp     .ob_ok
.ob_out:
    mov     bl, [es:OV_EP_OUT]
    mov     cl, [es:OV_MPS_OUT]
    mov     ch, [es:OV_TOG_OUT]
    mov     bh, [es:OV_ADDR]
    xor     al, al
    call    ohci_exec_ed
    jc      .ob_fail
    mov     [es:OV_TOG_OUT], ch
.ob_ok:
    mov     eax, [es:OHCI_TD_OFF + 0]
    shr     eax, 28
    test    al, al
    jz      .ob_ret_ok
    cmp     al, 9
    jne     .ob_fail
.ob_ret_ok:
    pop     es
    pop     edx
    pop     ecx
    pop     ebx
    pop     eax
    clc
    ret
.ob_fail:
    pop     es
    pop     edx
    pop     ecx
    pop     ebx
    pop     eax
    stc
    ret

ohci_load_state:
    push    es
    push    bx
    push    eax
    xor     ax, ax
    mov     es, ax
    cmp     dl, [es:SCRATCH_OHCI_COUNT]
    jae     .ols_bad
    movzx   bx, dl
    shl     bx, 2
    mov     cx, EBDA_RSVD_SEG
    mov     es, cx
    mov     eax, [es:EBDA_OHCI_BARS_OFF + bx]
    test    eax, eax
    jz      .ols_bad
    mov     [es:OV_BAR], eax
    movzx   bx, dh
    shl     bx, 3
    add     bx, EBDA_DRV_STATE_OFF
    mov     al, [es:bx + 0]
    mov     [es:OV_ADDR], al
    mov     al, [es:bx + 1]
    mov     [es:OV_EP_IN], al
    mov     al, [es:bx + 2]
    mov     [es:OV_EP_OUT], al
    mov     al, [es:bx + 3]
    mov     ah, al
    and     al, 1
    mov     [es:OV_TOG_IN], al
    shr     ah, 1
    and     ah, 1
    mov     [es:OV_TOG_OUT], ah
    mov     al, [es:bx + 6]
    mov     [es:OV_MPS_IN], al
    mov     al, [es:bx + 7]
    mov     [es:OV_MPS_OUT], al
    pop     eax
    pop     bx
    pop     es
    clc
    ret
.ols_bad:
    pop     eax
    pop     bx
    pop     es
    stc
    ret

ohci_save_toggles:
    push    es
    push    bx
    push    ax
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    movzx   bx, dh
    shl     bx, 3
    add     bx, EBDA_DRV_STATE_OFF
    mov     al, [es:OV_TOG_IN]
    and     al, 1
    mov     ah, [es:OV_TOG_OUT]
    and     ah, 1
    shl     ah, 1
    or      al, ah
    mov     [es:bx + 3], al
    pop     ax
    pop     bx
    pop     es
    ret

ohci_bot_xfer:
    pushad
    push    es
    mov     bp, ax
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     ecx, [es:OV_TAG]
    inc     ecx
    jnz     .obx_tag_ok
    inc     ecx
.obx_tag_ok:
    mov     [es:OV_TAG], ecx
    mov     dword [es:OHCI_CBW_OFF + 0], 0x43425355
    mov     [es:OHCI_CBW_OFF + 4], ecx
    movzx   eax, bp
    mov     [es:OHCI_CBW_OFF + 8], eax
    mov     byte [es:OHCI_CBW_OFF + 12], 0x80
    test    bp, bp
    jnz     .obx_fl_ok
    mov     byte [es:OHCI_CBW_OFF + 12], 0x00
.obx_fl_ok:
    mov     byte [es:OHCI_CBW_OFF + 13], 0
    mov     eax, OHCI_CBW_PHYS
    mov     dx, 31
    xor     bl, bl
    call    ohci_bulk_td
    jc      .obx_fail
    test    bp, bp
    jz      .obx_csw
    mov     eax, OHCI_BOUNCE_PHYS
    mov     dx, bp
    mov     bl, 1
    call    ohci_bulk_td
    jc      .obx_fail
.obx_csw:
    mov     dword [es:OHCI_CSW_OFF + 0], 0
    mov     eax, OHCI_CSW_PHYS
    mov     dx, 13
    mov     bl, 1
    call    ohci_bulk_td
    jc      .obx_fail
    cmp     dword [es:OHCI_CSW_OFF + 0], 0x53425355
    jne     .obx_fail
    mov     eax, [es:OV_TAG]
    cmp     [es:OHCI_CSW_OFF + 4], eax
    jne     .obx_fail
    cmp     byte [es:OHCI_CSW_OFF + 12], 0
    jne     .obx_fail
    pop     es
    popad
    clc
    ret
.obx_fail:
    pop     es
    popad
    stc
    ret

ohci_read_one_sector:
    pushad
    push    ds
    push    es
    push    fs
    call    enable_unreal_mode
    call    ohci_load_state
    jc      .or_fail

    call    usb_get_drv_blk_size            ; EAX = 512, 1024, 2048, or 4096
    cmp     eax, 512
    ja      .or_non512

    push    es
    push    di
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     di, OHCI_CBW_OFF
    xor     eax, eax
    mov     cx, 8
    cld
    rep     stosd
    mov     byte [es:OHCI_CBW_OFF + 14], 10
    mov     byte [es:OHCI_CBW_OFF + 15], 0x28
    mov     eax, ebx
    bswap   eax
    mov     [es:OHCI_CBW_OFF + 17], eax
    mov     byte [es:OHCI_CBW_OFF + 23], 1
    mov     ax, 512
    call    ohci_bot_xfer
    pop     di
    pop     es
    jc      .or_fail

    call    ohci_save_toggles
    mov     ax, EBDA_RSVD_SEG
    mov     ds, ax
    mov     si, OHCI_BOUNCE_OFF
    mov     cx, 128
    cld
    rep     movsd
    pop     fs
    pop     es
    pop     ds
    popad
    clc
    ret
.or_fail:
    pop     fs
    pop     es
    pop     ds
    popad
    stc
    ret

.or_non512:
    push    eax
    call    usb_alloc_4k_bounce
    jc      .or_n512_fail
    mov     esi, eax                        ; bounce phys
    pop     eax                             ; blk_size
    push    es
    push    di
    push    eax
    push    esi

    push    esi
    call    usb_blk_geom
    mov     edx, ebx
    and     edx, edi                        ; slice_idx
    shr     ebx, cl                         ; native LBA
    pop     esi

    push    edx
    push    eax
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     di, OHCI_CBW_OFF
    xor     eax, eax
    mov     cx, 8
    cld
    rep     stosd
    pop     eax
    mov     byte [es:OHCI_CBW_OFF + 14], 10
    mov     byte [es:OHCI_CBW_OFF + 15], 0x28
    mov     ecx, ebx
    bswap   ecx
    mov     [es:OHCI_CBW_OFF + 17], ecx
    mov     byte [es:OHCI_CBW_OFF + 23], 1

    mov     bp, ax
    mov     ecx, [es:OV_TAG]
    inc     ecx
    jnz     .or_n512_tag
    inc     ecx
.or_n512_tag:
    mov     [es:OV_TAG], ecx
    mov     dword [es:OHCI_CBW_OFF + 0], 0x43425355
    mov     [es:OHCI_CBW_OFF + 4], ecx
    movzx   eax, bp
    mov     [es:OHCI_CBW_OFF + 8], eax
    mov     byte [es:OHCI_CBW_OFF + 12], 0x80
    mov     byte [es:OHCI_CBW_OFF + 13], 0
    mov     eax, OHCI_CBW_PHYS
    mov     dx, 31
    xor     bl, bl
    call    ohci_bulk_td
    jc      .or_n512_fail_pop
    mov     eax, esi
    mov     dx, bp
    mov     bl, 1
    call    ohci_bulk_td
    jc      .or_n512_fail_pop
    mov     dword [es:OHCI_CSW_OFF + 0], 0
    mov     eax, OHCI_CSW_PHYS
    mov     dx, 13
    mov     bl, 1
    call    ohci_bulk_td
    jc      .or_n512_fail_pop
    cmp     dword [es:OHCI_CSW_OFF + 0], 0x53425355
    jne     .or_n512_fail_pop
    mov     eax, [es:OV_TAG]
    cmp     [es:OHCI_CSW_OFF + 4], eax
    jne     .or_n512_fail_pop
    cmp     byte [es:OHCI_CSW_OFF + 12], 0
    jne     .or_n512_fail_pop
    call    ohci_save_toggles

    pop     edx                             ; slice_idx
    pop     esi                             ; bounce phys
    pop     eax                             ; blk_size
    pop     di
    pop     es
    shl     edx, 9
    add     esi, edx
    movzx   edi, di
    mov     ax, es
    movzx   eax, ax
    shl     eax, 4
    add     edi, eax
    mov     cx, 128
.or_n512_cp:
    a32 mov eax, [fs:esi]
    a32 mov [fs:edi], eax
    add     esi, 4
    add     edi, 4
    dec     cx
    jnz     .or_n512_cp
    pop     fs
    pop     es
    pop     ds
    popad
    clc
    ret
.or_n512_fail_pop:
    add     sp, 12
    pop     di
    pop     es
    jmp     .or_fail
.or_n512_fail:
    add     sp, 4
    jmp     .or_fail

ohci_init:
    pushad
    push    ds
    push    es
    push    fs
    xor     ax, ax
    mov     es, ax
    mov     byte [es:SCRATCH_OHCI_FOUND_DRV], 0
    movzx   ecx, byte [es:SCRATCH_OHCI_COUNT]
    test    ecx, ecx
    jz      .oi_done

    call    enable_unreal_mode
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     dword [es:OV_TAG], 1

    xor     si, si
.oi_ctrl_loop:
    xor     ax, ax
    mov     es, ax
    cmp     si, cx
    jae     .oi_done
    push    cx
    push    si
    mov     bx, si
    shl     bx, 2
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     edi, [es:EBDA_OHCI_BARS_OFF + bx]
    test    edi, edi
    jz      .oi_next_ctrl

    mov     [es:OV_BAR], edi
    mov     byte [es:OV_MPS0], 8
    push    di
    mov     di, OHCI_HCCA_OFF
    xor     eax, eax
    mov     cx, 64
    cld
    rep     stosd
    pop     di
    mov     edi, [es:OV_BAR]

    ; SMM ownership handoff if HcControl.IR (bit 8) is set
    a32 mov eax, [fs:edi + 0x04]
    test    eax, 0x100
    jz      .oi_no_smm
    a32 mov dword [fs:edi + 0x08], 0x08     ; HcCommandStatus.OCR
    push    cx
    mov     cx, 50
.oi_wait_ir:
    a32 mov eax, [fs:edi + 0x04]
    test    eax, 0x100
    jz      .oi_ir_done
    mov     eax, 10
    call    ehci_delay_ms
    loop    .oi_wait_ir
.oi_ir_done:
    pop     cx
.oi_no_smm:
    a32 mov dword [fs:edi + 0x14], 0x8000007F
    a32 mov dword [fs:edi + 0x08], 1
    push    cx
    mov     cx, 50
.oi_wait_hcr:
    a32 mov eax, [fs:edi + 0x08]
    test    eax, 1
    jz      .oi_hcr_ok
    mov     eax, 1
    call    ehci_delay_ms
    loop    .oi_wait_hcr
.oi_hcr_ok:
    pop     cx
    a32 mov dword [fs:edi + 0x34], 0xA7782EDF
    a32 mov dword [fs:edi + 0x40], 0x00002A2F
    a32 mov dword [fs:edi + 0x18], OHCI_HCCA_PHYS
    a32 mov dword [fs:edi + 0x20], 0
    a32 mov dword [fs:edi + 0x28], 0
    a32 mov dword [fs:edi + 0x04], 0x00000080
    a32 mov dword [fs:edi + 0x50], 0x00010000
    mov     eax, 20
    call    ehci_delay_ms

    a32 mov eax, [fs:edi + 0x48]
    and     eax, 0x0F
    mov     [es:OV_NPORTS], al
    mov     byte [es:OV_PORT_ADDR], 1
    xor     bl, bl
.oi_port_loop:
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    cmp     bl, [es:OV_NPORTS]
    jae     .oi_next_ctrl
    push    bx
    mov     edi, [es:OV_BAR]
    movzx   edx, bl
    shl     edx, 2
    add     edx, 0x54
    a32 mov eax, [fs:edi + edx]
    test    eax, 1
    jz      .oi_next_port
    test    eax, (1 << 9)
    jnz     .oi_next_port

    a32 mov dword [fs:edi + edx], (1 << 4)
    mov     eax, 50
    call    ehci_delay_ms
    a32 mov dword [fs:edi + edx], (1 << 20) | (1 << 1)
    mov     eax, 10
    call    ehci_delay_ms
    a32 mov eax, [fs:edi + edx]
    test    eax, 2
    jz      .oi_next_port

    mov     byte [es:OV_ADDR], 0
    mov     al, [es:OV_PORT_ADDR]
    mov     byte [es:OHCI_SETUP_OFF + 0], 0x00
    mov     byte [es:OHCI_SETUP_OFF + 1], 0x05
    mov     [es:OHCI_SETUP_OFF + 2], al
    mov     byte [es:OHCI_SETUP_OFF + 3], 0
    mov     dword [es:OHCI_SETUP_OFF + 4], 0
    xor     ax, ax
    xor     bl, bl
    call    ohci_ctrl_xfer
    jc      .oi_next_port
    mov     eax, 4
    call    ehci_delay_ms
    mov     al, [es:OV_PORT_ADDR]
    mov     [es:OV_ADDR], al

    mov     byte [es:OHCI_SETUP_OFF + 0], 0x80
    mov     byte [es:OHCI_SETUP_OFF + 1], 0x06
    mov     word [es:OHCI_SETUP_OFF + 2], 0x0200
    mov     word [es:OHCI_SETUP_OFF + 4], 0
    mov     word [es:OHCI_SETUP_OFF + 6], 9
    mov     ax, 9
    mov     bl, 1
    call    ohci_ctrl_xfer
    jc      .oi_next_port
    mov     ax, [es:OHCI_BOUNCE_OFF + 2]
    cmp     ax, 9
    jb      .oi_next_port
    cmp     ax, 512
    jbe     .oi_tot_ok
    mov     ax, 512
.oi_tot_ok:
    mov     [es:OHCI_SETUP_OFF + 6], ax
    mov     bl, 1
    call    ohci_ctrl_xfer
    jc      .oi_next_port

    mov     bp, ax
    mov     al, [es:OHCI_BOUNCE_OFF + 5]
    test    al, al
    jnz     .oi_cfg_nz
    mov     al, 1
.oi_cfg_nz:
    mov     [es:OV_CFGVAL], al
    mov     byte [es:OV_EP_IN], 0
    mov     byte [es:OV_EP_OUT], 0
    mov     byte [es:OV_MPS_IN], 64
    mov     byte [es:OV_MPS_OUT], 64
    xor     di, di
    xor     al, al
.oi_parse:
    mov     dx, di
    add     dx, 2
    cmp     dx, bp
    ja      .oi_parse_done
    movzx   dx, byte [es:OHCI_BOUNCE_OFF + di]
    cmp     dx, 2
    jb      .oi_parse_done
    mov     bx, di
    add     bx, dx
    cmp     bx, bp
    ja      .oi_parse_done
    mov     bh, [es:OHCI_BOUNCE_OFF + di + 1]
    cmp     bh, 0x04
    jne     .oi_chk_ep
    cmp     dx, 9
    jb      .oi_parse_next
    cmp     byte [es:OV_EP_IN], 0
    je      .oi_if_reset
    cmp     byte [es:OV_EP_OUT], 0
    jne     .oi_parse_done
.oi_if_reset:
    mov     byte [es:OV_EP_IN], 0
    mov     byte [es:OV_EP_OUT], 0
    xor     al, al
    cmp     byte [es:OHCI_BOUNCE_OFF + di + 5], 0x08
    jne     .oi_parse_next
    cmp     byte [es:OHCI_BOUNCE_OFF + di + 6], 0x06
    jne     .oi_parse_next
    cmp     byte [es:OHCI_BOUNCE_OFF + di + 7], 0x50
    jne     .oi_parse_next
    mov     al, 1
    jmp     .oi_parse_next
.oi_chk_ep:
    cmp     bh, 0x05
    jne     .oi_parse_next
    test    al, al
    jz      .oi_parse_next
    cmp     dx, 7
    jb      .oi_parse_next
    mov     bl, [es:OHCI_BOUNCE_OFF + di + 3]
    and     bl, 3
    cmp     bl, 2
    jne     .oi_parse_next
    mov     bl, [es:OHCI_BOUNCE_OFF + di + 2]
    mov     cx, [es:OHCI_BOUNCE_OFF + di + 4]
    and     cx, 0x07FF
    test    cx, cx
    jnz     .oi_mps_nz
    mov     cl, 64
.oi_mps_nz:
    cmp     cx, 64
    jbe     .oi_mps_ok
    mov     cl, 64
.oi_mps_ok:
    test    bl, 0x80
    jz      .oi_ep_out
    and     bl, 0x0F
    jz      .oi_parse_next                  ; reject invalid EP 0
    mov     [es:OV_EP_IN], bl
    mov     [es:OV_MPS_IN], cl
    jmp     .oi_parse_next
.oi_ep_out:
    and     bl, 0x0F
    jz      .oi_parse_next                  ; reject invalid EP 0
    mov     [es:OV_EP_OUT], bl
    mov     [es:OV_MPS_OUT], cl
.oi_parse_next:
    add     di, dx
    jmp     .oi_parse
.oi_parse_done:
    cmp     byte [es:OV_EP_IN], 0
    je      .oi_next_port
    cmp     byte [es:OV_EP_OUT], 0
    je      .oi_next_port

    mov     al, [es:OV_CFGVAL]
    mov     byte [es:OHCI_SETUP_OFF + 0], 0x00
    mov     byte [es:OHCI_SETUP_OFF + 1], 0x09
    mov     [es:OHCI_SETUP_OFF + 2], al
    mov     byte [es:OHCI_SETUP_OFF + 3], 0
    mov     dword [es:OHCI_SETUP_OFF + 4], 0
    xor     ax, ax
    xor     bl, bl
    call    ohci_ctrl_xfer
    jc      .oi_next_port

    mov     byte [es:OV_TOG_IN], 0
    mov     byte [es:OV_TOG_OUT], 0

    mov     cx, 5
.oi_tur_loop:
    push    cx
    mov     di, OHCI_CBW_OFF
    xor     eax, eax
    mov     cx, 8
    cld
    rep     stosd
    mov     byte [es:OHCI_CBW_OFF + 14], 6
    xor     ax, ax
    call    ohci_bot_xfer
    jnc     .oi_tur_ok
    mov     eax, 20
    call    ehci_delay_ms
    pop     cx
    loop    .oi_tur_loop
    jmp     .oi_rc10
.oi_tur_ok:
    pop     cx

.oi_rc10:
    mov     di, OHCI_CBW_OFF
    xor     eax, eax
    mov     cx, 8
    cld
    rep     stosd
    mov     byte [es:OHCI_CBW_OFF + 14], 10
    mov     byte [es:OHCI_CBW_OFF + 15], 0x25
    mov     ax, 8
    call    ohci_bot_xfer
    jc      .oi_next_port
    mov     eax, [es:OHCI_BOUNCE_OFF + 4]
    bswap   eax
    call    usb_validate_blk_size
    jc      .oi_next_port
    cmp     eax, 512
    jbe     .oi_rc_ok
    push    eax
    call    usb_alloc_4k_bounce
    pop     eax
    jc      .oi_next_port
.oi_rc_ok:
    mov     ecx, eax                        ; EBDA_DRV_ARG_OFF = logical block size

    mov     di, sp
    mov     bx, [ss:di + 0]
    mov     al, DRV_TYPE_USB_OHCI
    mov     ah, bl
    mov     bh, [ss:di + 2]
    call    register_drive_ex
    jc      .oi_next_port

    movzx   di, dl
    sub     di, 0x80
    shl     di, 3
    add     di, EBDA_DRV_STATE_OFF
    mov     al, [es:OV_ADDR]
    mov     [es:di + 0], al
    mov     al, [es:OV_EP_IN]
    mov     [es:di + 1], al
    mov     al, [es:OV_EP_OUT]
    mov     [es:di + 2], al
    mov     al, [es:OV_TOG_IN]
    mov     ah, [es:OV_TOG_OUT]
    shl     ah, 1
    or      al, ah
    mov     [es:di + 3], al
    mov     word [es:di + 4], 512
    mov     al, [es:OV_MPS_IN]
    mov     [es:di + 6], al
    mov     al, [es:OV_MPS_OUT]
    mov     [es:di + 7], al
    inc     byte [es:OV_PORT_ADDR]

    xor     ax, ax
    mov     es, ax
    mov     byte [es:SCRATCH_OHCI_FOUND_DRV], 1

.oi_next_port:
    pop     bx
    inc     bl
    jmp     .oi_port_loop

.oi_next_ctrl:
    pop     si
    pop     cx
    inc     si
    jmp     .oi_ctrl_loop

.oi_done:
    xor     ax, ax
    mov     es, ax
    cmp     byte [es:SCRATCH_OHCI_FOUND_DRV], 1
    je      .oi_ok
    pop     fs
    pop     es
    pop     ds
    popad
    stc
    ret
.oi_ok:
    pop     fs
    pop     es
    pop     ds
    popad
    clc
    ret
