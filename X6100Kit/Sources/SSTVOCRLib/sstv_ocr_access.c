/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * Shack 6100: the fields of sstv_ocr_result_t for Swift (its arrays of
 * unnamed structs are not imported).
 */
#include "sstv_ocr_access.h"

const char *sstv_ocr_res_line_text(const sstv_ocr_result_t *r, int i) { return r->line[i].text; }

void sstv_ocr_res_line_box(const sstv_ocr_result_t *r, int i, int *box)
{
    for (int k = 0; k < 4; ++k) box[k] = r->line[i].box[k];
}

const char *sstv_ocr_res_sugg(const sstv_ocr_result_t *r, int i) { return r->sugg[i]; }

const char *sstv_ocr_res_found(const sstv_ocr_result_t *r, int i, int *role, float *conf, int *variant)
{
    *role = r->found[i].role;
    *conf = r->found[i].conf;
    *variant = r->found[i].variant;
    return r->found[i].call;
}
