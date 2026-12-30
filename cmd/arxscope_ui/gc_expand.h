// The prototype of the one Boehm GC function the merge worker calls (mergeworker.v), as gc.h has
// it. V's generated C does not include gc.h, and a compiler that rejects implicit declarations
// (gcc 14) stops without it.
#ifndef ARXSCOPE_GC_EXPAND_H
#define ARXSCOPE_GC_EXPAND_H
#include <stddef.h>
int GC_expand_hp(size_t bytes);
#endif
