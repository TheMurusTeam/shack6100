/* CWLib.h - the 1KO125 firmware's CW decoder (src/cw_decoder), C API for
 * X6100Kit. Audio at 4000 Hz (cwlib_sample_rate), tone anywhere between the
 * high-pass and low-pass edges (the CW filter: 400 / 1200 Hz by default). */
#ifndef CWLIB_H
#define CWLIB_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct cwlib_rx cwlib_rx;

/* Decoded text (letters, a space between words, '?' for a code it does not
 * know); a signal on (1) / off (0). */
typedef void (*cwlib_text_fn)(const char *text, void *user);
typedef void (*cwlib_onoff_fn)(int on, void *user);

float cwlib_sample_rate(void);

cwlib_rx *cwlib_create(cwlib_text_fn text, cwlib_onoff_fn onoff, void *user);
void cwlib_destroy(cwlib_rx *rx);
void cwlib_process(cwlib_rx *rx, const float *samples, size_t n);

float cwlib_wpm(const cwlib_rx *rx);
/* The tone the decoder follows (Hz). */
float cwlib_tone(const cwlib_rx *rx);
/* Detection threshold, dB over the noise (the radio: 5 to 30, 8 default). */
void cwlib_set_threshold(cwlib_rx *rx, float db);
void cwlib_set_band(cwlib_rx *rx, float hpf_hz, float lpf_hz);

#ifdef __cplusplus
}
#endif
#endif
