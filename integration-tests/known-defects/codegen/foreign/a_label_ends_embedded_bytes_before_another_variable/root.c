#include "root.strat.h"

#ifdef __APPLE__
#define SECTION ".section __TEXT,__const\n"
#define NAME(name) "_" name
#else
#define SECTION ".section .rodata.embedded,\"a\",@progbits\n"
#define NAME(name) name
#endif

__asm__(SECTION ".p2align 3\n" NAME("embedded") ": .byte 1,2,3,4,5\n" NAME("embedded_end") ":\n.p2align 3\n"
        NAME("following") ": .quad 6\n.text\n");

extern const unsigned char embedded[], embedded_end[];

int32_t measure_embedded(void) {
  int32_t length = 0;
  for (const unsigned char *byte = embedded; byte != embedded_end && length < 100; byte++) length++;
  return length;
}
