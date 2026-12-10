#include <stdlib.h>

static long long ulong_to_llong(unsigned long x) {
    return (long long)x;
}

static unsigned long llong_to_ulong(long long x) {
    return (unsigned long)x;
}

static long uint_to_long(unsigned int x) {
    return (long)x;
}

static unsigned int long_to_uint(long x) {
    return (unsigned int)x;
}

int main(void) {
    unsigned long ul = ~0UL;
    if (sizeof(unsigned long) == sizeof(long long)) {
        if (ulong_to_llong(ul) != -1LL) abort();
        if (llong_to_ulong(-1LL) != ul) abort();
    } else if (sizeof(unsigned long) == 4) {
        if (ulong_to_llong(ul) != 0xffffffffLL) abort();
    }

    unsigned int ui = ~0U;
    if (sizeof(unsigned int) == sizeof(long)) {
        if (uint_to_long(ui) != -1L) abort();
    } else if (sizeof(unsigned int) == 4) {
        if (uint_to_long(ui) != 0xffffffffL) abort();
    }
    if (long_to_uint(-1L) != ui) abort();
    return 0;
}

// run
