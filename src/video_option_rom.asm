; Map and execute PCI display Expansion ROM at 0xC000:0003, chaining INT 10h -> INT 42h.
; Expansion ROM BAR (reg 0x30) is placed temporarily in high 32-bit PCI MMIO space
; (above DRAM, below 0xFEC00000) so it never collides with legacy 0xC0000 Shadow DRAM.

BITS 16

; Returns CF=0 if an Option ROM initialized, CF=1 otherwise.
video_option_rom_init:
    pushad
    push    ds
    push    es
    push    fs

    xor     ax, ax
    mov     es, ax

    cmp     byte [es:SCRATCH_VGA_FOUND], 1
    jne     .no_video_rom

    ; Inspect host bridge (0:0.0) so we only touch PAM registers on Intel chipsets
    ; and pick legacy (0x5A/0x5B, incl. i440BX 0x7190/0x7192) vs PCIe MCH (0x91/0x92).
    xor     eax, eax
    call    pci_read_dword
    xor     ebp, ebp                        ; BP = DID, bit 31 = Intel host, bit 30 = shadowed
    cmp     ax, 0x8086
    jne     .host_done
    shr     eax, 16
    mov     bp, ax
    bts     ebp, 31
.host_done:

    movzx   eax, byte [es:SCRATCH_VGA_BUS]
    shl     eax, 16
    movzx   edx, byte [es:SCRATCH_VGA_DEVFN]
    shl     edx, 8
    or      eax, edx
    mov     esi, eax                        ; ESI = base PCI address

    ; Enable I/O + MMIO decode in Command (reg 0x04)
    mov     eax, esi
    or      eax, 0x04
    call    pci_read_dword
    or      al, 0x03
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x04
    call    pci_write_dword

    ; Size Expansion ROM BAR (reg 0x30) with decode bit 0 kept disabled
    mov     eax, esi
    or      eax, 0x30
    mov     ecx, 0xFFFFFFFE
    call    pci_write_dword
    mov     eax, esi
    or      eax, 0x30
    call    pci_read_dword
    mov     edi, eax
    mov     eax, esi
    or      eax, 0x30
    xor     ecx, ecx
    call    pci_write_dword

    and     edi, 0xFFFFF800
    test    edi, edi
    jz      .legacy_c000_check
    cmp     edi, 0xFFFFF800
    je      .legacy_c000_check

    mov     edx, edi
    not     edx
    inc     edx                             ; EDX = ROM BAR aperture size (fits inside MMIO32 window)
    cmp     edx, 512
    jb      .legacy_c000_check

    ; Temporarily allocate ROM BAR in high MMIO below IOAPIC/LAPIC (0xFEBF0000).
    ; Devices behind P2P bridges (bus != 0) would sit outside the closed bridge window,
    ; so fall back to legacy 0xC0000 shadowing on secondary buses.
    test    esi, 0x00FF0000
    jnz     .legacy_c000_check
    mov     ebx, [es:SCRATCH_PCI_MMIO_NEXT]
    lea     eax, [edx - 1]
    add     ebx, eax
    jc      .legacy_c000_check
    not     eax
    and     ebx, eax                        ; EBX = aligned rom_base
    mov     ecx, ebx
    add     ecx, edx
    jc      .legacy_c000_check
    cmp     ecx, 0xFEBF0000
    ja      .legacy_c000_check

    mov     eax, esi
    or      eax, 0x30
    mov     ecx, ebx
    or      ecx, 0x01                       ; enable Expansion ROM decode
    call    pci_write_dword

    ; Load FS with a 4 GiB flat descriptor so we can read high MMIO directly
    call    enable_unreal_mode

    a32 mov ax, [fs:ebx]
    pushad
    push    ax
    mov     si, msg_dbg_video_rom_sig
    call    fw_log
    pop     ax
    push    ax
    mov     al, ah                          ; high byte first
    call    fw_log_hex_byte
    pop     ax
    call    fw_log_hex_byte
    mov     si, msg_newline
    call    fw_log
    popad

    cmp     ax, 0xAA55
    jne     .disable_bar_fail

    ; Byte 2 is length in 512 B blocks (up to 255 blocks = 127.5 KiB for 0xC0000-0xDFFFF)
    a32 movzx ecx, byte [fs:ebx + 2]
    test    ecx, ecx
    jz      .disable_bar_fail
    cmp     ecx, OPTION_ROM_MAX_BLOCKS
    ja      .disable_bar_fail
    shl     ecx, 9
    cmp     ecx, edx                        ; guard against malformed header past BAR aperture
    ja      .disable_bar_fail

    xor     dl, dl
    xor     edi, edi
.bar_chksum_loop:
    a32 add dl, [fs:ebx + edi]
    inc     edi
    dec     ecx
    jnz     .bar_chksum_loop

    test    dl, dl
    jnz     .disable_bar_fail

    ; Open Shadow DRAM at 0xC0000..0xDFFFF (RW, PAM1..PAM4) on Intel host bridges
    bt      ebp, 31
    jnc     .copy_bar
    mov     al, 0x33
    call    .set_vrom_pam
    bts     ebp, 30

.copy_bar:
    mov     ax, 0xC000
    mov     es, ax
    a32 movzx ecx, byte [fs:ebx + 2]
    shl     ecx, 7                          ; dwords = (blocks * 512) / 4
    push    esi
    mov     esi, ebx
    xor     di, di
.copy_bar_loop:
    a32 mov eax, [fs:esi]
    mov     [es:di], eax
    add     esi, 4
    add     di, 4
    jnz     .copy_bar_no_wrap
    mov     ax, es
    add     ax, 0x1000
    mov     es, ax
.copy_bar_no_wrap:
    dec     ecx
    jnz     .copy_bar_loop
    pop     esi
    mov     ax, 0xC000
    mov     es, ax

    ; Disable temporary high-MMIO Expansion ROM decode now that ROM is copied
    mov     eax, esi
    or      eax, 0x30
    xor     ecx, ecx
    call    pci_write_dword

    cmp     word [es:0], 0xAA55
    je      .invoke_vrom

    ; Fallback for chipsets without Intel-style Shadow DRAM at 0xC0000
    bt      ebp, 30
    jnc     .fallback_c000_bar
    btr     ebp, 30
    xor     al, al
    call    .set_vrom_pam
.fallback_c000_bar:
    mov     eax, esi
    or      eax, 0x30
    mov     ecx, 0x000C0001
    call    pci_write_dword
    cmp     word [es:0], 0xAA55
    je      .invoke_vrom
    jmp     .disable_bar_fail

.legacy_c000_check:
    ; Device exposes no usable Expansion ROM BAR; probe legacy ROM at 0xC000:0000
    mov     ax, 0xC000
    mov     es, ax
    mov     ax, [es:0]

    pushad
    push    ax
    mov     si, msg_dbg_video_rom_sig
    call    fw_log
    pop     ax
    push    ax
    mov     al, ah
    call    fw_log_hex_byte
    pop     ax
    call    fw_log_hex_byte
    mov     si, msg_newline
    call    fw_log
    popad

    cmp     word [es:0], 0xAA55
    jne     .no_video_rom

    movzx   ecx, byte [es:2]
    test    ecx, ecx
    jz      .no_video_rom
    cmp     ecx, OPTION_ROM_MAX_BLOCKS
    ja      .no_video_rom
    shl     ecx, 9

    xor     dl, dl
    xor     di, di
.chksum_loop:
    add     dl, [es:di]
    inc     di
    jnz     .chk_no_wrap
    mov     ax, es
    add     ax, 0x1000
    mov     es, ax
.chk_no_wrap:
    dec     ecx
    jnz     .chksum_loop
    mov     ax, 0xC000
    mov     es, ax

    test    dl, dl
    jnz     .no_video_rom

.invoke_vrom:
    mov     si, msg_dbg_video_rom_call
    call    fw_log

    ; Save shadow-state flags across Option ROM execution
    push    ebp

    ; PCI bios spec: pass AH=bus, AL=devfn in AX
    push    ds
    xor     bx, bx
    mov     ds, bx
    mov     ah, [ds:SCRATCH_VGA_BUS]
    mov     al, [ds:SCRATCH_VGA_DEVFN]
    pop     ds

    ; Option ROMs address the LFB / MMIO BARs above 1 MiB with 32-bit
    ; offsets through DS/ES/GS and expect "big real mode" (4 GiB segment limits, base = seg<<4).
    ; Some software emulators skip data-segment limit checks, but real CPUs raise #GP(0) forever, so
    ; widen the cached limits of DS/ES/FS/GS before handing control to the ROM.
    call    enable_bigreal_segments

    ; Far call to Option ROM entry point at 0xC000:0x0003
    push    cs
    push    word .video_rom_ret
    push    word 0xC000
    push    word 0x0003
    retf

.video_rom_ret:
    cli
    ; Restore segments in case Option ROM modified DS/ES
    mov     ax, cs
    mov     ds, ax
    xor     ax, ax
    mov     es, ax

    pop     ebp
    ; Lock only actual shadowed Option ROM slices (16 KiB per PAM nibble) read-only
    bt      ebp, 30
    jnc     .skip_pam_lock
    push    es
    mov     ax, 0xC000
    mov     es, ax
    movzx   cx, byte [es:2]                 ; size in 512 B blocks
    pop     es
    mov     al, 0x11
    call    .set_vrom_pam_sized
.skip_pam_lock:

    ; Save Option ROM INT 10h vector at INT 42h ONLY if Option ROM actually hooked it
    ; (otherwise INT 42h would point back to int10h_handler and infinitely recurse!)
    mov     eax, [es:0x0040]
    mov     ebx, cs
    shl     ebx, 16
    mov     bx, int10h_handler
    cmp     eax, ebx
    je      .skip_int42_install
    mov     [es:0x0108], eax
    mov     byte [es:SCRATCH_VIDEO_ROM_ACTIVE], 1
.skip_int42_install:

    ; Keep bios INT 10h installed so AH=0Eh mirrors to COM1 before INT 42h
    mov     word [es:0x0040], int10h_handler
    mov     word [es:0x0042], cs

    mov     si, msg_dbg_video_rom_done
    call    fw_log
    pop     fs
    pop     es
    pop     ds
    popad
    clc
    ret

.disable_bar_fail:
    mov     eax, esi
    or      eax, 0x30
    xor     ecx, ecx
    call    pci_write_dword
.no_video_rom:
    pop     fs
    pop     es
    pop     ds
    popad
    stc
    ret

; Input: AL = PAM1/PAM2 attribute byte (e.g., 0x33 RW, 0x11 RO, 0x00 off), BP = host DID
.set_vrom_pam:
    push    eax
    push    ebx
    push    edx
    mov     bl, al
    ; Legacy 430/440/810/815/845/850/865/875/E7500 -> PAM1/PAM2 at 0x5A/0x5B
    ; Match i430FX (0x0122 in Bochs, 0x122D in Intel 82437FX datasheet) before Core 0x01xx mask.
    cmp     bp, 0x0122
    je      .pam_legacy
    cmp     bp, 0x122D
    je      .pam_legacy
    cmp     bp, 0x1237
    je      .pam_legacy
    cmp     bp, 0x1250
    je      .pam_legacy
    cmp     bp, 0x1130
    je      .pam_legacy
    cmp     bp, 0x1A30
    je      .pam_pcie
    cmp     bp, 0x2530
    je      .pam_legacy
    cmp     bp, 0x2540
    je      .pam_legacy
    cmp     bp, 0x2570
    je      .pam_pcie
    cmp     bp, 0x2578
    je      .pam_pcie
    cmp     bp, 0x7030
    je      .pam_legacy
    cmp     bp, 0x7100
    je      .pam_legacy
    cmp     bp, 0x7120
    jb      .pam_chk_440
    cmp     bp, 0x7124
    jbe     .pam_legacy
.pam_chk_440:
    cmp     bp, 0x7180
    jb      .pam_chk_9xx
    cmp     bp, 0x71A2
    jbe     .pam_legacy
.pam_chk_9xx:
    cmp     bp, 0x2580
    jb      .pam_chk_core
    cmp     bp, 0x2FFF
    jbe     .pam_pcie
.pam_chk_core:
    mov     dx, bp
    and     dx, 0xFF00
    cmp     dx, 0x0100
    je      .pam_core
    cmp     dx, 0x0600
    je      .pam_core
    cmp     dx, 0x0A00
    je      .pam_core
    cmp     dx, 0x0C00
    je      .pam_core
    cmp     dx, 0x0D00
    je      .pam_core
    cmp     dx, 0x1600
    je      .pam_core
    cmp     dx, 0x1900
    je      .pam_core
    cmp     dx, 0x3E00
    je      .pam_core
    cmp     dx, 0x5900
    je      .pam_core
    cmp     dx, 0x9B00
    je      .pam_core
    jmp     .pam_done
.pam_core:
    mov     eax, 0x80000080
    mov     dx, 0x0CF8
    out     dx, eax
    mov     dx, 0x0CFD                      ; Core PAM1..PAM3 (0x81..0x83)
    mov     al, bl
    out     dx, al
    inc     dx
    out     dx, al
    inc     dx
    out     dx, al
    mov     eax, 0x80000084
    mov     dx, 0x0CF8
    out     dx, eax
    mov     dx, 0x0CFC                      ; Core PAM4 (0x84, 0xD8000..0xDFFFF)
    mov     al, bl
    out     dx, al
    jmp     .pam_done
.pam_pcie:
    mov     eax, 0x80000090
    mov     dx, 0x0CF8
    out     dx, eax
    mov     dx, 0x0CFD                      ; PCIe host bridge PAM1..PAM3 (0x91..0x93)
    mov     al, bl
    out     dx, al
    inc     dx                              ; PAM2 (0x92)
    out     dx, al
    inc     dx                              ; PAM3 (0x93, 0xD0000..0xD7FFF)
    out     dx, al
    mov     eax, 0x80000094
    mov     dx, 0x0CF8
    out     dx, eax
    mov     dx, 0x0CFC                      ; PAM4 (0x94, 0xD8000..0xDFFFF)
    mov     al, bl
    out     dx, al
    jmp     .pam_done
.pam_legacy:
    mov     eax, 0x80000058
    mov     dx, 0x0CF8
    out     dx, eax
    mov     dx, 0x0CFE                      ; legacy host bridge PAM1 (0x5A) / PAM2 (0x5B)
    mov     al, bl
    mov     ah, bl
    out     dx, ax
    mov     eax, 0x8000005C
    mov     dx, 0x0CF8
    out     dx, eax
    mov     dx, 0x0CFC                      ; legacy host bridge PAM3 (0x5C) / PAM4 (0x5D)
    mov     al, bl
    mov     ah, bl
    out     dx, ax
.pam_done:
    pop     edx
    pop     ebx
    pop     eax
    ret

; Lock only the 16 KiB slices actually occupied by an Option ROM of CX 512 B blocks at 0xC0000.
; AL = PAM attribute (0x11 = read-only). Covers up to 8 x 16 KiB slices (PAM1..PAM4).
.set_vrom_pam_sized:
    push    eax
    push    ebx
    push    ecx
    push    edx
    push    esi
    mov     bl, al
    test    cx, cx
    jz      .svps_done
    ; slice_count = ceil(cx / 32), clamped to 1..8
    add     cx, 31
    shr     cx, 5
    cmp     cx, 8
    jbe     .svps_cnt_ok
    mov     cx, 8
.svps_cnt_ok:
    ; Pick PAM1 base register (0x5A legacy, 0x91 PCIe, 0x81 Core)
    mov     dx, 0x005A
    cmp     bp, 0x1A30
    je      .svps_pcie
    cmp     bp, 0x2570
    je      .svps_pcie
    cmp     bp, 0x2578
    je      .svps_pcie
    cmp     bp, 0x2580
    jb      .svps_chk_core
    cmp     bp, 0x2FFF
    jbe     .svps_pcie
.svps_chk_core:
    mov     ax, bp
    and     ax, 0xFF00
    cmp     ax, 0x0100
    je      .svps_core
    cmp     ax, 0x0600
    je      .svps_core
    cmp     ax, 0x0A00
    je      .svps_core
    cmp     ax, 0x0C00
    je      .svps_core
    cmp     ax, 0x0D00
    je      .svps_core
    cmp     ax, 0x1600
    je      .svps_core
    cmp     ax, 0x1900
    je      .svps_core
    cmp     ax, 0x3E00
    je      .svps_core
    cmp     ax, 0x5900
    je      .svps_core
    cmp     ax, 0x9B00
    je      .svps_core
    cmp     bp, 0x0122
    je      .svps_legacy
    cmp     bp, 0x122D
    je      .svps_legacy
    cmp     bp, 0x1237
    je      .svps_legacy
    cmp     bp, 0x1250
    je      .svps_legacy
    cmp     bp, 0x1130
    je      .svps_legacy
    cmp     bp, 0x2530
    je      .svps_legacy
    cmp     bp, 0x2540
    je      .svps_legacy
    cmp     bp, 0x7030
    je      .svps_legacy
    cmp     bp, 0x7100
    je      .svps_legacy
    cmp     bp, 0x7120
    jb      .svps_440
    cmp     bp, 0x7124
    jbe     .svps_legacy
.svps_440:
    cmp     bp, 0x7180
    jb      .svps_done
    cmp     bp, 0x71A2
    jbe     .svps_legacy
    jmp     .svps_done
.svps_core:
    mov     dx, 0x0081
    jmp     .svps_legacy
.svps_pcie:
    mov     dx, 0x0091
.svps_legacy:
    xor     si, si                          ; slice index 0..7
.svps_loop:
    cmp     si, cx
    jae     .svps_done
    movzx   ebx, dx
    mov     ax, si
    shr     ax, 1
    add     bx, ax
    push    dx
    push    bx
    movzx   eax, bx
    and     eax, 0xFC
    or      eax, 0x80000000
    mov     dx, 0x0CF8
    out     dx, eax
    pop     bx
    and     bx, 3
    lea     dx, [bx + 0x0CFC]
    in      al, dx
    test    si, 1
    jnz     .svps_hi
    and     al, 0xF0
    or      al, 0x01
    jmp     .svps_wr
.svps_hi:
    and     al, 0x0F
    or      al, 0x10
.svps_wr:
    out     dx, al
    pop     dx
    inc     si
    jmp     .svps_loop
.svps_done:
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    pop     eax
    ret

; Widen cached descriptor limits of DS, ES, FS, GS to 4 GiB ("big real mode")
; while preserving caller selector values, GDTR, registers, and flags.
enable_bigreal_segments:
    pushf
    push    eax
    push    ebx
    push    ds
    push    es
    push    gs

    cli
    sub     sp, 6
    mov     bx, sp
    o32 sgdt [ss:bx]

    ; Selector 0x08: 4 GiB flat RW data (G=1, D/B=0, P=1, DPL=0, A=1 -> 0x93)
    push    dword 0x008F9300
    push    dword 0x0000FFFF
    push    dword 0
    push    dword 0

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
    jmp     short $+2

    mov     ax, 0x08
    mov     ds, ax
    mov     es, ax
    mov     fs, ax
    mov     gs, ax

    mov     eax, cr0
    and     al, 0xFE
    mov     cr0, eax
    jmp     FW_RAM_SEG:.br_real
.br_real:
    add     sp, 16
    mov     bx, sp
    o32 lgdt [ss:bx]
    add     sp, 6

    pop     gs
    pop     es
    pop     ds
    pop     ebx
    pop     eax
    popf
    ret

msg_dbg_video_rom_sig  db "  [Video ROM] Signature = 0x", 0
msg_dbg_video_rom_call db "  [Video ROM] Invoking entry point C000:0003...", 10, 0
msg_dbg_video_rom_done db "  [Video ROM] Returned from initialization.", 10, 0
