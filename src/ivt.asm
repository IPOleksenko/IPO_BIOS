; IVT/BDA setup, PIC/PIT programming, and INT 11h/12h/14h/17h/1Ah handlers

BITS 16

%include "boot_constants.inc"

ivt_setup:
    push    es
    push    di
    push    cx
    push    ax
    push    bx

    mov     bx, cs                          ; 0xF000 in shadow RAM

    ; Point all 256 vectors to default IRET stub
    xor     ax, ax
    mov     es, ax
    xor     di, di

    mov     cx, 256
.loop_default:
    mov     word [es:di], default_int_handler
    mov     word [es:di+2], bx
    add     di, 4
    loop    .loop_default

    ; Master PIC IRQs (INT 08h..0Fh -> IVT 0x0020..0x003C)
    mov     cx, 8
    mov     di, 0x0020
.loop_pic1:
    mov     word [es:di], pic1_default_handler
    mov     word [es:di+2], bx
    add     di, 4
    loop    .loop_pic1

    ; Slave PIC IRQs (INT 70h..77h -> IVT 0x01C0..0x01DC)
    mov     cx, 8
    mov     di, 0x01C0
.loop_pic2:
    mov     word [es:di], pic2_default_handler
    mov     word [es:di+2], bx
    add     di, 4
    loop    .loop_pic2

    ; IRQ 0 (timer) and IRQ 1 (PS/2 keyboard)
    mov     word [es:0x0020], int08h_timer_handler
    mov     word [es:0x0022], bx

    mov     word [es:0x0024], int09h_keyboard_handler
    mov     word [es:0x0026], bx

    ; Software service vectors
    mov     word [es:0x0040], int10h_handler    ; INT 10h video
    mov     word [es:0x0042], bx

    mov     word [es:0x0044], int11h_handler    ; INT 11h equipment
    mov     word [es:0x0046], bx

    mov     word [es:0x0048], int12h_handler    ; INT 12h base RAM
    mov     word [es:0x004A], bx

    mov     word [es:0x004C], int13h_handler    ; INT 13h disk
    mov     word [es:0x004E], bx

    mov     word [es:0x0050], int14h_handler    ; INT 14h serial
    mov     word [es:0x0052], bx

    mov     word [es:0x0054], int15h_handler    ; INT 15h system / E820
    mov     word [es:0x0056], bx

    mov     word [es:0x0058], int16h_handler    ; INT 16h keyboard
    mov     word [es:0x005A], bx

    mov     word [es:0x005C], int17h_handler    ; INT 17h printer
    mov     word [es:0x005E], bx

    mov     word [es:0x0068], int1Ah_handler    ; INT 1Ah RTC / ticks
    mov     word [es:0x006A], bx

    mov     word [es:0x0070], default_int_handler ; INT 1Ch timer hook
    mov     word [es:0x0072], bx

    ; Populate BDA at 0x0040:0x0000 (64 KiB reserved EBDA at 0x90000..0x9FFFF; RSDP at 0x90000)
    mov     word [es:0x0400], 0x03F8            ; COM1 base port
    mov     word [es:0x040E], EBDA_RSVD_SEG     ; EBDA segment (0x9000)
    mov     word [es:0x0410], 0x4223            ; Equipment word: 80x25 color, mouse, FPU, floppy
    mov     word [es:0x0413], EBDA_RSVD_KB      ; Base RAM = 576 KiB (matches E820 entry 0)
    mov     byte [es:0x0417], 0                 ; Keyboard shift flags
    mov     byte [es:0x0418], 0                 ; Extended keyboard shift flags
    mov     word [es:0x041A], 0x001E            ; Kbd ring head
    mov     word [es:0x041C], 0x001E            ; Kbd ring tail
    mov     word [es:0x0460], 0x0607            ; Cursor shape
    mov     dword [es:0x046C], 0                ; Timer ticks
    mov     byte [es:0x0470], 0                 ; Midnight wrap flag
    mov     byte [es:0x0475], 1                 ; Hard disk count
    mov     word [es:0x0480], 0x001E            ; Kbd buffer start
    mov     word [es:0x0482], 0x003E            ; Kbd buffer end
    mov     byte [es:0x0496], 0                 ; Keyboard E0/E1/R-mod flags

    ; PIT channel 0: mode 3 square wave, 18.2 Hz (divisor 0 = 65536)
    mov     al, 0x36
    out     0x43, al
    xor     al, al
    out     0x40, al
    out     0x40, al

    ; Master/slave PIC cascade setup: master -> INT 08h-0Fh, slave -> INT 70h-77h
    mov     al, 0x11                            ; ICW1: edge, cascade, ICW4
    out     0x20, al
    out     0xA0, al
    in      al, 0x80
    mov     al, 0x08                            ; ICW2 master
    out     0x21, al
    mov     al, 0x70                            ; ICW2 slave
    out     0xA1, al
    in      al, 0x80
    mov     al, 0x04                            ; ICW3: slave on IRQ 2
    out     0x21, al
    mov     al, 0x02                            ; ICW3: cascade ID 2
    out     0xA1, al
    in      al, 0x80
    mov     al, 0x01                            ; ICW4: standard PC mode
    out     0x21, al
    out     0xA1, al
    in      al, 0x80

    ; Unmask IRQ 0 (timer), IRQ 1 (keyboard), IRQ 2 (cascade)
    mov     al, 0xF8
    out     0x21, al
    mov     al, 0xFF
    out     0xA1, al

    pop     bx
    pop     ax
    pop     cx
    pop     di
    pop     es
    ret

pic1_default_handler:
    push    ax
    mov     al, 0x20
    out     0x20, al
    pop     ax
    iret

pic2_default_handler:
    push    ax
    mov     al, 0x20
    out     0xA0, al                            ; Slave EOI first, then master
    out     0x20, al
    pop     ax
    iret

default_int_handler:
    iret

; IRQ 0 (INT 08h): increment 32-bit BDA tick count, handle 24 h wrap, call INT 1Ch
int08h_timer_handler:
    push    ds
    push    eax

    xor     ax, ax
    mov     ds, ax

    mov     eax, [ds:0x046C]
    inc     eax
    cmp     eax, 0x001800B0                     ; 1,573,040 ticks (~24 h at 18.2065 Hz)
    jb      .tick_stored
    xor     eax, eax
    mov     byte [ds:0x0470], 1                 ; Midnight wrap flag

.tick_stored:
    mov     [ds:0x046C], eax

    int     0x1C

    mov     al, 0x20
    out     0x20, al

    pop     eax
    pop     ds
    iret

; INT 11h: returns equipment word (BDA 0x0410) in AX
int11h_handler:
    push    ds
    xor     ax, ax
    mov     ds, ax
    mov     ax, [ds:0x0410]
    pop     ds
    iret

; INT 12h: returns base RAM size in KiB (BDA 0x0413) in AX
int12h_handler:
    push    ds
    xor     ax, ax
    mov     ds, ax
    mov     ax, [ds:0x0413]
    pop     ds
    iret

; INT 14h: serial status stub (TX/THR empty)
int14h_handler:
    mov     ah, 0x60
    mov     al, 0x00
    iret

; INT 17h: printer status stub (not busy / selected)
int17h_handler:
    mov     ah, 0x90
    iret

; INT 1Ah: BDA tick counter and CMOS RTC reads
int1Ah_handler:
    sti
    cmp     ah, 0x00
    je      .get_ticks
    cmp     ah, 0x01
    je      .set_ticks
    cmp     ah, 0x02
    je      .read_rtc_time
    cmp     ah, 0x04
    je      .read_rtc_date

    mov     ah, 0x01
    stc
    jmp     .exit

.get_ticks:
    push    ds
    xor     bx, bx
    mov     ds, bx
    mov     dx, [ds:0x046C]
    mov     cx, [ds:0x046E]
    mov     al, [ds:0x0470]
    mov     byte [ds:0x0470], 0
    pop     ds
    clc
    jmp     .exit

.set_ticks:
    push    ds
    xor     bx, bx
    mov     ds, bx
    mov     [ds:0x046C], dx
    mov     [ds:0x046E], cx
    mov     byte [ds:0x0470], 0
    pop     ds
    clc
    jmp     .exit

.read_rtc_time:
    push    bx
    mov     bx, 8
.rtc_t_retry:
    call    rtc_wait_uip
    call    .rtc_sample_time                    ; CH=hr, CL=min, DH=sec
    push    cx
    push    dx
    call    .rtc_sample_time
    pop     ax                                  ; AH=prev sec
    cmp     ah, dh
    pop     ax                                  ; AX=prev hr:min
    jne     .rtc_t_next
    cmp     ax, cx
    je      .rtc_t_stable
.rtc_t_next:
    dec     bx
    jnz     .rtc_t_retry
.rtc_t_stable:
    mov     al, 0x0B
    call    rtc_read_cmos
    mov     bl, al                              ; BL = Status Reg B (bit1=24h, bit2=DM bin)
    call    rtc_restore_nmi

    ; Handle 12h mode (bit 1 == 0) and binary mode (bit 2 == 1) -> output 24h BCD
    test    bl, 0x02
    jnz     .rtc_t_chk_dm
    mov     al, ch
    mov     bh, al
    and     bh, 0x80                            ; BH = PM flag
    and     al, 0x7F
    test    bl, 0x04
    jnz     .rtc_t_12_bin
    call    rtc_bcd_to_bin
.rtc_t_12_bin:
    cmp     al, 12
    jb      .rtc_t_12_not12
    xor     al, al                              ; 12 AM -> 0, 12 PM -> 12
.rtc_t_12_not12:
    test    bh, bh
    jz      .rtc_t_12_am
    add     al, 12
.rtc_t_12_am:
    call    rtc_bin_to_bcd
    mov     ch, al
    test    bl, 0x04
    jz      .rtc_t_done
    jmp     .rtc_t_conv_ms
.rtc_t_chk_dm:
    test    bl, 0x04
    jz      .rtc_t_done
    mov     al, ch
    call    rtc_bin_to_bcd
    mov     ch, al
.rtc_t_conv_ms:
    mov     al, cl
    call    rtc_bin_to_bcd
    mov     cl, al
    mov     al, dh
    call    rtc_bin_to_bcd
    mov     dh, al
.rtc_t_done:
    xor     dl, dl
    pop     bx
    clc
    jmp     .exit

.rtc_sample_time:
    mov     al, 0x04
    call    rtc_read_cmos
    mov     ch, al
    mov     al, 0x02
    call    rtc_read_cmos
    mov     cl, al
    mov     al, 0x00
    call    rtc_read_cmos
    mov     dh, al
    ret

.read_rtc_date:
    push    bx
    mov     bx, 8
.rtc_d_retry:
    call    rtc_wait_uip
    call    .rtc_sample_date                    ; CH=cent, CL=yr, DH=mon, DL=day
    push    cx
    push    dx
    call    .rtc_sample_date
    pop     ax
    cmp     ax, dx
    pop     ax
    jne     .rtc_d_next
    cmp     ax, cx
    je      .rtc_d_stable
.rtc_d_next:
    dec     bx
    jnz     .rtc_d_retry
.rtc_d_stable:
    mov     al, 0x0B
    call    rtc_read_cmos
    mov     bl, al
    call    rtc_restore_nmi
    test    bl, 0x04                            ; DM=1 -> convert yr/mon/day binary to BCD
    jz      .rtc_d_done
    mov     al, cl
    call    rtc_bin_to_bcd
    mov     cl, al
    mov     al, dh
    call    rtc_bin_to_bcd
    mov     dh, al
    mov     al, dl
    call    rtc_bin_to_bcd
    mov     dl, al
.rtc_d_done:
    pop     bx
    clc

.exit:
    push    bp
    mov     bp, sp
    jc      .set_cf
    and     byte [bp + 6], 0xFE
    pop     bp
    iret
.set_cf:
    or      byte [bp + 6], 0x01
    pop     bp
    iret

.rtc_sample_date:
    mov     al, 0x32
    call    rtc_read_cmos
    mov     ch, al
    mov     al, 0x09
    call    rtc_read_cmos
    mov     cl, al
    mov     al, 0x08
    call    rtc_read_cmos
    mov     dh, al
    mov     al, 0x07
    call    rtc_read_cmos
    mov     dl, al
    ret

; Wait for RTC Update-In-Progress (Reg 0x0A bit 7) to clear (masks NMI bit 7)
rtc_wait_uip:
    push    cx
    mov     cx, 0xFFFF
.uip_loop:
    mov     al, 0x0A
    call    rtc_read_cmos
    test    al, 0x80
    jz      .uip_ready
    loop    .uip_loop
.uip_ready:
    pop     cx
    ret

rtc_read_cmos:
    or      al, 0x80
    out     CMOS_INDEX_PORT, al
    in      al, CMOS_DATA_PORT
    ret

rtc_restore_nmi:
    mov     al, 0x0D
    out     CMOS_INDEX_PORT, al
    in      al, CMOS_DATA_PORT
    ret

rtc_bin_to_bcd:
    push    cx
    xor     ah, ah
    mov     cl, 10
    div     cl                                  ; AL = tens, AH = ones
    shl     al, 4
    or      al, ah
    pop     cx
    ret

rtc_bcd_to_bin:
    push    cx
    mov     ah, al
    and     al, 0x0F
    shr     ah, 4
    mov     cl, ah
    shl     ah, 3
    add     ah, cl
    add     ah, cl                              ; AH = tens * 10
    add     al, ah
    pop     cx
    ret
