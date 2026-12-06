/* X6100Kit: a stand-in for libsndfile. The firmware's decoder reads WAV
 * files only for its test functions (sstv_detect_wav, sstv_decode_wav),
 * which the app does not use: they fail cleanly here. */
#pragma once
#include <stddef.h>
#include <stdint.h>
typedef int64_t sf_count_t;
typedef struct SNDFILE_tag SNDFILE;
typedef struct { sf_count_t frames; int samplerate, channels, format, sections, seekable; } SF_INFO;
#define SFM_READ 0x10
static inline SNDFILE *sf_open(const char *p, int m, SF_INFO *i) { (void)p; (void)m; (void)i; return NULL; }
static inline const char *sf_strerror(SNDFILE *s) { (void)s; return "WAV files not supported"; }
static inline int sf_close(SNDFILE *s) { (void)s; return 0; }
static inline sf_count_t sf_readf_float(SNDFILE *s, float *p, sf_count_t n) { (void)s; (void)p; (void)n; return 0; }
