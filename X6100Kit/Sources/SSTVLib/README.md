# SSTVLib

The SSTV receive side of the 1KO125 firmware (TheMurusTeam/x6100_gui,
branch 1ko125, `src/sstv/`, commit 6bfa82c), by Hany El Imam, LGPL 2.1 or
later: VIS detector (`vis.c`), real-time line-sync tracker (`linesync.c`),
sync grid check for restarts (`syncgrid.c`), progressive display
(`preview.c`), batch decoder for Auto and Manual RX (`decoder.c`), the
classic denoiser (`sstv_denoise.c`), the ML denoiser (`sstv_dnn.c`, commit
c2759bd; its model `sstv_dnn.bin` is in the app's resources) and the
encoder (`encoder.c`).
Unchanged, but for one thing in `encoder.c`: built with
`X6100KIT_RGB_INPUT`, it takes the picture as RGB pixels from the app
(`sstv_encode_set_source()`) instead of loading a PNG file with libpng.

`sndfile.h` stands in for libsndfile: the decoder uses it only to read WAV
files in its test functions, which the app does not call. The decoder works
at 12000 Hz: X6100Kit resamples the radio's 16 kHz audio. The orchestration
(when to capture, preview, restart and split, final decode) is the firmware
dialog's (`dialog_sstv_rx.inc`), rewritten in Swift (SSTV.swift).
