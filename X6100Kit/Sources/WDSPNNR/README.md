# WDSPNNR

Neural noise reduction for SSB, from WDSP 2.11 by Warren Pratt, NR0V
(<https://github.com/TAPR/OpenHPSDR-wdsp>). It is licensed GPLv2 or later; the app is GPLv3.

- `nnet.c`, `nnio.c`, `nnet.h`, `nnio.h`, `nnet_profile.h`: unchanged from WDSP 2.11.
- `nnr_model_premium.c`: WDSP's `nnr_model_1.c` (the "Premium" voice
  model), symbols renamed to slot 0. The data is unchanged.
- `comm.h`: a stand-in for WDSP's Windows `comm.h` (allocation, logging).
- `include/WDSPNNR.h`: the functions X6100Kit calls.

WDSP's `nnr.c` (resampling and FFTW STFT) is not used: X6100Kit's
`NeuralNoiseReducer` does the same STFT (512/256, square-root Hann) in Swift.

To update the network, copy the new files from WDSP's `Source` folder and
redo the rename in the model file.
