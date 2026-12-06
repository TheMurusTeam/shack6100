/*  WDSPNNR.h - what X6100Kit uses of WDSP's neural noise reduction.

    The network is WDSP NNR by Warren Pratt, NR0V (WDSP 2.11, GPLv2 or
    later): a small model trained on real HF noise and on speech sent
    through an SSB channel. It works on the spectrum of 16 kHz audio:
    512-point frames, hop 256 (62.5 frames/s), 257 bins in, 257 bins out.
    The caller does the STFT; see NeuralNoiseReducer.swift.
*/

#ifndef WDSPNNR_h
#define WDSPNNR_h

typedef struct _nnet* NNET;

/*  Reads the built-in model's geometry. Returns 0 if there is no model. */
int nnet_probe_slot (int slot, int* nbins, int* nrate, int* nfft, int* hop,
	int* lookahead, double* band_lo, double* band_hi);

NNET create_nnet_slot (int slot, int nbins, int lookahead, double floor_db,
	double frame_rate, double band_low, double band_high);
void destroy_nnet (NNET n);
int ok_nnet (NNET n);
void flush_nnet (NNET n);

/*  One frame: the spectrum in (re, im), the cleaned spectrum out. */
void run_nnet (NNET n, const double* xre, const double* xim,
	double* yre, double* yim);

/*  Lowest gain, in dB (negative): how far the noise may be lowered. */
void setFloor_nnet (NNET n, double floor_db);

#endif
