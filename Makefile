# Makefile for ATtiny4313-PU with avra + avrdude (Diamex USB-ISP)

MCU      = t4313
PORT     = /dev/ttyACM0
PROG     = stk500v2
SRC      = main.asm

HEX      = $(SRC:.asm=.hex)
EEP      = $(SRC:.asm=.eep.hex)
EEP_OUT  = eeprom_dump.hex

# Fuses (1 = unprogrammed, 0 = programmed); HFUSE changed on 2026-12-27 (BOD)
# LFUSE 0xEB: crystal 0.9-3 MHz (CKSEL=1011, SUT=10 = 16K CK + 4.1 ms),
#             CKDIV8 off, CKOUT off -> 2.048 MHz system clock (XTAL in main.asm)
# HFUSE 0xDB: BOD 2.7 V, otherwise factory default (SPIEN on, RESET active, no debugWIRE)
# EFUSE 0xFF: factory default (SELFPRGEN off)
LFUSE    = 0xEB
HFUSE    = 0xDB
EFUSE    = 0xFF

AVRDUDE  = avrdude -c $(PROG) -P $(PORT) -p $(MCU)

.PHONY: all flash flash-eeprom erase read-eeprom read-eeprom-bin read-fuses write-fuses test clean help

## Assemble the program (creates .hex)
all: $(HEX)

$(HEX): $(SRC) $(wildcard *.inc) lcd.asm $(wildcard ../common/*.inc)
	avra -I ../common $(SRC)

## Write the program to flash
flash: $(HEX)
	$(AVRDUDE) -U flash:w:$(HEX):i

## Write the EEPROM data from the source code (.eseg)
flash-eeprom: $(HEX)
	$(AVRDUDE) -U eeprom:w:$(EEP):i

## Erase the chip (flash; EEPROM only if the EESAVE fuse is not programmed)
erase:
	$(AVRDUDE) -e

## Read the EEPROM -> Intel HEX file
read-eeprom:
	$(AVRDUDE) -U eeprom:r:$(EEP_OUT):i
	@echo "EEPROM saved to $(EEP_OUT)"

## Read the EEPROM -> binary file + hex dump
read-eeprom-bin:
	$(AVRDUDE) -U eeprom:r:eeprom_dump.bin:r
	@xxd eeprom_dump.bin

## Show the fuses
read-fuses:
	$(AVRDUDE) -U lfuse:r:-:h -U hfuse:r:-:h -U efuse:r:-:h

## Write the fuses (values LFUSE/HFUSE/EFUSE at the top of the Makefile)
write-fuses:
	$(AVRDUDE) -U lfuse:w:$(LFUSE):m -U hfuse:w:$(HFUSE):m -U efuse:w:$(EFUSE):m

## Connection test (only reads the signature)
test:
	$(AVRDUDE)

## Delete the generated files
clean:
	rm -f *.hex *.obj *.cof *.bin

## Show this help
help:
	@awk '/^## /{desc=substr($$0,4); next} \
	     /^[a-zA-Z_-]+:/{if(desc!=""){split($$0,t,":"); printf "  make %-17s %s\n", t[1], desc}; desc=""}' \
	     $(firstword $(MAKEFILE_LIST))
