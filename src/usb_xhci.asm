; Multi-controller USB xHCI (USB 3.x/2.x) Bulk-Only Transport (BOT) Mass Storage driver.
; Operates in FS 4 GiB unreal mode with polled Command/Event/Transfer rings in reserved EBDA
; (0x98000..0x9FFFF). Supports both 32-byte and 64-byte context sizes (HCCPARAMS1.CSZ),
; BIOS/OS handoff (USBLEGSUP), Scratchpad Buffers, and lazy switching across multiple
; controllers and devices.

BITS 16

XHCI_TRB_NORMAL        equ 1
XHCI_TRB_SETUP         equ 2
XHCI_TRB_DATA          equ 3
XHCI_TRB_STATUS        equ 4
XHCI_TRB_LINK          equ 6
XHCI_TRB_ENABLE_SLOT   equ 9
XHCI_TRB_ADDRESS_DEV   equ 11
XHCI_TRB_CONFIG_EP     equ 12
XHCI_TRB_TRANSFER_EVT  equ 32
XHCI_TRB_CMD_COMP_EVT  equ 33

; Load xHCI BAR0 for controller index BH into ESI. Returns CF=1 if invalid.
xhci_get_ctrl_bar:
    push    es
    push    bx
    xor     ax, ax
    mov     es, ax
    cmp     bh, [es:SCRATCH_XHCI_COUNT]
    jae     .xc_bad
    movzx   bx, bh
    shl     bx, 2
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     esi, [es:EBDA_XHCI_BARS_OFF + bx]
    test    esi, esi
    jz      .xc_bad
    pop     bx
    pop     es
    clc
    ret
.xc_bad:
    pop     bx
    pop     es
    stc
    ret

; Zero EAX-bytes starting at linear EDI (multiple of 4). Uses FS unreal mode.
xhci_zero_mem:
    push    eax
    push    ecx
    push    edi
    mov     ecx, eax
    shr     ecx, 2
    xor     eax, eax
.zm_loop:
    test    ecx, ecx
    jz      .zm_done
    a32 mov dword [fs:edi], eax
    add     edi, 4
    dec     ecx
    jmp     .zm_loop
.zm_done:
    pop     edi
    pop     ecx
    pop     eax
    ret

; Enqueue a 16-byte TRB onto Command Ring, write Link TRB wrap if needed, ring DB 0,
; and wait for Command Completion Event.
; Inputs: EAX=dw0, EBX=dw1, ECX=dw2, EDX=dw3 (control without cycle bit).
; Output: CF=0 with AL=completion_code, AH=slot_id (dw3[31:24]); CF=1 on timeout/error.
xhci_send_cmd:
    push    esi
    push    edi
    push    ebp
    push    es

    xor     si, si
    mov     es, si

    movzx   edi, byte [es:SCRATCH_XHCI_CMD_ENQ]
    shl     edi, 4
    add     edi, XHCI_CMD_RING_ADDR

    movzx   esi, byte [es:SCRATCH_XHCI_CMD_CYCLE]
    and     esi, 1
    or      edx, esi                        ; set Cycle bit = PCS

    a32 mov [fs:edi + 0x00], eax
    a32 mov [fs:edi + 0x04], ebx
    a32 mov [fs:edi + 0x08], ecx
    a32 mov [fs:edi + 0x0C], edx

    ; Advance enqueue index; wrap at slot 255 with Link TRB (TC=1)
    movzx   eax, byte [es:SCRATCH_XHCI_CMD_ENQ]
    inc     eax
    cmp     eax, 255
    jb      .cmd_no_wrap
    mov     edi, XHCI_CMD_RING_ADDR + (255 * 16)
    a32 mov dword [fs:edi + 0x00], XHCI_CMD_RING_ADDR
    a32 mov dword [fs:edi + 0x04], 0
    a32 mov dword [fs:edi + 0x08], 0
    mov     edx, (XHCI_TRB_LINK << 10) | 0x02 ; TC=1
    or      edx, esi
    a32 mov [fs:edi + 0x0C], edx
    xor     eax, eax
    xor     byte [es:SCRATCH_XHCI_CMD_CYCLE], 1
.cmd_no_wrap:
    mov     [es:SCRATCH_XHCI_CMD_ENQ], al

    ; Ring Host Controller Doorbell 0
    mov     ebp, [es:SCRATCH_XHCI_DBREGS]
    a32 mov dword [fs:ebp + 0x00], 0

    mov     al, XHCI_TRB_CMD_COMP_EVT
    call    xhci_wait_event
    pop     es
    pop     ebp
    pop     edi
    pop     esi
    ret

; Poll Event Ring until event TRB type AL arrives (skips unrelated port status events).
; Output: CF=0 with AL=completion_code (dw2[31:24]), AH=slot_id (dw3[31:24]); CF=1 timeout.
xhci_wait_event:
    push    ebx
    push    ecx
    push    edx
    push    esi
    push    edi
    push    ebp
    push    es

    mov     bl, al                          ; wanted TRB type
    xor     ax, ax
    mov     es, ax
    mov     esi, [es:SCRATCH_XHCI_RUNTIMEREGS]
    add     esi, 0x20                       ; Interrupter 0 base

    mov     ecx, 0x00FFFFFF
.ev_poll:
    movzx   edi, byte [es:SCRATCH_XHCI_EVT_DEQ]
    shl     edi, 4
    add     edi, XHCI_EVT_RING_ADDR

    a32 mov edx, [fs:edi + 0x0C]
    mov     al, dl
    and     al, 1
    cmp     al, [es:SCRATCH_XHCI_EVT_CYCLE]
    jne     .ev_spin

    ; Advance dequeue pointer & update ERDP (+0x18) with EHB (bit 3)
    movzx   eax, byte [es:SCRATCH_XHCI_EVT_DEQ]
    inc     eax
    cmp     eax, 256
    jb      .ev_no_wrap
    xor     eax, eax
    xor     byte [es:SCRATCH_XHCI_EVT_CYCLE], 1
.ev_no_wrap:
    mov     [es:SCRATCH_XHCI_EVT_DEQ], al

    push    eax
    push    edx
    shl     eax, 4
    add     eax, XHCI_EVT_RING_ADDR
    or      eax, 0x08                       ; EHB (Event Handler Busy) W1C
    a32 mov [fs:esi + 0x18], eax
    a32 mov dword [fs:esi + 0x1C], 0
    pop     edx
    pop     eax

    ; Check TRB type (dw3 bits 15:10)
    mov     eax, edx
    shr     eax, 10
    and     al, 0x3F
    cmp     al, bl
    jne     .ev_poll                        ; ignore Port Status Change etc.

    a32 mov eax, [fs:edi + 0x08]
    shr     eax, 24                         ; AL = completion code
    mov     ah, al
    a32 mov edx, [fs:edi + 0x0C]
    shr     edx, 24                         ; DL = slot_id
    mov     al, ah
    mov     ah, dl

    pop     es
    pop     ebp
    pop     edi
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    clc
    ret

.ev_spin:
    pause
    dec     ecx
    jnz     .ev_poll

    pop     es
    pop     ebp
    pop     edi
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    stc
    ret

; Perform BIOS->OS ownership handoff (USBLEGSUP, ext cap ID 1), reset xHC, setup rings/DCBAA/ERST.
; Input: BH = controller index. Returns CF=0 on success.
xhci_reset_and_start:
    pushad
    push    es
    push    fs

    xor     ax, ax
    mov     es, ax
    call    enable_unreal_mode

    ; Halt previously active xHCI controller before zeroing shared 0x98000..0x9FFFF rings
    mov     al, [es:SCRATCH_XHCI_CUR_CTRL]
    cmp     al, 0xFF
    je      .xr_no_prev
    cmp     al, bh
    je      .xr_no_prev
    mov     ebp, [es:SCRATCH_XHCI_OPREGS]
    test    ebp, ebp
    jz      .xr_no_prev
    a32 mov eax, [fs:ebp + 0x00]
    and     eax, ~1
    a32 mov [fs:ebp + 0x00], eax
    mov     ecx, 0x000FFFFF
.xr_wait_prev_hch:
    a32 mov eax, [fs:ebp + 0x04]
    test    al, 1
    jnz     .xr_no_prev
    pause
    dec     ecx
    jnz     .xr_wait_prev_hch
.xr_no_prev:
    call    xhci_get_ctrl_bar
    jc      .xr_fail

    mov     [es:SCRATCH_XHCI_CUR_CTRL], bh
    mov     [es:SCRATCH_XHCI_BAR0], esi

    ; Parse capability registers
    a32 movzx eax, byte [fs:esi + 0x00]     ; CAPLENGTH
    add     eax, esi
    mov     [es:SCRATCH_XHCI_OPREGS], eax

    a32 mov eax, [fs:esi + 0x04]            ; HCSPARAMS1
    mov     [es:SCRATCH_XHCI_MAX_SLOTS], al
    shr     eax, 24
    mov     [es:SCRATCH_XHCI_MAX_PORTS], al

    ; MaxScratchpadBufs from HCSPARAMS2 (+0x08): ((bits[25:21]) << 5) | bits[31:27]
    a32 mov eax, [fs:esi + 0x08]
    mov     ecx, eax
    shr     ecx, 27
    and     ecx, 0x1F
    shr     eax, 16
    and     eax, 0x03E0
    or      eax, ecx
    mov     [es:SCRATCH_XHCI_SCRATCH_CNT], ax

    a32 mov eax, [fs:esi + 0x10]            ; HCCPARAMS1
    mov     cl, al
    shr     cl, 2
    and     cl, 1
    mov     [es:SCRATCH_XHCI_CSZ], cl       ; 0=32B, 1=64B contexts

    ; Walk xECP list for USBLEGSUP (ID=1) BIOS->OS handoff (bounded to prevent cycle hangs)
    shr     eax, 16                         ; xECP in dwords
    test    eax, eax
    jz      .xr_no_handoff
    shl     eax, 2
    add     eax, esi
    mov     bx, 64
.xr_extcap_loop:
    dec     bx
    jz      .xr_no_handoff
    a32 mov ecx, [fs:eax]
    cmp     cl, 1
    je      .xr_legsup
    movzx   edx, ch
    test    edx, edx
    jz      .xr_no_handoff
    shl     edx, 2
    add     eax, edx
    jmp     .xr_extcap_loop
.xr_legsup:
    test    ecx, 0x00010000                 ; BIOS Owned Semaphore (bit 16)
    jz      .xr_no_handoff
    or      ecx, 0x01000000                 ; Set OS Owned Semaphore (bit 24)
    a32 mov [fs:eax], ecx
    mov     dx, 50                          ; wait up to 500 ms
.xr_wait_bios:
    a32 mov ecx, [fs:eax]
    test    ecx, 0x00010000
    jz      .xr_no_handoff
    push    eax
    mov     eax, 10
    call    ehci_delay_ms
    pop     eax
    dec     dx
    jnz     .xr_wait_bios
.xr_no_handoff:

    a32 mov eax, [fs:esi + 0x14]            ; DBOFF
    and     eax, ~3
    add     eax, esi
    mov     [es:SCRATCH_XHCI_DBREGS], eax

    a32 mov eax, [fs:esi + 0x18]            ; RTSOFF
    and     eax, ~0x1F
    add     eax, esi
    mov     [es:SCRATCH_XHCI_RUNTIMEREGS], eax

    mov     ebp, [es:SCRATCH_XHCI_OPREGS]

    ; Stop controller (USBCMD.RS = 0) and wait USBSTS.HCH = 1
    a32 mov eax, [fs:ebp + 0x00]
    and     eax, ~1
    a32 mov [fs:ebp + 0x00], eax
    mov     ecx, 0x000FFFFF
.xr_wait_halt:
    a32 mov eax, [fs:ebp + 0x04]
    test    al, 1
    jnz     .xr_halted
    dec     ecx
    jnz     .xr_wait_halt
.xr_halted:

    ; Reset controller (USBCMD.HCRST = 1), wait HCRST == 0 and USBSTS.CNR == 0
    a32 mov eax, [fs:ebp + 0x00]
    or      eax, 2
    a32 mov [fs:ebp + 0x00], eax
    mov     ecx, 0x001FFFFF
.xr_wait_rst:
    a32 mov eax, [fs:ebp + 0x00]
    test    al, 2
    jnz     .xr_rst_next
    a32 mov eax, [fs:ebp + 0x04]
    test    eax, 0x0800                     ; CNR
    jz      .xr_rst_done
.xr_rst_next:
    dec     ecx
    jnz     .xr_wait_rst
    jmp     .xr_fail
.xr_rst_done:

    ; Zero all xHCI rings & tables (0x98000..0x9FFFF = 32 KiB)
    mov     edi, XHCI_DCBAA_ADDR
    mov     eax, 0x8000
    call    xhci_zero_mem

    ; Set up Scratchpad Buffers for full 10-bit MaxScratchpadBufs (0..1023).
    ; When N > 2, carve pages (+ dynamic pointer array page(s) when N > 256) from top
    ; of E820 usable low RAM and insert Type 2 Reserved entry in sorted ascending order.
    movzx   ecx, word [es:SCRATCH_XHCI_SCRATCH_CNT]
    test    ecx, ecx
    jz      .xr_no_scratch
    cmp     ecx, 2
    jbe     .xr_scratch_pool
    mov     edx, [es:SCRATCH_XHCI_SCRATCH_EXT]
    test    edx, edx
    jz      .xr_carve_ext
    cmp     cx, [es:SCRATCH_XHCI_SCRATCH_EXT_CNT]
    jbe     .xr_fill_scratch_ext
.xr_carve_ext:
    push    eax
    push    ebx
    push    esi
    push    edi
    push    es
    ; total pages = N + (N > 256 ? ceil(N*8 / 4096) : 0)
    mov     eax, ecx
    cmp     ecx, 256
    jbe     .xr_arr_inline
    mov     edx, ecx
    shl     edx, 3
    add     edx, 4095
    shr     edx, 12
    add     eax, edx
.xr_arr_inline:
    shl     eax, 12                         ; required carved bytes
    xor     bx, bx
    mov     es, bx
    movzx   esi, word [es:SCRATCH_E820_COUNT]
    cmp     esi, EBDA_E820_MAX_ENTRIES
    jae     .xr_sc_fail_pop
    mov     bx, EBDA_RSVD_SEG
    mov     es, bx
    mov     edi, EBDA_E820_OFF
    xor     ebx, ebx
.xr_find_low:
    cmp     ebx, esi
    jae     .xr_sc_fail_pop
    cmp     dword [es:edi + 16], 1          ; usable
    jne     .xr_find_next
    cmp     dword [es:edi + 4], 0           ; < 4 GiB
    jne     .xr_find_next
    cmp     dword [es:edi + 0], 0x00100000  ; extended low RAM
    jne     .xr_find_next
    cmp     dword [es:edi + 12], 0
    jne     .xr_find_next
    mov     edx, [es:edi + 8]
    push    eax
    add     eax, 0x00400000                 ; keep >= 4 MiB usable RAM
    cmp     edx, eax
    pop     eax
    jb      .xr_sc_fail_pop
    sub     edx, eax
    and     edx, 0xFFFFF000
    mov     [es:edi + 8], edx               ; shrink usable E820 entry
    add     edx, 0x00100000                 ; EDX = carved base
    ; Insert Reserved entry RIGHT AFTER index EBX (keeps E820 sorted ascending!)
    push    ecx
    push    esi
    push    edi
    mov     ecx, esi
    sub     ecx, ebx
    dec     ecx                             ; entries to shift right: esi - (ebx + 1)
    jz      .xr_e820_shifted
    imul    esi, esi, 20
    add     esi, EBDA_E820_OFF
.xr_shift_loop:
    push    ecx
    mov     ecx, 5
.xr_shift_dw:
    sub     esi, 4
    mov     edi, [es:esi]
    mov     [es:esi + 20], edi
    loop    .xr_shift_dw
    pop     ecx
    loop    .xr_shift_loop
.xr_e820_shifted:
    pop     edi
    pop     esi
    pop     ecx
    add     edi, 20
    mov     dword [es:edi + 0], edx
    mov     dword [es:edi + 4], 0
    mov     dword [es:edi + 8], eax
    mov     dword [es:edi + 12], 0
    mov     dword [es:edi + 16], 2          ; Reserved
    xor     bx, bx
    mov     es, bx
    inc     word [es:SCRATCH_E820_COUNT]
    mov     [es:SCRATCH_XHCI_SCRATCH_EXT], edx
    mov     [es:SCRATCH_XHCI_SCRATCH_EXT_CNT], cx
    mov     edi, edx
    call    xhci_zero_mem
    pop     es
    pop     edi
    pop     esi
    pop     ebx
    pop     eax
    jmp     .xr_fill_scratch_ext
.xr_find_next:
    add     edi, 20
    inc     ebx
    jmp     .xr_find_low
.xr_sc_fail_pop:
    pop     es
    pop     edi
    pop     esi
    pop     ebx
    pop     eax
    jmp     .xr_fail
.xr_scratch_pool:
    mov     edi, XHCI_SCRATCH_ARR_ADDR
    mov     edx, XHCI_SCRATCH_POOL_ADDR
    jmp     .xr_fill_scratch_common
.xr_fill_scratch_ext:
    mov     edx, [es:SCRATCH_XHCI_SCRATCH_EXT]
    mov     edi, XHCI_SCRATCH_ARR_ADDR
    cmp     ecx, 256
    jbe     .xr_fill_scratch_common
    ; Dynamic pointer array lives at start of carved block; data pages follow it
    mov     edi, edx
    push    eax
    mov     eax, ecx
    shl     eax, 3
    add     eax, 4095
    and     eax, 0xFFFFF000
    add     edx, eax
    pop     eax
.xr_fill_scratch_common:
    push    edi
    push    ecx
.xr_sc_loop:
    a32 mov [fs:edi + 0], edx
    a32 mov dword [fs:edi + 4], 0
    add     edi, 8
    add     edx, 4096
    dec     ecx
    jnz     .xr_sc_loop
    pop     ecx
    pop     edi
    a32 mov [fs:XHCI_DCBAA_ADDR + 0], edi
    a32 mov dword [fs:XHCI_DCBAA_ADDR + 4], 0
.xr_no_scratch:

    ; Configure MaxSlotsEn (CONFIG +0x38)
    movzx   eax, byte [es:SCRATCH_XHCI_MAX_SLOTS]
    test    eax, eax
    jz      .xr_fail
    cmp     eax, 255
    jbe     .xr_ms_ok
    mov     eax, 255
.xr_ms_ok:
    a32 mov [fs:ebp + 0x38], eax

    ; Set DCBAAP (+0x30) and CRCR (+0x18, RCS=1)
    a32 mov dword [fs:ebp + 0x30], XHCI_DCBAA_ADDR
    a32 mov dword [fs:ebp + 0x34], 0
    a32 mov dword [fs:ebp + 0x18], XHCI_CMD_RING_ADDR | 1
    a32 mov dword [fs:ebp + 0x1C], 0

    ; Build ERST entry 0 (256 TRBs at XHCI_EVT_RING_ADDR)
    a32 mov dword [fs:XHCI_ERST_ADDR + 0x00], XHCI_EVT_RING_ADDR
    a32 mov dword [fs:XHCI_ERST_ADDR + 0x04], 0
    a32 mov dword [fs:XHCI_ERST_ADDR + 0x08], 256
    a32 mov dword [fs:XHCI_ERST_ADDR + 0x0C], 0

    ; Program Interrupter 0 ERSTSZ, ERDP, ERSTBA
    mov     edi, [es:SCRATCH_XHCI_RUNTIMEREGS]
    add     edi, 0x20
    a32 mov dword [fs:edi + 0x08], 1
    a32 mov dword [fs:edi + 0x18], XHCI_EVT_RING_ADDR
    a32 mov dword [fs:edi + 0x1C], 0
    a32 mov dword [fs:edi + 0x10], XHCI_ERST_ADDR
    a32 mov dword [fs:edi + 0x14], 0

    mov     byte [es:SCRATCH_XHCI_CMD_ENQ], 0
    mov     byte [es:SCRATCH_XHCI_CMD_CYCLE], 1
    mov     byte [es:SCRATCH_XHCI_EVT_DEQ], 0
    mov     byte [es:SCRATCH_XHCI_EVT_CYCLE], 1

    ; Start controller (USBCMD.RS = 1)
    a32 mov eax, [fs:ebp + 0x00]
    or      eax, 1
    a32 mov [fs:ebp + 0x00], eax
    mov     ecx, 0x000FFFFF
.xr_wait_run:
    a32 mov eax, [fs:ebp + 0x04]
    test    al, 1
    jz      .xr_running
    dec     ecx
    jnz     .xr_wait_run
    jmp     .xr_fail
.xr_running:
    ; Ensure Port Power (PORTSC.PP bit 9) is enabled on all root hub ports (required by Bochs uPD720202 & PPC=1 hardware)
    movzx   ecx, byte [es:SCRATCH_XHCI_MAX_PORTS]
    xor     ebx, ebx
    xor     dl, dl                          ; DL = 1 if any port needed power-on
.xr_pwr_loop:
    cmp     ebx, ecx
    jae     .xr_pwr_done
    mov     edi, ebx
    shl     edi, 4
    add     edi, ebp
    add     edi, 0x400
    a32 mov eax, [fs:edi]
    test    eax, 0x00000200                 ; PP already set?
    jnz     .xr_pwr_next
    and     eax, 0x0E000E00                 ; preserve RO/RsvdZ, do not W1C change bits
    or      eax, 0x00000200                 ; PP = 1
    a32 mov [fs:edi], eax
    mov     dl, 1
.xr_pwr_next:
    inc     ebx
    jmp     .xr_pwr_loop
.xr_pwr_done:
    test    dl, dl
    jz      .xr_pwr_ready
    mov     eax, 20                         ; allow powered ports to debounce CCS
    call    ehci_delay_ms
.xr_pwr_ready:
    pop     fs
    pop     es
    popad
    clc
    ret

.xr_fail:
    pop     fs
    pop     es
    popad
    stc
    ret

; Enqueue TRB onto an endpoint transfer ring and optionally ring doorbell.
; Inputs: EDI=ring_base, SI=enq_scratch_off (cycle=enq+1), EAX=dw0, EBX=dw1, ECX=dw2, EDX=dw3.
xhci_enq_xfer_trb:
    push    eax
    push    ebx
    push    ecx
    push    edx
    push    esi
    push    edi
    push    ebp
    push    es

    push    eax
    xor     ax, ax
    mov     es, ax
    pop     eax

    movzx   ebp, byte [es:si]
    push    ebp
    shl     ebp, 4
    add     ebp, edi

    push    eax
    movzx   eax, byte [es:si + 1]
    and     eax, 1
    or      edx, eax
    pop     eax

    a32 mov [fs:ebp + 0x00], eax
    a32 mov [fs:ebp + 0x04], ebx
    a32 mov [fs:ebp + 0x08], ecx
    a32 mov [fs:ebp + 0x0C], edx

    pop     ebp
    inc     ebp
    cmp     ebp, 63
    jb      .ex_no_wrap
    push    edi
    add     edi, (63 * 16)
    pop     eax
    a32 mov [fs:edi + 0x00], eax
    a32 mov dword [fs:edi + 0x04], 0
    a32 mov dword [fs:edi + 0x08], 0
    movzx   edx, byte [es:si + 1]
    and     edx, 1
    or      edx, (XHCI_TRB_LINK << 10) | 0x02
    a32 mov [fs:edi + 0x0C], edx
    xor     ebp, ebp
    xor     byte [es:si + 1], 1
.ex_no_wrap:
    mov     ax, bp
    mov     [es:si], al

    pop     es
    pop     ebp
    pop     edi
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    pop     eax
    ret

; Execute EP0 control transfer on active slot.
; Inputs: EAX=setup_lo, EBX=setup_hi, EDX=data_buf (0 if none), CX=data_len, BL_dir via SI (0=OUT/no-data, 1=IN).
xhci_ctrl_xfer:
    pushad
    push    es
    push    di
    xor     di, di
    mov     es, di
    pop     di

    mov     ebp, esi                        ; EBP = dir (0=OUT, 1=IN)

    ; Determine TRT (Transfer Type): 0=no data, 2=OUT data, 3=IN data
    xor     esi, esi
    test    cx, cx
    jz      .xc_trt_ok
    mov     esi, 2
    test    bp, 1
    jz      .xc_trt_ok
    mov     esi, 3
.xc_trt_ok:
    ; Setup Stage TRB (type=2, IDT=1 bit 6, TRT bits 17:16)
    push    ecx
    push    edx
    mov     edi, XHCI_EP0_RING_ADDR
    shl     esi, 16
    or      esi, (XHCI_TRB_SETUP << 10) | 0x40
    mov     edx, esi
    mov     ecx, 8
    mov     si, SCRATCH_XHCI_EP0_ENQ
    call    xhci_enq_xfer_trb
    pop     edx
    pop     ecx

    ; Optional Data Stage TRB (type=3, DIR bit 16 = 1 for IN)
    test    cx, cx
    jz      .xc_status
    push    ecx
    push    edx
    mov     eax, edx
    xor     ebx, ebx
    movzx   ecx, cx
    mov     edx, (XHCI_TRB_DATA << 10)
    test    bp, 1
    jz      .xc_data_out
    or      edx, 0x00010000                 ; DIR = IN
.xc_data_out:
    mov     edi, XHCI_EP0_RING_ADDR
    mov     si, SCRATCH_XHCI_EP0_ENQ
    call    xhci_enq_xfer_trb
    pop     edx
    pop     ecx

.xc_status:
    ; Status Stage TRB (type=4, IOC=1 bit 5, DIR = opposite of data or IN if no data)
    xor     eax, eax
    xor     ebx, ebx
    xor     ecx, ecx
    mov     edx, (XHCI_TRB_STATUS << 10) | 0x20
    test    bp, 1
    jnz     .xc_stat_out
    or      edx, 0x00010000                 ; Status IN
.xc_stat_out:
    mov     edi, XHCI_EP0_RING_ADDR
    mov     si, SCRATCH_XHCI_EP0_ENQ
    call    xhci_enq_xfer_trb

    ; Ring Slot Doorbell target 1 (EP0)
    movzx   eax, byte [es:SCRATCH_XHCI_SLOT]
    shl     eax, 2
    add     eax, [es:SCRATCH_XHCI_DBREGS]
    a32 mov dword [fs:eax], 1

    mov     al, XHCI_TRB_TRANSFER_EVT
    call    xhci_wait_event
    jc      .xc_fail
    cmp     al, 1                           ; Success
    je      .xc_ok
    cmp     al, 13                          ; Short Packet
    je      .xc_ok
.xc_fail:
    pop     es
    popad
    stc
    ret
.xc_ok:
    pop     es
    popad
    clc
    ret

; Execute Bulk OUT or IN transfer on active slot.
; Inputs: AL=dir (0=OUT, 1=IN), EDX=phys buf, CX=bytes.
xhci_bulk_xfer:
    pushad
    push    es
    xor     bx, bx
    mov     es, bx

    mov     bl, al
    mov     eax, edx
    xor     edx, edx
    push    ecx
    movzx   ecx, cx
    push    ebx
    mov     edx, (XHCI_TRB_NORMAL << 10) | 0x20 ; IOC = 1
    xor     ebx, ebx
    test    byte [esp], 1
    jz      .xb_out
    mov     edi, XHCI_BULK_IN_RING_ADDR
    mov     si, SCRATCH_XHCI_BI_ENQ
    call    xhci_enq_xfer_trb
    movzx   ebp, byte [es:SCRATCH_XHCI_EP_IN_DCI]
    jmp     .xb_ring
.xb_out:
    mov     edi, XHCI_BULK_OUT_RING_ADDR
    mov     si, SCRATCH_XHCI_BO_ENQ
    call    xhci_enq_xfer_trb
    movzx   ebp, byte [es:SCRATCH_XHCI_EP_OUT_DCI]
.xb_ring:
    pop     ebx
    pop     ecx

    movzx   eax, byte [es:SCRATCH_XHCI_SLOT]
    shl     eax, 2
    add     eax, [es:SCRATCH_XHCI_DBREGS]
    a32 mov [fs:eax], ebp

    mov     al, XHCI_TRB_TRANSFER_EVT
    call    xhci_wait_event
    jc      .xb_fail
    cmp     al, 1
    je      .xb_ok
    cmp     al, 13
    je      .xb_ok
.xb_fail:
    pop     es
    popad
    stc
    ret
.xb_ok:
    pop     es
    popad
    clc
    ret

; Address device on port BL (1-based), speed BH, configure BOT endpoints, issue SET_CONFIGURATION.
; Returns CF=0 if device is a USB Mass Storage (08h/06h/50h) device.
xhci_enum_port:
    pushad
    push    es
    xor     ax, ax
    mov     es, ax

    mov     [es:SCRATCH_XHCI_PORT_ID], bl
    mov     [es:SCRATCH_XHCI_SPEED], bh

    ; Enable Slot command
    xor     eax, eax
    xor     ebx, ebx
    xor     ecx, ecx
    mov     edx, (XHCI_TRB_ENABLE_SLOT << 10)
    call    xhci_send_cmd
    jc      .ep_fail
    cmp     al, 1
    jne     .ep_fail
    test    ah, ah
    jz      .ep_fail
    mov     [es:SCRATCH_XHCI_SLOT], ah

    ; Reset Input/Dev contexts and EP0/Bulk IN/Bulk OUT rings (0x9B100..0x9CFFF = 0x1F00 B)
    mov     edi, XHCI_INPUT_CTX_ADDR
    mov     eax, (XHCI_CBW_ADDR - XHCI_INPUT_CTX_ADDR)
    call    xhci_zero_mem
    mov     byte [es:SCRATCH_XHCI_EP0_ENQ], 0
    mov     byte [es:SCRATCH_XHCI_EP0_CYCLE], 1
    mov     byte [es:SCRATCH_XHCI_BI_ENQ], 0
    mov     byte [es:SCRATCH_XHCI_BI_CYCLE], 1
    mov     byte [es:SCRATCH_XHCI_BO_ENQ], 0
    mov     byte [es:SCRATCH_XHCI_BO_CYCLE], 1

    ; Context stride = 32 << CSZ
    mov     esi, 32
    cmp     byte [es:SCRATCH_XHCI_CSZ], 1
    jne     .ep_csz_ok
    mov     esi, 64
.ep_csz_ok:
    ; Input Control Context (+0): AddFlags = A0(Slot) | A1(EP0) = 0x03
    a32 mov dword [fs:XHCI_INPUT_CTX_ADDR + 0x04], 0x03

    ; Slot Context (+esi)
    mov     edi, XHCI_INPUT_CTX_ADDR
    add     edi, esi
    movzx   eax, byte [es:SCRATCH_XHCI_SPEED]
    shl     eax, 20                         ; Speed bits 23:20
    or      eax, (1 << 27)                  ; Context Entries = 1
    a32 mov [fs:edi + 0x00], eax
    movzx   eax, byte [es:SCRATCH_XHCI_PORT_ID]
    shl     eax, 16                         ; Root Hub Port Number bits 23:16
    a32 mov [fs:edi + 0x04], eax

    ; EP0 Context (+2*esi)
    add     edi, esi
    movzx   eax, byte [es:SCRATCH_XHCI_SPEED]
    mov     ecx, 64                         ; default FS/HS EP0 MPS
    cmp     al, 2                           ; Low-Speed
    jne     .ep_chk_ss
    mov     ecx, 8
    jmp     .ep_mps0_ok
.ep_chk_ss:
    cmp     al, 4                           ; SuperSpeed / SSP
    jb      .ep_mps0_ok
    mov     ecx, 512
.ep_mps0_ok:
    shl     ecx, 16
    or      ecx, (4 << 3) | (3 << 1)        ; EPType=4 (Control Bidir), CErr=3
    a32 mov [fs:edi + 0x04], ecx
    a32 mov dword [fs:edi + 0x08], XHCI_EP0_RING_ADDR | 1
    a32 mov dword [fs:edi + 0x0C], 0
    a32 mov dword [fs:edi + 0x10], 8        ; Avg TRB Length = 8

    ; Bind DCBAA[slot_id] = XHCI_DEV_CTX_ADDR
    movzx   eax, byte [es:SCRATCH_XHCI_SLOT]
    shl     eax, 3
    add     eax, XHCI_DCBAA_ADDR
    a32 mov dword [fs:eax + 0], XHCI_DEV_CTX_ADDR
    a32 mov dword [fs:eax + 4], 0

    ; Address Device command (BSR = 0)
    mov     eax, XHCI_INPUT_CTX_ADDR
    xor     ebx, ebx
    xor     ecx, ecx
    movzx   edx, byte [es:SCRATCH_XHCI_SLOT]
    shl     edx, 24
    or      edx, (XHCI_TRB_ADDRESS_DEV << 10)
    call    xhci_send_cmd
    jc      .ep_fail
    cmp     al, 1
    jne     .ep_fail

    ; GET_DESCRIPTOR(Configuration, 9 B)
    mov     eax, 0x02000680
    mov     ebx, 0x00090000
    mov     edx, XHCI_DATA_BUF_ADDR
    mov     cx, 9
    mov     si, 1
    call    xhci_ctrl_xfer
    jc      .ep_fail

    a32 movzx ebp, word [fs:XHCI_DATA_BUF_ADDR + 2]
    cmp     bp, 9
    jb      .ep_fail
    cmp     bp, XHCI_DESC_BUF_SIZE
    jbe     .ep_dlen_ok
    mov     bp, XHCI_DESC_BUF_SIZE
.ep_dlen_ok:
    mov     eax, 0x02000680
    mov     ebx, ebp
    shl     ebx, 16
    mov     edx, XHCI_DATA_BUF_ADDR
    mov     cx, bp
    mov     si, 1
    call    xhci_ctrl_xfer
    jc      .ep_fail

    ; Walk descriptor chain strictly for BOT (08h/06h/50h) Bulk IN & Bulk OUT
    mov     byte [es:SCRATCH_XHCI_CFG_VAL], 1
    mov     byte [es:SCRATCH_XHCI_EP_IN_DCI], 0
    mov     byte [es:SCRATCH_XHCI_EP_OUT_DCI], 0
    xor     edx, edx
    xor     bh, bh                          ; b0=in_bot, b1=have_in, b2=have_out
.ep_parse:
    cmp     dx, bp
    jae     .ep_parsed
    mov     edi, XHCI_DATA_BUF_ADDR
    add     edi, edx
    a32 movzx ecx, byte [fs:edi + 0]
    cmp     cl, 2
    jb      .ep_parsed
    mov     eax, edx
    add     eax, ecx
    cmp     ax, bp
    ja      .ep_parsed
    a32 mov al, [fs:edi + 1]
    cmp     al, USB_DESC_TYPE_CFG
    jne     .ep_chk_if
    cmp     cl, 6
    jb      .ep_next_desc
    a32 mov al, [fs:edi + 5]
    test    al, al
    jz      .ep_next_desc
    mov     [es:SCRATCH_XHCI_CFG_VAL], al
    jmp     .ep_next_desc
.ep_chk_if:
    cmp     al, USB_DESC_TYPE_IF
    jne     .ep_chk_ep
    cmp     cl, 9
    jb      .ep_next_desc
    mov     al, bh
    and     al, 0x06
    cmp     al, 0x06
    je      .ep_parsed                      ; already found a complete BOT interface
    xor     bh, bh                          ; reset IN/OUT flags across interfaces
    a32 mov al, [fs:edi + 5]
    cmp     al, 0x08
    jne     .ep_next_desc
    a32 mov al, [fs:edi + 6]
    cmp     al, 0x06
    jne     .ep_next_desc
    a32 mov al, [fs:edi + 7]
    cmp     al, 0x50
    jne     .ep_next_desc
    or      bh, 1
    jmp     .ep_next_desc
.ep_chk_ep:
    cmp     cl, 7
    jb      .ep_next_desc
    cmp     al, USB_DESC_TYPE_EP
    jne     .ep_next_desc
    test    bh, 1
    jz      .ep_next_desc
    a32 mov al, [fs:edi + 3]
    and     al, 3
    cmp     al, USB_EP_TYPE_BULK
    jne     .ep_next_desc
    a32 mov al, [fs:edi + 2]
    mov     ah, al
    and     ah, 0x0F
    jz      .ep_next_desc
    a32 mov si, word [fs:edi + 4]
    and     si, 0x07FF
    test    si, si
    jnz     .ep_mps_ok
    mov     si, 512
.ep_mps_ok:
    shl     ah, 1                           ; DCI = ep * 2 (+ 1 if IN)
    test    al, 0x80
    jz      .ep_bulk_out
    or      ah, 1
    mov     [es:SCRATCH_XHCI_EP_IN_DCI], ah
    mov     [es:SCRATCH_XHCI_MPS_IN], si
    or      bh, 2
    jmp     .ep_next_desc
.ep_bulk_out:
    mov     [es:SCRATCH_XHCI_EP_OUT_DCI], ah
    mov     [es:SCRATCH_XHCI_MPS_OUT], si
    or      bh, 4
.ep_next_desc:
    add     dx, cx
    jmp     .ep_parse

.ep_parsed:
    and     bh, 6
    cmp     bh, 6
    jne     .ep_fail

    ; Configure Endpoint command
    mov     edi, XHCI_INPUT_CTX_ADDR
    mov     eax, 0x0800
    call    xhci_zero_mem

    mov     esi, 32
    cmp     byte [es:SCRATCH_XHCI_CSZ], 1
    jne     .ep_cfg_csz
    mov     esi, 64
.ep_cfg_csz:
    movzx   ecx, byte [es:SCRATCH_XHCI_EP_IN_DCI]
    movzx   edx, byte [es:SCRATCH_XHCI_EP_OUT_DCI]
    mov     eax, 1                          ; A0 = Slot Context
    bts     eax, ecx
    bts     eax, edx
    a32 mov [fs:XHCI_INPUT_CTX_ADDR + 0x04], eax

    ; Copy Slot Context from Device Context and update Context Entries = max(in_dci, out_dci)
    mov     ebx, ecx
    cmp     edx, ebx
    jbe     .ep_max_dci
    mov     ebx, edx
.ep_max_dci:
    mov     edi, XHCI_INPUT_CTX_ADDR
    add     edi, esi
    a32 mov eax, [fs:XHCI_DEV_CTX_ADDR + 0x00]
    and     eax, 0x07FFFFFF
    shl     ebx, 27
    or      eax, ebx
    a32 mov [fs:edi + 0x00], eax
    a32 mov eax, [fs:XHCI_DEV_CTX_ADDR + 0x04]
    a32 mov [fs:edi + 0x04], eax

    ; Bulk IN Endpoint Context (EPType = 6)
    mov     eax, ecx
    inc     eax                             ; Input Context offset index = DCI + 1
    imul    eax, esi
    add     eax, XHCI_INPUT_CTX_ADDR
    movzx   ebx, word [es:SCRATCH_XHCI_MPS_IN]
    shl     ebx, 16
    or      ebx, (6 << 3) | (3 << 1)
    a32 mov [fs:eax + 0x04], ebx
    a32 mov dword [fs:eax + 0x08], XHCI_BULK_IN_RING_ADDR | 1
    a32 mov dword [fs:eax + 0x0C], 0
    a32 mov dword [fs:eax + 0x10], 512

    ; Bulk OUT Endpoint Context (EPType = 2)
    mov     eax, edx
    inc     eax
    imul    eax, esi
    add     eax, XHCI_INPUT_CTX_ADDR
    movzx   ebx, word [es:SCRATCH_XHCI_MPS_OUT]
    shl     ebx, 16
    or      ebx, (2 << 3) | (3 << 1)
    a32 mov [fs:eax + 0x04], ebx
    a32 mov dword [fs:eax + 0x08], XHCI_BULK_OUT_RING_ADDR | 1
    a32 mov dword [fs:eax + 0x0C], 0
    a32 mov dword [fs:eax + 0x10], 512

    mov     eax, XHCI_INPUT_CTX_ADDR
    xor     ebx, ebx
    xor     ecx, ecx
    movzx   edx, byte [es:SCRATCH_XHCI_SLOT]
    shl     edx, 24
    or      edx, (XHCI_TRB_CONFIG_EP << 10)
    call    xhci_send_cmd
    jc      .ep_fail
    cmp     al, 1
    jne     .ep_fail

    ; SET_CONFIGURATION(bConfigurationValue)
    movzx   eax, byte [es:SCRATCH_XHCI_CFG_VAL]
    shl     eax, 16
    or      eax, 0x00000900
    xor     ebx, ebx
    xor     edx, edx
    xor     cx, cx
    xor     si, si
    call    xhci_ctrl_xfer
    jc      .ep_fail

    ; Issue TEST UNIT READY to clear initial Unit Attention
    call    xhci_test_unit_ready

    pop     es
    popad
    clc
    ret

.ep_fail:
    pop     es
    popad
    stc
    ret

xhci_test_unit_ready:
    pushad
    mov     di, USB_TUR_RETRIES
.xt_loop:
    mov     esi, XHCI_CBW_ADDR
    a32 mov dword [fs:esi + 0x00], 0x43425355
    a32 mov dword [fs:esi + 0x04], 2
    a32 mov dword [fs:esi + 0x08], 0
    a32 mov byte  [fs:esi + 0x0C], 0
    a32 mov byte  [fs:esi + 0x0D], 0
    a32 mov byte  [fs:esi + 0x0E], 6
    a32 mov dword [fs:esi + 0x0F], 0
    a32 mov word  [fs:esi + 0x13], 0

    xor     al, al
    mov     edx, XHCI_CBW_ADDR
    mov     cx, 31
    call    xhci_bulk_xfer
    jc      .xt_retry

    mov     al, 1
    mov     edx, XHCI_CSW_ADDR
    mov     cx, 13
    call    xhci_bulk_xfer
    jc      .xt_retry

    a32 mov al, [fs:XHCI_CSW_ADDR + 12]
    test    al, al
    jz      .xt_done
.xt_retry:
    mov     eax, 10
    call    ehci_delay_ms
    dec     di
    jnz     .xt_loop
.xt_done:
    popad
    ret

; Issue SCSI READ CAPACITY(10) (0x25) over xHCI BOT.
; Returns CF=0, EAX=logical block size (512/1024/2048/4096).
xhci_read_capacity:
    push    ebx
    push    ecx
    push    edx
    push    esi
    push    di
    mov     di, USB_TUR_RETRIES
.xrc_loop:
    mov     esi, XHCI_CBW_ADDR
    a32 mov dword [fs:esi + 0x00], 0x43425355
    a32 mov dword [fs:esi + 0x04], 3
    a32 mov dword [fs:esi + 0x08], 8
    a32 mov byte  [fs:esi + 0x0C], 0x80
    a32 mov byte  [fs:esi + 0x0D], 0
    a32 mov byte  [fs:esi + 0x0E], 10
    a32 mov byte  [fs:esi + 0x0F], 0x25
    a32 mov dword [fs:esi + 0x10], 0
    a32 mov dword [fs:esi + 0x14], 0
    a32 mov word  [fs:esi + 0x18], 0

    xor     al, al
    mov     edx, XHCI_CBW_ADDR
    mov     cx, 31
    call    xhci_bulk_xfer
    jc      .xrc_retry

    mov     al, 1
    mov     edx, XHCI_DATA_BUF_ADDR
    mov     cx, 8
    call    xhci_bulk_xfer
    jc      .xrc_retry

    mov     al, 1
    mov     edx, XHCI_CSW_ADDR
    mov     cx, 13
    call    xhci_bulk_xfer
    jc      .xrc_retry

    a32 mov al, [fs:XHCI_CSW_ADDR + 12]
    test    al, al
    jnz     .xrc_retry
    a32 mov eax, [fs:XHCI_DATA_BUF_ADDR + 4]
    bswap   eax
    call    usb_validate_blk_size
    jnc     .xrc_ok
    jmp     .xrc_fail
.xrc_retry:
    mov     eax, 10
    call    ehci_delay_ms
    dec     di
    jnz     .xrc_loop
.xrc_fail:
    pop     di
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    stc
    ret
.xrc_ok:
    pop     di
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    clc
    ret

; Reset port BL (1-based) on active xHCI controller. Returns CF=0, BH=speed ID if enabled.
xhci_reset_port:
    push    eax
    push    ecx
    push    edi
    push    es
    xor     ax, ax
    mov     es, ax
    movzx   edi, bl
    dec     edi
    shl     edi, 4
    add     edi, [es:SCRATCH_XHCI_OPREGS]
    add     edi, 0x400                      ; PORTSC[port]

    a32 mov eax, [fs:edi]
    test    al, 1                           ; CCS
    jz      .rp_fail

    ; If already enabled (e.g. USB 3.0 SuperSpeed link auto-trained), skip reset
    test    al, 2                           ; PED
    jnz     .rp_enabled

    ; Assert Port Reset (PR bit 4), preserve PP (bit 9), never set PED (bit 1)
    and     eax, 0x0E000E00
    or      eax, 0x00000210                 ; PP | PR
    a32 mov [fs:edi], eax

    mov     ecx, 200                        ; wait up to 200 ms for PED=1
.rp_wait:
    a32 mov eax, [fs:edi]
    test    al, 2                           ; PED
    jnz     .rp_enabled
    push    eax
    mov     eax, 1
    call    ehci_delay_ms
    pop     eax
    dec     ecx
    jnz     .rp_wait
    jmp     .rp_fail

.rp_enabled:
    shr     eax, 10
    and     al, 0x0F
    test    al, al
    jz      .rp_fail
    mov     bh, al
    pop     es
    pop     edi
    pop     ecx
    pop     eax
    clc
    ret
.rp_fail:
    pop     es
    pop     edi
    pop     ecx
    pop     eax
    stc
    ret

; Probe ALL discovered xHCI controllers and ALL root hub ports, registering every Mass Storage
; BOT device into INT 13h (0x80..0xFF).
xhci_init:
    pushad
    push    es
    push    fs

    xor     ax, ax
    mov     es, ax
    mov     byte [es:SCRATCH_XHCI_FOUND_DRV], 0
    mov     dword [es:SCRATCH_XHCI_SCRATCH_EXT], 0
    mov     word [es:SCRATCH_XHCI_SCRATCH_EXT_CNT], 0
    cmp     byte [es:SCRATCH_XHCI_COUNT], 0
    je      .xi_none

    xor     ebp, ebp
    xor     bh, bh                          ; controller index
.xi_ctrl_loop:
    cmp     bh, [es:SCRATCH_XHCI_COUNT]
    jae     .xi_done

    call    xhci_reset_and_start
    jc      .xi_next_ctrl

    movzx   ecx, byte [es:SCRATCH_XHCI_MAX_PORTS]
    mov     bl, 1                           ; 1-based root hub port
.xi_port_loop:
    cmp     bl, cl
    ja      .xi_next_ctrl

    push    bx
    call    xhci_reset_port                 ; returns BH=speed if enabled
    jc      .xi_next_port_pop
    call    xhci_enum_port
    pop     bx
    jc      .xi_next_port

    ; Register discovered xHCI BOT drive in INT 13h (BH=ctrl_idx, AH=port_id, ECX=blk_size)
    push    ecx
    push    edx
    call    xhci_read_capacity
    jc      .xi_next_port_rc_fail
    cmp     eax, 512
    jbe     .xi_rc_ok
    push    eax
    call    usb_alloc_4k_bounce
    pop     eax
    jc      .xi_next_port_rc_fail
.xi_rc_ok:
    mov     ecx, eax
    mov     al, DRV_TYPE_USB_XHCI
    mov     ah, bl
    call    register_drive_ex
    jc      .xi_full
    ; Store per-drive metadata: [0]=ctrl, [1]=port_id, [2]=in_dci, [3]=out_dci, [4..5]=mps_in, [6..7]=mps_out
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
    mov     al, [ds:SCRATCH_XHCI_CUR_CTRL]
    mov     [es:si + 0], al
    mov     al, [ds:SCRATCH_XHCI_PORT_ID]
    mov     [es:si + 1], al
    mov     al, [ds:SCRATCH_XHCI_EP_IN_DCI]
    mov     [es:si + 2], al
    mov     al, [ds:SCRATCH_XHCI_EP_OUT_DCI]
    mov     [es:si + 3], al
    mov     ax, [ds:SCRATCH_XHCI_MPS_IN]
    mov     [es:si + 4], ax
    mov     ax, [ds:SCRATCH_XHCI_MPS_OUT]
    mov     [es:si + 6], ax
    pop     ds
    pop     es
    pop     edx
    pop     ecx
    inc     ebp
    jmp     .xi_next_port

.xi_full:
    pop     edx
    pop     ecx
    jmp     .xi_done

.xi_next_port_rc_fail:
    pop     edx
    pop     ecx
    jmp     .xi_next_port

.xi_next_port_pop:
    pop     bx
.xi_next_port:
    inc     bl
    jmp     .xi_port_loop

.xi_next_ctrl:
    inc     bh
    jmp     .xi_ctrl_loop

.xi_done:
    test    ebp, ebp
    jz      .xi_none
    mov     byte [es:SCRATCH_XHCI_FOUND_DRV], 1
    pop     fs
    pop     es
    popad
    clc
    ret
.xi_none:
    pop     fs
    pop     es
    popad
    stc
    ret

; Read sectors using SCSI READ(10) over xHCI BOT.
; Inputs: EBX=LBA, CX=count, ES:DI=dst buffer, DL=ctrl_idx, DH=drv_slot(0..127).
xhci_read_sectors:
    test    cx, cx
    jnz     .xr_cnt_ok
    xor     ah, ah
    clc
    ret
.xr_cnt_ok:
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
    mov     ebp, eax                        ; linear dst buffer

    xor     ax, ax
    mov     ds, ax

    ; Load target port & ctrl from EBDA_DRV_STATE_OFF + slot * 8 (preserve EBX=LBA32!)
    push    ebx
    movzx   si, dh
    push    dx                              ; save DH=drv_slot on stack
    shl     si, 3
    add     si, EBDA_DRV_STATE_OFF
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     bh, dl                          ; ctrl_idx
    mov     al, [es:si + 1]                 ; port_id (1-based)
    xor     dx, dx
    mov     es, dx

    ; Lazily re-activate controller/port if last active drive was a different one
    cmp     bh, [ds:SCRATCH_XHCI_CUR_CTRL]
    jne     .xr_reactivate
    cmp     al, [ds:SCRATCH_XHCI_PORT_ID]
    je      .xr_ready_pop
.xr_reactivate:
    push    ax
    call    xhci_reset_and_start
    pop     ax
    jc      .xr_inval_fail_pop
    mov     bl, al
    call    xhci_reset_port
    jc      .xr_inval_fail_pop
    call    xhci_enum_port
    jc      .xr_inval_fail_pop
.xr_ready_pop:
    pop     dx                              ; restore DH=drv_slot
    pop     ebx

    call    usb_get_drv_blk_size            ; EAX = 512, 1024, 2048, or 4096
    cmp     eax, 512
    ja      .xr_non512_start

.xr_ready:
.xr_chunk_loop:
    test    cx, cx
    jz      .xr_all_done
    ; Keep every single Normal TRB inside one 64 KiB window (xHCI §4.11.2.1).
    mov     eax, ebp
    and     eax, 0xFFFF
    mov     edx, 0x10000
    sub     edx, eax
    shr     edx, 9                          ; whole 512 B sectors before 64 KiB boundary
    mov     ax, cx
    cmp     ax, 8
    jbe     .xr_chunk_cap8
    mov     ax, 8
.xr_chunk_cap8:
    test    dx, dx
    jz      .xr_chunk_bounce
    cmp     ax, dx
    jbe     .xr_chunk_ok
    mov     ax, dx
    jmp     .xr_chunk_ok
.xr_chunk_bounce:
    mov     ax, 1
.xr_chunk_ok:
    sub     cx, ax
    push    cx                              ; remaining sectors
    push    ebp                             ; cur phys dst
    push    ebx                             ; cur LBA
    mov     cx, ax
    push    word USB_READ_RETRIES
.xr_retry_loop:
    mov     esi, XHCI_CBW_ADDR
    a32 mov dword [fs:esi + 0x00], 0x43425355
    a32 mov dword [fs:esi + 0x04], 1
    movzx   eax, cx
    shl     eax, 9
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
    mov     al, ch
    mov     ah, cl
    a32 mov [fs:esi + 0x16], ax
    a32 mov byte  [fs:esi + 0x18], 0

    xor     al, al
    mov     edx, XHCI_CBW_ADDR
    push    cx
    mov     cx, 31
    call    xhci_bulk_xfer
    pop     cx
    jc      .xr_retry_next

    mov     al, 1
    mov     edx, ebp
    push    eax
    mov     eax, ebp
    and     eax, 0xFFFF
    cmp     eax, 0xFE00
    pop     eax
    jbe     .xr_data_direct
    mov     edx, IO_SECTOR_BOUNCE_ADDR
.xr_data_direct:
    push    cx
    shl     cx, 9
    call    xhci_bulk_xfer
    pop     cx
    jc      .xr_retry_next

    mov     al, 1
    mov     edx, XHCI_CSW_ADDR
    push    cx
    mov     cx, 13
    call    xhci_bulk_xfer
    pop     cx
    jc      .xr_retry_next

    a32 mov eax, [fs:XHCI_CSW_ADDR + 0]
    cmp     eax, 0x53425355
    jne     .xr_retry_next
    a32 mov eax, [fs:XHCI_CSW_ADDR + 4]
    cmp     eax, 1
    jne     .xr_retry_next
    a32 mov al, [fs:XHCI_CSW_ADDR + 12]
    test    al, al
    jnz     .xr_retry_next
    ; Copy bounce buffer into caller EBP if straddling 64 KiB boundary
    mov     eax, ebp
    and     eax, 0xFFFF
    cmp     eax, 0xFE00
    jbe     .xr_ok
    push    esi
    push    ecx
    mov     esi, IO_SECTOR_BOUNCE_ADDR
    mov     ecx, 128
.xr_bcopy:
    a32 mov eax, [fs:esi]
    a32 mov [fs:ebp], eax
    add     esi, 4
    add     ebp, 4
    dec     ecx
    jnz     .xr_bcopy
    sub     ebp, 512
    pop     ecx
    pop     esi
    jmp     .xr_ok

.xr_retry_next:
    mov     si, sp
    dec     word [ss:si]
    jnz     .xr_retry_loop
    add     sp, 12
    jmp     .xr_fail

.xr_inval_fail_pop:
    mov     byte [ds:SCRATCH_XHCI_CUR_CTRL], 0xFF
    mov     byte [ds:SCRATCH_XHCI_PORT_ID], 0
.xr_fail_pop:
    pop     dx
    pop     ebx
.xr_fail:
    pop     fs
    pop     es
    pop     ds
    popad
    mov     ah, 0x04
    stc
    ret

.xr_ok:
    add     sp, 2
    pop     ebx
    pop     ebp
    pop     ax                              ; remaining sectors
    movzx   esi, cx
    add     ebx, esi
    shl     esi, 9
    add     ebp, esi
    mov     cx, ax
    jmp     .xr_chunk_loop

.xr_all_done:
    pop     fs
    pop     es
    pop     ds
    popad
    xor     ah, ah
    clc
    ret

.xr_non512_start:
    push    ax                              ; save blk_size
    call    usb_alloc_4k_bounce             ; EAX = 4 KiB bounce phys addr
    jc      .xr_n512_fail_hdr
    mov     edi, eax
    pop     ax
    push    edi                             ; [sp+2] = bounce
    push    ax                              ; [sp]   = blk_size
.xr_n512_loop:
    test    cx, cx
    jz      .xr_n512_done
    pop     ax
    pop     edi
    push    edi
    push    ax
    push    cx                              ; remaining 512B sectors
    push    ebp                             ; dst phys
    push    ebx                             ; cur 512B LBA

    movzx   eax, ax
    push    eax
    push    edi
    call    usb_blk_geom
    mov     esi, ebx
    and     esi, edi                        ; slice_idx
    shr     ebx, cl                         ; native LBA
    pop     edi
    pop     eax

    push    esi
    push    word USB_READ_RETRIES
.xr_n512_retry:
    push    eax
    mov     esi, XHCI_CBW_ADDR
    a32 mov dword [fs:esi + 0x00], 0x43425355
    a32 mov dword [fs:esi + 0x04], 1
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
    a32 mov word  [fs:esi + 0x16], 0x0100   ; 1 native block (BE)
    a32 mov byte  [fs:esi + 0x18], 0

    xor     al, al
    mov     edx, XHCI_CBW_ADDR
    mov     cx, 31
    call    xhci_bulk_xfer
    pop     eax
    jc      .xr_n512_rnext

    push    eax
    mov     cx, ax
    mov     al, 1
    mov     edx, edi
    call    xhci_bulk_xfer
    pop     eax
    jc      .xr_n512_rnext

    push    eax
    mov     al, 1
    mov     edx, XHCI_CSW_ADDR
    mov     cx, 13
    call    xhci_bulk_xfer
    pop     eax
    jc      .xr_n512_rnext

    a32 mov edx, [fs:XHCI_CSW_ADDR + 0]
    cmp     edx, 0x53425355
    jne     .xr_n512_rnext
    a32 mov edx, [fs:XHCI_CSW_ADDR + 4]
    cmp     edx, 1
    jne     .xr_n512_rnext
    a32 mov dl, [fs:XHCI_CSW_ADDR + 12]
    test    dl, dl
    jz      .xr_n512_blk_ok
.xr_n512_rnext:
    mov     si, sp
    dec     word [ss:si]
    jnz     .xr_n512_retry
    add     sp, 22
    jmp     .xr_fail

.xr_n512_blk_ok:
    add     sp, 2
    pop     esi
    pop     ebx
    pop     ebp
    pop     cx

    shr     eax, 9
    sub     eax, esi
    movzx   edx, cx
    cmp     eax, edx
    jbe     .xr_n512_cnt_ok
    mov     eax, edx
.xr_n512_cnt_ok:
    push    ax
    push    ebx
    shl     esi, 9
    add     esi, edi
    mov     edx, eax
    shl     edx, 7
.xr_n512_cp:
    a32 mov ebx, [fs:esi]
    a32 mov [fs:ebp], ebx
    add     esi, 4
    add     ebp, 4
    dec     edx
    jnz     .xr_n512_cp
    pop     ebx
    pop     ax
    movzx   esi, ax
    add     ebx, esi
    sub     cx, si
    jmp     .xr_n512_loop

.xr_n512_done:
    add     sp, 6
    jmp     .xr_all_done
.xr_n512_fail_hdr:
    add     sp, 2
    jmp     .xr_fail
