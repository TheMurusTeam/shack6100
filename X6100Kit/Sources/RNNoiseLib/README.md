# RNNoiseLib

RNNoise (Jean-Marc Valin, Xiph.Org; BSD 3-clause, see COPYING): recurrent
neural network noise suppression for speech, 48 kHz.

- Source: https://github.com/xiph/rnnoise, commit 70f1d256 (2025-02-22).
- Files: the library sources of `src/` (denoise, rnn, nnet, pitch, LPC,
  kiss_fft) and `include/rnnoise.h`, unchanged; `rnnoise_data.c` keeps only
  `init_rnnoise` (its weight arrays are left out).
- Built with `USE_WEIGHTS_FILE`: the model is read at run time with
  `rnnoise_model_from_buffer` from `Shared/Resources/rnnoise_weights.bin`.
- `rnnoise_weights.bin`: the weights of model
  `rnnoise_data-0a8755f8e2d834eff6a54714ecc7d75f9932e845df35f8b59bc52a7cfe6e8b37`
  (media.xiph.org, checksum verified), turned into RNNoise's binary blob format
  (the layout of `src/write_weights.c`) without the debug float copies, by
  `Tools/rnnoise_make_blob.py`.

Used by the RNNoiseDenoiser target (the iPad's AINR); the Mac uses WDSP's NNR.
