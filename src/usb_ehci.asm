; Multi-controller USB EHCI host controller and Bulk-Only Transport (BOT) SCSI READ(10) driver.
; Scans ALL discovered EHCI controllers and ALL connected ports, registering every Mass Storage
; device into INT 13h (0x80..0xFF) with per-drive state in EBDA_DRV_STATE_OFF.

BITS 16

; Shared USB helpers (used by EHCI, xHCI, UHCI, OHCI)
; Validate logical block size in EAX (accepts 512, 1024, 2048, or 4096). Returns CF=0 if valid.
usb_validate_blk_size:
    cmp     eax, 512
    je      .vbs_ok
    cmp     eax, 1024
    je      .vbs_ok
    cmp     eax, 2048
    je      .vbs_ok
    cmp     eax, 4096
    je      .vbs_ok
    stc
    ret
.vbs_ok:
    clc
    ret

; Compute shift CL and slice mask EDI for native block size EAX (1024/2048/4096).
usb_blk_geom:
    mov     edi, eax
    shr     edi, 9
    dec     edi                             ; 1, 3, or 7
    mov     cl, 1
    cmp     edi, 1
    je      .ubg_ok
    mov     cl, 2
    cmp     edi, 3
    je      .ubg_ok
    mov     cl, 3
.ubg_ok:
    ret

; Read per-drive logical block size for slot DH (0..127) into EAX (0 -> 512).
usb_get_drv_blk_size:
    push    es
    push    bx
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    movzx   bx, dh
    shl     bx, 2
    mov     eax, [es:EBDA_DRV_ARG_OFF + bx]
    test    eax, eax
    jnz     .ugb_ok
    mov     eax, 512
.ugb_ok:
    pop     bx
    pop     es
    ret

; Ensure a 4 KiB-aligned Reserved bounce page exists (carved once from E820 usable low RAM during *_init).
; Returns CF=0, EAX=phys addr on success.
usb_alloc_4k_bounce:
    push    ebx
    push    ecx
    push    edx
    push    esi
    push    edi
    push    es

    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     eax, [es:EBDA_USB_4K_BOUNCE_OFF]
    test    eax, eax
    jnz     .uab_ok

    xor     bx, bx
    mov     es, bx
    movzx   esi, word [es:SCRATCH_E820_COUNT]
    cmp     esi, EBDA_E820_MAX_ENTRIES
    jae     .uab_fail

    mov     bx, EBDA_RSVD_SEG
    mov     es, bx
    mov     edi, EBDA_E820_OFF
    xor     ebx, ebx
.uab_scan:
    cmp     ebx, esi
    jae     .uab_fail
    cmp     dword [es:edi + 16], 1          ; usable
    jne     .uab_next
    cmp     dword [es:edi + 4], 0           ; < 4 GiB
    jne     .uab_next
    cmp     dword [es:edi + 0], 0x00100000  ; extended low RAM
    jne     .uab_next
    cmp     dword [es:edi + 12], 0
    jne     .uab_next
    mov     edx, [es:edi + 8]
    cmp     edx, 0x00401000                 ; keep >= 4 MiB usable RAM
    jb      .uab_fail
    sub     edx, 4096
    and     edx, 0xFFFFF000
    mov     [es:edi + 8], edx
    add     edx, 0x00100000                 ; EDX = carved 4 KiB page
    ; Shift subsequent E820 entries right by 1 slot to insert Type 2 Reserved ascending
    push    esi
    push    edi
    push    edx
    mov     ecx, esi
    sub     ecx, ebx
    dec     ecx
    jz      .uab_shifted
    imul    esi, esi, 20
    add     esi, EBDA_E820_OFF
.uab_shift_loop:
    push    ecx
    mov     ecx, 5
.uab_shift_dw:
    sub     esi, 4
    mov     eax, [es:esi]
    mov     [es:esi + 20], eax
    loop    .uab_shift_dw
    pop     ecx
    loop    .uab_shift_loop
.uab_shifted:
    pop     edx
    pop     edi
    pop     esi
    add     edi, 20
    mov     dword [es:edi + 0], edx
    mov     dword [es:edi + 4], 0
    mov     dword [es:edi + 8], 4096
    mov     dword [es:edi + 12], 0
    mov     dword [es:edi + 16], 2          ; Reserved
    mov     [es:EBDA_USB_4K_BOUNCE_OFF], edx
    xor     bx, bx
    mov     es, bx
    inc     word [es:SCRATCH_E820_COUNT]
    mov     eax, edx
.uab_ok:
    pop     es
    pop     edi
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    clc
    ret
.uab_next:
    add     edi, 20
    inc     ebx
    jmp     .uab_scan
.uab_fail:
    pop     es
    pop     edi
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    stc
    ret

; Hardware-paced millisecond delay via PIT Channel 2 Mode 0 (1,193,182 Hz, 1193 ticks/ms).
; Reuses acpi_delay_pit2_counts (does not disturb PIT Ch0 or enable PC speaker).
ehci_delay_ms:
    push    eax
    push    ecx
    mov     ecx, eax
    test    ecx, ecx
    jz      .d_done
.d_ms_loop:
    push    ecx
    mov     cx, 1193                        ; ~1.000 ms at 1,193,182 Hz
    call    acpi_delay_pit2_counts
    pop     ecx
    dec     ecx
    jnz     .d_ms_loop
.d_done:
    pop     ecx
    pop     eax
    ret

; Load EHCI BAR0 for controller index BH into ESI. Returns CF=1 if invalid.
ehci_get_ctrl_bar:
    push    es
    push    bx
    xor     ax, ax
    mov     es, ax
    cmp     bh, [es:SCRATCH_USB_COUNT]
    jae     .ec_bad
    movzx   bx, bh
    shl     bx, 2
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     esi, [es:EBDA_EHCI_BARS_OFF + bx]
    test    esi, esi
    jz      .ec_bad
    pop     bx
    pop     es
    clc
    ret
.ec_bad:
    pop     bx
    pop     es
    stc
    ret

; Probe ALL EHCI controllers and ALL High-Speed Mass Storage ports.
; Returns CF=0 if at least one USB BOT drive was registered.
usb_init:
    pushad
    push    es
    push    fs

    xor     ax, ax
    mov     es, ax
    mov     byte [es:SCRATCH_EHCI_FOUND_DRV], 0

    cmp     byte [es:SCRATCH_USB_COUNT], 0
    je      .ehci_none

    call    enable_unreal_mode

    xor     ebp, ebp                        ; total registered EHCI BOT drives
    xor     bh, bh                          ; controller index
.ctrl_loop:
    cmp     bh, [es:SCRATCH_USB_COUNT]
    jae     .ctrl_done
    mov     dl, 1                           ; USB address 1..127 per controller (independent buses)

    ; Record controller index before lookup so .next_ctrl always advances properly
    mov     [es:SCRATCH_USB_CUR_CTRL], bh
    call    ehci_get_ctrl_bar
    jc      .next_ctrl

    mov     [es:SCRATCH_USB_BAR0], esi

    ; Operational registers = BAR0 + CAPLENGTH (+0x00)
    a32 movzx eax, byte [fs:esi + 0x00]
    add     eax, esi
    mov     [es:SCRATCH_USB_OPREGS], eax

    ; BIOS->OS ownership handoff via HCCPARAMS.EECP (USBLEGSUP ID=1)
    push    bx
    push    ecx
    push    edx
    push    esi
    a32 mov eax, [fs:esi + 0x08]            ; HCCPARAMS
    shr     eax, 8
    and     eax, 0xFF                       ; EECP offset
    cmp     eax, 0x40
    jb      .eh_ho_done
    mov     bl, [es:SCRATCH_USB_CUR_CTRL]
    movzx   bx, bl
    shl     bx, 1
    push    es
    mov     cx, EBDA_RSVD_SEG
    mov     es, cx
    movzx   esi, word [es:EBDA_EHCI_BDF_OFF + bx]
    pop     es
    shl     esi, 8
    or      esi, 0x80000000
    mov     bx, 16
.eh_eecp_loop:
    cmp     eax, 0xFC
    ja      .eh_ho_done
    dec     bx
    jz      .eh_ho_done
    mov     edx, eax
    or      eax, esi
    call    pci_read_dword
    cmp     al, 1                           ; USBLEGSUP
    je      .eh_legsup
    movzx   eax, ah
    test    eax, eax
    jz      .eh_ho_done
    jmp     .eh_eecp_loop
.eh_legsup:
    test    eax, 0x00010000                 ; HC BIOS Owned Semaphore
    jz      .eh_ho_done
    mov     ecx, eax
    or      ecx, 0x01000000                 ; set HC OS Owned Semaphore
    mov     eax, esi
    or      eax, edx
    call    pci_write_dword
    mov     cx, 50
.eh_ho_wait:
    mov     eax, esi
    or      eax, edx
    call    pci_read_dword
    test    eax, 0x00010000
    jz      .eh_ho_done
    mov     eax, 10
    call    ehci_delay_ms
    loop    .eh_ho_wait
.eh_ho_done:
    pop     esi
    pop     edx
    pop     ecx
    pop     bx

    ; Halt and HCRESET controller before programming CONFIGFLAG/USBCMD
    mov     eax, [es:SCRATCH_USB_OPREGS]
    a32 mov ecx, [fs:eax + 0x00]
    and     ecx, ~0x00000031                ; clear RS, PSE, ASE
    a32 mov [fs:eax + 0x00], ecx
    push    ecx
    mov     ecx, 50
.eh_wait_halt:
    a32 mov edx, [fs:eax + 0x04]
    test    edx, 0x00001000                 ; HCHalted
    jnz     .eh_halted
    push    eax
    mov     eax, 1
    call    ehci_delay_ms
    pop     eax
    loop    .eh_wait_halt
.eh_halted:
    pop     ecx
    a32 mov dword [fs:eax + 0x00], 0x00000002 ; HCRESET
    mov     ecx, 50
.eh_wait_rst:
    a32 mov edx, [fs:eax + 0x00]
    test    edx, 0x00000002
    jz      .eh_rst_ok
    push    eax
    mov     eax, 1
    call    ehci_delay_ms
    pop     eax
    loop    .eh_wait_rst
.eh_rst_ok:
    a32 mov dword [fs:eax + 0x08], 0x00000000 ; disable USBINTR

    ; Route ports to EHCI (CONFIGFLAG +0x40 = 1) and zero 64-bit segment (+0x10)
    a32 mov dword [fs:eax + 0x40], 0x00000001
    a32 mov dword [fs:eax + 0x10], 0x00000000

    ; Start controller (USBCMD Run/Stop bit 0)
    a32 mov ecx, [fs:eax + 0x00]
    or      ecx, 0x00000001
    a32 mov [fs:eax + 0x00], ecx

    ; N_PORTS from HCSPARAMS (+0x04 bits 3:0)
    a32 mov ecx, [fs:esi + 0x04]
    and     ecx, 0x0F
    test    ecx, ecx
    jz      .next_ctrl

    xor     ebx, ebx                        ; port index 0..N_PORTS-1
.port_scan:
    cmp     ebx, ecx
    jae     .next_ctrl
    test    dl, 0x80                        ; USB addresses 1..127 per controller
    jnz     .next_ctrl

    mov     edi, ebx
    shl     edi, 2
    add     edi, [es:SCRATCH_USB_OPREGS]
    add     edi, 0x44                       ; PORTSC[port]

    a32 mov eax, [fs:edi]
    test    al, 0x01                        ; Current Connect Status
    jz      .next_port

    ; Clear PE (bit 2) and assert Port Reset (bit 8) while leaving W1C bits (1, 3, 5) clear
    and     eax, ~0x002E
    or      eax, 0x00000100
    a32 mov [fs:edi], eax

    mov     eax, 50                         ; USB 2.0 TDRST >= 50 ms
    call    ehci_delay_ms

    a32 mov eax, [fs:edi]
    and     eax, ~0x0000012A
    a32 mov [fs:edi], eax

    push    ecx
    mov     ecx, 20
.wait_pr_clr:
    a32 mov eax, [fs:edi]
    test    eax, 0x00000100
    jz      .pr_clr_ok
    mov     eax, 1
    call    ehci_delay_ms
    loop    .wait_pr_clr
.pr_clr_ok:
    mov     ecx, 20
.wait_enable:
    a32 mov eax, [fs:edi]
    test    al, 0x04                        ; Port Enabled
    jnz     .port_ready_pop
    mov     eax, 1
    call    ehci_delay_ms
    dec     ecx
    jnz     .wait_enable
    pop     ecx
    jmp     .next_port                      ; not High-Speed (FS/LS handed off or ignored)

.port_ready_pop:
    pop     ecx
    mov     [es:SCRATCH_USB_PORTSC], edi
    mov     byte [es:SCRATCH_USB_ADDR], 0
    mov     byte [es:SCRATCH_USB_TOGGLE_IN], 0
    mov     byte [es:SCRATCH_USB_TOGGLE_OUT], 0
    mov     byte [es:SCRATCH_USB_EP_IN], 1
    mov     byte [es:SCRATCH_USB_EP_OUT], 2
    mov     word [es:SCRATCH_USB_MPS_IN], 512
    mov     word [es:SCRATCH_USB_MPS_OUT], 512
    mov     byte [es:SCRATCH_USB_CFG_VAL], 1

    ; Assign unique USB address DL and configure BOT interface
    push    ecx
    push    ebx
    push    edx
    mov     al, dl
    call    usb_set_configuration_addr
    jc      .enum_fail_pop

    call    usb_test_unit_ready
    call    ehci_read_capacity
    jc      .enum_fail_pop
    cmp     eax, 512
    jbe     .eh_rc_ok
    push    eax
    call    usb_alloc_4k_bounce
    pop     eax
    jc      .enum_fail_pop
.eh_rc_ok:
    pop     edx
    pop     ebx
    pop     ecx

    ; Register discovered USB Mass Storage device in INT 13h
    push    ecx
    push    edx
    push    ebx
    mov     ecx, eax                        ; EBDA_DRV_ARG_OFF = logical block size (512/1024/2048/4096)
    mov     al, DRV_TYPE_USB_BOT
    mov     ah, bl                          ; port#
    mov     bh, [es:SCRATCH_USB_CUR_CTRL]   ; restore controller index (EBX holds port#)
    call    register_drive_ex
    pop     ebx
    jc      .reg_usb_full

    ; Save per-drive USB state into EBDA_DRV_STATE_OFF + slot * 8
    ; [0]=addr, [1]=ep_in, [2]=ep_out, [3]=toggles(in:b0|out:b1), [4..5]=mps_in, [6..7]=mps_out
    push    es
    movzx   si, dl
    sub     si, 0x80
    shl     si, 3
    add     si, EBDA_DRV_STATE_OFF
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    push    ds
    xor     ax, ax
    mov     ds, ax
    mov     al, [ds:SCRATCH_USB_ADDR]
    mov     [es:si + 0], al
    mov     al, [ds:SCRATCH_USB_EP_IN]
    mov     [es:si + 1], al
    mov     al, [ds:SCRATCH_USB_EP_OUT]
    mov     [es:si + 2], al
    mov     al, [ds:SCRATCH_USB_TOGGLE_IN]
    and     al, 1
    mov     ah, [ds:SCRATCH_USB_TOGGLE_OUT]
    and     ah, 1
    shl     ah, 1
    or      al, ah
    mov     [es:si + 3], al
    mov     ax, [ds:SCRATCH_USB_MPS_IN]
    mov     [es:si + 4], ax
    mov     ax, [ds:SCRATCH_USB_MPS_OUT]
    mov     [es:si + 6], ax
    pop     ds
    pop     es

    pop     edx
    pop     ecx
    inc     dl
    inc     ebp
    jmp     .next_port

.reg_usb_full:
    pop     edx
    pop     ecx
    jmp     .ctrl_done

.enum_fail_pop:
    pop     edx
    pop     ebx
    pop     ecx
    inc     dl                              ; never reuse address after possible SET_ADDRESS

.next_port:
    inc     ebx
    jmp     .port_scan

.next_ctrl:
    mov     bh, [es:SCRATCH_USB_CUR_CTRL]
    inc     bh
    jmp     .ctrl_loop

.ctrl_done:
    test    ebp, ebp
    jz      .ehci_none
    mov     byte [es:SCRATCH_EHCI_FOUND_DRV], 1
    pop     fs
    pop     es
    popad
    clc
    ret

.ehci_none:
    pop     fs
    pop     es
    popad
    stc
    ret

; Load per-drive EHCI state for INT 13h slot BL (0..127) and controller BH into scratch vars.
ehci_load_drive_state:
    push    es
    push    ds
    push    si
    push    ax
    xor     ax, ax
    mov     es, ax
    call    ehci_get_ctrl_bar
    jc      .lds_fail
    mov     [es:SCRATCH_USB_CUR_CTRL], bh
    mov     [es:SCRATCH_USB_BAR0], esi
    a32 movzx eax, byte [fs:esi + 0x00]
    add     eax, esi
    mov     [es:SCRATCH_USB_OPREGS], eax

    movzx   si, bl
    shl     si, 3
    add     si, EBDA_DRV_STATE_OFF
    mov     ax, EBDA_RSVD_SEG
    mov     ds, ax
    mov     al, [ds:si + 0]
    mov     [es:SCRATCH_USB_ADDR], al
    mov     al, [ds:si + 1]
    mov     [es:SCRATCH_USB_EP_IN], al
    mov     al, [ds:si + 2]
    mov     [es:SCRATCH_USB_EP_OUT], al
    mov     al, [ds:si + 3]
    mov     ah, al
    and     ah, 1
    mov     [es:SCRATCH_USB_TOGGLE_IN], ah
    shr     al, 1
    and     al, 1
    mov     [es:SCRATCH_USB_TOGGLE_OUT], al
    mov     ax, [ds:si + 4]
    mov     [es:SCRATCH_USB_MPS_IN], ax
    mov     ax, [ds:si + 6]
    mov     [es:SCRATCH_USB_MPS_OUT], ax
    pop     ax
    pop     si
    pop     ds
    pop     es
    clc
    ret
.lds_fail:
    pop     ax
    pop     si
    pop     ds
    pop     es
    stc
    ret

; Save updated bulk data toggles back into EBDA_DRV_STATE_OFF for slot BL (0..127).
ehci_save_drive_toggles:
    push    es
    push    ds
    push    si
    push    ax
    xor     ax, ax
    mov     ds, ax
    mov     al, [ds:SCRATCH_USB_TOGGLE_IN]
    and     al, 1
    mov     ah, [ds:SCRATCH_USB_TOGGLE_OUT]
    and     ah, 1
    shl     ah, 1
    or      al, ah
    movzx   si, bl
    shl     si, 3
    add     si, EBDA_DRV_STATE_OFF
    mov     dx, EBDA_RSVD_SEG
    mov     es, dx
    mov     [es:si + 3], al
    pop     ax
    pop     si
    pop     ds
    pop     es
    ret

; Send SCSI TEST UNIT READY (0x00) up to 5 times to clear Unit Attention
usb_test_unit_ready:
    pushad
    push    es
    xor     ax, ax
    mov     es, ax

    mov     di, USB_TUR_RETRIES
.tur_loop:
    mov     esi, EHCI_CBW_ADDR
    a32 mov dword [fs:esi + 0x00], 0x43425355
    a32 mov dword [fs:esi + 0x04], 0x00000002
    a32 mov dword [fs:esi + 0x08], 0
    a32 mov byte  [fs:esi + 0x0C], 0
    a32 mov byte  [fs:esi + 0x0D], 0
    a32 mov byte  [fs:esi + 0x0E], 6
    a32 mov dword [fs:esi + 0x0F], 0
    a32 mov word  [fs:esi + 0x13], 0

    mov     al, 0
    mov     cx, 31
    mov     edx, EHCI_CBW_ADDR
    mov     bl, [es:SCRATCH_USB_EP_OUT]
    call    ehci_exec_transfer
    jc      .tur_retry

    mov     al, 1
    mov     cx, 13
    mov     edx, EHCI_CSW_ADDR
    mov     bl, [es:SCRATCH_USB_EP_IN]
    call    ehci_exec_transfer
    jc      .tur_retry

    a32 mov al, byte [fs:EHCI_CSW_ADDR + 12]
    test    al, al
    jz      .tur_done

.tur_retry:
    mov     eax, 10
    call    ehci_delay_ms
    dec     di
    jnz     .tur_loop

.tur_done:
    pop     es
    popad
    ret

; Issue SCSI READ CAPACITY(10) (0x25) over EHCI BOT.
; Returns CF=0, EAX=logical block size (512/1024/2048/4096).
ehci_read_capacity:
    push    ebx
    push    ecx
    push    edx
    push    esi
    push    di
    push    es
    xor     ax, ax
    mov     es, ax
    mov     di, USB_TUR_RETRIES
.erc_loop:
    mov     esi, EHCI_CBW_ADDR
    a32 mov dword [fs:esi + 0x00], 0x43425355
    a32 mov dword [fs:esi + 0x04], 0x00000003
    a32 mov dword [fs:esi + 0x08], 8
    a32 mov byte  [fs:esi + 0x0C], 0x80
    a32 mov byte  [fs:esi + 0x0D], 0
    a32 mov byte  [fs:esi + 0x0E], 10
    a32 mov byte  [fs:esi + 0x0F], 0x25
    a32 mov dword [fs:esi + 0x10], 0
    a32 mov dword [fs:esi + 0x14], 0
    a32 mov word  [fs:esi + 0x18], 0

    mov     al, 0
    mov     cx, 31
    mov     edx, EHCI_CBW_ADDR
    mov     bl, [es:SCRATCH_USB_EP_OUT]
    call    ehci_exec_transfer
    jc      .erc_retry

    mov     al, 1
    mov     cx, 8
    mov     edx, EHCI_CSW_ADDR
    mov     bl, [es:SCRATCH_USB_EP_IN]
    call    ehci_exec_transfer
    jc      .erc_retry

    a32 mov eax, [fs:EHCI_CSW_ADDR + 4]
    bswap   eax
    push    eax

    mov     al, 1
    mov     cx, 13
    mov     edx, EHCI_CSW_ADDR
    mov     bl, [es:SCRATCH_USB_EP_IN]
    call    ehci_exec_transfer
    pop     eax
    jc      .erc_retry

    a32 mov dl, byte [fs:EHCI_CSW_ADDR + 12]
    test    dl, dl
    jnz     .erc_retry
    call    usb_validate_blk_size
    jnc     .erc_ok
    jmp     .erc_fail
.erc_retry:
    mov     eax, 10
    call    ehci_delay_ms
    dec     di
    jnz     .erc_loop
.erc_fail:
    pop     es
    pop     di
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    stc
    ret
.erc_ok:
    pop     es
    pop     di
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    clc
    ret

; Read sectors using SCSI READ(10) over EHCI BOT.
; Inputs: EBX=LBA, CX=count (1..128), ES:DI=dst buffer, DL=ctrl_idx, DH=drv_slot(0..127).
usb_read_sectors:
    pushad
    push    ds
    push    es
    push    fs

    call    enable_unreal_mode

    mov     ax, es
    movzx   eax, ax
    shl     eax, 4
    movzx   esi, di
    add     eax, esi
    mov     ebp, eax                        ; physical dst buffer

    push    dx                              ; save DH=drv_slot, DL=ctrl_idx
    push    ebx
    mov     bh, dl
    mov     bl, dh
    call    ehci_load_drive_state
    pop     ebx
    pop     dx
    jc      .read_bad_ctrl

    xor     ax, ax
    mov     es, ax

    call    usb_get_drv_blk_size            ; EAX = 512, 1024, 2048, or 4096
    cmp     eax, 512
    ja      .eh_non512_start

.chunk_loop:
    test    cx, cx
    jz      .all_chunks_done
    mov     ax, cx
    cmp     ax, 8                           ; max 8 sectors (4 KiB) per qTD transfer (avoids 16-bit cx overflow & missing page2..4)
    jbe     .chunk_ok
    mov     ax, 8
.chunk_ok:
    sub     cx, ax
    push    cx                              ; [sp+12] = remaining sectors
    push    ebp                             ; [sp+8]  = cur phys dst
    push    ebx                             ; [sp+4]  = cur LBA
    push    dx                              ; [sp+2]  = DH=slot, DL=ctrl
    mov     cx, ax
    push    word USB_READ_RETRIES           ; [sp]    = retry limit
.retry_read_loop:
    mov     esi, EHCI_CBW_ADDR

    a32 mov dword [fs:esi + 0x00], 0x43425355
    a32 mov dword [fs:esi + 0x04], 0x00000001
    movzx   eax, cx
    shl     eax, 9
    a32 mov [fs:esi + 0x08], eax
    a32 mov byte [fs:esi + 0x0C], 0x80
    a32 mov byte [fs:esi + 0x0D], 0
    a32 mov byte [fs:esi + 0x0E], 10
    a32 mov byte [fs:esi + 0x0F], 0x28
    a32 mov byte [fs:esi + 0x10], 0

    bswap   ebx
    a32 mov [fs:esi + 0x11], ebx
    bswap   ebx

    a32 mov byte [fs:esi + 0x15], 0
    mov     al, ch
    mov     ah, cl
    a32 mov [fs:esi + 0x16], ax
    a32 mov byte [fs:esi + 0x18], 0

    mov     al, 0
    push    cx
    mov     cx, 31
    mov     edx, EHCI_CBW_ADDR
    mov     bl, [es:SCRATCH_USB_EP_OUT]
    call    ehci_exec_transfer
    pop     cx
    jc      .read_failed_try

    push    cx
    movzx   eax, cx
    shl     eax, 9
    mov     cx, ax
    mov     al, 1
    mov     edx, ebp
    mov     bl, [es:SCRATCH_USB_EP_IN]
    call    ehci_exec_transfer
    pop     cx
    jc      .read_failed_try

    mov     al, 1
    push    cx
    mov     cx, 13
    mov     edx, EHCI_CSW_ADDR
    mov     bl, [es:SCRATCH_USB_EP_IN]
    call    ehci_exec_transfer
    pop     cx
    jc      .read_failed_try

    a32 mov eax, [fs:EHCI_CSW_ADDR + 0]
    cmp     eax, 0x53425355
    jne     .read_failed_try
    a32 mov eax, [fs:EHCI_CSW_ADDR + 4]
    cmp     eax, 0x00000001
    jne     .read_failed_try
    a32 mov al, byte [fs:EHCI_CSW_ADDR + 12]
    test    al, al
    jz      .read_success

.read_failed_try:
    mov     si, sp
    dec     word [ss:si]
    jnz     .retry_read_loop

    add     sp, 2
    pop     dx
    add     sp, 10
    mov     bl, dh
    call    ehci_save_drive_toggles
.read_bad_ctrl:
    pop     fs
    pop     es
    pop     ds
    popad
    mov     ah, 0x04
    stc
    ret

.read_success:
    add     sp, 2
    pop     dx
    pop     ebx
    pop     ebp
    pop     ax                              ; remaining sectors
    movzx   esi, cx
    add     ebx, esi
    shl     esi, 9
    add     ebp, esi
    mov     cx, ax
    jmp     .chunk_loop

.all_chunks_done:
    mov     bl, dh
    call    ehci_save_drive_toggles
    pop     fs
    pop     es
    pop     ds
    popad
    xor     ah, ah
    clc
    ret

.eh_non512_start:
    ; EAX = 1024, 2048, or 4096. Read 1 native block into E820-carved 4 KiB bounce, copy slice(s).
    push    dx                              ; save DH=slot, DL=ctrl
    push    ax                              ; save blk_size
    call    usb_alloc_4k_bounce             ; EAX = 4 KiB bounce phys addr
    jc      .eh_n512_fail_hdr
    mov     edi, eax                        ; EDI = bounce phys addr
    pop     ax
    movzx   eax, ax
    push    edi                             ; [sp+2] = bounce
    push    ax                              ; [sp]   = blk_size
.eh_n512_loop:
    test    cx, cx
    jz      .eh_n512_done
    pop     ax
    pop     edi
    push    edi
    push    ax
    push    cx                              ; save remaining 512B sectors
    push    ebp                             ; save dst phys
    push    ebx                             ; save cur 512B LBA

    movzx   eax, ax                         ; EAX = blk_size
    push    eax                             ; [sp] = blk_size
    push    edi                             ; save bounce
    call    usb_blk_geom                    ; CL = shift (1/2/3), EDI = slice mask (1/3/7)
    mov     esi, ebx
    and     esi, edi                        ; ESI = slice_idx
    shr     ebx, cl                         ; EBX = native LBA
    pop     edi                             ; EDI = bounce
    pop     eax                             ; EAX = blk_size

    push    esi                             ; save slice_idx
    push    word USB_READ_RETRIES
.eh_n512_retry:
    push    eax
    mov     esi, EHCI_CBW_ADDR
    a32 mov dword [fs:esi + 0x00], 0x43425355
    a32 mov dword [fs:esi + 0x04], 0x00000001
    a32 mov [fs:esi + 0x08], eax
    a32 mov byte  [fs:esi + 0x0C], 0x80
    a32 mov byte  [fs:esi + 0x0D], 0
    a32 mov byte  [fs:esi + 0x0E], 10
    a32 mov byte  [fs:esi + 0x0F], 0x28
    a32 mov byte  [fs:esi + 0x10], 0
    bswap   ebx
    a32 mov [fs:esi + 0x11], ebx
    bswap   ebx
    a32 mov byte  [fs:esi + 0x15], 0
    a32 mov word  [fs:esi + 0x16], 0x0100   ; transfer length = 1 native block (BE)
    a32 mov byte  [fs:esi + 0x18], 0

    mov     al, 0
    mov     cx, 31
    mov     edx, EHCI_CBW_ADDR
    mov     bl, [es:SCRATCH_USB_EP_OUT]
    call    ehci_exec_transfer
    pop     eax
    jc      .eh_n512_rnext

    push    eax
    mov     cx, ax
    mov     al, 1
    mov     edx, edi
    mov     bl, [es:SCRATCH_USB_EP_IN]
    call    ehci_exec_transfer
    pop     eax
    jc      .eh_n512_rnext

    push    eax
    mov     al, 1
    mov     cx, 13
    mov     edx, EHCI_CSW_ADDR
    mov     bl, [es:SCRATCH_USB_EP_IN]
    call    ehci_exec_transfer
    pop     eax
    jc      .eh_n512_rnext

    a32 mov edx, [fs:EHCI_CSW_ADDR + 0]
    cmp     edx, 0x53425355
    jne     .eh_n512_rnext
    a32 mov edx, [fs:EHCI_CSW_ADDR + 4]
    cmp     edx, 0x00000001
    jne     .eh_n512_rnext
    a32 mov dl, byte [fs:EHCI_CSW_ADDR + 12]
    test    dl, dl
    jz      .eh_n512_blk_ok
.eh_n512_rnext:
    mov     si, sp
    dec     word [ss:si]
    jnz     .eh_n512_retry
    add     sp, 18                          ; retry(2) + slice(4) + ebx(4) + ebp(4) + cx(2) + blk(2)? -> clean pop below
    add     sp, 4
    pop     dx
    mov     bl, dh
    call    ehci_save_drive_toggles
    jmp     .read_bad_ctrl

.eh_n512_blk_ok:
    add     sp, 2                           ; drop retry count
    pop     esi                             ; ESI = slice_idx
    pop     ebx                             ; EBX = cur 512B LBA
    pop     ebp                             ; EBP = cur dst phys
    pop     cx                              ; CX  = remaining 512B sectors

    shr     eax, 9                          ; ratio (2, 4, or 8)
    sub     eax, esi                        ; slices available in this block
    movzx   edx, cx
    cmp     eax, edx
    jbe     .eh_n512_cnt_ok
    mov     eax, edx
.eh_n512_cnt_ok:
    push    ax                              ; save copied slice count
    push    ebx
    shl     esi, 9
    add     esi, edi                        ; ESI = bounce + slice * 512
    mov     edx, eax
    shl     edx, 7                          ; dwords to copy
.eh_n512_cp:
    a32 mov ebx, [fs:esi]
    a32 mov [fs:ebp], ebx
    add     esi, 4
    add     ebp, 4
    dec     edx
    jnz     .eh_n512_cp
    pop     ebx
    pop     ax
    movzx   esi, ax
    add     ebx, esi
    sub     cx, si
    jmp     .eh_n512_loop

.eh_n512_done:
    add     sp, 6                           ; blk_size(2) + bounce(4)
    pop     dx
    jmp     .all_chunks_done
.eh_n512_fail_hdr:
    add     sp, 4
    jmp     .read_bad_ctrl

; Execute single QH/qTD transfer.
; Inputs: AL=PID (0=OUT, 1=IN, 2=SETUP), CX=bytes, EDX=phys buf, BL=endpoint.
ehci_exec_transfer:
    pushad
    push    es

    xor     di, di
    mov     es, di
    mov     bh, al

    mov     esi, EHCI_QTD_ADDR
    a32 mov dword [fs:esi + 0x00], 0x00000001
    a32 mov dword [fs:esi + 0x04], 0x00000001

    movzx   eax, al
    shl     eax, 8
    or      eax, 0x00008C80
    movzx   edi, cx
    shl     edi, 16
    or      eax, edi

    test    bl, bl
    jnz     .toggle_bulk
    cmp     bh, 2
    je      .toggle_ready
    or      eax, 0x80000000
    jmp     .toggle_ready
.toggle_bulk:
    cmp     bh, 1
    je      .toggle_bulk_in
    cmp     byte [es:SCRATCH_USB_TOGGLE_OUT], 0
    je      .toggle_ready
    or      eax, 0x80000000
    jmp     .toggle_ready
.toggle_bulk_in:
    cmp     byte [es:SCRATCH_USB_TOGGLE_IN], 0
    je      .toggle_ready
    or      eax, 0x80000000
.toggle_ready:
    a32 mov [fs:esi + 0x08], eax

    a32 mov [fs:esi + 0x0C], edx
    mov     eax, edx
    add     eax, 0x1000
    and     eax, 0xFFFFF000
    a32 mov [fs:esi + 0x10], eax
    a32 mov dword [fs:esi + 0x14], 0
    a32 mov dword [fs:esi + 0x18], 0
    a32 mov dword [fs:esi + 0x1C], 0

    mov     esi, EHCI_QH_ADDR
    a32 mov dword [fs:esi + 0x00], (EHCI_QH_ADDR | 0x02)

    movzx   eax, bl
    shl     eax, 8
    or      al, [es:SCRATCH_USB_ADDR]
    test    bl, bl
    jnz     .bulk_char
    or      eax, 0x0040E000
    jmp     .store_ep_char
.bulk_char:
    movzx   edx, word [es:SCRATCH_USB_MPS_OUT]
    cmp     bh, 1
    jne     .bulk_mps_ok
    movzx   edx, word [es:SCRATCH_USB_MPS_IN]
.bulk_mps_ok:
    shl     edx, 16
    or      eax, edx
    or      eax, 0x0000E000
.store_ep_char:
    a32 mov [fs:esi + 0x04], eax

    a32 mov dword [fs:esi + 0x08], 0x40000000
    a32 mov dword [fs:esi + 0x0C], 0
    a32 mov dword [fs:esi + 0x10], EHCI_QTD_ADDR
    a32 mov dword [fs:esi + 0x14], 0x00000001
    a32 mov dword [fs:esi + 0x18], 0

    mov     ebp, [es:SCRATCH_USB_OPREGS]
    a32 mov dword [fs:ebp + 0x18], EHCI_QH_ADDR

    a32 mov eax, [fs:ebp + 0x00]
    or      eax, 0x00000020
    a32 mov [fs:ebp + 0x00], eax

    mov     ecx, 0x00FFFFFF
.poll_qtd:
    mov     esi, EHCI_QTD_ADDR
    a32 mov eax, [fs:esi + 0x08]
    test    al, 0x80
    jz      .qtd_done
    pause
    dec     ecx
    jnz     .poll_qtd
    jmp     .qtd_err

.qtd_done:
    test    al, 0x78
    jnz     .qtd_err
    test    eax, 0x7FFF0000                 ; reject silent short transfer (Total Bytes != 0)
    jnz     .qtd_err

    a32 mov eax, [fs:ebp + 0x00]
    and     eax, ~0x00000020
    a32 mov [fs:ebp + 0x00], eax
    mov     ecx, 0x00010000
.wait_ass_clr:
    a32 mov eax, [fs:ebp + 0x04]
    test    eax, 0x00008000
    jz      .ass_clr_ok
    dec     ecx
    jnz     .wait_ass_clr
.ass_clr_ok:

    test    bl, bl
    jz      .skip_toggle_save
    mov     esi, EHCI_QH_ADDR
    a32 mov eax, [fs:esi + 0x18]
    shr     eax, 31
    cmp     bh, 1
    je      .save_toggle_in
    mov     [es:SCRATCH_USB_TOGGLE_OUT], al
    jmp     .skip_toggle_save
.save_toggle_in:
    mov     [es:SCRATCH_USB_TOGGLE_IN], al
.skip_toggle_save:
    pop     es
    popad
    clc
    ret

.qtd_err:
    a32 mov eax, [fs:ebp + 0x00]
    and     eax, ~0x00000020
    a32 mov [fs:ebp + 0x00], eax
    mov     ecx, 0x00010000
.wait_ass_err:
    a32 mov eax, [fs:ebp + 0x04]
    test    eax, 0x00008000
    jz      .ass_err_ok
    dec     ecx
    jnz     .wait_ass_err
.ass_err_ok:
    pop     es
    popad
    stc
    ret

; Assign USB address AL (1..127), parse BOT interface (08h/06h/50h) & endpoints, SET_CONFIGURATION.
usb_set_configuration_addr:
    pushad
    push    es
    xor     dx, dx
    mov     es, dx
    push    ax                              ; save new USB address in [sp]

    mov     esi, EHCI_SETUP_ADDR
    a32 mov dword [fs:esi + 0x00], 0x00000500
    movzx   eax, al
    shl     eax, 16
    a32 or  [fs:esi + 0x00], eax            ; wValue = new_addr
    a32 mov dword [fs:esi + 0x04], 0

    mov     al, 2
    mov     cx, 8
    mov     edx, EHCI_SETUP_ADDR
    xor     bl, bl
    call    ehci_exec_transfer
    jc      .set_addr_fail_pop

    mov     al, 1
    xor     cx, cx
    mov     edx, EHCI_SETUP_ADDR
    xor     bl, bl
    call    ehci_exec_transfer
    jc      .set_addr_fail_pop

    mov     eax, 4
    call    ehci_delay_ms
    pop     ax
    mov     [es:SCRATCH_USB_ADDR], al

    ; GET_DESCRIPTOR(Configuration, 9 B)
    a32 mov dword [fs:esi + 0x00], 0x02000680
    a32 mov dword [fs:esi + 0x04], 0x00090000
    mov     al, 2
    mov     cx, 8
    mov     edx, EHCI_SETUP_ADDR
    xor     bl, bl
    call    ehci_exec_transfer
    jc      .set_addr_fail
    mov     al, 1
    mov     cx, 9
    mov     edx, EHCI_CSW_ADDR
    xor     bl, bl
    call    ehci_exec_transfer
    jc      .set_addr_fail
    mov     al, 0
    xor     cx, cx
    mov     edx, EHCI_CSW_ADDR
    xor     bl, bl
    call    ehci_exec_transfer
    jc      .set_addr_fail

    a32 mov bp, word [fs:EHCI_CSW_ADDR + 2]
    cmp     bp, 9
    jb      .set_addr_fail
    cmp     bp, EHCI_DESC_BUF_SIZE
    jbe     .desc_len_ok
    mov     bp, EHCI_DESC_BUF_SIZE
.desc_len_ok:
    a32 mov dword [fs:esi + 0x00], 0x02000680
    movzx   eax, bp
    shl     eax, 16
    a32 mov [fs:esi + 0x04], eax
    mov     al, 2
    mov     cx, 8
    mov     edx, EHCI_SETUP_ADDR
    xor     bl, bl
    call    ehci_exec_transfer
    jc      .set_addr_fail
    mov     al, 1
    mov     cx, bp
    mov     edx, EHCI_CSW_ADDR
    xor     bl, bl
    call    ehci_exec_transfer
    jc      .set_addr_fail
    mov     al, 0
    xor     cx, cx
    mov     edx, EHCI_CSW_ADDR
    xor     bl, bl
    call    ehci_exec_transfer
    jc      .set_addr_fail

    ; Require genuine BOT interface (08h/06h/50h) — skip mice/keyboards/hubs!
    xor     edx, edx
    xor     bh, bh                          ; bit0: in_bot_if, bit1: found_bot_ep
.parse_desc:
    cmp     dx, bp
    jae     .chk_bot_found
    mov     edi, EHCI_CSW_ADDR
    add     edi, edx
    a32 movzx ecx, byte [fs:edi + 0]
    cmp     cl, 2
    jb      .chk_bot_found
    mov     eax, edx
    add     eax, ecx
    cmp     ax, bp
    ja      .chk_bot_found
    a32 mov al, [fs:edi + 1]
    cmp     al, USB_DESC_TYPE_CFG
    jne     .chk_if_desc
    cmp     cl, 6
    jb      .next_desc
    a32 mov al, [fs:edi + 5]
    test    al, al
    jz      .next_desc
    mov     [es:SCRATCH_USB_CFG_VAL], al
    jmp     .next_desc
.chk_if_desc:
    cmp     al, USB_DESC_TYPE_IF
    jne     .chk_ep_desc
    cmp     cl, 9
    jb      .next_desc
    mov     al, bh
    and     al, 0x06
    cmp     al, 0x06
    je      .chk_bot_found                  ; already found a complete BOT interface
    xor     bh, bh                          ; reset IN/OUT flags across interfaces
    a32 mov al, [fs:edi + 5]
    cmp     al, 0x08
    jne     .next_desc
    a32 mov al, [fs:edi + 6]
    cmp     al, 0x06
    jne     .next_desc
    a32 mov al, [fs:edi + 7]
    cmp     al, 0x50
    jne     .next_desc
    or      bh, 0x01
    jmp     .next_desc
.chk_ep_desc:
    cmp     cl, 7
    jb      .next_desc
    cmp     al, USB_DESC_TYPE_EP
    jne     .next_desc
    test    bh, 0x01
    jz      .next_desc
    a32 mov al, [fs:edi + 3]
    and     al, 0x03
    cmp     al, USB_EP_TYPE_BULK
    jne     .next_desc
    a32 mov al, [fs:edi + 2]
    mov     ah, al
    and     ah, 0x0F
    jz      .next_desc
    a32 mov si, word [fs:edi + 4]
    and     si, 0x07FF
    test    si, si
    jnz     .ep_mps_ok
    mov     si, 512
.ep_mps_ok:
    test    al, 0x80
    jz      .found_ep_out
    mov     [es:SCRATCH_USB_EP_IN], ah
    mov     [es:SCRATCH_USB_MPS_IN], si
    or      bh, 0x02
    jmp     .next_desc
.found_ep_out:
    mov     [es:SCRATCH_USB_EP_OUT], ah
    mov     [es:SCRATCH_USB_MPS_OUT], si
    or      bh, 0x04
.next_desc:
    add     dx, cx
    jmp     .parse_desc

.chk_bot_found:
    ; Accept only devices exposing BOTH Bulk IN and Bulk OUT on a BOT (08/06/50) interface
    and     bh, 0x06
    cmp     bh, 0x06
    jne     .set_addr_fail

.set_config_only:
    mov     esi, EHCI_SETUP_ADDR
    a32 mov dword [fs:esi + 0x00], 0x00000900
    movzx   eax, byte [es:SCRATCH_USB_CFG_VAL]
    shl     eax, 16
    a32 or  [fs:esi + 0x00], eax
    a32 mov dword [fs:esi + 0x04], 0
    mov     al, 2
    mov     cx, 8
    mov     edx, EHCI_SETUP_ADDR
    xor     bl, bl
    call    ehci_exec_transfer
    jc      .set_addr_fail
    mov     al, 1
    xor     cx, cx
    mov     edx, EHCI_SETUP_ADDR
    xor     bl, bl
    call    ehci_exec_transfer
    jc      .set_addr_fail

    mov     byte [es:SCRATCH_USB_TOGGLE_IN], 0
    mov     byte [es:SCRATCH_USB_TOGGLE_OUT], 0
    pop     es
    popad
    clc
    ret

.set_addr_fail_pop:
    add     sp, 2
.set_addr_fail:
    pop     es
    popad
    stc
    ret
