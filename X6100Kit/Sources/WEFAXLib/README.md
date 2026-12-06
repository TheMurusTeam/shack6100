# WEFAXLib

The WEFAX (radio fax, 120 LPM, IOC 576) decoder of the 1KO125 firmware
(TheMurusTeam/x6100_gui, branch 1ko125, `src/wefax/decoder.c`, commit
5e8df85), by Hany El Imam, LGPL 2.1 or later: FM demodulator (phase
discriminator, or the Denoise demodulator for selective fading), Manual RX
(CONT) and Auto RX (start tone, phasing, FAX CONFIRMED, stop tone), slant
measured on the phasing band.

Unchanged but for the header's name (`decoder.h` → `wefax_decoder.h`).
`WEFAXLib.h` declares two functions the firmware declares in its dialog.
The decoder works at 12000 Hz: X6100Kit resamples the radio's 16 kHz audio.
