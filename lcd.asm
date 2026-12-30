; SPDX-License-Identifier: MIT
; Copyright (c) 2026 Dr. Lutz Bellmann
;
; Driver for HD44780-compatible character LCDs (e.g. ST7066U), 4-bit mode,
; write only: R/W of the display must be tied to ground.
;
; Wiring:  DB4..DB7 = bits 0..3 of LCD_PORT, RS = LCD_RS, E = LCD_E
; The remaining pins of the port are left untouched.
;
; Expects XTAL (clock in Hz) and the registers temp1 and temp2 (r16..r31).
; Every routine preserves temp2; temp1 is preserved unless noted otherwise.
; The T flag is used internally to select between command and character.

.equ LCD_PORT = PORTB
.equ LCD_DDR = DDRB
.equ LCD_RS = 4
.equ LCD_E = 5
.equ LCD_PINS = (1<< LCD_E) | (1<< LCD_RS) | 0x0F

; Initialize the display
;--------------------------------
; Sequence for 4-bit mode from the controller datasheet. The caller has to wait
; until the display has powered up. Leaves it cleared, on, without a cursor.
; Modifies temp1
lcd_init:
in temp1, LCD_PORT		; all LCD lines low ...
andi temp1, 0xff & ~LCD_PINS
out LCD_PORT, temp1
in temp1, LCD_DDR		; ... and switched to output
ori temp1, LCD_PINS
out LCD_DDR, temp1

clt				; everything below is a command
ldi temp1, 0x03			; "8-bit mode" three times brings the controller
rcall lcd_nibble		; into a defined state, whatever it was in before
ldi temp1, 5			; datasheet: more than 4.1 ms
rcall delay_ms
ldi temp1, 0x03
rcall lcd_nibble
ldi temp1, 1			; datasheet: more than 100 us
rcall delay_ms
ldi temp1, 0x03
rcall lcd_nibble
ldi temp1, 1
rcall delay_ms
ldi temp1, 0x02			; switch to 4-bit mode
rcall lcd_nibble
ldi temp1, 1
rcall delay_ms

ldi temp1, 0x28			; function set: 4-bit bus, 2 lines, 5x8 font
rcall lcd_command
ldi temp1, 0x08			; display off
rcall lcd_command
rcall lcd_clear
ldi temp1, 0x06			; entry mode: cursor moves right, no shift
rcall lcd_command
ldi temp1, 0x0C			; display on, cursor off, blinking off
rjmp lcd_command

; Clear the display, cursor to line 1, column 1
;--------------------------------
; Modifies temp1
lcd_clear:
ldi temp1, 0x01
rcall lcd_command
ldi temp1, 5			; clearing takes far longer than other commands
rjmp delay_ms

; Send the command in temp1
;--------------------------------
; 0x80 + address sets the cursor: line 1 starts at 0x80, line 2 at 0xC0
lcd_command:
clt				; T = 0: RS low
rjmp lcd_send

; Print the character in temp1
;--------------------------------
lcd_char:
set				; T = 1: RS high

lcd_send:			; send temp1, RS = T flag
push temp1
swap temp1			; high nibble first
rcall lcd_nibble
pop temp1
push temp1
rcall lcd_nibble
ldi temp1, (XTAL / 1000 * 60) / 3000 + 1	; 60 us, 3 cycles per pass
lcd_send_wait:			; the controller needs approx. 40 us
dec temp1
brne lcd_send_wait
pop temp1
ret

; Put the low nibble of temp1 on the bus, RS = T flag
;--------------------------------
; Modifies temp1
lcd_nibble:
push temp2
andi temp1, 0x0F
bld temp1, LCD_RS
in temp2, LCD_PORT
andi temp2, 0xff & ~LCD_PINS	; keep the pins that do not belong to the LCD
or temp1, temp2
out LCD_PORT, temp1		; data and RS are stable before E rises
sbi LCD_PORT, LCD_E
nop
nop
cbi LCD_PORT, LCD_E		; the display reads the data on the falling edge
pop temp2
ret

; Print a 0-terminated string from flash
;--------------------------------
; Z = byte address of the string, points past the terminating 0 afterwards
lcd_print:
push temp1
lcd_print_next:
lpm temp1, Z+
tst temp1
breq lcd_print_end
rcall lcd_char
rjmp lcd_print_next
lcd_print_end:
pop temp1
ret

; Print temp1 (0..99) as two decimal digits
;--------------------------------
lcd_print_2digits:
push temp1
push temp2
ldi temp2, '0'			; temp2 = tens digit
lcd_tens:
cpi temp1, 10
brlo lcd_tens_done
subi temp1, 10
inc temp2
rjmp lcd_tens
lcd_tens_done:
push temp1			; what is left are the ones
mov temp1, temp2
rcall lcd_char
pop temp1
ori temp1, '0'
rcall lcd_char
pop temp2
pop temp1
ret

; Wait for temp1 milliseconds (1..255)
;--------------------------------
; Inner loop: 10 cycles per pass, for clocks up to 2.55 MHz
; Modifies temp1
delay_ms:
push temp2
delay_ms_outer:
ldi temp2, XTAL / 10000
delay_ms_inner:
rjmp delay_ms_1			; an rjmp to the next line just takes 2 cycles
delay_ms_1:
rjmp delay_ms_2
delay_ms_2:
rjmp delay_ms_3
delay_ms_3:
nop
dec temp2
brne delay_ms_inner
dec temp1
brne delay_ms_outer
pop temp2
ret
