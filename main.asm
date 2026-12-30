; SPDX-License-Identifier: MIT
; Copyright (c) 2026 Dr. Lutz Bellmann
;
; DCF77 radio clock for the ATtiny4313
; Shows time, time zone and date on a character LCD (4-bit mode, PORTB).
;
; INT0 measures the DCF77 pulses and collects the bits of one minute.
; Timer0 provides the seconds, so the clock keeps running without reception.
; At each minute mark the main program decodes the telegram and sets the clock.

.include "tn4313def.inc"

; Constants
;--------------------------------

.equ XTAL = 2048000		; system clock in Hz (2.048 MHz crystal)
.equ DCF_PIN = PD2		; DCF77 receiver output, also INT0 (high = second pulse)
.equ LED_PIN = PD5		; LED mirrors the DCF77 signal
; Unused pins: input with pull-up (PA0/PA1 = crystal, PA2 = reset)
.equ UNUSED_B = (1<< PB6) | (1<< PB7)
.equ UNUSED_D = (1<< PD0) | (1<< PD1) | (1<< PD3) | (1<< PD4) | (1<< PD6)
; Pulse/pause limits in Timer1 ticks (0.5 ms each)
.equ min_mark = 3000		; 1.5 s: a longer pause is the minute mark
.equ bit0_mark_low = 140	;  70 ms: shortest pulse accepted as 0
.equ bit0_mark_high = 260	; 130 ms: from here on a pulse counts as 1 (nominal 0 is 100 ms)
.equ bit1_mark_low = 340	; 170 ms: currently unused (nominal 1 is 200 ms)
.equ bit1_mark_high = 460	; 230 ms: pulses this long or longer are ignored
; Marks without a valid telegram: approx. accepted deviation of the clock in seconds
.equ SYNC_WINDOW = 2
.equ dcf_state = GPIOR0	; status flags ISR <-> main program (bit-addressable I/O register)
.equ MIN_FLAG = 0		; bit 0: minute mark detected
.equ DATE_OK = 1		; bit 1: date valid (at least one telegram decoded)
.equ MESZ_FLAG = 2		; bit 2: 1 = summer time (CEST), 0 = standard time (CET)

; Register definitions
;--------------------------------

.def temp1 = r16		; scratch registers, temp1 and temp2 also used by lcd.asm
.def temp2 = r17
.def temp3 = r18
.def hours = r19		; current time, binary (not BCD)
.def minutes = r20
.def seconds = r21
.def d_bitcount = r22		; number of pulses received in the current minute
.def dcf_min = r23		; decoder: minute
.def weight = r24		; decoder: BCD weight of the current bit
.def parity = r25		; decoder: number of 1 bits (parity check)
.def sec_count = r0		; 50 ms ticks left in the current second
.def upd_clock = r1		; set to 20 by the ISR when a second has elapsed
.def dcf_tz = r2		; decoder: bit 17 (CEST)
.def dcf_hour = r3		; decoder: hour
.def dcf_par = r4		; decoder: parity sum of the date (bits 36..58)
.def dcf_day = r5		; decoder: day
.def dcf_wday = r6		; decoder: weekday
.def dcf_mon = r7		; decoder: month
.def dcf_year = r8		; decoder: year

; Variables in SRAM
;--------------------------------
.dseg
dcf_buf: .byte 59		; one byte per second (0 or 1), index = bit number
date_day: .byte 1		; 1..31
date_wday: .byte 1		; 1 = Monday .. 7 = Sunday
date_month: .byte 1		; 1..12
date_year: .byte 1		; 0..99 (20xx)
.cseg

; Interrupt vectors
;--------------------------------

.org	$0000

	rjmp reset		; 0x0000 Reset handler
	rjmp int0_isr		; 0x0001 INT0 External Interrupt Request 0
	reti			; 0x0002 INT1 External Interrupt Request 1
	reti			; 0x0003 Timer/Counter1 Capture Event
	reti			; 0x0004 Timer/Counter1 Compare Match A
	reti			; 0x0005 Timer/Counter1 Overflow
	reti			; 0x0006 Timer/Counter0 Overflow
	reti			; 0x0007 USART Rx Complete
	reti			; 0x0008 USART Data Register Empty
	reti			; 0x0009 USART Tx Complete
	reti			; 0x000A Analog Comparator
	reti			; 0x000B Pin Change Interrupt Request B
	reti			; 0x000C Timer/Counter1 Compare Match B
	rjmp TIMER0_COMPA	; 0x000D Timer/Counter0 Compare Match A
	reti			; 0x000E Timer/Counter0 Compare Match B
	reti			; 0x000F USI Start Condition
	reti			; 0x0010 USI Overflow
	reti			; 0x0011 EEPROM Ready
	reti			; 0x0012 Watchdog Timer Overflow
	reti			; 0x0013 Pin Change Interrupt Request A
	reti			; 0x0014 Pin Change Interrupt Request D


; RESET
;--------------------------------

reset:
ldi temp1, LOW(RAMEND)		; stack pointer = top of RAM, low byte
out SPL, temp1
ldi temp1, HIGH(RAMEND)		; high byte
out SPH, temp1
ldi temp1, 0xff & ~UNUSED_B	; LCD pins PB0..PB5 as outputs
out DDRB, temp1
ldi temp1, (1<< LED_PIN)	; LED pin as output
out DDRD, temp1
ldi temp1, UNUSED_D | (1<< DCF_PIN)	; pull-ups on (including DCF input), LED off
out PORTD, temp1
ldi hours, 0
ldi minutes, 0
ldi seconds, 0
clr temp1
out dcf_state, temp1		; clear all status flags
ldi d_bitcount, 0		; reset the bit counter

start:
; Main program: initialization, then the endless loop

ldi temp1, 200			; wait 200 ms until the display has safely
rcall delay_ms			; powered up at 3.3 V
rcall lcd_init     ; initialize and clear the display
in temp1, PORTB
ori temp1, UNUSED_B		; pull-ups on for the unused pins
out PORTB, temp1
rcall init_clock    ; show the start screen
rcall init_dcf	  ; start DCF77 reception
rcall sec_tim      ; start the 50 ms timer
loop:
rcall run_clock    ; advance and display the time once per second
rcall show_minute   ; synchronize when a minute mark was received
in temp1, PIND			; copy the DCF input level to the LED
sbrc temp1, DCF_PIN
sbi PORTD, LED_PIN
sbrs temp1, DCF_PIN
cbi PORTD, LED_PIN
rjmp loop

; Configure Timer0
; Generates a compare match interrupt every 50 ms and enables interrupts
;--------------------------------
sec_tim:
ldi temp1, (1<< WGM01)		; CTC mode: counter resets at OCR0A
out TCCR0A, temp1
ldi temp1, (1<< CS02) | (1<< CS00)	; prescaler 1024 -> 2 kHz, 0.5 ms per tick
out TCCR0B, temp1
ldi temp1, (XTAL / (20 * 1024)) - 1	; 100 ticks = 50 ms
out OCR0A, temp1
ldi temp1, (1<< OCIE0A)		; interrupt on compare match A
out TIMSK, temp1
ldi temp1, 20			; 20 x 50 ms = 1 s
mov sec_count, temp1
sei
ret

; init clock
; Shows the start screen: "00:00:00" and the waiting message
;--------------------------------
init_clock:
ldi temp1, 0x82
rcall lcd_command  ; cursor to line 1, column 3
ldi ZL, LOW(start_clock*2)	; flash is word-addressed, lpm needs a byte address
ldi ZH, HIGH(start_clock*2)
rcall lcd_print
ldi temp1, 0xC0
rcall lcd_command  ; cursor to line 2, column 1
ldi ZL, LOW(str_wait*2)
ldi ZH, HIGH(str_wait*2)
rcall lcd_print
ret

; run clock
; Advances the time by one second when the timer ISR requests it.
; Only the fields that changed are redrawn.
;--------------------------------
run_clock:
ldi temp1, 20
cp temp1, upd_clock
brne run_clock_exit		; no full second elapsed yet
clr upd_clock
inc seconds
cpi seconds, 60
brne sec_next
clr seconds
inc minutes
cpi minutes, 60
brne min_next
clr minutes
inc hours
cpi hours, 24
brne hour_next
clr hours
rcall next_day     ; midnight: advance the date
rcall show_date
hour_next:
ldi temp1, 0x82
rcall lcd_command  ; cursor to line 1, column 3
mov temp1, hours
rcall lcd_print_2digits
min_next:
ldi temp1, 0x85
rcall lcd_command  ; cursor to line 1, column 6
mov temp1, minutes
rcall lcd_print_2digits
sec_next:
ldi temp1, 0x88
rcall lcd_command  ; cursor to line 1, column 9
mov temp1, seconds
rcall lcd_print_2digits
run_clock_exit:
ret

; show minute
;--------------------------------
; Handles a minute mark. The telegram describes the minute that is just
; beginning. If it is valid, time and date are set from it.
; Without a valid telegram the mark may be false: a single lost pulse also
; causes a long pause. Once the clock has been set, such a mark is therefore
; only used if the clock is close to the minute change (see SYNC_WINDOW).
show_minute:
sbis dcf_state, MIN_FLAG	; minute mark received?
rjmp show_minute_exit
cli				; the ISRs use the same variables
cbi dcf_state, MIN_FLAG
mov temp3, d_bitcount		; save the number of received bits
clr d_bitcount			; start collecting a new telegram
sei
cpi temp3, 59			; exactly 59 bits? otherwise reception was disturbed
brne sm_fallback
rcall dcf_decode
brcs sm_fallback		; carry set: telegram invalid
rcall sync_second
clr seconds			; the DCF time is valid from this very moment
rcall show_time			; redraw everything
rcall show_zone
rjmp show_date			; tail call, its ret returns to the main loop

sm_fallback:			; no valid telegram: only synchronize the seconds
sbis dcf_state, DATE_OK
rjmp sm_accept			; clock not set yet: accept every mark
cpi seconds, SYNC_WINDOW
brlo sm_accept			; just after the minute change
cpi seconds, 59 - SYNC_WINDOW	; 59, not 60: the clock may still show the old second
brlo show_minute_exit		; mid-minute: false mark, leave the clock alone
sm_accept:
rcall sync_second
ldi temp1, 20
mov upd_clock, temp1		; make run_clock update the display immediately
cpi seconds, 30
brlo sm_rolled_over		; clock has already rolled over into the new minute
ldi seconds, 59			; run_clock: 59 -> 0, minutes + 1
rjmp show_minute_exit
sm_rolled_over:
ldi seconds, 0xFF		; run_clock: 0xFF -> 0, minute unchanged
show_minute_exit:
ret

; sync second
;--------------------------------
; Restarts the current second so that it begins at the minute mark
; Modifies temp1
sync_second:
cli				; the timer ISR uses the same variables
clr temp1
out TCNT0, temp1		; align the Timer0 phase to the minute mark
ldi temp1, (1<< OCF0A)
out TIFR, temp1			; discard a pending compare match (cleared by writing 1)
ldi temp1, 20			; restart the second
mov sec_count, temp1
clr upd_clock			; drop a second that has not been processed yet
sei
ret

; show time
;--------------------------------
; Prints hours, minutes and seconds
show_time:
ldi temp1, 0x82
rcall lcd_command		; cursor to line 1, column 3
mov temp1, hours
rcall lcd_print_2digits
ldi temp1, 0x85
rcall lcd_command		; cursor to line 1, column 6
mov temp1, minutes
rcall lcd_print_2digits
ldi temp1, 0x88
rcall lcd_command		; cursor to line 1, column 9
mov temp1, seconds
rcall lcd_print_2digits
ret

; show zone
;--------------------------------
; Prints "MEZ " (CET) or "MESZ" (CEST) in line 1 from column 12
show_zone:
ldi temp1, 0x8B
rcall lcd_command		; cursor to line 1, column 12
ldi ZL, LOW(str_mez*2)
ldi ZH, HIGH(str_mez*2)
sbis dcf_state, MESZ_FLAG	; flag set: skip the jump and use the summer time string
rjmp show_zone_out
ldi ZL, LOW(str_mesz*2)
ldi ZH, HIGH(str_mesz*2)
show_zone_out:
rcall lcd_print
ret

; show date
;--------------------------------
; Prints all of line 2: " Mo, 13.12.2026 "
; Does nothing until a date has been received
show_date:
sbis dcf_state, DATE_OK
ret
ldi temp1, 0xC0
rcall lcd_command		; cursor to line 2, column 1
ldi temp1, ' '
rcall lcd_char
lds temp2, date_wday		; 1..7 -> offset 0, 2, .. 12 (two characters per name)
dec temp2
lsl temp2
ldi ZL, LOW(wday_names*2)
ldi ZH, HIGH(wday_names*2)
add ZL, temp2
clr temp2			; clr does not affect carry
adc ZH, temp2
lpm temp1, Z+			; first letter of the weekday
rcall lcd_char
lpm temp1, Z			; second letter
rcall lcd_char
ldi temp1, ','
rcall lcd_char
ldi temp1, ' '
rcall lcd_char
lds temp1, date_day
rcall lcd_print_2digits
ldi temp1, '.'
rcall lcd_char
lds temp1, date_month
rcall lcd_print_2digits
ldi temp1, '.'
rcall lcd_char
ldi temp1, '2'			; the century is fixed: 20xx
rcall lcd_char
ldi temp1, '0'
rcall lcd_char
lds temp1, date_year
rcall lcd_print_2digits
ldi temp1, ' '
rcall lcd_char
ret

; next day
;--------------------------------
; Advances weekday and date by one day (only if the date is valid)
; Leap year: year divisible by 4 (holds for 2001..2099)
next_day:
sbis dcf_state, DATE_OK
ret
lds temp1, date_wday
inc temp1
cpi temp1, 8
brlo nd_wday
ldi temp1, 1			; Sunday is followed by Monday
nd_wday:
sts date_wday, temp1
lds temp2, date_month		; get the length of the current month
ldi ZL, LOW(month_len*2 - 1)	; -1 because months start at 1
ldi ZH, HIGH(month_len*2 - 1)
add ZL, temp2
clr temp3			; clr does not affect carry
adc ZH, temp3
lpm temp3, Z			; temp3 = days in this month
cpi temp2, 2			; February?
brne nd_len
lds temp1, date_year
andi temp1, 0x03		; year divisible by 4?
brne nd_len
inc temp3			; February in a leap year: 29 days
nd_len:
lds temp1, date_day
cp temp1, temp3
brsh nd_new_month		; last day reached -> new month
inc temp1
sts date_day, temp1
ret
nd_new_month:
ldi temp1, 1
sts date_day, temp1
inc temp2
cpi temp2, 13
brlo nd_month
ldi temp2, 1			; January of the next year
lds temp1, date_year
inc temp1
cpi temp1, 100			; year 99 wraps to 0
brlo nd_year
clr temp1
nd_year:
sts date_year, temp1
nd_month:
sts date_month, temp2
ret

; Decode the DCF77 telegram
;--------------------------------
; dcf_buf[n] = bit from second n
;   Bit 17     : 1 = CEST,  bit 18: 1 = CET (exactly one is set)
;   Bit 20     : start bit of the time information, always 1
;   Bits 21..27: minute (BCD, LSB first), bit 28: even parity
;   Bits 29..34: hour (BCD, LSB first), bit 35: even parity
;   Bits 36..41: day, 42..44: weekday (1 = Monday), 45..49: month
;   Bits 50..57: year, bit 58: even parity over 36..57
; Returns: C = 0 -> ok (time, date and time zone set), C = 1 -> error
; Modifies temp1..temp3, weight, parity, Z and the dcf_* registers
dcf_decode:
lds temp2, dcf_buf+20		; start bit must be 1
cpi temp2, 1
breq dcf_start_ok
rjmp dcf_err			; dcf_err is out of range for brne
dcf_start_ok:
lds temp1, dcf_buf+17		; CEST
lds temp2, dcf_buf+18		; CET
eor temp2, temp1
cpi temp2, 1			; exactly one of the two bits must be 1
breq dcf_tz_ok
rjmp dcf_err
dcf_tz_ok:
mov dcf_tz, temp1
; Minute: bits 21..27, parity bit 28
ldi ZL, low(dcf_buf+21)		; dcf_bcd advances Z from field to field
ldi ZH, high(dcf_buf+21)
ldi temp3, 7
rcall dcf_bcd
ld temp2, Z+			; parity bit 28, Z then points to bit 29
add parity, temp2
sbrc parity, 0			; the number of 1 bits must be even
rjmp dcf_err
cpi temp1, 60
brsh dcf_err
mov dcf_min, temp1
; Hour: bits 29..34, parity bit 35
ldi temp3, 6
rcall dcf_bcd
ld temp2, Z+			; parity bit 35, Z then points to bit 36
add parity, temp2
sbrc parity, 0			; the number of 1 bits must be even
rjmp dcf_err
cpi temp1, 24
brsh dcf_err
mov dcf_hour, temp1
; Day: bits 36..41 (1..31)
ldi temp3, 6
rcall dcf_bcd
mov dcf_par, parity		; one parity bit covers all date fields
cpi temp1, 1
brlo dcf_err
cpi temp1, 32
brsh dcf_err
mov dcf_day, temp1
; Weekday: bits 42..44 (1..7)
ldi temp3, 3
rcall dcf_bcd
add dcf_par, parity
cpi temp1, 1
brlo dcf_err
cpi temp1, 8
brsh dcf_err
mov dcf_wday, temp1
; Month: bits 45..49 (1..12)
ldi temp3, 5
rcall dcf_bcd
add dcf_par, parity
cpi temp1, 1
brlo dcf_err
cpi temp1, 13
brsh dcf_err
mov dcf_mon, temp1
; Year: bits 50..57 (0..99)
ldi temp3, 8
rcall dcf_bcd
add dcf_par, parity
cpi temp1, 100
brsh dcf_err
mov dcf_year, temp1
ld temp2, Z			; parity bit 58
add dcf_par, temp2
sbrc dcf_par, 0			; the number of 1 bits must be even
rjmp dcf_err
; Everything was valid: only now take over the values
mov hours, dcf_hour
mov minutes, dcf_min
sts date_day, dcf_day
sts date_wday, dcf_wday
sts date_month, dcf_mon
sts date_year, dcf_year
sbi dcf_state, DATE_OK
cbi dcf_state, MESZ_FLAG
sbrc dcf_tz, 0
sbi dcf_state, MESZ_FLAG
clc				; carry clear = success
ret
dcf_err:
sec				; carry set = error
ret

; Reads temp3 bits starting at Z as BCD (weights 1,2,4,8,10,20,40,80)
; Returns: temp1 = value, parity = number of 1 bits, Z points past the last bit
dcf_bcd:
clr temp1
clr parity
ldi weight, 1
dcf_bcd_loop:
ld temp2, Z+			; next bit (0 or 1)
tst temp2
breq dcf_bcd_next
add temp1, weight		; bit set: add its weight
inc parity
dcf_bcd_next:
lsl weight			; 1 -> 2 -> 4 -> 8 -> 16
cpi weight, 16
brne dcf_bcd_cnt
ldi weight, 10			; the ones are followed by the tens: 10, 20, 40, 80
dcf_bcd_cnt:
dec temp3			; number of bits left
brne dcf_bcd_loop
ret


; Initialize DCF77 Reception
;--------------------------------
init_dcf:
rcall set_tim1			; Timer1 runs continuously from now on
ldi temp1, (1<< ISC00)		; any edge on INT0 generates an interrupt request
out MCUCR, temp1
ldi temp1, (1<< INT0)		; enable INT0
cli
out GIMSK, temp1
sei
ret

; Start Timer1 for Reading the DCF77 Signal
;--------------------------------
set_tim1:
clr temp1
out TCNT1H, temp1		; 16-bit write: high byte first
out TCNT1L, temp1
ldi temp1, (1<< CS12) | (1<< CS10)	; prescaler 1024 -> 0.5 ms per tick
out TCCR1B, temp1
ret

; INT0 Interrupt Service Routine
;--------------------------------
; Timer1 runs freely (0.5 ms/tick). Every edge reads the duration of the
; phase that has just ended from TCNT1 and resets the timer.
int0_isr:
push temp1			; save the registers used and SREG
in temp1, SREG
push temp1
push temp2
push temp3

in temp1, TCNT1L		; read the low byte first!
in temp2, TCNT1H		; temp2:temp1 = duration of the last phase
clr temp3
out TCNT1H, temp3		; write the high byte first!
out TCNT1L, temp3

sbis PIND, DCF_PIN		; pin is high now -> rising edge
rjmp falling_edge

rising_edge:
; Low phase (pause) ended: >= 1.5 s -> minute mark (no pulse in second 59)
ldi temp3, high(min_mark)
cpi temp1, low(min_mark)
cpc temp2, temp3		; 16-bit compare
brlo exit_int0
sbi dcf_state, MIN_FLAG	; signal the main program
rjmp exit_int0

falling_edge:
; High phase (second pulse) ended: temp2:temp1 = pulse duration
; Approx. 100 ms = bit 0, approx. 200 ms = bit 1
ldi temp3, high(bit1_mark_high)
cpi temp1, low(bit1_mark_high)
cpc temp2, temp3
brsh exit_int0		; pulse too long -> ignore
ldi temp3, high(bit0_mark_low)
cpi temp1, low(bit0_mark_low)
cpc temp2, temp3
brlo exit_int0		; pulse too short -> ignore
; Duration is in the accepted range -> bit 0 or bit 1?
ldi temp3, high(bit0_mark_high)
cpi temp1, low(bit0_mark_high)
cpc temp2, temp3
brsh bit1_detected	; long pulse -> bit is 1
clr temp3			; short pulse -> bit is 0
rjmp store_bit
bit1_detected:
ldi temp3, 1
store_bit:
cpi d_bitcount, 59
brsh store_skip			; too many bits -> do not write past the buffer
push ZL
push ZH
ldi ZL, low(dcf_buf)
ldi ZH, high(dcf_buf)
add ZL, d_bitcount		; no carry possible: dcf_buf+58 < 0x100
st Z, temp3			; store the bit at its position
pop ZH
pop ZL
store_skip:
inc d_bitcount			; keep counting so that errors can be detected
exit_int0:
pop temp3			; restore the registers and SREG
pop temp2
pop temp1
out SREG, temp1
pop temp1
reti

TIMER0_COMPA:
; Timer/Counter0 Compare Match A interrupt service routine (every 50 ms)
;--------------------------------
push temp1				; save the registers used and SREG
in temp1, SREG
push temp1
dec sec_count			; count down the 50 ms ticks
brne TIMER0_COMPA_EXIT	; not 0 yet: second not complete
ldi temp1, 20			; 20 x 50 ms = 1 s
mov upd_clock, temp1	; tell run_clock that a second has elapsed
mov sec_count, temp1	; reload the tick counter
TIMER0_COMPA_EXIT:
pop temp1				; restore the registers and SREG
out SREG, temp1
pop temp1
reti

; Constants in flash
;--------------------------------
start_clock:
.db "00:00:00", 0,0		; 0-terminated, padded to an even number of bytes
str_wait:
.db "Warte auf DCF77", 0	; "Waiting for DCF77"
str_mez:
.db "MEZ ", 0,0			; CET
str_mesz:
.db "MESZ", 0,0			; CEST
wday_names:
.db "MoDiMiDoFrSaSo"		; Mo Tu We Th Fr Sa Su, two characters each
month_len:
.db 31,28,31,30,31,30,31,31,30,31,30,31	; January .. December
.include "lcd.asm"
