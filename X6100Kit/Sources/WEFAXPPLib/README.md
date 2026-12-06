# WEFAXPPLib

The WEFAX post-processing network of the 1KO125 firmware
(TheMurusTeam/x6100_gui, branch 1ko125, `src/wefax/wefax_pp.c` and
`wefax_pp.h`, commit c2759bd), by Hany El Imam, LGPL 2.1 or later: a small
U-Net in plain C (NEON inner loop on ARM, Apple Silicon included), run in
overlapping tiles. It cleans a saved fax ("Post Proc."). Unchanged.

The model is the firmware's `rootfs/usr/share/x6100/wefax_pp.bin` (v11,
base 16), in the app's resources (Shared/Resources); it is trained by
`tests/wefax/ml` of the firmware repository.
