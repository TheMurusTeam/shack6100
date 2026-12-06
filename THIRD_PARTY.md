# Third-party code and data

Shack 6100 is © 2026 murus.it (code by Hany El Imam), GPL v3 (see [LICENSE](LICENSE))
with the additional terms of [LICENSE-ADDITIONAL-TERMS.md](LICENSE-ADDITIONAL-TERMS.md);
its app icon and logo are all rights reserved, not GPL. The
code and data below come from others, or from the 1KO125 firmware, and keep
their own licenses. Each library folder has a README with its origin, the
commit it was taken from and what was changed.

## Code

| What | Where | Author | License |
|---|---|---|---|
| SSTV decoder, encoder, quality and garbage model, classic and neural denoisers | `X6100Kit/Sources/SSTVLib` | Hany El Imam, from the 1KO125 firmware (`src/sstv/`) | LGPL 2.1 or later |
| SSTV callsign reader (OCR) | `X6100Kit/Sources/SSTVOCRLib` | Hany El Imam, from the 1KO125 firmware (`src/sstv/sstv_ocr.c`) | LGPL 2.1 or later |
| WEFAX decoder | `X6100Kit/Sources/WEFAXLib` | Hany El Imam, from the 1KO125 firmware (`src/wefax/`) | LGPL 2.1 or later |
| WEFAX post-processing network | `X6100Kit/Sources/WEFAXPPLib` | Hany El Imam, from the 1KO125 firmware | LGPL 2.1 or later |
| NAVTEX decoder | `X6100Kit/Sources/NAVTEXLib` | Hany El Imam, from the 1KO125 firmware (`src/navtex/`) | LGPL 2.1 or later |
| DSC decoder | `X6100Kit/Sources/DSCLib` | Hany El Imam, from the 1KO125 firmware (`src/dsc/`) | LGPL 2.1 or later |
| CW decoder | `X6100Kit/Sources/CWLib` | from the 1KO125 firmware (`src/cw_decoder/`) | LGPL 2.1 or later |
| DSP functions of the CW decoder | `X6100Kit/Sources/CWLib/liquid` | rewritten after liquid-dsp by Joseph Gaeddert | MIT |
| RTTY decoding logic | `X6100Kit/Sources/X6100Kit/Digital/RTTY.swift` | after x6100_gui by Oleg Belousov, R1CBU | LGPL 2.1 or later |
| Waterfall palettes | `X6100Kit/Sources/ShackCore/WaterfallPalettes.swift` | from x6100_gui by Oleg Belousov, R1CBU | LGPL 2.1 or later |
| FT8 / FT4 / FT2 | `X6100Kit/Sources/FT8Lib` | ft8_lib by Kārlis Goba, YL3JG | MIT (see its `LICENSE`) |
| Neural noise reduction (NNR) | `X6100Kit/Sources/WDSPNNR` | WDSP 2.11 by Warren Pratt, NR0V | GPL 2 or later |
| RNNoise noise suppression | `X6100Kit/Sources/RNNoiseLib` | Jean-Marc Valin, Xiph.Org Foundation | BSD 3-clause (see its `COPYING`) |

## Trained networks and data

| What | Where | Source | Terms |
|---|---|---|---|
| SSTV denoiser, SSTV OCR and WEFAX post-processing networks | `Shared/Resources/sstv_dnn.bin`, `sstv_ocr.bin`, `wefax_pp.bin` | the 1KO125 firmware, Hany El Imam | LGPL 2.1 or later |
| RNNoise weights | `Shared/Resources/rnnoise_weights.bin` | RNNoise, Xiph.Org Foundation | BSD 3-clause |
| SSTV default TX pictures | `Shared/Resources/sstv_defaultpic*.png` | the 1KO125 firmware | as the firmware |
| DXCC prefixes (cty.dat) | `Shared/Resources/cty.dat`, `X6100Kit/Sources/FT8Lib/cty_dat.c` | Jim Reisert, AD1C, country-files.com | free to use and distribute, per country-files.com |
| Shortwave broadcast schedule | `Shared/Resources/broadcast.csv` | EiBi, Eike Bierwirth, eibispace.de | free to use and distribute (see `README-broadcast.md`) |
| Ship and coast station names (DSC) | `Shared/Resources/dsc_ships.bin` | TheMurusTeam/dsc_db, from Fintraffic / digitraffic.fi (CC BY 4.0), the Danish AIS system, NOAA Marine Cadastre, FCC ULS, Wikidata (CC0), ITU | GPL 3 or later for the list (see `README-dsc.md`) |
| Radio fax stations and schedules | `Shared/Resources/wefax_stations.txt` | weatherfax.com, as in the 1KO125 firmware | |
| World map | `Shared/Resources/ne_110m_land.txt` | Natural Earth | public domain |

## Online services

The apps read data from online services while they run (nothing of theirs
is in this repository): N0NBH (hamqsl.com), KC2G (prop.kc2g.com) with GIRO
data, the Australian Bureau of Meteorology Space Weather Services, NOAA
Space Weather Prediction Center, DX Cluster nodes and the Reverse Beacon
Network, PSK Reporter (through the MQTT feed by Tom Fanning, M0LTE),
VesselFinder, QRZ.COM. The full list, with thanks, is in the apps' About
window (`Shared/Resources/Credits.rtf`).

## The firmware

1KO125, firmware for the Xiegu X6100, by Hany El Imam:
https://github.com/TheMurusTeam/x6100_gui. Based on OpenX6100 / x6100_gui by
Georgy Dyuldin, R2RFE, and on the original X6100 LVGL interface by Oleg
Belousov, R1CBU, with all the contributors to x6100_gui.
