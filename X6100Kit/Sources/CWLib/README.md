# CWLib

The CW decoder of the 1KO125 firmware (TheMurusTeam/x6100_gui, branch
1ko125, `src/cw_decoder/`, commit c2759bd), LGPL 2.1 or later: a streaming
FFT finds the tone, a coherent tone tracker (NCO and PLL) follows it, a
detector with a threshold over the noise keys it, a timing classifier turns
the keying into dots, dashes and spaces at the measured speed, and the
Morse decoder into text. C++17, unchanged.

Added for X6100Kit:

- `liquid/liquid.h`: the few liquid-dsp (MIT) functions the decoder uses,
  written again after liquid-dsp's sources (window, FFT, Hann, NCO and its
  PLL, Kaiser FIR filter), header-only; sin/cos from the math library
  instead of liquid's table.
- `cwlib.cpp`, `include/CWLib.h`: a C API for Swift.

Audio at 4000 Hz; X6100Kit's CWReceiver brings the radio's 16 kHz down.
