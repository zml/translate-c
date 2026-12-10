#include <stdbool.h>
#include <stddef.h>
#include <stdlib.h>

int main(void) {
    unsigned char buf[16];
    for (int i = 0; i < 16; i++) buf[i] = (unsigned char)i;

    void *p = buf;
    if (*(unsigned char *)(p + 0) != 0) abort();
    if (*(unsigned char *)(p + 3) != 3) abort();
    if (*(unsigned char *)(4u + p) != 4) abort();
    if (*(unsigned char *)(5 + p) != 5) abort();
    bool step = true;
    if (*(unsigned char *)(p + step) != 1) abort();

    void *q = p + 10;
    if (*(unsigned char *)(q - 2) != 8) abort();
    if (*(unsigned char *)(q - 3u) != 7) abort();
    if (*(unsigned char *)(q + (-4)) != 6) abort();

    const void *cp = buf;
    if (*(const unsigned char *)(cp + 12) != 12) abort();
    if (*(const unsigned char *)((cp + 12) - 5) != 7) abort();

    volatile void *vp = buf;
    if (*(volatile unsigned char *)(vp + 6) != 6) abort();

    p += 5;
    if (*(unsigned char *)p != 5) abort();
    p += -2;
    if (*(unsigned char *)p != 3) abort();
    p -= -1;
    if (*(unsigned char *)p != 4) abort();
    p -= 3;
    if (*(unsigned char *)p != 1) abort();

    p++;
    if (*(unsigned char *)p != 2) abort();
    ++p;
    if (*(unsigned char *)p != 3) abort();
    p--;
    if (*(unsigned char *)p != 2) abort();
    --p;
    if (*(unsigned char *)p != 1) abort();

    void *r = p++;
    if (*(unsigned char *)r != 1) abort();
    if (*(unsigned char *)p != 2) abort();
    r = ++p;
    if (*(unsigned char *)r != 3) abort();
    r = p--;
    if (*(unsigned char *)r != 3) abort();
    if (*(unsigned char *)p != 2) abort();
    r = --p;
    if (*(unsigned char *)r != 1) abort();

    void *null_p = NULL;
    if ((null_p + 0) != NULL) abort();

    return 0;
}

// run
