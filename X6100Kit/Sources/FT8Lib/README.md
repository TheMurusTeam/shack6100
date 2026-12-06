# FT8Lib

FT8 / FT4 / FT2 decoding and encoding: ft8_lib by Kārlis Goba
(<https://github.com/kgoba/ft8_lib>, MIT, see LICENSE), commit 9fec6ca.

- `ft8/`, `fft/`: unchanged.
- `common/monitor.c/.h`: one change, marked "X6100Kit": the monitor can take
  a symbol period and slot length, for FT2 (FT4 with a 24 ms symbol and a
  3.75 s slot, as the 1KO125 firmware decodes it).
- `ftx_glue.c`, `include/FT8Lib.h`: what X6100Kit calls (a slot in, the
  messages out; text in, the tones out), with a WSJT-X-like SNR.

`cty_dat.c` (`include/CTYData.h`): cty.dat by Jim Reisert AD1C
(country-files.com, MIT), version VER20240202 as in the firmware: the DXCC
prefix list behind the country and flag of the FT8 messages. To update it,
regenerate the byte array from a newer cty.dat.
