/*
 *  FT8Lib.h - what X6100Kit uses of ft8_lib (Karlis Goba, MIT):
 *  FT8, FT4 and FT2 (FT4 at twice the speed) decoding and encoding.
 *  See ftx_glue.c.
 */

#ifndef FT8LIB_h
#define FT8LIB_h

#include <stdint.h>
#include "CTYData.h"

enum { FTX_FT8 = 0, FTX_FT4 = 1, FTX_FT2 = 2 };

typedef struct {
    char text[40];   /* the message, as WSJT-X shows it */
    float snr;       /* dB in 2500 Hz */
    float time_sec;  /* start of the signal from the start of the audio (s) */
    float freq_hz;   /* lowest tone (Hz) */
} ftx_decoded_t;

/* Decodes one slot: `samples` start at the start of the slot. Returns how
 * many messages went into `out`. */
int ftx_decode_slot(int protocol, int sample_rate, const float *samples, int n_samples, float f_min, float f_max,
                    int ldpc_iterations, ftx_decoded_t *out, int max_out);

/* Once a slot: forget calls not heard for `max_age` slots. */
void ftx_hashtable_age(int max_age);

/* Own call, so <...> hashes of it can be resolved. */
void ftx_hashtable_remember(const char *callsign);

/* 1 if `call` goes in standard messages as it is, 0 if it must be sent
 * as a type 4 message (or hashed): non-standard calls such as 1KO125. */
int ftx_call_is_standard(const char *call);

/* The tones of a message (0 if the text cannot be encoded). With a
 * non-standard call, "CQ CALL" and "<DX> CALL [RRR|RR73|73]" go as type 4. `tones` must
 * hold 105 values. */
int ftx_encode_tones(int protocol, const char *text, uint8_t *tones);

float ftx_symbol_period(int protocol);
float ftx_slot_time(int protocol);
int ftx_num_tones(int protocol);

#endif
