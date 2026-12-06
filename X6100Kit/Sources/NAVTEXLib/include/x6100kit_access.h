/* X6100Kit: access to the long arrays of nb_bulletin_t from Swift. */
#ifndef X6100KIT_NAVTEX_ACCESS_H
#define X6100KIT_NAVTEX_ACCESS_H
#include <stdint.h>
#include "bulletin.h"
char *nb_text_ptr(nb_bulletin_t *b);
uint8_t *nb_q_ptr(nb_bulletin_t *b);
#endif
