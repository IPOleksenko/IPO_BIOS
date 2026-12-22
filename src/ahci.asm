; Real-mode multi-controller SATA AHCI & SATA ATAPI driver
; (uses FS 4 GiB unreal mode for 32-bit HBA MMIO and DMA)

BITS 16

; Load FS with a 4 GiB flat descriptor (G=1, D/B=0) using a temp stack GDT
enable_unreal_mode:
    pushf
    push    eax
    push    ebx
    push    ds

    cli
    ; Preserve caller's 6-byte GDTR (e.g., OS bootloader switching to protected mode)
    sub     sp, 6
    mov     bx, sp
    o32 sgdt [ss:bx]

    ; Selector 0x08: 4 GiB flat data (A=1 for strict hypervisors/RO GDT), selector 0x00: null
    push    dword 0x008F9300
    push    dword 0x0000FFFF
    push    dword 0
    push    dword 0

    ; Linear GDT base = (SS << 4) + SP
    mov     bx, ss
    movzx   ebx, bx
    shl     ebx, 4
    movzx   eax, sp
    add     ebx, eax

    push    ebx
    push    word 15

    mov     bx, sp
    o32 lgdt [ss:bx]
    add     sp, 6

    mov     eax, cr0
    or      al, 0x01
    mov     cr0, eax
    jmp     short $+2                       ; serialize pipeline

    mov     ax, 0x08
    mov     fs, ax

    mov     eax, cr0
    and     al, 0xFE
    mov     cr0, eax
    jmp     FW_RAM_SEG:.real_mode           ; reload CS and flush prefetch queue
.real_mode:

    add     sp, 16
    mov     bx, sp
    o32 lgdt [ss:bx]
    add     sp, 6

    pop     ds
    pop     ebx
    pop     eax
    popf
    ret

; Load AHCI ABAR for controller index BH into ESI (ES=0). Returns CF=1 if invalid.
ahci_get_ctrl_bar:
    push    es
    push    bx
    xor     ax, ax
    mov     es, ax
    cmp     bh, [es:SCRATCH_AHCI_COUNT]
    jae     .bad_ctrl
    movzx   bx, bh
    shl     bx, 2
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     esi, [es:EBDA_AHCI_BARS_OFF + bx]
    test    esi, esi
    jz      .bad_ctrl
    pop     bx
    pop     es
    clc
    ret
.bad_ctrl:
    pop     bx
    pop     es
    stc
    ret

; Probe ALL discovered AHCI controllers and ALL implemented ports (SATA HDD + SATA ATAPI).
; Returns CF=0 if at least one SATA/ATAPI drive was registered.
ahci_init:
    pushad
    push    es
    push    fs

    xor     ax, ax
    mov     es, ax
    mov     byte [es:SCRATCH_ATAPI_FOUND], 0

    cmp     byte [es:SCRATCH_AHCI_COUNT], 0
    je      .ahci_not_found

    call    enable_unreal_mode

    xor     ebp, ebp                        ; EBP = total registered SATA/ATAPI drives
    xor     bh, bh                          ; controller index 0..count-1
.ctrl_loop:
    cmp     bh, [es:SCRATCH_AHCI_COUNT]
    jae     .ctrl_done

    call    ahci_get_ctrl_bar
    jc      .next_ctrl

    mov     [es:SCRATCH_AHCI_CUR_CTRL], bh
    mov     [es:SCRATCH_AHCI_BAR5], esi

    ; Set GHC.AE (ABAR + 0x04 bit 31)
    a32 mov eax, [fs:esi + 0x04]
    or      eax, 0x80000000
    a32 mov [fs:esi + 0x04], eax

    ; Read PI (implemented ports mask at ABAR + 0x0C)
    a32 mov eax, [fs:esi + 0x0C]
    mov     [es:SCRATCH_AHCI_PORTS], eax
    test    eax, eax
    jz      .next_ctrl

    xor     ecx, ecx
.port_loop:
    mov     eax, [es:SCRATCH_AHCI_PORTS]
    bt      eax, ecx
    jnc     .next_port

    ; PxBase = ABAR + 0x100 + (port * 0x80)
    mov     edi, ecx
    shl     edi, 7
    add     edi, 0x100
    add     edi, esi

    ; Assert SUD (bit 1) and POD (bit 2) in PxCMD (+0x18)
    a32 mov eax, [fs:edi + 0x18]
    or      eax, 0x00000006
    a32 mov [fs:edi + 0x18], eax

    ; PxSSTS (+0x28) DET[3:0] == 3 means device present and PHY up
    a32 mov eax, [fs:edi + 0x28]
    and     al, 0x0F
    cmp     al, 0x03
    jne     .next_port

    ; Some HBAs (incl. ICH9/Q35) leave PxSIG=0xFFFFFFFF until the port receives its
    ; initial D2H Register FIS via FRE=1 (AHCI 1.3.1 §10.1.2). Briefly start/stop
    ; the port if PxSIG is still unknown, then poll briefly for the signature.
    a32 mov eax, [fs:edi + 0x24]
    cmp     eax, 0xFFFFFFFF
    jne     .sig_ready
    push    ecx
    call    ahci_stop_port
    xor     al, al
    call    ahci_start_port
    mov     ecx, 0x1000
.wait_sig:
    a32 mov eax, [fs:edi + 0x24]
    cmp     eax, 0xFFFFFFFF
    jne     .sig_got
    dec     ecx
    jnz     .wait_sig
.sig_got:
    push    eax
    call    ahci_stop_port
    pop     eax
    pop     ecx
.sig_ready:
    cmp     eax, 0xFFFFFFFF                 ; no valid device signature reported
    je      .next_port

    ; Reject invalid/uninitialized PxSIG=0x00000000; accept only SATA disk (0x00000101) / ATAPI
    test    eax, eax
    jz      .next_port
    cmp     eax, 0x96690101                 ; Port Multiplier (not yet handled)
    je      .next_port
    cmp     eax, 0xC33C0101                 ; SEMB enclosure
    je      .next_port
    cmp     eax, 0xEB140101                 ; SATA ATAPI optical drive
    je      .reg_atapi
    cmp     eax, 0x00000101                 ; Standard SATA disk
    jne     .next_port
    mov     byte [es:SCRATCH_AHCI_PORT_N], cl
    mov     dword [es:SCRATCH_AHCI_PXBASE], edi
    push    ecx
    mov     al, DRV_TYPE_SATA_AHCI
    mov     ah, cl
    xor     ecx, ecx
    call    register_drive_ex
    pop     ecx
    jc      .next_port
    inc     ebp
    jmp     .next_port

.reg_atapi:
    push    ecx
    mov     al, DRV_TYPE_SATA_ATAPI
    mov     ah, cl
    xor     ecx, ecx
    call    register_drive_ex
    pop     ecx
    jc      .next_port
    mov     byte [es:SCRATCH_ATAPI_FOUND], 1
    inc     ebp

.next_port:
    inc     ecx
    cmp     ecx, 32                         ; PI is a 32-bit mask per AHCI spec
    jb      .port_loop

.next_ctrl:
    inc     bh
    jmp     .ctrl_loop

.ctrl_done:
    test    ebp, ebp
    jz      .ahci_not_found

    pop     fs
    pop     es
    popad
    clc
    ret

.ahci_not_found:
    pop     fs
    pop     es
    popad
    stc
    ret

; Common port stop helper: EDI = PxBase. Stops ST/FRE and waits for CR/FR clear.
ahci_stop_port:
    push    eax
    push    si
    a32 mov eax, [fs:edi + 0x18]
    and     eax, ~0x0011
    a32 mov [fs:edi + 0x18], eax
    mov     si, 0xFFFF
.st_wait:
    a32 mov eax, [fs:edi + 0x18]
    test    eax, 0xC000
    jz      .st_done
    pause
    dec     si
    jnz     .st_wait
.st_done:
    pop     si
    pop     eax
    ret

; Common port bind+start helper: EDI = PxBase, AL = 1 for ATAPI (sets PxCMD.ATAPI bit 24)
ahci_start_port:
    push    eax
    push    ebx
    push    si
    mov     bl, al
    a32 mov dword [fs:edi + 0x00], AHCI_CMD_LIST_ADDR
    a32 mov dword [fs:edi + 0x04], 0
    a32 mov dword [fs:edi + 0x08], AHCI_RX_FIS_ADDR
    a32 mov dword [fs:edi + 0x0C], 0
    a32 mov dword [fs:edi + 0x30], 0xFFFFFFFF
    a32 mov dword [fs:edi + 0x10], 0xFFFFFFFF

    a32 mov eax, [fs:edi + 0x18]
    and     eax, ~0x01000000                ; clear ATAPI bit first
    test    bl, bl
    jz      .sp_no_atapi
    or      eax, 0x01000000                 ; set PxCMD.ATAPI for optical drives
.sp_no_atapi:
    or      eax, 0x0010                     ; FRE
    a32 mov [fs:edi + 0x18], eax

    mov     si, 0x1000
.sp_wait_tfd:
    a32 mov eax, [fs:edi + 0x20]
    test    al, 0x88                        ; BSY | DRQ
    jz      .sp_tfd_ok
    pause
    dec     si
    jnz     .sp_wait_tfd
    pop     si                              ; TFD stuck busy/DRQ: do NOT start ST
    pop     ebx
    pop     eax
    stc
    ret
.sp_tfd_ok:
    a32 mov eax, [fs:edi + 0x18]
    or      eax, 0x0001                     ; ST
    a32 mov [fs:edi + 0x18], eax
    pop     si
    pop     ebx
    pop     eax
    clc
    ret

; Read sectors using AHCI DMA for a specific controller & port.
; Inputs: AL=port number (0..31), BH=controller index, EBX=LBA, CX=count (1..128), ES:DI=dst buffer.
; Output: CF=0 on success, CF=1 with AH=status on error.
ahci_read_sectors:
    test    cx, cx
    jnz     .ahci_cnt_ok
    xor     ah, ah
    clc
    ret
.ahci_cnt_ok:
    pushad
    push    ds
    push    es
    push    fs

    movzx   ebp, al                         ; port number
    mov     ax, es
    movzx   eax, ax
    shl     eax, 4
    movzx   edx, di
    add     eax, edx
    push    eax                             ; save linear dst buffer

    xor     ax, ax
    mov     es, ax
    push    ebx                             ; preserve LBA32 (ahci_get_ctrl_bar takes BH=ctrl_idx)
    mov     bh, [es:SCRATCH_AHCI_CUR_CTRL]
    call    ahci_get_ctrl_bar
    pop     ebx
    jc      .ahci_bad_ctrl

    mov     edi, ebp
    shl     edi, 7
    add     edi, 0x100
    add     edi, esi                        ; PxBase = ABAR + 0x100 + port*0x80
    pop     ebp                             ; EBP = linear dst buffer

    call    enable_unreal_mode

.ahci_batch_loop:
    push    cx
    push    ebx
    cmp     cx, 8192                        ; cap single PRDT entry at 4 MiB (22-bit DBC)
    jbe     .ahci_batch_ok
    mov     cx, 8192
.ahci_batch_ok:
    ; Bounce odd-aligned destination buffers (AHCI PRDT DBA bit 0 is reserved = 0)
    test    ebp, 1
    jz      .ahci_aligned_buf
    mov     cx, 1
.ahci_aligned_buf:
    call    ahci_stop_port
    xor     al, al                          ; non-ATAPI
    call    ahci_start_port
    jc      .cmd_error_batch

    ; Command header slot 0: PRDTL=1, CFL=5 dwords -> 0x00010005
    mov     esi, AHCI_CMD_LIST_ADDR
    a32 mov dword [fs:esi + 0x00], 0x00010005
    a32 mov dword [fs:esi + 0x04], 0
    a32 mov dword [fs:esi + 0x08], AHCI_CMD_TAB_ADDR
    a32 mov dword [fs:esi + 0x0C], 0

    ; 20 B Host-to-Device Register FIS at AHCI_CMD_TAB_ADDR
    mov     esi, AHCI_CMD_TAB_ADDR
    a32 mov dword [fs:esi + 0x00], 0x00258027 ; ATA READ DMA EXT (0x25), C=1, type 0x27
    mov     eax, ebx
    and     eax, 0x00FFFFFF
    or      eax, 0x40000000
    a32 mov [fs:esi + 0x04], eax
    mov     eax, ebx
    shr     eax, 24
    and     eax, 0x000000FF
    a32 mov [fs:esi + 0x08], eax
    movzx   eax, cx
    a32 mov [fs:esi + 0x0C], eax
    a32 mov dword [fs:esi + 0x10], 0

    ; PRDT entry 0 (+0x80) — bounce odd EBP via IO_SECTOR_BOUNCE_ADDR
    test    ebp, 1
    jz      .ahci_prdt_direct
    a32 mov dword [fs:esi + 0x80], IO_SECTOR_BOUNCE_ADDR
    jmp     .ahci_prdt_hi
.ahci_prdt_direct:
    a32 mov [fs:esi + 0x80], ebp
.ahci_prdt_hi:
    a32 mov dword [fs:esi + 0x84], 0
    a32 mov dword [fs:esi + 0x88], 0
    movzx   eax, cx
    shl     eax, 9
    dec     eax
    or      eax, 0x80000000
    a32 mov [fs:esi + 0x8C], eax

    ; Issue slot 0 in PxCI (+0x38)
    a32 mov dword [fs:edi + 0x38], 0x00000001

    push    cx
    mov     ecx, 0x00FFFFFF
.poll_ci:
    a32 mov eax, [fs:edi + 0x38]
    test    eax, 0x00000001
    jz      .cmd_finished
    a32 mov eax, [fs:edi + 0x10]            ; PxIS bit 30 = TFES (Task File Error Status)
    test    eax, 0x40000000
    jnz     .cmd_error_batch
    pause
    dec     ecx
    jnz     .poll_ci
    jmp     .cmd_error_batch

.cmd_finished:
    a32 mov eax, [fs:edi + 0x20]
    test    al, 0x21                        ; ERR (bit 0) | DF (bit 5) after command completes
    jnz     .cmd_error_batch

    call    ahci_stop_port
    test    ebp, 1
    jz      .ahci_no_bounce_copy
    push    esi
    push    ecx
    mov     esi, IO_SECTOR_BOUNCE_ADDR
    mov     ecx, 512
.ahci_bcopy:
    a32 mov al, [fs:esi]
    a32 mov [fs:ebp], al
    inc     esi
    inc     ebp
    dec     ecx
    jnz     .ahci_bcopy
    sub     ebp, 512
    pop     ecx
    pop     esi
.ahci_no_bounce_copy:
    pop     ax                              ; AX = batch count
    pop     ebx
    pop     cx
    movzx   eax, ax
    add     ebx, eax
    mov     esi, eax
    shl     esi, 9
    add     ebp, esi
    sub     cx, ax
    jnz     .ahci_batch_loop

    pop     fs
    pop     es
    pop     ds
    popad
    xor     ah, ah
    clc
    ret

.cmd_error_batch:
    pop     ax
    pop     ebx
    pop     cx
.cmd_error:
    call    ahci_stop_port
    pop     fs
    pop     es
    pop     ds
    popad
    mov     ah, 0x04
    stc
    ret

.ahci_bad_ctrl:
    add     sp, 4
    pop     fs
    pop     es
    pop     ds
    popad
    mov     ah, 0x04
    stc
    ret

; Read 512-byte virtual sectors from a SATA ATAPI optical drive (2048 B physical blocks).
; Uses AHCI PACKET (0xA0) + SCSI READ(10) (0x28) into ATAPI_BOUNCE_ADDR, then slices 512 B.
; Inputs: AL=port number, SCRATCH_AHCI_CUR_CTRL=ctrl_idx, EBX=512B-LBA, CX=count, ES:DI=dst.
ahci_atapi_read_sectors:
    test    cx, cx
    jnz     .at_cnt_ok
    xor     ah, ah
    clc
    ret
.at_cnt_ok:
    pushad
    push    ds
    push    es
    push    fs

    movzx   ebp, al                         ; port number

    mov     ax, es
    movzx   eax, ax
    shl     eax, 4
    movzx   edx, di
    add     eax, edx
    push    eax                             ; [sp] = linear dst cursor

    xor     ax, ax
    mov     es, ax
    push    ebx                             ; preserve LBA32 (ahci_get_ctrl_bar takes BH=ctrl_idx)
    mov     bh, [es:SCRATCH_AHCI_CUR_CTRL]
    call    ahci_get_ctrl_bar
    pop     ebx
    jc      .at_bad_ctrl

    mov     edi, ebp
    shl     edi, 7
    add     edi, 0x100
    add     edi, esi                        ; PxBase
    pop     ebp                             ; EBP = linear dst cursor

    call    enable_unreal_mode

.at_sector_loop:
    push    cx
    push    ebx

    call    ahci_stop_port
    mov     al, 1                           ; ATAPI mode (PxCMD.ATAPI = 1)
    call    ahci_start_port
    jc      .at_err

    ; Command header slot 0: PRDTL=1, A(bit 5)=1, CFL=5 -> 0x00010025
    mov     esi, AHCI_CMD_LIST_ADDR
    a32 mov dword [fs:esi + 0x00], 0x00010025
    a32 mov dword [fs:esi + 0x04], 0
    a32 mov dword [fs:esi + 0x08], AHCI_CMD_TAB_ADDR
    a32 mov dword [fs:esi + 0x0C], 0

    ; 20 B H2D FIS: ATA PACKET (0xA0), Features=0x05 (DMA | DMADIR=device-to-host), C=1, type 0x27
    mov     esi, AHCI_CMD_TAB_ADDR
    a32 mov dword [fs:esi + 0x00], 0x05A08027
    a32 mov dword [fs:esi + 0x04], 0x40000000
    a32 mov dword [fs:esi + 0x08], 0
    a32 mov dword [fs:esi + 0x0C], 0
    a32 mov dword [fs:esi + 0x10], 0

    ; 12-byte ATAPI command packet (+0x40): SCSI READ(10) 1 x 2048 B block
    a32 mov dword [fs:esi + 0x40], 0
    a32 mov dword [fs:esi + 0x44], 0
    a32 mov dword [fs:esi + 0x48], 0
    a32 mov byte  [fs:esi + 0x40], 0x28     ; READ(10)
    mov     eax, ebx
    shr     eax, 2                          ; 2048 B block LBA = 512B_LBA / 4
    bswap   eax
    a32 mov dword [fs:esi + 0x42], eax
    a32 mov byte  [fs:esi + 0x48], 1        ; transfer 1 optical block (2048 B)

    ; PRDT entry 0 (+0x80) -> ATAPI_BOUNCE_ADDR (2048 B)
    a32 mov dword [fs:esi + 0x80], ATAPI_BOUNCE_ADDR
    a32 mov dword [fs:esi + 0x84], 0
    a32 mov dword [fs:esi + 0x88], 0
    a32 mov dword [fs:esi + 0x8C], 0x800007FF ; DBC = 2047 (2048 B) | IOC

    a32 mov dword [fs:edi + 0x38], 0x00000001

    mov     ecx, 0x00FFFFFF
.at_poll:
    a32 mov eax, [fs:edi + 0x38]
    test    eax, 0x00000001
    jz      .at_done
    a32 mov eax, [fs:edi + 0x10]            ; PxIS bit 30 = TFES
    test    eax, 0x40000000
    jnz     .at_err
    a32 mov eax, [fs:edi + 0x20]
    test    al, 0x21                        ; ERR | DF
    jnz     .at_err
    pause
    dec     ecx
    jnz     .at_poll
    jmp     .at_err

.at_done:
    a32 mov eax, [fs:edi + 0x20]
    test    al, 0x21                        ; ERR | DF
    jnz     .at_err
    call    ahci_stop_port

    ; Copy selected 512 B slice ((LBA & 3) * 512) from bounce buffer -> EBP
    pop     ebx
    push    ebx
    mov     esi, ebx
    and     esi, 3
    shl     esi, 9
    add     esi, ATAPI_BOUNCE_ADDR
    mov     ecx, 128                        ; 512 B / 4
.at_copy:
    a32 mov eax, [fs:esi]
    a32 mov [fs:ebp], eax
    add     esi, 4
    add     ebp, 4
    dec     ecx
    jnz     .at_copy

    pop     ebx
    pop     cx
    inc     ebx
    dec     cx
    jnz     .at_sector_loop

    pop     fs
    pop     es
    pop     ds
    popad
    xor     ah, ah
    clc
    ret

.at_err:
    call    ahci_stop_port
    pop     ebx
    pop     cx
    pop     fs
    pop     es
    pop     ds
    popad
    mov     ah, 0x04
    stc
    ret

.at_bad_ctrl:
    add     sp, 4
    pop     fs
    pop     es
    pop     ds
    popad
    mov     ah, 0x04
    stc
    ret
