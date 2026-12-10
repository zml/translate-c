#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef int32_t i32x4 __attribute__((vector_size(16)));

struct Inner {
    uint32_t x;
    uint32_t arr[4];
    uint32_t matrix[2][2];
};

struct Outer {
    struct Inner inner;
    struct Inner items[2];
};

struct VecWrap {
    i32x4 v __attribute__((aligned(16)));
};

static void copy_arr(struct Inner *dst, const struct Inner *src) {
    memcpy(&dst->arr, src->arr, sizeof(dst->arr));
}

static void copy_nested(struct Inner *dst, const struct Outer *src) {
    memcpy(&dst->arr, src->inner.arr, sizeof(dst->arr));
}

static void copy_indexed(struct Inner *dst, const struct Outer *src) {
    memcpy(&dst->arr, src->items[1].arr, sizeof(dst->arr));
}

static uint32_t *cast_away_multidim(const struct Inner *src) {
    return (uint32_t *)src->matrix[1];
}

static uint32_t *cast_away_deref_item(const struct Outer *src) {
    return (uint32_t *)(*src->items).arr;
}

static uint32_t *cast_away_addr_arrow(const struct Outer *src) {
    return (uint32_t *)(&src->inner)->arr;
}

static uint32_t *cast_away_paren_index(const struct Outer *src) {
    return (uint32_t *)(src->items)[1].arr;
}

static const i32x4 *addr_const_vec(const struct VecWrap *w) {
    return &w->v;
}

static const void *as_const_void(const struct Inner *s) {
    return s->arr;
}

static const uint32_t *as_const_ptr(const struct Inner *s) {
    return s->arr;
}

static uint32_t *cast_away_const_arr(const struct Inner *s) {
    return (uint32_t *)s->arr;
}

static uint32_t *cast_away_const_field(const struct Inner *s) {
    return (uint32_t *)&s->x;
}

static void *cast_away_const_void(const struct Inner *s) {
    return (void *)&s->x;
}

static uint32_t *cast_away_volatile_arr(volatile struct Inner *s) {
    return (uint32_t *)s->arr;
}

int main(void) {
    const struct Outer o = {
        .inner = { .x = 42, .arr = { 1, 2, 3, 4 }, .matrix = { { 10, 11 }, { 12, 13 } } },
        .items = {
            { .x = 10, .arr = { 10, 20, 30, 40 }, .matrix = { { 1, 2 }, { 3, 4 } } },
            { .x = 99, .arr = { 5, 6, 7, 8 }, .matrix = { { 5, 6 }, { 7, 8 } } },
        },
    };
    struct Inner dst = {0};

    copy_arr(&dst, &o.inner);
    if (dst.arr[0] != 1 || dst.arr[3] != 4) abort();

    copy_nested(&dst, &o);
    if (dst.arr[1] != 2 || dst.arr[2] != 3) abort();

    copy_indexed(&dst, &o);
    if (dst.arr[0] != 5 || dst.arr[3] != 8) abort();

    if (cast_away_multidim(&o.inner)[1] != 13) abort();
    if (cast_away_deref_item(&o)[2] != 30) abort();
    if (cast_away_addr_arrow(&o)[3] != 4) abort();
    if (cast_away_paren_index(&o)[0] != 5) abort();

    const struct VecWrap vw = { .v = { 10, 20, 30, 40 } };
    const i32x4 *vp = addr_const_vec(&vw);
    if ((*vp)[2] != 30) abort();

    const uint32_t *p1 = (const uint32_t *)as_const_void(&o.inner);
    const uint32_t *p2 = as_const_ptr(&o.inner);
    if (p1[2] != 3 || p2[3] != 4) abort();

    if (cast_away_const_arr(&o.inner)[1] != 2) abort();
    if (*cast_away_const_field(&o.inner) != 42) abort();
    if (*(uint32_t *)cast_away_const_void(&o.inner) != 42) abort();

    volatile struct Inner vi = { .x = 7, .arr = { 11, 22, 33, 44 } };
    if (cast_away_volatile_arr(&vi)[2] != 33) abort();

    return 0;
}

// run
