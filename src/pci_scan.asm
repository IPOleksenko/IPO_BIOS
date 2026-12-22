; PCI bus enumeration (recursive PCI-to-PCI bridge discovery up to 256 buses),
; PIRQ/ELCR IRQ routing, BAR allocator, and boot device tracking

BITS 16

; PCI config space access (mechanism 1, 0xCF8/0xCFC)
pci_read_dword:
    push    edx
    and     eax, 0xFFFFFFFC
    or      eax, 0x80000000
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    in      eax, dx
    pop     edx
    ret

pci_write_dword:
    push    edx
    push    eax
    and     eax, 0xFFFFFFFC
    or      eax, 0x80000000
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    mov     eax, ecx
    out     dx, eax
    pop     eax
    pop     edx
    ret

; Scan PCI buses recursively up to 256 buses, slots 0..31 (multi-function aware)
pci_scan_devices:
    pushad
    push    es

    xor     ax, ax
    mov     es, ax                          ; scratch RAM segment

    ; Reset discovered flags, multi-controller counts, and BAR allocation cursors
    mov     byte [es:SCRATCH_AHCI_FOUND], 0
    mov     byte [es:SCRATCH_AHCI_COUNT], 0
    mov     byte [es:SCRATCH_AHCI_CUR_CTRL], 0xFF
    mov     byte [es:SCRATCH_USB_FOUND], 0
    mov     byte [es:SCRATCH_USB_COUNT], 0
    mov     byte [es:SCRATCH_USB_CUR_CTRL], 0xFF
    mov     byte [es:SCRATCH_USB_TYPE], 0
    mov     byte [es:SCRATCH_VGA_FOUND], 0
    mov     byte [es:SCRATCH_NVME_FOUND], 0
    mov     byte [es:SCRATCH_NVME_COUNT], 0
    mov     byte [es:SCRATCH_NVME_CUR_CTRL], 0xFF
    mov     byte [es:SCRATCH_NVME_INIT_OK], 0
    mov     byte [es:SCRATCH_XHCI_FOUND], 0
    mov     byte [es:SCRATCH_XHCI_COUNT], 0
    mov     byte [es:SCRATCH_XHCI_CUR_CTRL], 0xFF
    mov     byte [es:SCRATCH_UHCI_FOUND], 0
    mov     byte [es:SCRATCH_UHCI_COUNT], 0
    mov     byte [es:SCRATCH_UHCI_FOUND_DRV], 0
    mov     byte [es:SCRATCH_OHCI_FOUND], 0
    mov     byte [es:SCRATCH_OHCI_COUNT], 0
    mov     byte [es:SCRATCH_OHCI_FOUND_DRV], 0
    mov     byte [es:SCRATCH_VIDEO_ROM_ACTIVE], 0
    mov     byte [es:SCRATCH_VGA_SUBCLASS], 0xFF
    mov     byte [es:SCRATCH_INTEL_PIRQ], 0
    mov     byte [es:SCRATCH_PCI_IRQ_SWIZZLE], 0
    mov     word [es:SCRATCH_PCI_IO_NEXT], 0x8000
    mov     dword [es:SCRATCH_PCI_MMIO_NEXT], 0xF0000000
    mov     word [es:SCRATCH_PCI_NEXT_BUS], 1
    push    di
    mov     di, SCRATCH_PCI_BUS_VISITED
    xor     eax, eax
    mov     cx, 8
    cld
    rep     stosd
    pop     di

    ; Pre-probe all host root buses 1..255 into EBDA_PCI_ROOT_MAP_OFF before recursing
    ; so P2P secondary bus assignments never collide with another unvisited root bus.
    push    es
    push    di
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    mov     di, EBDA_PCI_ROOT_MAP_OFF
    xor     eax, eax
    mov     cx, 8
    cld
    rep     stosd
    xor     cx, cx
.pre_root_bus:
    cmp     cx, PCI_MAX_BUS
    jae     .pre_root_done
    test    cx, cx
    jz      .pre_root_mark
    xor     bl, bl
.pre_root_dev:
    movzx   eax, cl
    shl     eax, 16
    movzx   edx, bl
    shl     edx, 11
    or      eax, edx
    call    pci_read_dword
    cmp     ax, 0xFFFF
    je      .pre_root_dnext
    test    ax, ax
    jz      .pre_root_dnext
.pre_root_mark:
    movzx   eax, cx
    bts     [es:EBDA_PCI_ROOT_MAP_OFF], eax
    jmp     .pre_root_next
.pre_root_dnext:
    inc     bl
    cmp     bl, PCI_MAX_DEV
    jb      .pre_root_dev
.pre_root_next:
    inc     cx
    jmp     .pre_root_bus
.pre_root_done:
    pop     di
    pop     es

    xor     bh, bh                          ; start at root bus 0; follow P2P bridges
    call    .scan_bus

    ; Scan any unvisited extra host/root buses recorded above (e.g. pxb-pcie, multi-socket roots)
    mov     cx, 1
.scan_extra_root:
    cmp     cx, PCI_MAX_BUS
    jae     .scan_extra_done
    movzx   eax, cx
    bt      [es:SCRATCH_PCI_BUS_VISITED], eax
    jc      .scan_extra_next
    push    es
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    movzx   eax, cx
    bt      [es:EBDA_PCI_ROOT_MAP_OFF], eax
    pop     es
    jnc     .scan_extra_next
    push    cx
    mov     bh, cl
    mov     byte [es:SCRATCH_PCI_IRQ_SWIZZLE], 0
    call    .scan_bus
    pop     cx
.scan_extra_next:
    inc     cx
    jmp     .scan_extra_root
.scan_extra_done:

    pop     es
    popad
    ret

; Enumerate all present devices/functions on bus BH and recurse into P2P bridges.
; Input: BH=bus, ES=0x0000. Preserves all GP registers used by caller.
.scan_bus:
    push    eax
    movzx   eax, bh
    bts     [es:SCRATCH_PCI_BUS_VISITED], eax
    pop     eax
    jc      .scan_bus_ret

    push    eax
    push    ebx
    push    ecx
    push    edx
    push    esi

    xor     bl, bl
.dev_loop:
    ; Probe function 0 first before checking multi-function bit
    movzx   eax, bh
    shl     eax, 16
    movzx   edx, bl
    shl     edx, 11
    or      eax, edx
    call    pci_read_dword
    cmp     ax, 0xFFFF
    je      .next_dev
    test    ax, ax
    jz      .next_dev

    ; Header Type (reg 0x0C, bits 23:16)
    movzx   eax, bh
    shl     eax, 16
    movzx   edx, bl
    shl     edx, 11
    or      eax, edx
    or      eax, 0x0C
    call    pci_read_dword
    shr     eax, 16
    mov     ch, 1                           ; 1 function unless bit 7 is set
    test    al, PCI_HDR_TYPE_MULTI_FN
    jz      .scan_funcs
    mov     ch, PCI_MAX_FN

.scan_funcs:
    xor     cl, cl
.fn_loop:
    call    .process_function

    ; Follow PCI-to-PCI bridges (class 0x06, subclass 0x04, header type 0x01)
    movzx   eax, bh
    shl     eax, 16
    movzx   edx, bl
    shl     edx, 11
    or      eax, edx
    movzx   edx, cl
    shl     edx, 8
    or      eax, edx
    mov     esi, eax
    call    pci_read_dword
    cmp     ax, 0xFFFF
    je      .fn_next
    test    ax, ax
    jz      .fn_next

    mov     eax, esi
    or      eax, 0x0C
    call    pci_read_dword
    shr     eax, 16
    and     al, 0x7F
    cmp     al, PCI_HDR_TYPE_BRIDGE
    jne     .fn_next

    mov     eax, esi
    or      eax, 0x08
    call    pci_read_dword
    shr     eax, 16
    cmp     ax, (PCI_CLASS_BRIDGE << 8) | PCI_SUBCLASS_P2P
    jne     .fn_next

    call    .scan_p2p_bridge

.fn_next:
    inc     cl
    cmp     cl, ch
    jb      .fn_loop

.next_dev:
    inc     bl
    cmp     bl, PCI_MAX_DEV
    jb      .dev_loop

    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    pop     eax
.scan_bus_ret:
    ret

; Program/follow a PCI-to-PCI bridge at ESI (BH=cur_bus, BL=slot, CL=func, ES=0).
.scan_p2p_bridge:
    cmp     sp, 0x7180                      ; guard conventional stack headroom
    jb      .p2p_done

    push    eax
    push    ebx
    push    ecx
    push    edx
    push    esi
    push    ebp
    push    edi

    mov     eax, esi
    or      eax, 0x18
    call    pci_read_dword                  ; AL=pri, AH=sec, byte2=sub, byte3=lat
    test    ah, ah
    jz      .p2p_assign_bus

    ; Pre-configured bridge: follow only strictly increasing acyclic bus numbers
    cmp     ah, bh
    jbe     .p2p_exit
    mov     edx, eax
    shr     edx, 16                         ; DL = subordinate bus
    cmp     dl, ah
    jb      .p2p_exit
    movzx   ecx, dl
    inc     cx
    cmp     cx, [es:SCRATCH_PCI_NEXT_BUS]
    jbe     .p2p_follow_existing
    cmp     cx, PCI_MAX_BUS
    jbe     .p2p_bump_next
    mov     cx, PCI_MAX_BUS
.p2p_bump_next:
    mov     [es:SCRATCH_PCI_NEXT_BUS], cx
.p2p_follow_existing:
    ; Ensure pre-configured bridge decodes IO/MEM/BM for downstream devices
    mov     eax, esi
    or      eax, 0x04
    call    pci_read_dword
    or      al, 0x07
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x04
    call    pci_write_dword
    ; Accumulate IRQ swizzle and track VGA presence across downstream scan
    movzx   ecx, byte [es:SCRATCH_PCI_IRQ_SWIZZLE]
    push    cx
    movzx   edx, bl
    add     cx, dx
    and     cl, 3
    mov     [es:SCRATCH_PCI_IRQ_SWIZZLE], cl
    movzx   ecx, byte [es:SCRATCH_VGA_FOUND]
    push    cx
    mov     bh, ah
    call    .scan_bus
    pop     cx
    cmp     [es:SCRATCH_VGA_FOUND], cl
    je      .p2p_ex_no_vga
    mov     eax, esi
    or      eax, 0x3C
    call    pci_read_dword
    or      eax, 0x00080000                 ; Bridge Control (0x3E) bit 3 = VGA Enable
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x3C
    call    pci_write_dword
.p2p_ex_no_vga:
    pop     cx
    mov     [es:SCRATCH_PCI_IRQ_SWIZZLE], cl
    jmp     .p2p_exit

.p2p_assign_bus:
    ; Skip any bus already populated as a host root bus or visited
    movzx   edx, word [es:SCRATCH_PCI_NEXT_BUS]
.p2p_find_free_bus:
    cmp     dx, PCI_MAX_BUS
    jae     .p2p_exit
    movzx   eax, dx
    bt      [es:SCRATCH_PCI_BUS_VISITED], eax
    jc      .p2p_try_next_bus
    push    es
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    movzx   eax, dx
    bt      [es:EBDA_PCI_ROOT_MAP_OFF], eax
    pop     es
    jnc     .p2p_got_free_bus
.p2p_try_next_bus:
    inc     dx
    jmp     .p2p_find_free_bus
.p2p_got_free_bus:
    mov     ax, dx
    inc     ax
    mov     [es:SCRATCH_PCI_NEXT_BUS], ax

    ; Program Primary=BH, Secondary=DL, Subordinate=0xFF while preserving byte 3
    and     eax, 0xFF000000
    mov     al, bh
    mov     ah, dl
    or      eax, 0x00FF0000
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x18
    call    pci_write_dword
    push    ecx                             ; save programmed bus dword for subordinate update

    ; Reserve 1 MiB-aligned MMIO and 4 KiB-aligned I/O windows only if children use them
    mov     ebp, [es:SCRATCH_PCI_MMIO_NEXT] ; original MMIO cursor
    mov     edi, ebp
    add     edi, 0x000FFFFF
    and     edi, 0xFFF00000                 ; aligned MMIO base candidate
    push    ebp                             ; [sp+4] orig_mmio
    push    edi                             ; [sp+0] aligned_mmio
    cmp     edi, 0xFEB00000
    jae     .p2p_mmio_exhausted
    mov     [es:SCRATCH_PCI_MMIO_NEXT], edi
    jmp     .p2p_mmio_prep_done
.p2p_mmio_exhausted:
    mov     dword [es:SCRATCH_PCI_MMIO_NEXT], 0xFEB00000
.p2p_mmio_prep_done:

    movzx   eax, word [es:SCRATCH_PCI_IO_NEXT]
    push    ax                              ; orig_io
    add     ax, 0x0FFF
    and     ax, 0xF000                      ; aligned_io
    push    ax                              ; aligned_io
    cmp     ax, 0xF000
    jae     .p2p_io_exhausted
    mov     [es:SCRATCH_PCI_IO_NEXT], ax
    jmp     .p2p_io_prep_done
.p2p_io_exhausted:
    mov     word [es:SCRATCH_PCI_IO_NEXT], 0xF000
.p2p_io_prep_done:

    movzx   ecx, byte [es:SCRATCH_PCI_IRQ_SWIZZLE]
    push    cx
    movzx   eax, bl
    add     cx, ax
    and     cl, 3
    mov     [es:SCRATCH_PCI_IRQ_SWIZZLE], cl
    movzx   ecx, byte [es:SCRATCH_VGA_FOUND]
    push    cx
    mov     bh, dl
    call    .scan_bus
    pop     cx
    cmp     [es:SCRATCH_VGA_FOUND], cl
    je      .p2p_new_no_vga
    mov     eax, esi
    or      eax, 0x3C
    call    pci_read_dword
    or      eax, 0x00080000                 ; Bridge Control (0x3E) bit 3 = VGA Enable
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x3C
    call    pci_write_dword
.p2p_new_no_vga:
    pop     cx
    mov     [es:SCRATCH_PCI_IRQ_SWIZZLE], cl

    ; Configure bridge I/O window (reg 0x1C low 16 bits, preserve non-RW1C upper word carefully)
    pop     dx                              ; aligned_io
    pop     cx                              ; orig_io
    movzx   eax, word [es:SCRATCH_PCI_IO_NEXT]
    cmp     ax, dx
    jbe     .p2p_no_io_used
    add     ax, 0x0FFF
    and     ax, 0xF000
    cmp     ax, 0xF000
    ja      .p2p_io_cap
    mov     [es:SCRATCH_PCI_IO_NEXT], ax
    jmp     .p2p_io_write
.p2p_io_cap:
    mov     ax, 0xF000
    mov     [es:SCRATCH_PCI_IO_NEXT], ax
.p2p_io_write:
    sub     ax, 0x1000
    shr     ax, 8
    and     al, 0xF0
    mov     ah, al                          ; I/O limit [15:8]
    mov     cx, dx
    shr     cx, 8
    and     cl, 0xF0
    mov     al, cl                          ; I/O base [7:0]
    movzx   ecx, ax
    mov     eax, esi
    or      eax, 0x1C
    call    pci_write_word_low
    mov     eax, esi
    or      eax, 0x04
    call    pci_read_dword
    or      al, 0x05                        ; enable I/O + Bus Master
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x04
    call    pci_write_dword
    jmp     .p2p_io_done
.p2p_no_io_used:
    mov     [es:SCRATCH_PCI_IO_NEXT], cx
    mov     ecx, 0x000000F0                 ; closed (limit < base)
    mov     eax, esi
    or      eax, 0x1C
    call    pci_write_word_low
.p2p_io_done:

    ; Configure bridge MMIO32 window (reg 0x20, 1 MiB granularity)
    pop     edi                             ; aligned_mmio
    pop     ebp                             ; orig_mmio
    mov     eax, [es:SCRATCH_PCI_MMIO_NEXT]
    cmp     eax, edi
    jbe     .p2p_no_mmio_used
    add     eax, 0x000FFFFF
    and     eax, 0xFFF00000
    cmp     eax, 0xFEB00000
    jbe     .p2p_mmio_save
    mov     eax, 0xFEB00000
.p2p_mmio_save:
    mov     [es:SCRATCH_PCI_MMIO_NEXT], eax
    sub     eax, 0x00100000
    and     eax, 0xFFF00000                 ; mem_limit = top - 1 MiB (bits 31:16)
    mov     ecx, edi
    shr     ecx, 16
    and     ecx, 0x0000FFF0                 ; mem_base (bits 15:0)
    or      ecx, eax
    mov     eax, esi
    or      eax, 0x20
    call    pci_write_dword
    mov     eax, esi
    or      eax, 0x04
    call    pci_read_dword
    or      al, 0x06                        ; enable Memory + Bus Master
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x04
    call    pci_write_dword
    jmp     .p2p_mmio_done
.p2p_no_mmio_used:
    mov     [es:SCRATCH_PCI_MMIO_NEXT], ebp
    mov     eax, esi
    or      eax, 0x20
    mov     ecx, 0x0000FFF0                 ; closed (limit < base)
    call    pci_write_dword
.p2p_mmio_done:
    ; Close prefetchable memory window (0x24/0x28/0x2C) since we only allocate non-prefetchable MMIO32
    mov     eax, esi
    or      eax, 0x24
    mov     ecx, 0x0000FFF0                 ; limit < base (closed)
    call    pci_write_dword
    mov     eax, esi
    or      eax, 0x28
    xor     ecx, ecx
    call    pci_write_dword
    mov     eax, esi
    or      eax, 0x2C
    xor     ecx, ecx
    call    pci_write_dword

    ; Tighten Subordinate Bus to highest bus assigned under this bridge
    pop     ecx
    movzx   eax, word [es:SCRATCH_PCI_NEXT_BUS]
    dec     eax
    and     ecx, 0xFF00FFFF
    shl     eax, 16
    or      ecx, eax
    mov     eax, esi
    or      eax, 0x18
    call    pci_write_dword

.p2p_exit:
    pop     edi
    pop     ebp
    pop     esi
    pop     edx
    pop     ecx
    pop     ebx
    pop     eax
.p2p_done:
    ret

; Input: BH=bus, BL=slot, CL=func, ES=0x0000
.process_function:
    pushad

    movzx   eax, bh
    shl     eax, 16
    movzx   edx, bl
    shl     edx, 11
    or      eax, edx
    movzx   edx, cl
    shl     edx, 8
    or      eax, edx
    mov     esi, eax                        ; base PCI config address

    mov     eax, esi
    call    pci_read_dword
    cmp     ax, 0xFFFF
    je      .fn_done
    test    ax, ax
    jz      .fn_done

    ; EDI = Class/Subclass/ProgIF/Rev (reg 0x08)
    mov     eax, esi
    or      eax, 0x08
    call    pci_read_dword
    mov     edi, eax

    ; Bridge devices (class 0x06)
    mov     eax, edi
    shr     eax, 24
    cmp     al, PCI_CLASS_BRIDGE
    jne     .not_bridge

    mov     eax, edi
    shr     eax, 16
    and     al, 0xFF
    cmp     al, PCI_SUBCLASS_HOST
    je      .fn_done                        ; leave host bridge untouched
    cmp     al, PCI_SUBCLASS_ISA
    je      .setup_isa_bridge
    cmp     al, PCI_SUBCLASS_PM
    je      .setup_pm_controller
    jmp     .route_pci_irq

.setup_isa_bridge:
    ; Only apply Intel PIIX/ICH PIRQ & PMBASE registers on Intel (0x8086) LPC bridges
    mov     eax, esi
    call    pci_read_dword
    cmp     ax, 0x8086
    jne     .fn_done

    ; Route PIRQ[A..D] -> IRQ [10, 10, 11, 11] on Intel ISA/LPC bridge
    mov     byte [es:SCRATCH_INTEL_PIRQ], 1
    mov     eax, esi
    or      eax, 0x60
    mov     ecx, 0x0B0B0A0A
    call    pci_write_dword

    ; Set ELCR level-triggered bits for IRQ 9, 10, 11 (port 0x4D1 bits 1..3)
    mov     dx, 0x04D1
    in      al, dx
    or      al, 0x0E
    out     dx, al

    ; Explicitly whitelist Intel ICH6-ICH9 / Q35 / 3-5 Series LPC bridges (exclude PIIX3/4/5 0x7000..0x7FFF!)
    mov     eax, esi
    call    pci_read_dword
    shr     eax, 16
    cmp     ax, 0x2640                      ; ICH6 (0x2640..0x2642)
    jb      .fn_done
    cmp     ax, 0x3B1F                      ; through Intel 5-Series/3400 PCH
    jbe     .ich6_lpc_ok
    cmp     ax, 0x1C40                      ; Intel 6-Series..9-Series / C200..C220 LPC
    jb      .fn_done
    cmp     ax, 0x1D41
    jbe     .ich6_lpc_ok
    cmp     ax, 0x1E40
    jb      .fn_done
    cmp     ax, 0x1E5F
    jbe     .ich6_lpc_ok
    cmp     ax, 0x8C40
    jb      .fn_done
    cmp     ax, 0x8CCF
    ja      .fn_done
.ich6_lpc_ok:

    ; Route PIRQE..H (reg 0x68) and enable PMBASE on PCIe LPC bridge (do NOT touch
    ; reg 0x80 LPC_IO_DEC here — bit 0 would remap COM1 from 0x3F8 to 0x2F8!)
    mov     eax, esi
    or      eax, 0x68
    mov     ecx, 0x0B0B0A0A
    call    pci_write_dword

    mov     eax, esi
    or      eax, 0x40
    mov     ecx, 0x00000601
    call    pci_write_dword

    mov     eax, esi
    or      eax, 0x44
    call    pci_read_dword
    or      al, 0x80
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x44
    call    pci_write_dword

    mov     eax, esi
    or      eax, 0x04
    call    pci_read_dword
    or      al, 0x01                        ; enable PM I/O decode
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x04
    call    pci_write_dword
    jmp     .fn_done

.setup_pm_controller:
    ; Only configure PIIX4/440MX PM controller (8086:7113 / 8086:719B)
    mov     eax, esi
    call    pci_read_dword
    cmp     ax, 0x8086
    jne     .route_pci_irq
    shr     eax, 16
    cmp     ax, 0x7113
    je      .pm_piix4_ok
    cmp     ax, 0x719B
    jne     .route_pci_irq
.pm_piix4_ok:
    ; Set ACPI PM I/O base = 0x0600 on power-management controller (subclass 0x80, e.g. PIIX4 PM)
    mov     eax, esi
    or      eax, 0x40
    mov     ecx, 0x00000601
    call    pci_write_dword

    mov     eax, esi
    or      eax, 0x44
    call    pci_read_dword
    or      al, 0x80
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x44
    call    pci_write_dword

    mov     eax, esi
    or      eax, 0x80
    call    pci_read_dword
    or      al, 0x01                        ; PIIX4 PMREGMISC.PMIOSE
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x80
    call    pci_write_dword

    mov     eax, esi
    or      eax, 0x04
    call    pci_read_dword
    or      al, 0x01                        ; enable PM I/O decode
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x04
    call    pci_write_dword
    jmp     .route_pci_irq

.not_bridge:
    ; Only configure BARs on Header Type 0 endpoints
    mov     eax, esi
    or      eax, 0x0C
    call    pci_read_dword
    shr     eax, 16
    and     al, 0x7F
    jnz     .route_pci_irq

    push    bx                              ; preserve BH=bus, BL=slot
    call    pci_allocate_endpoint_bars      ; returns BL = Command enable mask (IO=1, MEM=2, BM=4)
    mov     dl, bl
    pop     bx

    ; Enable only the decode bits for BARs actually mapped/valid (never decode 0x00000000!)
    mov     eax, esi
    or      eax, 0x04
    call    pci_read_dword
    or      al, dl
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x04
    call    pci_write_dword

    ; Real Intel PIIX/PIIX3/PIIX4/ICH compatibility IDE controllers leave legacy decode
    ; (IDETIM 0x40/0x42 bit 15) disabled at reset until bios sets it.
    mov     eax, edi
    shr     eax, 16
    cmp     ax, 0x0101
    jne     .route_pci_irq
    mov     eax, edi
    shr     eax, 8
    and     al, 0x05                        ; skip if both channels are pure native-PCI mode
    cmp     al, 0x05
    je      .route_pci_irq
    mov     eax, esi
    call    pci_read_dword
    cmp     ax, 0x8086
    jne     .route_pci_irq
    mov     eax, esi
    or      eax, 0x40
    call    pci_read_dword
    or      eax, 0x80008000
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x40
    call    pci_write_dword

.route_pci_irq:
    ; Program Interrupt Line (0x3C) if Interrupt Pin (0x3D) is 1..4
    mov     eax, esi
    or      eax, 0x3C
    call    pci_read_dword
    mov     ecx, eax
    shr     ecx, 8
    and     ecx, 0xFF                       ; 1=INTA..4=INTD
    test    ecx, ecx
    jz      .check_boot_roles
    cmp     ecx, 4
    ja      .check_boot_roles

    ; Only write PCI Interrupt Line (0x3C) on Intel PIIX/ICH PIRQ bridges
    cmp     byte [es:SCRATCH_INTEL_PIRQ], 1
    jne     .check_boot_roles
    ; Cumulative PCI swizzle across bridge hops: pirq = (swizzle + slot + pin - 1) & 3
    movzx   edx, bl
    add     dl, [es:SCRATCH_PCI_IRQ_SWIZZLE]
    add     edx, ecx
    dec     edx
    and     edx, 3
    movzx   edx, byte [cs:pci_pirq_irq_map + edx]
    and     eax, 0xFFFFFF00
    or      eax, edx
    mov     ecx, eax
    mov     eax, esi
    or      eax, 0x3C
    call    pci_write_dword

.check_boot_roles:
    ; Record boot-relevant display, storage, and USB controllers
    mov     eax, edi
    shr     eax, 24                         ; class code
    cmp     al, PCI_CLASS_DISPLAY
    je      .record_vga
    cmp     al, PCI_CLASS_STORAGE
    je      .record_storage
    cmp     al, PCI_CLASS_SERIAL
    je      .record_usb
    jmp     .fn_done

.record_vga:
    ; Prefer VGA-compatible controller (subclass 0x00) over 3D/compute display controllers
    mov     eax, edi
    shr     eax, 16
    and     al, 0xFF                        ; AL = display subclass
    cmp     byte [es:SCRATCH_VGA_FOUND], 1
    jne     .rec_vga_store
    cmp     byte [es:SCRATCH_VGA_SUBCLASS], 0x00
    je      .fn_done
    cmp     al, 0x00
    jne     .fn_done
.rec_vga_store:
    mov     byte [es:SCRATCH_VGA_FOUND], 1
    mov     byte [es:SCRATCH_VGA_SUBCLASS], al
    mov     byte [es:SCRATCH_VGA_BUS], bh
    mov     eax, esi
    shr     eax, 8
    mov     byte [es:SCRATCH_VGA_DEVFN], al
    mov     eax, esi
    or      eax, 0x30
    call    pci_read_dword
    mov     dword [es:SCRATCH_VGA_ROMBAR], eax
    jmp     .fn_done

.record_storage:
    mov     eax, edi
    shr     eax, 16
    and     al, 0xFF                        ; AL = Subclass
    cmp     al, PCI_SUBCLASS_AHCI
    je      .record_ahci
    cmp     al, 0x08
    je      .record_nvme
    jmp     .fn_done

.record_ahci:
    push    es
    push    bx
    movzx   bx, byte [es:SCRATCH_AHCI_COUNT]
    cmp     bx, MAX_CTRL_PER_CLASS
    jae     .rec_ahci_done
    mov     eax, esi
    or      eax, 0x24
    call    pci_read_dword
    test    al, 0x01                        ; reject I/O BAR
    jnz     .rec_ahci_done
    and     eax, 0xFFFFFFF0
    test    eax, eax
    jz      .rec_ahci_done
    ; Also reject un-relocated 64-bit high BAR (>4 GiB) if controller BAR5 cannot be reached (BAR5 is 32-bit per AHCI spec)
    push    eax
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    pop     eax
    shl     bx, 2
    mov     [es:EBDA_AHCI_BARS_OFF + bx], eax
    xor     bx, bx
    mov     es, bx
    mov     byte [es:SCRATCH_AHCI_FOUND], 1
    cmp     byte [es:SCRATCH_AHCI_COUNT], 0
    jne     .rec_ahci_inc
    mov     dword [es:SCRATCH_AHCI_BAR5], eax
.rec_ahci_inc:
    inc     byte [es:SCRATCH_AHCI_COUNT]
.rec_ahci_done:
    pop     bx
    pop     es
    jmp     .fn_done

.record_nvme:
    push    es
    push    bx
    movzx   bx, byte [es:SCRATCH_NVME_COUNT]
    cmp     bx, MAX_CTRL_PER_CLASS
    jae     .rec_nvme_done
    ; Skip if BAR0 is still placed above 4 GiB (could not be relocated into MMIO32)
    mov     eax, esi
    or      eax, 0x10
    call    pci_read_dword
    mov     edx, eax
    and     al, 0x06
    cmp     al, 0x04
    jne     .rec_nvme_bar_ok
    mov     eax, esi
    or      eax, 0x14
    call    pci_read_dword
    test    eax, eax
    jnz     .rec_nvme_done
.rec_nvme_bar_ok:
    and     edx, 0xFFFFFFF0
    test    edx, edx
    jz      .rec_nvme_done
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    shl     bx, 2
    mov     [es:EBDA_NVME_BARS_OFF + bx], edx
    xor     bx, bx
    mov     es, bx
    mov     byte [es:SCRATCH_NVME_FOUND], 1
    cmp     byte [es:SCRATCH_NVME_COUNT], 0
    jne     .rec_nvme_inc
    mov     dword [es:SCRATCH_NVME_BAR0], edx
.rec_nvme_inc:
    inc     byte [es:SCRATCH_NVME_COUNT]
.rec_nvme_done:
    pop     bx
    pop     es
    jmp     .fn_done

.record_usb:
    mov     eax, edi
    shr     eax, 16
    and     al, 0xFF
    cmp     al, PCI_SUBCLASS_USB
    jne     .fn_done
    mov     eax, edi
    shr     eax, 8
    and     al, 0xFF                        ; AL = ProgIF
    cmp     al, PCI_PROGIF_EHCI
    je      .rec_ehci
    cmp     al, PCI_PROGIF_XHCI
    je      .rec_xhci
    cmp     al, PCI_PROGIF_UHCI
    je      .rec_uhci
    cmp     al, PCI_PROGIF_OHCI
    je      .rec_ohci
    jmp     .fn_done

.rec_uhci:
    push    es
    push    bx
    movzx   bx, byte [es:SCRATCH_UHCI_COUNT]
    cmp     bx, USB_LEG_MAX_CTRL
    jae     .rec_uhci_done
    mov     eax, esi
    or      eax, 0x20                       ; BAR4 I/O base
    call    pci_read_dword
    test    al, 0x01
    jz      .rec_uhci_done
    and     ax, 0xFFE0
    jz      .rec_uhci_done
    push    ax
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    pop     ax
    shl     bx, 1
    mov     [es:EBDA_UHCI_BARS_OFF + bx], ax
    xor     bx, bx
    mov     es, bx
    mov     byte [es:SCRATCH_UHCI_FOUND], 1
    inc     byte [es:SCRATCH_UHCI_COUNT]
.rec_uhci_done:
    pop     bx
    pop     es
    jmp     .fn_done

.rec_ohci:
    push    es
    push    bx
    movzx   bx, byte [es:SCRATCH_OHCI_COUNT]
    cmp     bx, USB_LEG_MAX_CTRL
    jae     .rec_ohci_done
    mov     eax, esi
    or      eax, 0x10                       ; BAR0 MMIO base
    call    pci_read_dword
    test    al, 0x01
    jnz     .rec_ohci_done
    mov     edx, eax
    and     al, 0x06
    cmp     al, 0x04
    jne     .rec_ohci_bar_ok
    mov     eax, esi
    or      eax, 0x14
    call    pci_read_dword
    test    eax, eax
    jnz     .rec_ohci_done
.rec_ohci_bar_ok:
    and     edx, 0xFFFFFFF0
    test    edx, edx
    jz      .rec_ohci_done
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    shl     bx, 2
    mov     [es:EBDA_OHCI_BARS_OFF + bx], edx
    xor     bx, bx
    mov     es, bx
    mov     byte [es:SCRATCH_OHCI_FOUND], 1
    inc     byte [es:SCRATCH_OHCI_COUNT]
.rec_ohci_done:
    pop     bx
    pop     es
    jmp     .fn_done

.rec_ehci:
    push    es
    push    bx
    movzx   bx, byte [es:SCRATCH_USB_COUNT]
    cmp     bx, MAX_CTRL_PER_CLASS
    jae     .rec_ehci_done
    mov     eax, esi
    or      eax, 0x10
    call    pci_read_dword
    test    al, 0x01                        ; reject I/O BAR
    jnz     .rec_ehci_done
    mov     edx, eax
    and     al, 0x06
    cmp     al, 0x04
    jne     .rec_ehci_bar_ok
    mov     eax, esi
    or      eax, 0x14
    call    pci_read_dword
    test    eax, eax
    jnz     .rec_ehci_done
.rec_ehci_bar_ok:
    and     edx, 0xFFFFFFF0
    test    edx, edx
    jz      .rec_ehci_done
    ; Store PCI BDF for EHCI (needed by USBLEGSUP EECP handoff)
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    shl     bx, 2
    mov     [es:EBDA_EHCI_BARS_OFF + bx], edx
    shr     bx, 1
    mov     eax, esi
    shr     eax, 8
    mov     [es:EBDA_EHCI_BDF_OFF + bx], ax
    xor     bx, bx
    mov     es, bx
    mov     byte [es:SCRATCH_USB_FOUND], 1
    mov     byte [es:SCRATCH_USB_TYPE], 1
    cmp     byte [es:SCRATCH_USB_COUNT], 0
    jne     .rec_ehci_inc
    mov     dword [es:SCRATCH_USB_BAR0], edx
.rec_ehci_inc:
    inc     byte [es:SCRATCH_USB_COUNT]
.rec_ehci_done:
    pop     bx
    pop     es
    jmp     .fn_done

.rec_xhci:
    push    es
    push    bx
    movzx   bx, byte [es:SCRATCH_XHCI_COUNT]
    cmp     bx, MAX_CTRL_PER_CLASS
    jae     .rec_xhci_done
    mov     eax, esi
    or      eax, 0x10
    call    pci_read_dword
    test    al, 0x01                        ; reject I/O BAR
    jnz     .rec_xhci_done
    mov     edx, eax
    and     al, 0x06
    cmp     al, 0x04
    jne     .rec_xhci_bar_ok
    mov     eax, esi
    or      eax, 0x14
    call    pci_read_dword
    test    eax, eax
    jnz     .rec_xhci_done
.rec_xhci_bar_ok:
    and     edx, 0xFFFFFFF0
    test    edx, edx
    jz      .rec_xhci_done
    mov     ax, EBDA_RSVD_SEG
    mov     es, ax
    shl     bx, 2
    mov     [es:EBDA_XHCI_BARS_OFF + bx], edx
    xor     bx, bx
    mov     es, bx
    mov     byte [es:SCRATCH_XHCI_FOUND], 1
    cmp     byte [es:SCRATCH_XHCI_COUNT], 0
    jne     .rec_xhci_inc
    mov     dword [es:SCRATCH_XHCI_BAR0], edx
.rec_xhci_inc:
    inc     byte [es:SCRATCH_XHCI_COUNT]
.rec_xhci_done:
    pop     bx
    pop     es
    jmp     .fn_done

.fn_done:
    popad
    ret

; Size and assign unconfigured BAR0..BAR5 on a type-0 endpoint.
; Input: ESI = PCI base addr, EDI = class dword, ES = 0x0000.
; Output: BL = Command enable mask (bit0=I/O, bit1=MEM, bit2=Bus Master).
pci_allocate_endpoint_bars:
    push    eax
    push    ecx
    push    edx
    push    esi
    push    edi
    push    ebp

    ; Keep accumulated enable mask in [sp+4] (low byte) and is_64bit flag in [sp+5] (high byte)
    xor     ax, ax
    push    ax                              ; [sp] = cmd_mask | (is_64bit << 8)

    ; Disable I/O and Mem decode (bits 0..1) while probing BAR masks
    mov     eax, esi
    or      eax, 0x04
    call    pci_read_dword
    push    eax                             ; [sp] = orig cmd, [sp+4] = cmd_mask
    mov     ecx, eax
    and     ecx, ~0x0003
    mov     eax, esi
    or      eax, 0x04
    call    pci_write_dword

    mov     ebx, 0x10                       ; BAR offset (0x10..0x24)
.bar_loop:
    cmp     ebx, 0x10 + (PCI_BAR_COUNT * 4)
    jae     .bars_done

    ; Skip legacy compatibility IDE BAR0..BAR3 per channel on class 0x01/0x01
    mov     eax, edi
    shr     eax, 16
    cmp     ax, 0x0101
    jne     .probe_bar
    cmp     ebx, 0x20
    jae     .probe_bar
    mov     eax, edi
    shr     eax, 8
    cmp     ebx, 0x18
    jae     .ide_chk_secondary
    test    al, 0x01                        ; ProgIF bit 0: primary native mode
    jnz     .probe_bar
    or      byte [esp + 4], 0x01            ; legacy IDE I/O decode
    add     ebx, 4
    jmp     .bar_loop
.ide_chk_secondary:
    test    al, 0x04                        ; ProgIF bit 2: secondary native mode
    jnz     .probe_bar
    or      byte [esp + 4], 0x01
    add     ebx, 4
    jmp     .bar_loop

.probe_bar:
    mov     eax, esi
    or      eax, ebx
    call    pci_read_dword
    mov     ebp, eax                        ; original BAR value

    ; Determine 64-bit BAR flag BEFORE testing mask so stride is always +8 for 64-bit BARs
    mov     byte [esp + 5], 0
    test    ebp, 0x01
    jnz     .do_bar_size
    mov     eax, ebp
    and     al, 0x06
    cmp     al, 0x04
    jne     .do_bar_size
    mov     byte [esp + 5], 1               ; 64-bit MMIO BAR

.do_bar_size:
    mov     ecx, 0xFFFFFFFF
    mov     eax, esi
    or      eax, ebx
    call    pci_write_dword
    mov     eax, esi
    or      eax, ebx
    call    pci_read_dword
    mov     edx, eax                        ; size mask
    mov     ecx, ebp
    mov     eax, esi
    or      eax, ebx
    call    pci_write_dword

    test    edx, edx
    jz      .mmio_advance                   ; honors +8 stride if 64-bit BAR
    cmp     edx, 0xFFFFFFFF
    je      .mmio_advance

    test    ebp, 0x01
    jnz     .handle_io_bar

    ; Preserve pre-configured 64-bit BARs with upper 32 bits != 0, EXCEPT relocate
    ; boot-critical storage (AHCI/NVMe) & USB (EHCI/xHCI) BARs into MMIO32 so
    ; 32-bit unreal-mode bios drivers can access them directly.
    cmp     byte [esp + 5], 1
    jne     .mmio_32_check
    cmp     ebx, 0x24                       ; guard against malformed 64-bit flag in last BAR5
    jae     .mmio_advance
    mov     eax, esi
    or      eax, ebx
    add     eax, 4
    call    pci_read_dword
    test    eax, eax
    jz      .mmio_32_check
    mov     eax, edi
    shr     eax, 16
    cmp     ax, (PCI_CLASS_STORAGE << 8) | PCI_SUBCLASS_AHCI
    je      .need_mmio_alloc
    cmp     ax, (PCI_CLASS_STORAGE << 8) | PCI_SUBCLASS_NVME
    je      .need_mmio_alloc
    cmp     ax, (PCI_CLASS_STORAGE << 8) | 0x00 ; SCSI / virtio-blk-pci
    je      .need_mmio_alloc
    cmp     ax, (PCI_CLASS_SERIAL << 8) | PCI_SUBCLASS_USB
    je      .need_mmio_alloc
    or      byte [esp + 4], 0x02
    jmp     .mmio_advance

.mmio_32_check:
    ; Use detected TOLUD (default 0xE0000000 if unset) instead of hardcoded 0x80000000
    mov     eax, [es:SCRATCH_ACPI_TOP]
    test    eax, eax
    jnz     .tolud_ok
    mov     eax, 0xE0000000
.tolud_ok:
    mov     ecx, ebp
    and     ecx, 0xFFFFFFF0
    cmp     ecx, eax
    jb      .need_mmio_alloc
    or      byte [esp + 4], 0x02            ; already validly placed above TOLUD
    jmp     .mmio_advance

.need_mmio_alloc:
    and     edx, 0xFFFFFFF0
    jz      .mmio_advance
    not     edx
    inc     edx                             ; MMIO BAR size in bytes

    ; Place first root-bus display BAR0 at 0xE0000000 LFB if it fits below 0xF0000000
    test    esi, 0x00FF0000                 ; behind a P2P bridge: allocate inside bridge MMIO window
    jnz     .alloc_mmio_cursor
    mov     eax, edi
    shr     eax, 24
    cmp     al, PCI_CLASS_DISPLAY
    jne     .alloc_mmio_cursor
    cmp     ebx, 0x10
    jne     .alloc_mmio_cursor
    cmp     byte [es:SCRATCH_VGA_FOUND], 0
    jne     .alloc_mmio_cursor              ; secondary GPUs allocate from MMIO cursor (no collision!)
    cmp     edx, 0x10000000
    ja      .alloc_mmio_cursor
    mov     ecx, 0xE0000000
    mov     eax, esi
    or      eax, ebx
    call    pci_write_dword
    or      byte [esp + 4], 0x02
    jmp     .clear_hi64_check

.alloc_mmio_cursor:
    cmp     edx, 0x1000
    jae     .mmio_align_ok
    mov     edx, 0x1000
.mmio_align_ok:
    mov     eax, [es:SCRATCH_PCI_MMIO_NEXT]
    push    edx
    dec     edx
    add     eax, edx
    jc      .mmio_pop_overflow
    not     edx
    and     eax, edx
    pop     edx
    mov     ecx, eax
    add     ecx, edx
    jc      .mmio_advance
    cmp     ecx, 0xFEB00000                 ; unified limit matching P2P bridge MMIO window
    ja      .mmio_advance

    mov     [es:SCRATCH_PCI_MMIO_NEXT], ecx
    mov     ecx, eax
    mov     eax, esi
    or      eax, ebx
    call    pci_write_dword
    or      byte [esp + 4], 0x02
    jmp     .clear_hi64_check

.mmio_pop_overflow:
    pop     edx
    jmp     .mmio_advance

.clear_hi64_check:
    cmp     byte [esp + 5], 1
    jne     .next_bar
    add     ebx, 4
    xor     ecx, ecx
    mov     eax, esi
    or      eax, ebx
    call    pci_write_dword                 ; zero upper 32 bits of 64-bit BAR
    jmp     .next_bar

.mmio_advance:
    cmp     byte [esp + 5], 1
    jne     .next_bar
    add     ebx, 4
    jmp     .next_bar

.handle_io_bar:
    mov     eax, ebp
    and     eax, 0x0000FFFC
    cmp     eax, 0x0100
    jb      .need_io_alloc
    or      byte [esp + 4], 0x01            ; already allocated
    jmp     .next_bar

.need_io_alloc:
    and     edx, 0xFFFFFFFC
    or      edx, 0xFFFF0000                 ; 16-bit I/O mask
    not     edx
    inc     edx                             ; I/O BAR size
    test    edx, edx
    jz      .next_bar
    cmp     edx, 0x1000
    ja      .next_bar

    ; Natural BAR-size alignment (minimum 16 B) instead of wasteful 256 B forcing
    mov     ecx, edx
    cmp     ecx, 0x0010
    jae     .io_step_ok
    mov     ecx, 0x0010
.io_step_ok:
    movzx   eax, word [es:SCRATCH_PCI_IO_NEXT]
    push    ecx
    dec     ecx
    add     eax, ecx
    not     ecx
    and     eax, ecx
    pop     ecx
    mov     edx, eax
    add     edx, ecx
    cmp     edx, 0xF000
    ja      .next_bar
    mov     [es:SCRATCH_PCI_IO_NEXT], dx

    or      eax, 0x01
    mov     ecx, eax
    mov     eax, esi
    or      eax, ebx
    call    pci_write_dword
    or      byte [esp + 4], 0x01

.next_bar:
    add     ebx, 4
    jmp     .bar_loop

.bars_done:
    pop     ecx                             ; restore original Command dword
    mov     eax, esi
    or      eax, 0x04
    call    pci_write_dword

    pop     bx                              ; BL = allocated IO/MEM mask
    test    bl, 0x03
    jz      .no_bm
    or      bl, 0x04                        ; enable Bus Master only if device has decoded BARs
.no_bm:
    pop     ebp
    pop     edi
    pop     esi
    pop     edx
    pop     ecx
    pop     eax
    ret

; Write low 16 bits of ECX to dword-aligned PCI reg EAX without writing back upper RW1C status bits (e.g., 0x1E).
pci_write_word_low:
    push    dx
    push    eax
    mov     dx, PCI_CONFIG_ADDR
    and     eax, 0xFFFFFFFC
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    mov     ax, cx
    out     dx, ax
    pop     eax
    pop     dx
    ret

; PIRQ[0..3] -> IRQ mapping
pci_pirq_irq_map:
    db 10, 10, 11, 11
