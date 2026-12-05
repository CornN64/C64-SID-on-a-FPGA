C64 SID audio chip on a FPGA which allows to play classic SID tunes through a computers COM port. This SID VHDL implementation is based on source from http://papilio.gadgetfactory.net/index.php?n=Playground.C64SID. Adding a digital filter to emulate the analog one present on the real SID and the undocumented modes when several waveforms are selected for a SID voice which some sounds rely on. A 3rd order 16bit Delta Sigma DAC was added to the audio output to give some nice quality audio reproduction. Some minor changes was done to the noise generator as well. The implementation basically takes writes to the SID register and allows to stream SID data directly to the SID through a 115k2 baud RS232 interface. An ACTEL A3P1500 flash FPGA was used for testing of which about 25% was occupied by the logic. The non pipelined multiplers used for volume and filtering uses quite a bit of logic and makes the solution "slow"<br/>
A youtube clip can be found here of the FPGA SID playing a tune https://www.youtube.com/watch?v=a_OK4_-QRLo&t<br/>
(Sorry fo the crappy phone recording...) 

The FPGA expects a main clock of 40MHz but can be tweaked to other rates (The real SID works at 1MHz after all)<br/>
The fastest clock is for the  Delta Sigma converter to produce a clean audio up to ~20kHz<br/>
The COM port need to run as fast as possible but 115200 baud seem to run well enough for most SIDs tunes<br/>
The audio pin require a simple RC filter with 1k5 resistor and 4n7 capacitor to ground to smooth out the DS modulator noise.<br/> 
Below you can see the interface signals need to make this work.<br/>

RESET	: in  std_logic;	-- active low reset<br/>
OSC 	: in  std_logic;	-- main clock 40Mhz<br/>
Aout	: out std_logic;	-- audio out<br/>
RX	    : in  std_logic;	-- RS232 data to FPGA<br/>
TX  	: out std_logic		-- RS232 data from FPGA<br/>

A three pin UART FTDI USB to TTL 3.3V cable can be used to connect the computer to the FPGA RX & TX pins<br/>

First I used siddump.exe (https://csdb.dk/release/?id=152422) to dump a SID track to something that looks like this<br/>
```
|     0 | 0000  ... ..  00 0000 000 | 0000  ... ..  00 0000 000 | 0000  ... ..  00 0000 000 | 0000 00 Off 0 |
|     1 | 0116  ... ..  .. .... ... | 0116  ... ..  .. .... ... | 0116  ... ..  .. .... ... | .... .. ... F |
|     2 | ....  ... ..  .. .... ... | ....  ... ..  .. .... ... | ....  ... ..  .. .... ... | .... .. ... . |
|     3 | 02EA  ... ..  08 076F 0A0 | ....  ... ..  .. .... ... | ....  ... ..  .. .... ... | .... .. ... . |
|     4 | 7517  A-6 D1  81 .... 140 | ....  ... ..  .. .... ... | ....  ... ..  .. .... ... | .... .. ... . |
|     5 | 0BA1 (F-3 A9) 41 .... 800 | ....  ... ..  .. .... ... | ....  ... ..  .. .... ... | .... .. ... . |
|     6 | 057E (E-2 9C) .. .... ... | ....  ... ..  .. .... ... | ....  ... ..  .. .... ... | .... .. ... . |
|     7 | 02EA (F-1 91) .. .... 220 | ....  ... ..  .. .... ... | ....  ... ..  .. .... ... | .... .. ... . |
```

Then this file is parsed, translated to SID register writes and transmitted through UART/RS232 with a matlab script<br/>
All in all a fun project to hear the good old (and new) SID tunes.<br/>
Enjoy (^.^)

## Files

```
           FPGA design (SID_top.vhd is the top level)
matlab/    PC side scripts
```

## MATLAB scripts

Two scripts are provided, both of which stream the same `w<register><value>` protocol to the FPGA over the COM port.

### matlab/SID_play_siddump.m (the original one)

This is the script behind the example above. It opens a fixed COM port at 115200 baud, reads a siddump text file with `textscan`, and walks it line by line. For every line it emits the frequency, pulse width, ADSR and waveform-control writes for the three voices plus the filter cutoff, filter mode and resonance writes, then waits until 20 ms have passed (PAL; use 16.67 ms for NTSC) before handling the next line. Only the lines where a column is not `....` produce register writes, so the dump has to keep the timing columns it was generated with. Change the `serial('COM1',...)` and `fopen('ghouls-n-ghosts.txt')` lines to match your setup.

### matlab/SID_play_gui.m (the new one)

A GUI player that skips the siddump step and plays `.sid`/`.psid` files directly, so no C64 or player-routine dump is needed. It reads the PSID header (v1-v4), loads the tune into a 64 kB memory image, and runs the tune's own init and play routines on a small 6502 interpreter written in MATLAB. Writes to the SID registers are tracked as dirty registers and streamed to the FPGA once per frame (registers `$D400`-`$D418`, i.e. everything up to and including the filter/resonance and mode registers), so the player code drives the SID exactly as it would on real hardware.

The window lets you browse for a file, pick a song for multi-song tunes, pick the COM port (auto-detected, refresh button) and choose PAL 50 Hz or NTSC 60 Hz timing. Play runs the interpreter from a MATLAB timer, Stop sends a gate-off to all three voices and closes the port.

Limitations, same as the status line in the window says: direct-play PSID only. RSID files and players that are driven by the C64 IRQ are not supported (they have no play address to call), undocumented 6502 opcodes are not implemented, and C64 ROM and hardware emulation is limited to what the interpreter itself provides, so tunes that call into the KERNAL or read the CIA/JOY ports will not behave correctly.