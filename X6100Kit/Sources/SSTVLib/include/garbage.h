#pragma once
#include <stdint.h>

/* The probability (0...1) that rgb (w x h RGB pixels, h >= 2) is garbage,
 * -1 without memory.  As the 1KO125 firmware: on the whole picture, and on
 * bands of 16 or 32 rows for the quality bars. */
double sstv_garbage_prob(const uint8_t *rgb, int w, int h);
