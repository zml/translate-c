#include <stddef.h>
#include <stdlib.h>

struct Opaque;

static int cmp_void(const void *a, void *b) {
    if (a < b) return -1;
    if (a > b) return 1;
    return 0;
}

static int cmp_opaque(const struct Opaque *a, const struct Opaque *b) {
    if (a <= b && a >= b) return 0;
    return a < b ? -1 : 1;
}

static int fn_a(void) { return 1; }
static int fn_b(void) { return 2; }

int main(void) {
    unsigned char buf[16] = {0};
    void *p0 = &buf[0];
    void *p8 = &buf[8];
    const void *cp8 = &buf[8];

    if (!(p0 < p8)) abort();
    if (!(p0 <= p8)) abort();
    if (!(p8 > p0)) abort();
    if (!(p8 >= p0)) abort();
    if (!(p8 <= cp8)) abort();
    if (!(p8 >= cp8)) abort();
    if (p8 <= p0) abort();
    if (p0 >= p8) abort();

    if (!(p0 > NULL)) abort();
    if (!(NULL < p0)) abort();
    if (!(p0 > 0)) abort();

    if (cmp_void(p0, p8) != -1) abort();
    if (cmp_void(p8, p0) != 1) abort();
    if (cmp_void(cp8, p8) != 0) abort();

    const struct Opaque *o0 = (const struct Opaque *)p0;
    const struct Opaque *o8 = (const struct Opaque *)p8;
    if (cmp_opaque(o0, o8) != -1) abort();
    if (cmp_opaque(o8, o0) != 1) abort();
    if (cmp_opaque(o8, o8) != 0) abort();

    int (*fp_a)(void) = fn_a;
    int (*fp_b)(void) = fn_b;
    if (fp_a() == fp_b()) abort();
    if (!((fn_a < fn_b) || (fn_a > fn_b))) abort();
    if (!(fp_a <= fn_a && fp_a >= fn_a)) abort();
    if ((fp_a < fp_b) != (fn_a < fn_b)) abort();
    if (!(fp_a > NULL)) abort();

    return 0;
}

// run
