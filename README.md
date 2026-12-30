# DCF77 clock for the ATtiny4313

A radio-controlled clock written in AVR assembly. It decodes the German DCF77
time signal and shows time, time zone and date on a 16x2 character LCD:

```
  12:59:00 MEZ
 Mi, 30.12.2026
```

The display texts are German: `MEZ`/`MESZ` are CET/CEST, and the weekdays are
Mo, Di, Mi, Do, Fr, Sa, So. Until the first telegram has been decoded, line 2
shows `Warte auf DCF77` ("Waiting for DCF77").

## Features

- Decodes time, date, weekday and time zone, and checks parity, value ranges
  and the start bit before the clock is set
- Keeps running on its own crystal when there is no reception, including month
  lengths and leap years
- Ignores false minute marks caused by lost pulses
- LED that mirrors the DCF77 signal, useful for aligning the antenna
- About 1.2 KB of flash

## Hardware

- ATtiny4313 (DIP-20) with a 2.048 MHz crystal
- HD44780-compatible 16x2 LCD in 4-bit mode (developed with an RC1602B-BIW-ESV)
- DCF77 receiver module with a non-inverted output (high during the second pulse)
- LED with series resistor
- ISP programmer (the Makefile is set up for a Diamex USB-ISP)

The clock runs on a 3.3 V supply. The brown-out detector is set to 2.7 V.

| Pin (DIP-20) | Port | Connected to |
|---|---|---|
| 1 | PA2 | RESET (ISP) |
| 4, 5 | PA1, PA0 | 2.048 MHz crystal |
| 6 | PD2 | DCF77 receiver output (internal pull-up enabled) |
| 9 | PD5 | LED, lit when the pin is high |
| 10 | GND | Ground |
| 12-15 | PB0-PB3 | LCD DB4-DB7 |
| 16 | PB4 | LCD RS |
| 17 | PB5 | LCD E (also ISP MOSI) |
| 18, 19 | PB6, PB7 | ISP MISO, SCK |
| 20 | VCC | Supply |

The firmware never reads from the LCD, so connect its R/W pin to ground.

## Building and flashing

You need `make`, [avra](https://github.com/Ro5bert/avra) and `avrdude`. On Debian
or Ubuntu:

```sh
sudo apt install make avra avrdude
```

The register definitions (`tn4313def.inc`) come with the avra package.

```sh
make              # assemble, creates main.hex
make test         # check the connection to the chip
make write-fuses  # once per chip, see below
make flash        # write the program to the chip
make help         # list all targets
```

Programmer and port are set at the top of the `Makefile`. They can also be
overridden on the command line, for example `make flash PORT=/dev/ttyUSB0`.

### Fuses

| Fuse | Value | Meaning |
|---|---|---|
| Low | `0xEB` | External crystal 0.9-3 MHz, clock divider off |
| High | `0xDB` | Brown-out detection at 2.7 V |
| Extended | `0xFF` | Factory default |

**Connect the crystal before writing the fuses.** Afterwards the chip runs only
from the crystal, and without it the programmer can no longer reach the chip.

## How it works

- **INT0** fires on every edge of the DCF77 signal. Timer1 measures how long each
  phase lasted: about 100 ms is a 0, about 200 ms is a 1, and a pause of at least
  1.5 s marks the start of a new minute.
- **Timer0** generates a 50 ms tick, and 20 ticks make one second.
- At each minute mark the main loop decodes the 59 collected bits. A valid telegram
  sets the clock.
- Without a valid telegram, the mark only corrects the seconds if the clock is
  already close to the minute change. Otherwise a single lost pulse, which looks
  just like a minute mark, would throw the clock off.

Setting the clock takes one completely received minute, so expect at least one to
two minutes after power-up, or longer with poor reception.

## Files

| File | Content |
|---|---|
| `main.asm` | Clock, DCF77 decoder, interrupt handlers |
| `lcd.asm` | Driver for the character LCD |
| `Makefile` | Build, flash and fuse targets |

## Credits

Thanks to andreas-s and the
[AVR tutorial on mikrocontroller.net](https://www.mikrocontroller.net/articles/AVR-Tutorial:_LCD).
Earlier versions of this clock used the LCD routines from that tutorial. They have
since been replaced by a new driver, `lcd.asm`.

## License

MIT License, Copyright (c) 2026 Dr. Lutz Bellmann, see [LICENSE](LICENSE).
