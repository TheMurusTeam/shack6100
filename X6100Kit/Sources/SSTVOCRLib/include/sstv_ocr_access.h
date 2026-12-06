/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * Shack 6100: the fields of sstv_ocr_result_t for Swift.
 */
#ifndef SSTV_OCR_ACCESS_H
#define SSTV_OCR_ACCESS_H

#include "sstv_ocr.h"

const char *sstv_ocr_res_line_text(const sstv_ocr_result_t *r, int i);
void        sstv_ocr_res_line_box(const sstv_ocr_result_t *r, int i, int *box);
const char *sstv_ocr_res_sugg(const sstv_ocr_result_t *r, int i);
const char *sstv_ocr_res_found(const sstv_ocr_result_t *r, int i, int *role, float *conf, int *variant);

#endif
