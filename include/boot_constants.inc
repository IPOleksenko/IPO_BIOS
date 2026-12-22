; Shared bios and boot constants (16-bit Real Mode, shadow RAM 0xF000:0x0000)

%ifndef BOOT_CONSTANTS_INC
%define BOOT_CONSTANTS_INC

; BIOS memory layout
FW_RAM_SEG          equ 0xF000      ; Shadow RAM segment
FW_ENTRY_OFF        equ 0x000C      ; Entry point offset past 12-byte magic

; MBR load destination
MBR_SEG             equ 0x0000
MBR_OFF             equ 0x7C00
MBR_MAGIC           equ 0xAA55      ; 0x55, 0xAA at offset 510-511

; Stack layout
FW_STACK_PTR        equ 0x7C00      ; Stack below MBR load area (0x7C00 -> 0x7000)

; Hardware and I/O ports
COM1_PORT           equ 0x03F8
VGA_TEXT_SEG        equ 0xB800
CRT_ADDR_PORT       equ 0x03D4

; ATA Primary & Secondary Legacy Channels
ATA_PRI_DATA        equ 0x01F0
ATA_PRI_SEC_CNT     equ 0x01F2
ATA_PRI_LBA_LO      equ 0x01F3
ATA_PRI_LBA_MID     equ 0x01F4
ATA_PRI_LBA_HI      equ 0x01F5
ATA_PRI_DRIVE_HEAD  equ 0x01F6
ATA_PRI_STATUS      equ 0x01F7
ATA_PRI_CTRL        equ 0x03F6
ATA_SEC_DATA        equ 0x0170
ATA_SEC_CTRL        equ 0x0376

; CMOS Ports
CMOS_INDEX_PORT     equ 0x0070
CMOS_DATA_PORT      equ 0x0071

; PCI Configuration Ports and Class Codes
PCI_CONFIG_ADDR       equ 0x0CF8
PCI_CONFIG_DATA       equ 0x0CFC
PCI_MAX_BUS           equ 256
PCI_MAX_DEV           equ 32
PCI_MAX_FN            equ 8
PCI_BAR_COUNT         equ 6
PCI_HDR_TYPE_MULTI_FN equ 0x80
PCI_HDR_TYPE_BRIDGE   equ 0x01
PCI_CLASS_BRIDGE      equ 0x06
PCI_SUBCLASS_HOST     equ 0x00
PCI_SUBCLASS_ISA      equ 0x01
PCI_SUBCLASS_P2P      equ 0x04
PCI_SUBCLASS_PM       equ 0x80
PCI_CLASS_STORAGE     equ 0x01
PCI_SUBCLASS_AHCI     equ 0x06
PCI_SUBCLASS_NVME     equ 0x08
PCI_CLASS_DISPLAY     equ 0x03
PCI_CLASS_SERIAL      equ 0x0C
PCI_SUBCLASS_USB      equ 0x03
PCI_PROGIF_UHCI       equ 0x00
PCI_PROGIF_OHCI       equ 0x10
PCI_PROGIF_EHCI       equ 0x20
PCI_PROGIF_XHCI       equ 0x30
OPTION_ROM_MAX_BLOCKS equ 255       ; up to 127.5 KiB window (0xC0000-0xDFFFF, 8-bit header count)

; Scratch RAM offsets (Segment 0x0000)
SCRATCH_HOST_DID       equ 0x050A   ; word: Host Bridge Device ID
SCRATCH_MEM_FLAG       equ 0x0510   ; byte: 1 = memory already detected
SCRATCH_TOTAL_RAM      equ 0x0514   ; dword: total low RAM in bytes (clamped <= TOLUD)
SCRATCH_RAM_1_16M      equ 0x0518   ; word: RAM 1-16 MiB in KiB
SCRATCH_RAM_ABOVE16    equ 0x051A   ; word: RAM above 16 MiB in 64 KiB blocks
SCRATCH_CPU_BITS       equ 0x051E   ; byte: detected max CPU bitness (16, 32, or 64)
SCRATCH_ACPI_BASE      equ 0x0520   ; dword: physical base of 128 KiB ACPI table block
SCRATCH_ACPI_TOP       equ 0x0524   ; dword: low RAM top before ACPI reservation
SCRATCH_CPU_COUNT      equ 0x0528   ; word: discovered hardware CPU count
SCRATCH_IOAPIC_FOUND   equ 0x052A   ; byte: 1 if IOAPIC present at 0xFEC00000
SCRATCH_PCI_IO_NEXT    equ 0x052C   ; word: next free PCI I/O port base (starts 0x8000)
SCRATCH_PCI_MMIO_NEXT  equ 0x0530   ; dword: next free PCI MMIO32 base (starts 0xF0000000)
SCRATCH_LAPIC_BASE     equ 0x0534   ; dword: physical Local APIC base (default 0xFEE00000)
SCRATCH_RAM_ABOVE4G_LO equ 0x0538   ; dword: low32 bytes of RAM above 4 GiB
SCRATCH_RAM_ABOVE4G_HI equ 0x053C   ; dword: high32 bytes of RAM above 4 GiB

; Multi-controller discovery counters and active state (Segment 0x0000)
SCRATCH_AHCI_FOUND     equ 0x0540   ; byte: >=1 if any AHCI controller found
SCRATCH_AHCI_COUNT     equ 0x0541   ; byte: number of discovered AHCI controllers (0..128)
SCRATCH_AHCI_CUR_CTRL  equ 0x0542   ; byte: active AHCI controller index
SCRATCH_AHCI_PORT_N    equ 0x0543   ; byte: last probed port
SCRATCH_AHCI_BAR5      equ 0x0544   ; dword: active AHCI ABAR
SCRATCH_AHCI_PORTS     equ 0x0548   ; dword: active controller PI mask
SCRATCH_AHCI_PXBASE    equ 0x054C   ; dword: last probed PxBase

SCRATCH_USB_FOUND      equ 0x0550   ; byte: >=1 if any EHCI controller found
SCRATCH_USB_COUNT      equ 0x0551   ; byte: number of discovered EHCI controllers (0..128)
SCRATCH_USB_CUR_CTRL   equ 0x0552   ; byte: active EHCI controller index
SCRATCH_USB_TYPE       equ 0x0553   ; byte: 1=EHCI, 2=xHCI (legacy compat)
SCRATCH_USB_BAR0       equ 0x0554   ; dword: active EHCI BAR0
SCRATCH_USB_OPREGS     equ 0x0558   ; dword: active EHCI OpRegs base
SCRATCH_USB_ADDR       equ 0x055C   ; byte: active USB device addr
SCRATCH_USB_TOGGLE_IN  equ 0x055D   ; byte
SCRATCH_USB_TOGGLE_OUT equ 0x055E   ; byte
SCRATCH_USB_EP_IN      equ 0x055F   ; byte

SCRATCH_VGA_FOUND        equ 0x0560
SCRATCH_VGA_BUS          equ 0x0561
SCRATCH_VGA_DEVFN        equ 0x0562
SCRATCH_VGA_ROMBAR       equ 0x0564
SCRATCH_VIDEO_ROM_ACTIVE equ 0x0568
SCRATCH_PCI_NEXT_BUS     equ 0x056A ; word: next unassigned PCI secondary bus (1..255)
SCRATCH_X2APIC_ACTIVE    equ 0x056C ; byte: 1 if x2APIC / MADT Type 9 active
SCRATCH_DRV_COUNT        equ 0x0570 ; byte: actual discovered drive count (mirrored to BDA 0x0475)
SCRATCH_USB_PORTSC       equ 0x0574 ; dword: active EHCI PORTSC MMIO address
SCRATCH_USB_EP_OUT       equ 0x0578 ; byte
SCRATCH_COM1_PRESENT     equ 0x0579 ; byte: 1 if COM1 UART detected
SCRATCH_PS2_PRESENT      equ 0x057A ; byte: 1 if 8042 PS/2 controller detected
SCRATCH_USB_CFG_VAL      equ 0x057B ; byte: selected bConfigurationValue
SCRATCH_USB_MPS_IN       equ 0x057C ; word: bulk IN wMaxPacketSize
SCRATCH_USB_MPS_OUT      equ 0x057E ; word: bulk OUT wMaxPacketSize

SCRATCH_NVME_FOUND       equ 0x0580 ; byte: >=1 if any NVMe controller found
SCRATCH_NVME_COUNT       equ 0x0581 ; byte: number of discovered NVMe controllers (0..128)
SCRATCH_NVME_CUR_CTRL    equ 0x0582 ; byte: initialized NVMe controller index (0xFF = none)
SCRATCH_NVME_INIT_OK     equ 0x0583 ; byte: 1 if SCRATCH_NVME_CUR_CTRL is active
SCRATCH_NVME_BAR0        equ 0x0584 ; dword: active NVMe BAR0
SCRATCH_NVME_NSID        equ 0x0588 ; dword: active NVMe NSID
SCRATCH_NVME_SEC_SIZE    equ 0x058C ; word
SCRATCH_NVME_SQ_TAIL     equ 0x058E ; byte
SCRATCH_NVME_CQ_HEAD     equ 0x058F ; byte
SCRATCH_E820_COUNT       equ 0x0590 ; word
SCRATCH_NVME_CQ_PHASE    equ 0x0592 ; byte
SCRATCH_NVME_DSTRD       equ 0x0594 ; dword: doorbell stride in bytes (4 << CAP.DSTRD)

SCRATCH_XHCI_FOUND       equ 0x0598 ; byte: >=1 if any xHCI controller found
SCRATCH_XHCI_COUNT       equ 0x0599 ; byte: number of discovered xHCI controllers (0..128)
SCRATCH_XHCI_CUR_CTRL    equ 0x059A ; byte: initialized xHCI controller index (0xFF = none)
SCRATCH_XHCI_CSZ         equ 0x059B ; byte: HCCPARAMS1.CSZ (0=32B ctx, 1=64B ctx)
SCRATCH_XHCI_BAR0        equ 0x059C ; dword: active xHCI BAR0
SCRATCH_XHCI_OPREGS      equ 0x05A0 ; dword: active xHCI Operational regs
SCRATCH_XHCI_RUNTIMEREGS equ 0x05A4 ; dword: active xHCI Runtime regs (RTSOFF)
SCRATCH_XHCI_DBREGS      equ 0x05A8 ; dword: active xHCI Doorbell regs (DBOFF)
SCRATCH_XHCI_CMD_ENQ     equ 0x05AC ; byte: command ring enqueue index (0..254)
SCRATCH_XHCI_CMD_CYCLE   equ 0x05AD ; byte: command ring PCS (0 or 1)
SCRATCH_XHCI_EVT_DEQ     equ 0x05AE ; byte: event ring dequeue index (0..255)
SCRATCH_XHCI_EVT_CYCLE   equ 0x05AF ; byte: event ring CCS (0 or 1)
SCRATCH_XHCI_EP0_ENQ     equ 0x05B0 ; byte
SCRATCH_XHCI_EP0_CYCLE   equ 0x05B1 ; byte
SCRATCH_XHCI_BI_ENQ      equ 0x05B2 ; byte
SCRATCH_XHCI_BI_CYCLE    equ 0x05B3 ; byte
SCRATCH_XHCI_BO_ENQ      equ 0x05B4 ; byte
SCRATCH_XHCI_BO_CYCLE    equ 0x05B5 ; byte
SCRATCH_XHCI_SLOT        equ 0x05B6 ; byte: active slot ID
SCRATCH_XHCI_EP_IN_DCI   equ 0x05B7 ; byte: bulk IN DCI
SCRATCH_XHCI_EP_OUT_DCI  equ 0x05B8 ; byte: bulk OUT DCI
SCRATCH_XHCI_CFG_VAL     equ 0x05B9 ; byte
SCRATCH_XHCI_MAX_PORTS   equ 0x05BA ; byte
SCRATCH_XHCI_MAX_SLOTS   equ 0x05BB ; byte
SCRATCH_XHCI_MPS_IN      equ 0x05BC ; word
SCRATCH_XHCI_MPS_OUT     equ 0x05BE ; word
SCRATCH_XHCI_PORT_ID     equ 0x05C0 ; byte: 1-based root hub port
SCRATCH_XHCI_SPEED       equ 0x05C1 ; byte: PORTSC speed ID (1=FS,2=LS,3=HS,4=SS,5=SSP)
SCRATCH_XHCI_SCRATCH_CNT equ 0x05C2 ; word: MaxScratchpadBufs
SCRATCH_XHCI_SCRATCH_EXT equ 0x05C4 ; dword: optional extra scratchpad base (>2 pages)
SCRATCH_ATAPI_FOUND      equ 0x05C8 ; byte: >=1 if any SATA ATAPI optical drive found
SCRATCH_EHCI_FOUND_DRV   equ 0x05C9 ; byte: >=1 if any EHCI BOT drive registered
SCRATCH_XHCI_FOUND_DRV   equ 0x05CA ; byte: >=1 if any xHCI BOT drive registered
SCRATCH_NVME_FOUND_DRV   equ 0x05CB ; byte: >=1 if any NVMe namespace registered
SCRATCH_ACPI_PIT2_DEAD   equ 0x05CC ; byte: 1 if PIT Ch2 OUT2 timed out (skip repeated polls)
SCRATCH_FW_HDR_ACTIVE    equ 0x05CD ; byte: 1 if row 0 header is displayed and should stay pinned
SCRATCH_XHCI_SCRATCH_EXT_CNT equ 0x05CE ; word: page count carved at SCRATCH_XHCI_SCRATCH_EXT
SCRATCH_PCI_BUS_VISITED  equ 0x05D0 ; 32 B bitmap (256 buses: 0x05D0..0x05EF)
SCRATCH_UHCI_FOUND       equ 0x05F0 ; byte
SCRATCH_UHCI_COUNT       equ 0x05F1 ; byte
SCRATCH_UHCI_FOUND_DRV   equ 0x05F2 ; byte
SCRATCH_OHCI_FOUND       equ 0x05F3 ; byte
SCRATCH_OHCI_COUNT       equ 0x05F4 ; byte
SCRATCH_OHCI_FOUND_DRV   equ 0x05F5 ; byte
SCRATCH_ATA_LBA48_MASK   equ 0x05F6 ; byte: bit (ch*2+drv) = 1 if LBA48 supported
SCRATCH_VGA_SUBCLASS     equ 0x05F7 ; byte: recorded display subclass (prefer 0x00)
SCRATCH_INTEL_PIRQ       equ 0x05F8 ; byte: 1 if Intel PIRQ ISA/LPC bridge present
SCRATCH_PCI_IRQ_SWIZZLE  equ 0x05F9 ; byte: accumulated P2P bridge slot swizzle mod 4
SCRATCH_NVME_QSIZE       equ 0x05FA ; byte: active NVMe IO queue depth (1..16)
SCRATCH_NVME_TO_500MS    equ 0x05FB ; byte: active NVMe CAP.TO (500 ms units)
SCRATCH_NVME_MDTS        equ 0x05FC ; byte: active NVMe Identify Controller MDTS
USB_LEG_MAX_CTRL         equ 128

; Expanded reserved EBDA (0x90000..0x9FFFF = 64 KiB; RSDP in first 1 KiB at 0x90000 per ACPI spec)
EBDA_RSVD_SEG            equ 0x9000
EBDA_RSVD_BASE           equ 0x00090000
EBDA_RSVD_KB             equ 576    ; conventional RAM below EBDA (0..0x90000)

EBDA_E820_OFF            equ 0x0400 ; 3072 B @ 0x90400..0x90FFF (153 x 20 B entries, 12 B spare)
EBDA_E820_MAX_ENTRIES    equ 153

; Dynamic INT 13h Drive Registry & Multi-Controller BAR Tables (@ 0x91000..0x91FFF)
INT13_MAX_HD             equ 128    ; architectural limit of 8-bit DL (0x80..0xFF)
MAX_CTRL_PER_CLASS       equ 128    ; up to 128 controllers per class (AHCI, NVMe, EHCI, xHCI, UHCI, OHCI)

EBDA_DRV_TYPE_OFF        equ 0x1000 ; 128 B @ 0x91000
EBDA_DRV_UNIT_OFF        equ 0x1080 ; 128 B @ 0x91080 (port# / etc.)
EBDA_DRV_CTRL_OFF        equ 0x1100 ; 128 B @ 0x91100 (controller index 0..127)
EBDA_PCI_ROOT_MAP_OFF    equ 0x1180 ; 32 B  @ 0x91180 (temp bitmap of populated buses during pci_scan)
EBDA_DRV_ARG_OFF         equ 0x1200 ; 512 B @ 0x91200 (dword arg per drive: NVMe NSID, etc.)
EBDA_AHCI_BARS_OFF       equ 0x1400 ; 512 B @ 0x91400 (128 x dword BAR5)
EBDA_NVME_BARS_OFF       equ 0x1600 ; 512 B @ 0x91600 (128 x dword BAR0)
EBDA_EHCI_BARS_OFF       equ 0x1800 ; 512 B @ 0x91800 (128 x dword BAR0)
EBDA_XHCI_BARS_OFF       equ 0x1A00 ; 512 B @ 0x91A00 (128 x dword BAR0)
EBDA_DRV_STATE_OFF       equ 0x1C00 ; 1024 B @ 0x91C00 (128 x 8 B per-drive USB/slot metadata)

DRV_TYPE_NONE            equ 0x00
DRV_TYPE_ATA_PIO         equ 0x01
DRV_TYPE_SATA_AHCI       equ 0x02
DRV_TYPE_USB_BOT         equ 0x03
DRV_TYPE_NVME            equ 0x04
DRV_TYPE_SATA_ATAPI      equ 0x05
DRV_TYPE_USB_XHCI        equ 0x06
DRV_TYPE_USB_UHCI        equ 0x07
DRV_TYPE_USB_OHCI        equ 0x08
DRV_TYPE_VIRTIO_BLK      equ 0x09
DRV_TYPE_VIRTIO_MMIO     equ 0x0A

; Architectural / protocol bounds
XAPIC_MAX_ID             equ 254    ; xAPIC 8-bit IDs 0..254 (0xFF reserved broadcast)
ACPI_BLOCK_SIZE          equ 0x20000 ; 128 KiB reserved ACPI table window
EBDA_SIZE                equ 1024   ; 1 KiB RSDP/fallback region at 0x90000..0x903FF
USB_DESC_TYPE_CFG        equ 0x02
USB_DESC_TYPE_IF         equ 0x04
USB_DESC_TYPE_EP         equ 0x05
USB_EP_TYPE_BULK         equ 0x02
USB_TUR_RETRIES          equ 5
USB_READ_RETRIES         equ 3

; DMA / bounce buffers inside reserved EBDA (0x92000..0x9FFFF)
ATAPI_BOUNCE_ADDR        equ 0x00092000 ; 2 KiB optical sector bounce buffer
AHCI_CMD_LIST_ADDR       equ 0x00092800 ; 1 KiB Command List (1 KiB aligned)
AHCI_RX_FIS_ADDR         equ 0x00092C00 ; 256 B Received FIS (256 B aligned)
AHCI_CMD_TAB_ADDR        equ 0x00092D00 ; 512 B Command Table + ACMD + PRDT (128 B aligned)
EBDA_EHCI_BDF_OFF        equ 0x2F00     ; 256 B @ 0x92F00..0x92FFF (128 x word PCI BDF for EHCI)

EHCI_QH_ADDR             equ 0x00093000 ; 64 B aligned
EHCI_QTD_ADDR            equ 0x00093100 ; 32 B aligned
EHCI_CBW_ADDR            equ 0x00093200 ; 31 B CBW
EHCI_CSW_ADDR            equ 0x00093280 ; 13 B CSW / 2432 B descriptor buffer (init-only above 0x93A00)
EBDA_IO_BOUNCE_OFF       equ 0x3A00     ; 512 B @ 0x93A00..0x93BFF (runtime single-sector bounce)
IO_SECTOR_BOUNCE_ADDR    equ 0x00093A00
EHCI_SETUP_ADDR          equ 0x00093C00 ; 8 B Setup packet
EHCI_DESC_BUF_SIZE       equ (EHCI_SETUP_ADDR - EHCI_CSW_ADDR)
EBDA_UV_OFF              equ 0x3C40     ; 64 B  @ 0x93C40..0x93C7F (UHCI mutable state)
EBDA_OV_OFF              equ 0x3C80     ; 64 B  @ 0x93C80..0x93CBF (OHCI mutable state)
EBDA_UHCI_BARS_OFF       equ 0x3CC0     ; 256 B @ 0x93CC0..0x93DBF (128 x word I/O base)
EBDA_OHCI_BARS_OFF       equ 0x3DC0     ; 512 B @ 0x93DC0..0x93FBF (128 x dword MMIO base)
EBDA_USB_4K_BOUNCE_OFF   equ 0x3FC0     ; 4 B   @ 0x93FC0..0x93FC3 (E820-carved 4 KiB bounce for >512B USB disks)
EBDA_VBLK_STATE_OFF      equ 0x3FC4     ; 32 B  @ 0x93FC4..0x93FE3 (shared virtio-blk-pci ring/active state)
EBDA_VMMIO_STATE_OFF     equ 0x3FE4     ; 20 B  @ 0x93FE4..0x93FF7 (virtio-mmio active state)

NVME_ADMIN_SQ_ADDR       equ 0x00094000 ; 4 KiB
NVME_ADMIN_CQ_ADDR       equ 0x00095000 ; 4 KiB
NVME_IO_SQ_ADDR          equ 0x00096000 ; 4 KiB
NVME_IO_CQ_ADDR          equ 0x00097000 ; 4 KiB

; xHCI rings, contexts, and buffers (0x98000..0x9FFFF)
; Note: 0x98000..0x98FFF is also reused as temporary 4 KiB NVMe Identify/CNS=2 page during nvme_init
NVME_ID_PAGE_ADDR        equ 0x00098000 ; 4 KiB temp page during nvme_init
XHCI_DCBAA_ADDR          equ 0x00098000 ; 2 KiB (up to 256 x 8 B slots)
XHCI_SCRATCH_ARR_ADDR    equ 0x00098800 ; 2 KiB (up to 256 x 8 B scratchpad ptrs)
XHCI_CMD_RING_ADDR       equ 0x00099000 ; 4 KiB (256 TRBs)
XHCI_EVT_RING_ADDR       equ 0x0009A000 ; 4 KiB (256 TRBs)
XHCI_ERST_ADDR           equ 0x0009B000 ; 256 B (16 B Event Ring Segment Table, aligned)
XHCI_INPUT_CTX_ADDR      equ 0x0009B100 ; 2816 B (fits 33 x 64 B = 2112 B CSZ=1 contexts)
XHCI_DEV_CTX_ADDR        equ 0x0009BC00 ; 2 KiB (Device Context)
XHCI_EP0_RING_ADDR       equ 0x0009C400 ; 1 KiB (64 TRBs)
XHCI_BULK_IN_RING_ADDR   equ 0x0009C800 ; 1 KiB (64 TRBs)
XHCI_BULK_OUT_RING_ADDR  equ 0x0009CC00 ; 1 KiB (64 TRBs)
XHCI_CBW_ADDR            equ 0x0009D000 ; 31 B CBW (also 4 KiB-aligned NVMe >512B bounce)
NVME_4K_BOUNCE_ADDR      equ 0x0009D000 ; 4 KiB transient bounce (single-threaded polled I/O)
XHCI_CSW_ADDR            equ 0x0009D040 ; 13 B CSW
XHCI_DATA_BUF_ADDR       equ 0x0009D100 ; 3840 B descriptor/misc buffer
XHCI_DESC_BUF_SIZE       equ 0x0F00
XHCI_SCRATCH_POOL_ADDR   equ 0x0009E000 ; 8 KiB (2 x 4 KiB scratchpad pages)

; POST Diagnostic Port 0x80
POST_PORT                equ 0x80
POST_DISK_SPINUP_WAIT    equ 0x29

%endif ; BOOT_CONSTANTS_INC
