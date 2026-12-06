#pragma once
#include "decoder.h"
#include "vis.h"
#include "linesync.h"
#include "syncgrid.h"
#include "preview.h"
#include "sstv_denoise.h"
#include "encoder.h"
#include "garbage.h"
#include "sstv_dnn.h"

/* X6100Kit (encoder.c built with X6100KIT_RGB_INPUT): the picture the next
 * sstv_encode_*_png_pcm() call on this thread transmits, width x height
 * RGB pixels; png_path is then ignored. */
void sstv_encode_set_source(const uint8_t *rgb, int width, int height);
