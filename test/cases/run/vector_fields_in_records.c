#include <stdalign.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

typedef int32_t i32x2 __attribute__((vector_size(8), aligned(8)));
typedef int64_t i64x2 __attribute__((vector_size(16), aligned(16)));
typedef int64_t i64x4 __attribute__((vector_size(32), aligned(32)));

typedef union rte_xmm_like {
    i64x2 x;
    uint8_t u8[16];
    uint64_t u64[2];
} rte_xmm_like_t;

typedef union rte_ymm_like {
    i64x4 y;
    i64x2 x[2];
    uint64_t u64[4];
} rte_ymm_like_t;

struct packed_vec {
    i64x2 v;
} __attribute__((packed));

struct padded_vec {
    uint8_t tag;
    i64x2 v;
};

struct mixed_align_vec {
    i64x4 w;
    uint8_t a;
    i64x2 v;
};

struct non_pow2_offset_vec {
    uint8_t buf[17];
    i32x2 v;
    i64x4 w;
};

static i64x2 load_unaligned(const void *p) {
    return ((const struct packed_vec *)p)->v;
}

static void store_unaligned(void *p, i64x2 val) {
    ((struct packed_vec *)p)->v = val;
}

static const i64x2 *const_vec_ptr(const struct padded_vec *p) {
    return &p->v;
}

int main(void) {
    if (sizeof(rte_xmm_like_t) != 16) abort();
    if (alignof(rte_xmm_like_t) != 16) abort();
    if (sizeof(rte_ymm_like_t) != 32) abort();
    if (alignof(rte_ymm_like_t) != 32) abort();
    if (sizeof(struct packed_vec) != 16) abort();
    if (alignof(struct packed_vec) != 1) abort();
    if (sizeof(struct padded_vec) != 32) abort();
    if (alignof(struct padded_vec) != 16) abort();

    if (sizeof(struct mixed_align_vec) != 64) abort();
    if (alignof(struct mixed_align_vec) != 32) abort();
    if (offsetof(struct mixed_align_vec, v) != 48) abort();

    if (sizeof(struct non_pow2_offset_vec) != 64) abort();
    if (alignof(struct non_pow2_offset_vec) != 32) abort();
    if (offsetof(struct non_pow2_offset_vec, v) != 24) abort();
    if (offsetof(struct non_pow2_offset_vec, w) != 32) abort();

    rte_xmm_like_t u = { .x = (i64x2){ 0x1122334455667788LL, 0x0102030405060708LL } };
    if (u.u64[0] != 0x1122334455667788ULL) abort();
    if (u.u64[1] != 0x0102030405060708ULL) abort();

    i64x2 v = u.x;
    if (v[0] != 0x1122334455667788LL || v[1] != 0x0102030405060708LL) abort();

    i64x2 assigned = (u.x = (i64x2){ 10, 20 });
    if (assigned[0] != 10 || assigned[1] != 20) abort();
    if (u.u64[0] != 10 || u.u64[1] != 20) abort();

    i64x2 added = (u.x += (i64x2){ 5, 7 });
    if (added[0] != 15 || added[1] != 27) abort();
    if (u.u64[0] != 15 || u.u64[1] != 27) abort();

    i64x2 *ux_ptr = &u.x;
    if ((*ux_ptr)[0] != 15 || (*ux_ptr)[1] != 27) abort();

    int idx = 1;
    u.x[idx] = 99;
    if (u.u64[1] != 99) abort();

    if (offsetof(rte_ymm_like_t, x[1]) != 16) abort();
    rte_ymm_like_t ymm = { .x = { (i64x2){ 1, 2 }, (i64x2){ 3, 4 } } };
    if (ymm.u64[0] != 1 || ymm.u64[1] != 2 || ymm.u64[2] != 3 || ymm.u64[3] != 4) abort();
    i64x2 lane1 = ymm.x[1];
    if (lane1[0] != 3 || lane1[1] != 4) abort();
    ymm.x[0] = (i64x2){ 11, 22 };
    ymm.x[0] += (i64x2){ 1, 2 };
    ymm.x[1][idx] = 77;
    if (ymm.u64[0] != 12 || ymm.u64[1] != 24 || ymm.u64[3] != 77) abort();
    i64x2 *ymmx1 = &ymm.x[1];
    if ((*ymmx1)[0] != 3 || (*ymmx1)[1] != 77) abort();

    uint8_t raw[32] = {0};
    store_unaligned(&raw[1], (i64x2){ 42, 84 });
    i64x2 loaded = load_unaligned(&raw[1]);
    if (loaded[0] != 42 || loaded[1] != 84) abort();

    struct padded_vec pv = { .tag = 7, .v = (i64x2){ 100, 200 } };
    if (pv.tag != 7 || pv.v[0] != 100 || pv.v[1] != 200) abort();
    const i64x2 *cp = const_vec_ptr(&pv);
    if ((*cp)[0] != 100 || (*cp)[1] != 200) abort();

    return 0;
}

// run
