; PS/2 keyboard controller init (Set 2 -> Set 1 translation), IRQ 1, and INT 16h

BITS 16

ps2_controller_init:
    push    ax
    push    bx
    push    cx
    push    es

    xor     ax, ax
    mov     es, ax
    in      al, 0x64
    cmp     al, 0xFF
    je      .no_ps2
    mov     byte [es:SCRATCH_PS2_PRESENT], 1

    ; Flush stale output bytes
    mov     cx, 1000
.drain1:
    in      al, 0x64
    test    al, 0x01
    jz      .drained1
    in      al, 0x60
    loop    .drain1
.drained1:

    ; Read controller config byte (cmd 0x20)
    call    ps2_wait_write
    mov     al, 0x20
    out     0x64, al

    call    ps2_wait_read
    jc      .done
    in      al, 0x60

    ; Enable translation (bit 6), keyboard IRQ 1 (bit 0), and keyboard clock (bit 4=0)
    or      al, 0x41
    and     al, ~0x10
    mov     bl, al

    ; Write updated controller config byte (cmd 0x60)
    call    ps2_wait_write
    mov     al, 0x60
    out     0x64, al

    call    ps2_wait_write
    mov     al, bl
    out     0x60, al

    ; Enable keyboard port (cmd 0xAE)
    call    ps2_wait_write
    mov     al, 0xAE
    out     0x64, al

    mov     cx, 1000
.drain2:
    in      al, 0x64
    test    al, 0x01
    jz      .done
    in      al, 0x60
    loop    .drain2

.done:
    pop     es
    pop     cx
    pop     bx
    pop     ax
    ret
.no_ps2:
    mov     byte [es:SCRATCH_PS2_PRESENT], 0
    jmp     .done

; Wait for controller input buffer empty (port 0x64 bit 1 == 0)
ps2_wait_write:
    push    cx
    mov     cx, 0xFFFF
.wait_w:
    in      al, 0x64
    test    al, 0x02
    jz      .w_done
    loop    .wait_w
.w_done:
    pop     cx
    ret

; Wait for controller output buffer full (port 0x64 bit 0 == 1). CF=1 on timeout.
ps2_wait_read:
    push    cx
    mov     cx, 10000
.wait_r:
    in      al, 0x64
    test    al, 0x01
    jnz     .r_done
    loop    .wait_r
    pop     cx
    stc
    ret
.r_done:
    pop     cx
    clc
    ret

; IRQ 1 (INT 09h): read Set 1 scancode, track E0/E1 & modifiers, push into BDA ring, EOI
int09h_keyboard_handler:
    push    ds
    push    ax
    push    bx
    push    dx
    push    si

    xor     ax, ax
    mov     ds, ax

    in      al, 0x60

    ; BDA 0x0496: b1=E0 pending, b3:b2=E1 skip counter (0..2), b4=R-Ctrl down, b5=R-Alt down
    mov     dl, [ds:0x0496]
    mov     ah, dl
    and     ah, 0x0C
    jz      .chk_prefix
    sub     dl, 0x04                        ; drop trailing byte of Pause/Break (0xE1 xx xx)
    mov     [ds:0x0496], dl
    jmp     .kbd_eoi

.chk_prefix:
    cmp     al, 0xE1
    jne     .chk_e0
    or      dl, 0x08                        ; skip next 2 bytes of E1 sequence
    mov     [ds:0x0496], dl
    jmp     .kbd_eoi
.chk_e0:
    cmp     al, 0xE0
    jne     .have_byte
    or      dl, 0x02
    mov     [ds:0x0496], dl
    jmp     .kbd_eoi

.have_byte:
    mov     dh, dl
    and     dh, 0x02                        ; DH != 0 if preceded by 0xE0
    and     dl, ~0x02
    mov     [ds:0x0496], dl

    ; Ctrl (0x1D make / 0x9D break; E0 = R-Ctrl, else L-Ctrl)
    cmp     al, 0x1D
    je      .ctrl_make
    cmp     al, 0x9D
    je      .ctrl_brk
    ; Alt (0x38 make / 0xB8 break; E0 = R-Alt, else L-Alt)
    cmp     al, 0x38
    je      .alt_make
    cmp     al, 0xB8
    je      .alt_brk
    test    dh, dh
    jnz     .chk_break                      ; skip fake shifts / locks on E0 prefix

    cmp     al, 0x2A
    jne     .chk_rshift_make
    or      byte [ds:0x0417], 0x02
    jmp     .kbd_eoi
.chk_rshift_make:
    cmp     al, 0x36
    jne     .chk_lshift_brk
    or      byte [ds:0x0417], 0x01
    jmp     .kbd_eoi
.chk_lshift_brk:
    cmp     al, 0xAA
    jne     .chk_rshift_brk
    and     byte [ds:0x0417], ~0x02
    jmp     .kbd_eoi
.chk_rshift_brk:
    cmp     al, 0xB6
    jne     .chk_locks
    and     byte [ds:0x0417], ~0x01
    jmp     .kbd_eoi

.ctrl_make:
    test    dh, dh
    jnz     .rctrl_make
    or      byte [ds:0x0418], 0x01
    jmp     .sync_ctrl
.rctrl_make:
    or      byte [ds:0x0496], 0x10
    jmp     .sync_ctrl
.ctrl_brk:
    test    dh, dh
    jnz     .rctrl_brk
    and     byte [ds:0x0418], ~0x01
    jmp     .sync_ctrl
.rctrl_brk:
    and     byte [ds:0x0496], ~0x10
.sync_ctrl:
    and     byte [ds:0x0417], ~0x04
    test    byte [ds:0x0418], 0x01
    jnz     .set_ctrl_bit
    test    byte [ds:0x0496], 0x10
    jz      .kbd_eoi
.set_ctrl_bit:
    or      byte [ds:0x0417], 0x04
    jmp     .kbd_eoi

.alt_make:
    test    dh, dh
    jnz     .ralt_make
    or      byte [ds:0x0418], 0x02
    jmp     .sync_alt
.ralt_make:
    or      byte [ds:0x0496], 0x20
    jmp     .sync_alt
.alt_brk:
    test    dh, dh
    jnz     .ralt_brk
    and     byte [ds:0x0418], ~0x02
    jmp     .sync_alt
.ralt_brk:
    and     byte [ds:0x0496], ~0x20
.sync_alt:
    and     byte [ds:0x0417], ~0x08
    test    byte [ds:0x0418], 0x02
    jnz     .set_alt_bit
    test    byte [ds:0x0496], 0x20
    jz      .kbd_eoi
.set_alt_bit:
    or      byte [ds:0x0417], 0x08
    jmp     .kbd_eoi

.chk_locks:
    mov     bl, 0x40                        ; Caps Lock
    cmp     al, 0x3A
    je      .lock_make
    cmp     al, 0xBA
    je      .lock_brk
    mov     bl, 0x20                        ; Num Lock
    cmp     al, 0x45
    je      .lock_make
    cmp     al, 0xC5
    je      .lock_brk
    mov     bl, 0x10                        ; Scroll Lock
    cmp     al, 0x46
    je      .lock_make
    cmp     al, 0xC6
    je      .lock_brk
    jmp     .chk_break
.lock_make:
    test    byte [ds:0x0418], bl
    jnz     .kbd_eoi                        ; ignore typematic repeat
    or      byte [ds:0x0418], bl
    xor     byte [ds:0x0417], bl
    jmp     .kbd_eoi
.lock_brk:
    not     bl
    and     byte [ds:0x0418], bl
    jmp     .kbd_eoi

.chk_break:
    test    al, 0x80
    jnz     .kbd_eoi

    mov     ah, al
    test    dh, dh
    jnz     .non_ascii                      ; E0 keys carry 0 ASCII + scancode
    cmp     al, 0x39
    ja      .non_ascii
    movzx   bx, al
    test    byte [ds:0x0417], 0x03
    jnz     .use_shifted
    mov     al, [cs:kbd_scancode_unshifted + bx]
    jmp     .store_key
.use_shifted:
    mov     al, [cs:kbd_scancode_shifted + bx]
    jmp     .store_key
.non_ascii:
    xor     al, al

.store_key:
    mov     si, [ds:0x041C]
    mov     bx, si
    add     bx, 2
    cmp     bx, [ds:0x0482]
    jb      .wrap_ok
    mov     bx, [ds:0x0480]
.wrap_ok:
    cmp     bx, [ds:0x041A]
    je      .kbd_eoi

    mov     [ds:0x0400 + si], ax
    mov     [ds:0x041C], bx

.kbd_eoi:
    mov     al, 0x20
    out     0x20, al

    pop     si
    pop     dx
    pop     bx
    pop     ax
    pop     ds
    iret

kbd_scancode_unshifted:
    db 0, 27, '1','2','3','4','5','6','7','8','9','0','-','=', 8, 9
    db 'q','w','e','r','t','y','u','i','o','p','[',']', 13, 0, 'a','s'
    db 'd','f','g','h','j','k','l',';',"'",'`', 0, '\','z','x','c','v'
    db 'b','n','m',',','.','/', 0, '*', 0, ' '

kbd_scancode_shifted:
    db 0, 27, '!','@','#','$','%','^','&','*','(',')','_','+', 8, 9
    db 'Q','W','E','R','T','Y','U','I','O','P','{','}', 13, 0, 'A','S'
    db 'D','F','G','H','J','K','L',':','"','~', 0, '|','Z','X','C','V'
    db 'B','N','M','<','>','?', 0, '*', 0, ' '

; INT 16h keyboard services (AH=00h/10h blocking read, 01h/11h status, 02h shift flags)
int16h_handler:
    sti
    cmp     ah, 0x00
    je      .fn_read_key
    cmp     ah, 0x10
    je      .fn_read_key
    cmp     ah, 0x01
    je      .fn_check_key
    cmp     ah, 0x11
    je      .fn_check_key
    cmp     ah, 0x02
    je      .fn_get_shift
    iret

.fn_read_key:
    push    ds
    push    si
    push    bx
    xor     bx, bx
    mov     ds, bx
.wait_key:
    cli
    mov     si, [ds:0x041A]
    cmp     si, [ds:0x041C]
    jne     .consume_key_sti
    sti
    hlt
    jmp     .wait_key
.consume_key_sti:
    sti

.consume_key:
    mov     ax, [ds:0x0400 + si]
    add     si, 2
    cmp     si, [ds:0x0482]
    jb      .head_ok
    mov     si, [ds:0x0480]
.head_ok:
    mov     [ds:0x041A], si
    pop     bx
    pop     si
    pop     ds
    iret

.fn_check_key:
    push    ds
    push    si
    push    bp
    mov     bp, sp
    xor     si, si
    mov     ds, si
    mov     si, [ds:0x041A]
    cmp     si, [ds:0x041C]
    jne     .key_ready

    or      byte [bp + 10], 0x40
    xor     ax, ax
    pop     bp
    pop     si
    pop     ds
    iret

.key_ready:
    and     byte [bp + 10], ~0x40
    mov     ax, [ds:0x0400 + si]
    pop     bp
    pop     si
    pop     ds
    iret

.fn_get_shift:
    push    ds
    xor     ax, ax
    mov     ds, ax
    mov     al, [ds:0x0417]
    pop     ds
    iret
