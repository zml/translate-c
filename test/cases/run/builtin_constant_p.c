#include <stddef.h>
#include <stdlib.h>

static int side_effects = 0;

static int bump(void) {
    side_effects += 1;
    return 42;
}

static int return_const_val(int x) {
    return __builtin_constant_p(123) + __builtin_constant_p(x);
}

static int check_const(int x) {
    _Static_assert(!!__builtin_constant_p(2), "literal must be constant");
    _Static_assert(!!__builtin_constant_p(1 + 3), "constant expr must be constant");
    _Static_assert(!!__builtin_constant_p("hello"), "string literal must be constant");
    if (!__builtin_constant_p(2)) abort();
    if (!__builtin_constant_p(1 + 3)) abort();
    if (!__builtin_constant_p("hello")) abort();
    if (!__builtin_constant_p(_Generic(0, int: "hi"))) abort();
    if (!__builtin_constant_p(NULL)) abort();
    if (__builtin_constant_p(&side_effects)) abort();
    if (__builtin_constant_p(x)) abort();
    if (__builtin_constant_p(bump())) abort();

    (void)__builtin_constant_p(bump());
    int c1 = __builtin_constant_p(7) + 10;
    int c0 = __builtin_constant_p(x) + 10;
    if (c1 != 11 || c0 != 10) abort();
    if (return_const_val(x) != 1) abort();
    return side_effects;
}

int main(void) {
    volatile int v = 7;
    if (check_const(v) != 0) abort();
    return 0;
}

// run
