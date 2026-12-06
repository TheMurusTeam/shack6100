#pragma once
#include "wefax_decoder.h"

/* Declared by the firmware's dialog_wefax.c, not in decoder.h. */
uint32_t wefax_decoder_auto_start_generation(const wefax_decoder_t *decoder);
bool wefax_decoder_auto_fax_confirmed(const wefax_decoder_t *decoder);
