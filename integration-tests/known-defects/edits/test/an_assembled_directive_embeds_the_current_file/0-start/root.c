#include "root.strat.h"

#define TEXT(x) #x
#define LABEL(prefix) TEXT(prefix) "embedded"
#define DIRECTIVE(name, operand) "." #name " \"" operand "\"\n"

__asm__(".data\n.globl " LABEL(__USER_LABEL_PREFIX__) "\n" LABEL(__USER_LABEL_PREFIX__) ":\n"
        DIRECTIVE(incbin, "number.txt") ".text\n");

extern const uint8_t embedded[];

int32_t one(void) { return embedded[0] - '0'; }
