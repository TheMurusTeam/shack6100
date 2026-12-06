/*  comm.h - X6100Kit stand-in for WDSP's comm.h.

    nnet.c and nnio.c come unchanged from WDSP 2.11; this header gives them
    the few things they take from WDSP's Windows build: malloc0 (zeroed,
    aligned), _aligned_free, dprintf (silenced here), PORT and __declspec.

    Copyright (C) 2026 TheMurusTeam. GPLv2 or later, like WDSP.
*/

#ifndef _x6100kit_comm_h
#define _x6100kit_comm_h

#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <math.h>

#define __declspec(x)
#ifndef PORT
#define PORT
#endif

#ifndef PI
#define PI 3.1415926535897932
#endif
#ifndef TWOPI
#define TWOPI 6.2831853071795864
#endif

static inline void* malloc0 (size_t size)
{
	void* p = NULL;
	if (posix_memalign (&p, 16, size ? size : 16) != 0) return NULL;
	memset (p, 0, size);
	return p;
}

#define _aligned_free(p) free (p)

/*  WDSP logs to the debugger; the app has nowhere useful to send it. */
#undef dprintf
#define dprintf(...) ((void)0)

#endif
