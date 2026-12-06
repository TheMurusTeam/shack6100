/* X6100Kit: the text and quality arrays of nb_bulletin_t are too long to be
 * imported into Swift (as tuples); reached through these. */
#include "bulletin.h"
#include "x6100kit_access.h"

char *nb_text_ptr(nb_bulletin_t *b) { return b->text; }
uint8_t *nb_q_ptr(nb_bulletin_t *b) { return b->q; }
