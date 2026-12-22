; Multi-controller USB 1.1 UHCI (0x0C/0x03/0x00) Mass Storage BOT READ(10) driver.
; Uses writable EBDA RAM only (never writes to read-only shadow CS):
;   0x92000..0x927FF (QH, TDs, setup, 512 B bounce, state vars @ 0x92780..0x927BF)
;   0x9D000..0x9DFFF (4 KiB Frame List)
; Stops USBCMD=0 after each polled transfer so no DMA persists across drivers/OS handoff.

BITS 16

UHCI_FL_PHYS        equ 0x0009D000
UHCI_FL_OFF         equ 0xD000          ; seg 0x9000
UHCI_QH_PHYS        equ 0x00092000
UHCI_QH_OFF         equ 0x2000          ; seg 0x9000
UHCI_TD_PHYS        equ 0x00092100
UHCI_TD_OFF         equ 0x2100          ; seg 0x9000 (up to 32 x 32 B = 1 KiB)
UHCI_SETUP_PHYS     equ 0x00092500
UHCI_SETUP_OFF      equ 0x2500
UHCI_BOUNCE_PHYS    equ 0x00092580
UHCI_BOUNCE_OFF     equ 0x2580          ; 512 B (0x92580..0x9277F)
UHCI_CSW_PHYS       equ 0x00092780
UHCI_CSW_OFF        equ 0x2780          ; 13 B CSW (0x92780..0x927BF, separate from sector bounce)

; Mutable state in writable EBDA (seg 0x9000, non-overlapping EBDA_UV_OFF = 0x3C40..0x3C7F)
UV_IO               equ EBDA_UV_OFF + 0x00 ; word
UV_ADDR             equ EBDA_UV_OFF + 0x02 ; byte
UV_EP_IN            equ EBDA_UV_OFF + 0x03 ; byte
UV_EP_OUT           equ EBDA_UV_OFF + 0x04 ; byte
UV_TOG_IN           equ EBDA_UV_OFF + 0x05 ; byte
UV_TOG_OUT          equ EBDA_UV_OFF + 0x06 ; byte
UV_MPS_IN           equ EBDA_UV_OFF + 0x07 ; byte
UV_MPS_OUT          equ EBDA_UV_OFF + 0x08 ; byte
UV_DIR              equ EBDA_UV_OFF + 0x09 ; byte
UV_BMPS             equ EBDA_UV_OFF + 0x0A ; byte
UV_PORT_ADDR        equ EBDA_UV_OFF + 0x0B ; byte
UV_CFGVAL           equ EBDA_UV_OFF + 0x0C ; byte
UV_MPS0             equ EBDA_UV_OFF + 0x0D ; byte (queried bMaxPacketSize0)
UV_BPART            equ EBDA_UV_OFF + 0x0E ; word
UV_TAG              equ EBDA_UV_OFF + 0x10 ; dword

uhci_setup_fl:
    push    es
    push    eax
    push    cx
    push    di
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     di, UHCI_FL_OFF
    mov     eax, UHCI_QH_PHYS | 0x02
    mov     cx, 1024
    cld
    rep     stosd
    pop     di
    pop     cx
    pop     eax
    pop     es
    ret

; Run CX TDs starting at UHCI_TD_OFF on I/O base [es:UV_IO]. Returns CF=0 on success.
uhci_run_tds:
    push    eax
    push    ebx
    push    ecx
    push    edx
    push    esi
    push    es

    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     dword [es:UHCI_QH_OFF + 0], 1
    mov     dword [es:UHCI_QH_OFF + 4], UHCI_TD_PHYS

    mov     dx, [es:UV_IO]
    add     dx, 0x02                        ; USBSTS
    mov     ax, 0x003F
    out     dx, ax
    add     dx, 0x04                        ; FRNUM (0x06)
    xor     ax, ax
    out     dx, ax
    add     dx, 0x02                        ; FLBASEADD (0x08)
    mov     eax, UHCI_FL_PHYS
    out     dx, eax
    mov     dx, [es:UV_IO]                  ; USBCMD (0x00)
    mov     ax, 0x00C1                      ; RS | CF | MAXP
    out     dx, ax

    mov     ebx, 0x00FFFFFF
.ut_poll:
    xor     si, si
    mov     dl, 1
.ut_chk_loop:
    cmp     si, cx
    jae     .ut_chk_done
    push    si
    shl     si, 5
    mov     eax, [es:UHCI_TD_OFF + si + 4]
    pop     si
    test    eax, 0x00760000
    jnz     .ut_err
    test    eax, 0x00800000
    jz      .ut_td_ok
    xor     dl, dl
    jmp     .ut_chk_done
.ut_td_ok:
    inc     si
    jmp     .ut_chk_loop
.ut_chk_done:
    test    dl, dl
    jnz     .ut_ok
    pause
    dec     ebx
    jnz     .ut_poll
.ut_err:
    stc
    jmp     .ut_stop
.ut_ok:
    clc
.ut_stop:
    pushf
    mov     dx, [es:UV_IO]
    xor     ax, ax
    out     dx, ax
    add     dx, 0x02
    mov     cx, 2000
.ut_halt:
    in      ax, dx
    test    ax, 0x0020
    jnz     .ut_halt_done
    pause
    loop    .ut_halt
.ut_halt_done:
    popf
    pop     es
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    pop     eax
    ret

; Build a single TD at index DI (0..31): EAX=token, EDX=buf_phys, BL=is_last (0/1).
uhci_write_td:
    push    es
    push    si
    push    ecx
    push    eax
    mov     cx, EBDA_RSVD_SEG
    mov     es, cx
    mov     si, di
    shl     si, 5
    test    bl, bl
    jnz     .wt_last
    movzx   ecx, di
    inc     ecx
    shl     ecx, 5
    add     ecx, UHCI_TD_PHYS
    or      ecx, 0x04
    jmp     .wt_store
.wt_last:
    mov     ecx, 1
.wt_store:
    mov     [es:UHCI_TD_OFF + si + 0], ecx
    mov     dword [es:UHCI_TD_OFF + si + 4], (3 << 27) | (1 << 23)
    pop     eax
    mov     [es:UHCI_TD_OFF + si + 8], eax
    mov     [es:UHCI_TD_OFF + si + 12], edx
    pop     ecx
    pop     si
    pop     es
    ret

; Make UHCI token in EAX: BL=pid, BH=addr, CL=ep, CH=tog(0/1), SI=len(0..64).
uhci_make_token:
    push    edx
    test    si, si
    jnz     .mt_nz
    mov     eax, 0x7FF
    jmp     .mt_pack
.mt_nz:
    movzx   eax, si
    dec     eax
.mt_pack:
    shl     eax, 21
    movzx   edx, ch
    and     edx, 1
    shl     edx, 19
    or      eax, edx
    movzx   edx, cl
    and     edx, 0x0F
    shl     edx, 15
    or      eax, edx
    movzx   edx, bh
    and     edx, 0x7F
    shl     edx, 8
    or      eax, edx
    movzx   edx, bl
    or      eax, edx
    pop     edx
    ret

; Control xfer (setup at UHCI_SETUP_OFF). AX=wLen (<=512), BL=dir_in (0/1).
uhci_ctrl_xfer:
    pushad
    push    es
    mov     cx, EBDA_RSVD_SEG
    mov     es, cx
    mov     bp, ax
    mov     [es:UV_DIR], bl
    xor     di, di

    mov     bl, 0x2D
    mov     bh, [es:UV_ADDR]
    xor     cx, cx
    mov     si, 8
    call    uhci_make_token
    mov     edx, UHCI_SETUP_PHYS
    xor     bl, bl
    call    uhci_write_td
    inc     di

    test    bp, bp
    jz      .uc_status
    xor     si, si
    mov     ch, 1
    mov     edx, UHCI_BOUNCE_PHYS
.uc_data_loop:
    movzx   ebx, byte [es:UV_MPS0]
    test    bl, bl
    jnz     .uc_m0_ok
    mov     bl, 8
.uc_m0_ok:
    mov     ax, bp
    sub     ax, si
    cmp     ax, bx
    jbe     .uc_part_ok
    mov     ax, bx
.uc_part_ok:
    push    si
    push    ax
    mov     si, ax
    mov     bl, 0x69
    cmp     byte [es:UV_DIR], 1
    je      .uc_pid_ok
    mov     bl, 0xE1
.uc_pid_ok:
    mov     bh, [es:UV_ADDR]
    xor     cl, cl
    call    uhci_make_token
    mov     bl, 0
    cmp     di, 29                          ; terminate batch before flush (TD 29 -> 30 TDs)
    jne     .uc_not_flush_last
    mov     bl, 1
.uc_not_flush_last:
    call    uhci_write_td
    pop     ax
    pop     si
    inc     di
    xor     ch, 1
    add     si, ax
    movzx   eax, ax
    add     edx, eax
    cmp     di, 30                          ; flush before TD pool (32 slots) can overflow
    jb      .uc_chk_more
    push    cx
    mov     cx, di
    call    uhci_run_tds
    pop     cx
    jc      .uc_fail
    xor     di, di
.uc_chk_more:
    cmp     si, bp
    jb      .uc_data_loop

.uc_status:
    mov     bl, 0x69
    test    bp, bp
    jz      .uc_st_pid_ok
    cmp     byte [es:UV_DIR], 1
    jne     .uc_st_pid_ok
    mov     bl, 0xE1
.uc_st_pid_ok:
    mov     bh, [es:UV_ADDR]
    mov     cx, 0x0100
    xor     si, si
    call    uhci_make_token
    xor     edx, edx
    mov     bl, 1
    call    uhci_write_td
    inc     di

    mov     cx, di
    call    uhci_run_tds
.uc_fail:
    pop     es
    popad
    ret

; Bulk xfer via caller-provided EDX phys buffer (AX=len <= 512, BL=dir_in).
uhci_bulk_xfer:
    pushad
    push    es
    mov     cx, EBDA_RSVD_SEG
    mov     es, cx
    mov     bp, ax
    mov     [es:UV_DIR], bl
    xor     di, di
    xor     si, si
    test    bl, bl
    jz      .ub_out
    mov     cl, [es:UV_EP_IN]
    mov     ch, [es:UV_TOG_IN]
    mov     al, [es:UV_MPS_IN]
    mov     [es:UV_BMPS], al
    jmp     .ub_loop_prep
.ub_out:
    mov     cl, [es:UV_EP_OUT]
    mov     ch, [es:UV_TOG_OUT]
    mov     al, [es:UV_MPS_OUT]
    mov     [es:UV_BMPS], al
.ub_loop_prep:
    test    al, al
    jnz     .ub_loop
    mov     byte [es:UV_BMPS], 64
.ub_loop:
    movzx   eax, byte [es:UV_BMPS]
    mov     bx, bp
    sub     bx, si
    cmp     bx, ax
    ja      .ub_part_ok
    mov     ax, bx
.ub_part_ok:
    mov     [es:UV_BPART], ax
    push    si
    mov     si, ax
    mov     bl, 0x69
    cmp     byte [es:UV_DIR], 1
    je      .ub_pid_ok
    mov     bl, 0xE1
.ub_pid_ok:
    mov     bh, [es:UV_ADDR]
    call    uhci_make_token
    mov     bl, 0
    pop     si
    push    ax
    mov     ax, si
    add     ax, [es:UV_BPART]
    cmp     ax, bp
    pop     ax
    jb      .ub_not_last
    mov     bl, 1
.ub_not_last:
    cmp     di, 31                          ; terminate batch at TD 31 before pool flush
    jne     .ub_not_cap_last
    mov     bl, 1
.ub_not_cap_last:
    call    uhci_write_td
    inc     di
    xor     ch, 1
    mov     ax, [es:UV_BPART]
    add     si, ax
    movzx   eax, ax
    add     edx, eax
    ; Flush batch at 32 TDs so MPS=8 never overflows UHCI_TD_OFF (32-slot pool)
    cmp     di, 32
    jb      .ub_chk_more
    push    cx
    push    edx
    mov     cx, di
    call    uhci_run_tds
    pop     edx
    pop     cx
    jc      .ub_fail
    xor     di, di
.ub_chk_more:
    cmp     si, bp
    jb      .ub_loop

    test    di, di
    jz      .ub_save_tog
    mov     cx, di
    call    uhci_run_tds
    jc      .ub_fail
.ub_save_tog:
    cmp     byte [es:UV_DIR], 1
    je      .ub_save_in
    mov     [es:UV_TOG_OUT], ch
    jmp     .ub_done
.ub_save_in:
    mov     [es:UV_TOG_IN], ch
.ub_done:
    pop     es
    popad
    clc
    ret
.ub_fail:
    pop     es
    popad
    stc
    ret

uhci_load_state:
    push    es
    push    bx
    push    ax
    xor     ax, ax
    mov     es, ax
    cmp     dl, [es:SCRATCH_UHCI_COUNT]
    jae     .uls_bad
    movzx   bx, dl
    shl     bx, 1
    mov     cx, EBDA_RSVD_SEG
    mov     es, cx
    mov     ax, [es:EBDA_UHCI_BARS_OFF + bx]
    test    ax, ax
    jz      .uls_bad
    mov     [es:UV_IO], ax
    movzx   bx, dh
    shl     bx, 3
    add     bx, EBDA_DRV_STATE_OFF
    mov     al, [es:bx + 0]
    mov     [es:UV_ADDR], al
    mov     al, [es:bx + 1]
    mov     [es:UV_EP_IN], al
    mov     al, [es:bx + 2]
    mov     [es:UV_EP_OUT], al
    mov     al, [es:bx + 3]
    mov     ah, al
    and     al, 1
    mov     [es:UV_TOG_IN], al
    shr     ah, 1
    and     ah, 1
    mov     [es:UV_TOG_OUT], ah
    mov     al, [es:bx + 6]
    mov     [es:UV_MPS_IN], al
    mov     al, [es:bx + 7]
    mov     [es:UV_MPS_OUT], al
    pop     ax
    pop     bx
    pop     es
    clc
    ret
.uls_bad:
    pop     ax
    pop     bx
    pop     es
    stc
    ret

uhci_save_toggles:
    push    es
    push    bx
    push    ax
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    movzx   bx, dh
    shl     bx, 3
    add     bx, EBDA_DRV_STATE_OFF
    mov     al, [es:UV_TOG_IN]
    and     al, 1
    mov     ah, [es:UV_TOG_OUT]
    and     ah, 1
    shl     ah, 1
    or      al, ah
    mov     [es:bx + 3], al
    pop     ax
    pop     bx
    pop     es
    ret

uhci_bot_data_in:
    push    eax
    push    bx
    push    ecx
    push    edx
    push    bp
    push    es
    mov     bp, ax
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     ecx, [es:UV_TAG]
    inc     ecx
    jnz     .ubd_tag_ok
    inc     ecx
.ubd_tag_ok:
    mov     [es:UV_TAG], ecx
    mov     dword [es:UHCI_BOUNCE_OFF + 0], 0x43425355
    mov     [es:UHCI_BOUNCE_OFF + 4], ecx
    movzx   eax, bp
    mov     [es:UHCI_BOUNCE_OFF + 8], eax
    mov     byte [es:UHCI_BOUNCE_OFF + 12], 0x80
    test    bp, bp
    jnz     .ubd_flags_ok
    mov     byte [es:UHCI_BOUNCE_OFF + 12], 0x00
.ubd_flags_ok:
    mov     byte [es:UHCI_BOUNCE_OFF + 13], 0
    mov     ax, 31
    xor     bl, bl
    mov     edx, UHCI_BOUNCE_PHYS
    call    uhci_bulk_xfer
    jc      .ubd_fail
    test    bp, bp
    jz      .ubd_done
    mov     ax, bp
    mov     bl, 1
    mov     edx, UHCI_BOUNCE_PHYS
    call    uhci_bulk_xfer
    jc      .ubd_fail
.ubd_done:
    pop     es
    pop     bp
    pop     edx
    pop     ecx
    pop     bx
    pop     eax
    clc
    ret
.ubd_fail:
    pop     es
    pop     bp
    pop     edx
    pop     ecx
    pop     bx
    pop     eax
    stc
    ret

uhci_wait_csw:
    push    es
    push    eax
    push    bx
    push    edx
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     dword [es:UHCI_CSW_OFF + 0], 0
    mov     ax, 13
    mov     bl, 1
    mov     edx, UHCI_CSW_PHYS
    call    uhci_bulk_xfer
    jc      .uwc_fail
    cmp     dword [es:UHCI_CSW_OFF + 0], 0x53425355
    jne     .uwc_fail
    mov     eax, [es:UV_TAG]
    cmp     [es:UHCI_CSW_OFF + 4], eax
    jne     .uwc_fail
    cmp     byte [es:UHCI_CSW_OFF + 12], 0
    jne     .uwc_fail
    pop     edx
    pop     bx
    pop     eax
    pop     es
    clc
    ret
.uwc_fail:
    pop     edx
    pop     bx
    pop     eax
    pop     es
    stc
    ret

; Read 1 512-byte sector at LBA EBX from controller DL, drive slot DH into ES:DI.
uhci_read_one_sector:
    pushad
    push    ds
    push    es
    call    uhci_load_state
    jc      .ur_fail
    call    uhci_setup_fl

    call    usb_get_drv_blk_size            ; EAX = 512, 1024, 2048, or 4096
    cmp     eax, 512
    ja      .ur_non512

    push    es
    push    di
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     di, UHCI_BOUNCE_OFF
    xor     eax, eax
    mov     cx, 8
    cld
    rep     stosd
    mov     byte [es:UHCI_BOUNCE_OFF + 14], 10
    mov     byte [es:UHCI_BOUNCE_OFF + 15], 0x28
    mov     eax, ebx
    bswap   eax
    mov     [es:UHCI_BOUNCE_OFF + 17], eax
    mov     byte [es:UHCI_BOUNCE_OFF + 23], 1
    mov     ax, 512
    call    uhci_bot_data_in
    pop     di
    pop     es
    jc      .ur_fail

    ; Verify CSW BEFORE copying sector data into caller ES:DI
    call    uhci_wait_csw
    jc      .ur_fail
    call    uhci_save_toggles

    push    si
    push    di
    push    cx
    mov     ax, EBDA_RSVD_SEG
    mov     ds, ax
    mov     si, UHCI_BOUNCE_OFF
    mov     cx, 128
    cld
    rep     movsd
    pop     cx
    pop     di
    pop     si
    pop     es
    pop     ds
    popad
    clc
    ret
.ur_fail:
    pop     es
    pop     ds
    popad
    stc
    ret

.ur_non512:
    call    enable_unreal_mode
    push    fs
    push    eax                             ; [sp] = blk_size
    call    usb_alloc_4k_bounce             ; EAX = 4 KiB bounce phys
    jc      .ur_n512_fail
    mov     esi, eax                        ; ESI = bounce phys
    pop     eax                             ; EAX = blk_size
    push    es
    push    di
    push    eax
    push    esi

    push    esi
    call    usb_blk_geom                    ; CL = shift, EDI = slice mask
    mov     edx, ebx
    and     edx, edi                        ; EDX = slice_idx
    shr     ebx, cl                         ; EBX = native LBA
    pop     esi

    push    edx                             ; save slice_idx
    push    eax                             ; save blk_size
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     di, UHCI_BOUNCE_OFF
    xor     eax, eax
    mov     cx, 8
    cld
    rep     stosd
    pop     eax                             ; EAX = blk_size
    mov     byte [es:UHCI_BOUNCE_OFF + 14], 10
    mov     byte [es:UHCI_BOUNCE_OFF + 15], 0x28
    mov     ecx, ebx
    bswap   ecx
    mov     [es:UHCI_BOUNCE_OFF + 17], ecx
    mov     byte [es:UHCI_BOUNCE_OFF + 23], 1

    ; Send CBW (31 B), read 1 native block (blk_size B) directly into bounce ESI, wait CSW.
    mov     bp, ax
    mov     ecx, [es:UV_TAG]
    inc     ecx
    jnz     .ur_n512_tag
    inc     ecx
.ur_n512_tag:
    mov     [es:UV_TAG], ecx
    mov     dword [es:UHCI_BOUNCE_OFF + 0], 0x43425355
    mov     [es:UHCI_BOUNCE_OFF + 4], ecx
    movzx   eax, bp
    mov     [es:UHCI_BOUNCE_OFF + 8], eax
    mov     byte [es:UHCI_BOUNCE_OFF + 12], 0x80
    mov     byte [es:UHCI_BOUNCE_OFF + 13], 0
    mov     ax, 31
    xor     bl, bl
    mov     edx, UHCI_BOUNCE_PHYS
    call    uhci_bulk_xfer
    jc      .ur_n512_fail_pop
    mov     ax, bp
    mov     bl, 1
    mov     edx, esi
    call    uhci_bulk_xfer
    jc      .ur_n512_fail_pop
    call    uhci_wait_csw
    jc      .ur_n512_fail_pop
    call    uhci_save_toggles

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
.ur_n512_cp:
    a32 mov eax, [fs:esi]
    a32 mov [fs:edi], eax
    add     esi, 4
    add     edi, 4
    dec     cx
    jnz     .ur_n512_cp
    pop     fs
    pop     es
    pop     ds
    popad
    clc
    ret
.ur_n512_fail_pop:
    add     sp, 12                          ; slice(4) + bounce(4) + blk_size(4)
    pop     di
    pop     es
    pop     fs
    jmp     .ur_fail
.ur_n512_fail:
    add     sp, 4
    pop     fs
    jmp     .ur_fail

uhci_init:
    pushad
    push    ds
    push    es
    xor     ax, ax
    mov     es, ax
    mov     byte [es:SCRATCH_UHCI_FOUND_DRV], 0
    movzx   ecx, byte [es:SCRATCH_UHCI_COUNT]
    test    ecx, ecx
    jz      .ui_done

    call    uhci_setup_fl
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     dword [es:UV_TAG], 1

    xor     si, si
.ui_ctrl_loop:
    xor     ax, ax
    mov     es, ax
    cmp     si, cx
    jae     .ui_done
    push    cx
    push    si
    mov     bx, si
    shl     bx, 1
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     dx, [es:EBDA_UHCI_BARS_OFF + bx]
    test    dx, dx
    jz      .ui_next_ctrl

    mov     [es:UV_IO], dx
    mov     byte [es:UV_MPS0], 8

    mov     ax, 0x0004
    out     dx, ax
    mov     eax, 20
    call    ehci_delay_ms
    mov     ax, 0x0002
    out     dx, ax
    push    cx
    mov     cx, 50
.ui_wait_rst:
    in      ax, dx
    test    ax, 0x0002
    jz      .ui_rst_ok
    mov     eax, 1
    call    ehci_delay_ms
    loop    .ui_wait_rst
.ui_rst_ok:
    pop     cx
    xor     ax, ax
    out     dx, ax
    add     dx, 0x04
    out     dx, ax
    add     dx, 0x08
    mov     al, 0x40
    out     dx, al

    mov     byte [es:UV_PORT_ADDR], 1
    xor     bl, bl
.ui_port_loop:
    cmp     bl, 2
    jae     .ui_next_ctrl
    push    bx
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     dx, [es:UV_IO]
    add     dx, 0x10
    movzx   ax, bl
    shl     ax, 1
    add     dx, ax
    in      ax, dx
    test    ax, 0x0001
    jz      .ui_next_port
    test    ax, 0x0100
    jnz     .ui_next_port

    mov     ax, 0x0200
    out     dx, ax
    mov     eax, 50
    call    ehci_delay_ms
    xor     ax, ax
    out     dx, ax
    mov     eax, 2
    call    ehci_delay_ms
    mov     ax, 0x000E
    out     dx, ax
    mov     eax, 4
    call    ehci_delay_ms
    in      ax, dx
    test    ax, 0x0004
    jz      .ui_next_port

    mov     al, [es:UV_PORT_ADDR]
    mov     byte [es:UV_ADDR], 0
    mov     byte [es:UHCI_SETUP_OFF + 0], 0x00
    mov     byte [es:UHCI_SETUP_OFF + 1], 0x05
    mov     [es:UHCI_SETUP_OFF + 2], al
    mov     byte [es:UHCI_SETUP_OFF + 3], 0
    mov     dword [es:UHCI_SETUP_OFF + 4], 0
    xor     ax, ax
    xor     bl, bl
    call    uhci_ctrl_xfer
    jc      .ui_next_port
    mov     eax, 4
    call    ehci_delay_ms

    mov     al, [es:UV_PORT_ADDR]
    mov     [es:UV_ADDR], al

    mov     byte [es:UHCI_SETUP_OFF + 0], 0x80
    mov     byte [es:UHCI_SETUP_OFF + 1], 0x06
    mov     word [es:UHCI_SETUP_OFF + 2], 0x0200
    mov     word [es:UHCI_SETUP_OFF + 4], 0x0000
    mov     word [es:UHCI_SETUP_OFF + 6], 9
    mov     ax, 9
    mov     bl, 1
    call    uhci_ctrl_xfer
    jc      .ui_next_port
    mov     ax, [es:UHCI_BOUNCE_OFF + 2]
    cmp     ax, 9
    jb      .ui_next_port
    cmp     ax, 512
    jbe     .ui_tot_ok
    mov     ax, 512
.ui_tot_ok:
    mov     [es:UHCI_SETUP_OFF + 6], ax
    mov     bl, 1
    call    uhci_ctrl_xfer
    jc      .ui_next_port

    mov     bp, ax
    mov     al, [es:UHCI_BOUNCE_OFF + 5]
    test    al, al
    jnz     .ui_cfg_nz
    mov     al, 1
.ui_cfg_nz:
    mov     [es:UV_CFGVAL], al
    mov     byte [es:UV_EP_IN], 0
    mov     byte [es:UV_EP_OUT], 0
    mov     byte [es:UV_MPS_IN], 64
    mov     byte [es:UV_MPS_OUT], 64
    xor     di, di
    xor     al, al
.ui_parse:
    mov     dx, di
    add     dx, 2
    cmp     dx, bp
    ja      .ui_parse_done
    movzx   dx, byte [es:UHCI_BOUNCE_OFF + di]
    cmp     dx, 2
    jb      .ui_parse_done
    mov     bx, di
    add     bx, dx
    cmp     bx, bp
    ja      .ui_parse_done
    mov     bh, [es:UHCI_BOUNCE_OFF + di + 1]
    cmp     bh, 0x04
    jne     .ui_chk_ep
    cmp     dx, 9
    jb      .ui_parse_next
    cmp     byte [es:UV_EP_IN], 0
    je      .ui_if_reset
    cmp     byte [es:UV_EP_OUT], 0
    jne     .ui_parse_done
.ui_if_reset:
    mov     byte [es:UV_EP_IN], 0
    mov     byte [es:UV_EP_OUT], 0
    xor     al, al
    cmp     byte [es:UHCI_BOUNCE_OFF + di + 5], 0x08
    jne     .ui_parse_next
    cmp     byte [es:UHCI_BOUNCE_OFF + di + 6], 0x06
    jne     .ui_parse_next
    cmp     byte [es:UHCI_BOUNCE_OFF + di + 7], 0x50
    jne     .ui_parse_next
    mov     al, 1
    jmp     .ui_parse_next
.ui_chk_ep:
    cmp     bh, 0x05
    jne     .ui_parse_next
    test    al, al
    jz      .ui_parse_next
    cmp     dx, 7
    jb      .ui_parse_next
    mov     bl, [es:UHCI_BOUNCE_OFF + di + 3]
    and     bl, 3
    cmp     bl, 2
    jne     .ui_parse_next
    mov     bl, [es:UHCI_BOUNCE_OFF + di + 2]
    mov     cx, [es:UHCI_BOUNCE_OFF + di + 4]
    and     cx, 0x07FF
    test    cx, cx
    jnz     .ui_mps_nz
    mov     cl, 64
.ui_mps_nz:
    cmp     cx, 64
    jbe     .ui_mps_ok
    mov     cl, 64
.ui_mps_ok:
    test    bl, 0x80
    jz      .ui_ep_out
    and     bl, 0x0F
    mov     [es:UV_EP_IN], bl
    mov     [es:UV_MPS_IN], cl
    jmp     .ui_parse_next
.ui_ep_out:
    and     bl, 0x0F
    mov     [es:UV_EP_OUT], bl
    mov     [es:UV_MPS_OUT], cl
.ui_parse_next:
    add     di, dx
    jmp     .ui_parse
.ui_parse_done:
    cmp     byte [es:UV_EP_IN], 0
    je      .ui_next_port
    cmp     byte [es:UV_EP_OUT], 0
    je      .ui_next_port

    mov     al, [es:UV_CFGVAL]
    mov     byte [es:UHCI_SETUP_OFF + 0], 0x00
    mov     byte [es:UHCI_SETUP_OFF + 1], 0x09
    mov     [es:UHCI_SETUP_OFF + 2], al
    mov     byte [es:UHCI_SETUP_OFF + 3], 0
    mov     dword [es:UHCI_SETUP_OFF + 4], 0
    xor     ax, ax
    xor     bl, bl
    call    uhci_ctrl_xfer
    jc      .ui_next_port

    mov     byte [es:UV_TOG_IN], 0
    mov     byte [es:UV_TOG_OUT], 0

    mov     cx, 5
.ui_tur_loop:
    push    cx
    mov     di, UHCI_BOUNCE_OFF
    xor     eax, eax
    mov     cx, 8
    cld
    rep     stosd
    mov     byte [es:UHCI_BOUNCE_OFF + 14], 6
    xor     ax, ax
    call    uhci_bot_data_in
    jc      .ui_tur_retry
    call    uhci_wait_csw
    jnc     .ui_tur_ok
.ui_tur_retry:
    mov     eax, 20
    call    ehci_delay_ms
    pop     cx
    loop    .ui_tur_loop
    jmp     .ui_rc10
.ui_tur_ok:
    pop     cx

.ui_rc10:
    mov     di, UHCI_BOUNCE_OFF
    xor     eax, eax
    mov     cx, 8
    cld
    rep     stosd
    mov     byte [es:UHCI_BOUNCE_OFF + 14], 10
    mov     byte [es:UHCI_BOUNCE_OFF + 15], 0x25
    mov     ax, 8
    call    uhci_bot_data_in
    jc      .ui_next_port
    mov     eax, [es:UHCI_BOUNCE_OFF + 4]
    bswap   eax
    push    eax
    call    uhci_wait_csw
    pop     eax
    jc      .ui_next_port
    call    usb_validate_blk_size
    jc      .ui_next_port
    cmp     eax, 512
    jbe     .ui_rc_ok
    push    eax
    call    usb_alloc_4k_bounce
    pop     eax
    jc      .ui_next_port
.ui_rc_ok:
    mov     ecx, eax                        ; EBDA_DRV_ARG_OFF = logical block size

    mov     di, sp
    mov     bx, [ss:di + 0]                 ; saved port bx
    mov     al, DRV_TYPE_USB_UHCI
    mov     ah, bl
    mov     bh, [ss:di + 2]                 ; ctrl idx (saved si low byte)
    call    register_drive_ex
    jc      .ui_next_port

    movzx   di, dl
    sub     di, 0x80
    shl     di, 3
    add     di, EBDA_DRV_STATE_OFF
    mov     al, [es:UV_ADDR]
    mov     [es:di + 0], al
    mov     al, [es:UV_EP_IN]
    mov     [es:di + 1], al
    mov     al, [es:UV_EP_OUT]
    mov     [es:di + 2], al
    mov     al, [es:UV_TOG_IN]
    mov     ah, [es:UV_TOG_OUT]
    shl     ah, 1
    or      al, ah
    mov     [es:di + 3], al
    mov     word [es:di + 4], 512
    mov     al, [es:UV_MPS_IN]
    mov     [es:di + 6], al
    mov     al, [es:UV_MPS_OUT]
    mov     [es:di + 7], al
    inc     byte [es:UV_PORT_ADDR]

    xor     ax, ax
    mov     es, ax
    mov     byte [es:SCRATCH_UHCI_FOUND_DRV], 1

.ui_next_port:
    pop     bx
    inc     bl
    jmp     .ui_port_loop

.ui_next_ctrl:
    pop     si
    pop     cx
    inc     si
    jmp     .ui_ctrl_loop

.ui_done:
    xor     ax, ax
    mov     es, ax
    cmp     byte [es:SCRATCH_UHCI_FOUND_DRV], 1
    je      .ui_ok
    pop     es
    pop     ds
    popad
    stc
    ret
.ui_ok:
    pop     es
    pop     ds
    popad
    clc
    ret
