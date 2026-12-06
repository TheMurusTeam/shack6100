/* CTYData.h - AD1C's cty.dat (country-files.com, MIT), the DXCC prefix
 * list: a NUL-terminated text, read by X6100Kit's DXCC. */
#ifndef CTYDATA_h
#define CTYDATA_h
extern const unsigned char x6100_cty_dat[];
extern const unsigned int x6100_cty_dat_size;
/* The text (NUL-terminated). */
const char *x6100_cty_text(void);
#endif
