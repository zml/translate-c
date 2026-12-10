#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdalign.h>

#define CH_MACRO 'A'

enum Mode {
    MODE_A = 0,
    MODE_B = 1,
    MODE_C = 2,
    MODE_D = 3,
};

struct Basic {
    unsigned int a : 3;
    int b : 1;
    int c : 3;
    _Bool flag : 1;
    enum Mode mode : 2;
};

struct Span3 {
    unsigned int a : 12;
    int b : 12;
    unsigned char c;
};

struct Span3Bool {
    unsigned int a : 12;
    unsigned int b : 11;
    _Bool flag : 1;
    unsigned char c;
};

struct InlineEnumBf {
    enum {
        INLINE_A = 1,
        INLINE_B = 2,
    } kind : 3;
};

typedef int AlignedInt16 __attribute__((aligned(16)));

struct AlignedTypedefBf {
    unsigned int a : 3;
    AlignedInt16 x;
};

struct NarrowFullSigned {
    int8_t x : 8;
};

struct Span7 {
    uint64_t a : 36;
    uint64_t b : 20;
    uint8_t c;
};

struct Span5Middle {
    uint8_t x;
    uint64_t a : 40;
    uint16_t y;
};

struct ZeroWidthGap {
    char a;
    int : 0;
    char b;
};

struct TrailingUnnamed {
    unsigned char a;
    unsigned int : 17;
};

#pragma pack(push, 1)
struct PragmaPacked {
    uint8_t tag;
    unsigned int a : 12;
    unsigned int b : 12;
    uint16_t tail;
};
#pragma pack(pop)

struct OverAligned {
    unsigned int a : 4;
    unsigned int b : 4;
} __attribute__((aligned(16)));

union BitUnion {
    unsigned int a : 3;
    int b : 5;
    uint32_t raw;
};

union __attribute__((packed)) PackedUnion5 {
    uint64_t a : 40;
    uint8_t bytes[5];
};

/* DPDK rte_ipv4_hdr-style nested anonymous struct inside anonymous union */
struct Ipv4Like {
    union {
        uint8_t version_ihl;
        struct {
            uint8_t ihl : 4;
            uint8_t version : 4;
        };
    };
    uint8_t tos;
    uint16_t total_len;
};

/* DPDK rte_lpm_tbl_entry-style 32-bit bitfields */
struct LpmEntryLike {
    uint32_t next_hop : 24;
    uint32_t valid : 1;
    uint32_t valid_group : 1;
    uint32_t depth : 6;
};

/* Synthetic field/accessor name collision stress test */
struct Collision {
    int _bitfield_0;
    int _pad_0;
    int get_a;
    int set_a;
    unsigned int a : 4;
    unsigned int b : 4;
};

/* Global comptime initializers for both bitpack and byte-array structs */
static const struct Basic g_basic = { .a = 10, .b = 1, .c = 4, .flag = true, .mode = MODE_C };
static const struct Span3 g_span3 = { .a = 0xABC, .b = -123, .c = 0x5A };
static const union PackedUnion5 g_union5 = { .a = 0x123456789AULL };
static const struct Ipv4Like g_ipv4 = { .ihl = 5, .version = 4, .tos = 1, .total_len = 60 };

static int eval_count = 0;

static struct Basic *get_basic_once(struct Basic *p) {
    eval_count++;
    return p;
}

static struct Span3 *get_span3_once(struct Span3 *p) {
    eval_count++;
    return p;
}

static struct Basic make_basic_rval(unsigned int a, int c) {
    struct Basic s = { .a = a, .b = -1, .c = c, .flag = true, .mode = MODE_D };
    return s;
}

static struct Span3 make_span3_rval(unsigned int a, int b) {
    struct Span3 s = { .a = a, .b = b, .c = 0x77 };
    return s;
}

static int sum_by_value(struct Basic s, struct Span3 s3) {
    return (int)s.a + s.b + s.c + (int)s3.a + s3.b + (int)s3.c;
}

int main(void) {
    /* Layout assertions */
    if (sizeof(struct Basic) != 4 || alignof(struct Basic) != 4) abort();
    if (sizeof(struct Span3) != 4 || alignof(struct Span3) != 4 || offsetof(struct Span3, c) != 3) abort();
    if (sizeof(struct Span7) != 8 || alignof(struct Span7) != 8 || offsetof(struct Span7, c) != 7) abort();
    if (sizeof(struct Span5Middle) != 8 || alignof(struct Span5Middle) != 8 || offsetof(struct Span5Middle, y) != 6) abort();
    if (sizeof(struct ZeroWidthGap) != 5 || offsetof(struct ZeroWidthGap, b) != 4) abort();
    if (sizeof(struct TrailingUnnamed) != 4) abort();
    if (sizeof(struct PragmaPacked) != 6 || alignof(struct PragmaPacked) != 1 || offsetof(struct PragmaPacked, tail) != 4) abort();
    if (sizeof(struct OverAligned) != 16 || alignof(struct OverAligned) != 16) abort();
    if (sizeof(union BitUnion) != 4 || alignof(union BitUnion) != 4) abort();
    if (sizeof(union PackedUnion5) != 5 || alignof(union PackedUnion5) != 1) abort();
    if (sizeof(struct Ipv4Like) != 4 || offsetof(struct Ipv4Like, total_len) != 2) abort();
    if (sizeof(struct LpmEntryLike) != 4 || alignof(struct LpmEntryLike) != 4) abort();

    /* Global comptime initializers */
    if (g_basic.a != 2 || g_basic.b != -1 || g_basic.c != -4 || !g_basic.flag || g_basic.mode != MODE_C) abort();
    if (g_span3.a != 0xABC || g_span3.b != -123 || g_span3.c != 0x5A) abort();
    /* Assign >32-bit bitfields to uint64_t before comparison to avoid upstream Aro promoteBitfield bug */
    {
        uint64_t u5_val = g_union5.a;
        if (u5_val != 0x123456789AULL) abort();
    }
    if (g_ipv4.ihl != 5 || g_ipv4.version != 4 || g_ipv4.tos != 1 || g_ipv4.total_len != 60) abort();

    /* Basic read/write, truncation, sign extension, assignment expression result */
    struct Basic s = { 0 };
    if (s.a != 0 || s.b != 0 || s.c != 0 || s.flag != false || s.mode != MODE_A) abort();

    unsigned int r_u = (s.a = 10);
    if (r_u != 2 || s.a != 2) abort();

    int r_s1 = (s.b = 1);
    if (r_s1 != -1 || s.b != -1) abort();
    if ((s.b = 2) != 0 || s.b != 0) abort();

    int r_s3 = (s.c = 4);
    if (r_s3 != -4 || s.c != -4) abort();
    if ((s.c = 3) != 3 || s.c != 3) abort();

    /* Narrow signed inc/dec wraparound without panic + pre/post return values */
    int post_c = s.c++;
    if (post_c != 3 || s.c != -4) abort();
    int pre_c = --s.c;
    if (pre_c != 3 || s.c != 3) abort();

    /* Unsigned inc/dec wraparound */
    s.a = 7;
    if (s.a++ != 7 || s.a != 0) abort();
    if (--s.a != 7 || s.a != 7) abort();

    /* _Bool bitfield inc/dec */
    s.flag = false;
    if (s.flag++ != false || s.flag != true) abort();
    if (s.flag++ != true || s.flag != true) abort();
    if (--s.flag != false || s.flag != false) abort();
    if (--s.flag != true || s.flag != true) abort();

    /* Compound assignment single-eval check on bitpack struct */
    eval_count = 0;
    s.a = 5;
    unsigned int r_comp = (get_basic_once(&s)->a += 6);
    if (eval_count != 1 || r_comp != 3 || s.a != 3) abort();

    eval_count = 0;
    s.c = 2;
    int r_comp_s = (get_basic_once(&s)->c += 3);
    if (eval_count != 1 || r_comp_s != -3 || s.c != -3) abort();

    /* Non-ABI [3]u8 byte-array bitfields: read, write, assign result, compound assign, inc/dec */
    struct Span3 s3 = { .a = 0x123, .b = -456, .c = 0xEE };
    if (s3.a != 0x123 || s3.b != -456 || s3.c != 0xEE) abort();

    unsigned int r3 = (s3.a = 0x1FFF);
    if (r3 != 0xFFF || s3.a != 0xFFF || s3.b != -456 || s3.c != 0xEE) abort();

    eval_count = 0;
    unsigned int r3_comp = (get_span3_once(&s3)->a += 2);
    if (eval_count != 1 || r3_comp != 1 || s3.a != 1 || s3.c != 0xEE) abort();

    eval_count = 0;
    s3.b = 2047;
    int post_b = get_span3_once(&s3)->b++;
    if (eval_count != 1 || post_b != 2047 || s3.b != -2048 || s3.c != 0xEE) abort();

    eval_count = 0;
    int pre_b = --get_span3_once(&s3)->b;
    if (eval_count != 1 || pre_b != 2047 || s3.b != 2047) abort();

    /* Non-ABI [7]u8 and [5]u8 structs */
    struct Span7 s7 = { .a = 0xABCDEF123ULL, .b = 0x54321, .c = 0x99 };
    {
        uint64_t s7_a = s7.a;
        if (s7_a != 0xABCDEF123ULL || s7.b != 0x54321 || s7.c != 0x99) abort();
        s7.b = 0xFFFFF;
        s7_a = s7.a;
        if (s7_a != 0xABCDEF123ULL || s7.b != 0xFFFFF || s7.c != 0x99) abort();
    }

    struct Span5Middle s5 = { .x = 0x11, .a = 0xFEDCBA9876ULL, .y = 0x2233 };
    {
        uint64_t s5_a = s5.a;
        if (s5.x != 0x11 || s5_a != 0xFEDCBA9876ULL || s5.y != 0x2233) abort();
    }

    /* Pragma pack(1) */
    struct PragmaPacked pp = { .tag = 0xAA, .a = 0x555, .b = 0xAAA, .tail = 0xBEEF };
    if (pp.tag != 0xAA || pp.a != 0x555 || pp.b != 0xAAA || pp.tail != 0xBEEF) abort();

    /* Unions with bitfields (normal bitpack + packed 5-byte array) */
    union BitUnion bu = { .b = -5 };
    if (bu.b != -5) abort();
    bu.a = 6;
    if (bu.a != 6) abort();

    union PackedUnion5 pu5 = { .a = 0x55AA33CC11ULL };
    {
        uint64_t pu5_a = pu5.a;
        if (pu5_a != 0x55AA33CC11ULL) abort();
        pu5.a = 0xFFFFFFFFFFULL;
        pu5_a = pu5.a;
        if (pu5_a != 0xFFFFFFFFFFULL) abort();
    }

    /* DPDK-style structs */
    struct Ipv4Like ip = { .ihl = 5, .version = 4, .tos = 0x10, .total_len = 40 };
    if (ip.ihl != 5 || ip.version != 4 || ip.tos != 0x10 || ip.total_len != 40) abort();
    ip.ihl = 15;
    if (ip.ihl != 15 || ip.version != 4) abort();

    struct LpmEntryLike lpm = { .next_hop = 0x123456, .valid = 1, .valid_group = 0, .depth = 24 };
    if (lpm.next_hop != 0x123456 || lpm.valid != 1 || lpm.valid_group != 0 || lpm.depth != 24) abort();

    /* Volatile access on both bitpack and byte-array structs */
    volatile struct Basic *vp = &s;
    vp->a = 6;
    vp->c = -2;
    if (vp->a != 6 || vp->c != -2) abort();

    volatile struct Span3 *vp3 = &s3;
    vp3->a = 0x789;
    vp3->b = -100;
    if (vp3->a != 0x789 || vp3->b != -100 || vp3->c != 0xEE) abort();

    /* Rvalue struct reads & compound literals */
    if (make_basic_rval(5, -2).a != 5) abort();
    if (make_basic_rval(5, -2).c != -2) abort();
    if (make_span3_rval(0x321, -77).a != 0x321) abort();
    if (make_span3_rval(0x321, -77).b != -77) abort();
    if (((struct Span3){ .a = 7, .b = -3, .c = 1 }).b != -3) abort();

    /* Pass by value */
    struct Basic bv = { .a = 3, .b = -1, .c = 2, .flag = true, .mode = MODE_B };
    struct Span3 s3v = { .a = 100, .b = -20, .c = 10 };
    if (sum_by_value(bv, s3v) != (3 - 1 + 2 + 100 - 20 + 10)) abort();

    /* Name collision stress test */
    struct Collision col = { ._bitfield_0 = 11, ._pad_0 = 22, .get_a = 33, .set_a = 44, .a = 9, .b = 6 };
    if (col._bitfield_0 != 11 || col._pad_0 != 22 || col.get_a != 33 || col.set_a != 44 || col.a != 9 || col.b != 6) abort();

    /* Inline enum bitfield */
    struct InlineEnumBf ie = { .kind = INLINE_B };
    if (ie.kind != INLINE_B) abort();
    ie.kind = INLINE_A;
    if (ie.kind != INLINE_A) abort();

    /* Over-aligned typedef field inside bitfield struct */
    if (alignof(struct AlignedTypedefBf) != 16) abort();
    if (offsetof(struct AlignedTypedefBf, x) != 16) abort();
    if (sizeof(struct AlignedTypedefBf) != 32) abort();
    struct AlignedTypedefBf at = { .a = 5, .x = 99 };
    if (at.a != 5 || at.x != 99) abort();

    /* _Bool bitfield unused & pre-inc on both bitpack and byte-array structs */
    s.flag = false;
    s.flag++;
    if (!s.flag) abort();
    s.flag = false;
    ++s.flag;
    if (!s.flag) abort();
    s.flag = false;
    if (!(++s.flag)) abort();
    s.flag = false;
    bool pre_flag = ++s.flag;
    if (!pre_flag || !s.flag) abort();
    s.flag = false;
    s.flag += 1;
    if (!s.flag) abort();

    struct Span3Bool s3b = { .a = 0x123, .b = 0x456, .flag = false, .c = 0x77 };
    s3b.flag++;
    if (!s3b.flag) abort();
    s3b.flag = false;
    ++s3b.flag;
    if (!s3b.flag) abort();
    s3b.flag = false;
    if (!(++s3b.flag) || s3b.a != 0x123 || s3b.b != 0x456 || s3b.c != 0x77) abort();

    /* Unused statement forms of compound assign and inc/dec */
    s.a = 1;
    s.a += 3;
    s.a++;
    s.c = 2;
    --s.c;
    if (s.a != 5 || s.c != 1) abort();

    s3.a = 10;
    s3.a += 5;
    s3.b = -2;
    s3.b++;
    if (s3.a != 15 || s3.b != -1) abort();

    /* Char-literal macro assignment, chained assign, and truncated zero-condition */
    s3.a = CH_MACRO;
    if (s3.a != 'A') abort();
    s.a = s.b = 3;
    if (s.b != -1 || s.a != 7) abort();
    s3.a = s3.b = -1;
    if (s3.b != -1 || s3.a != 0xFFF) abort();
    if (s.a = 8) abort();
    if (s.a != 0) abort();

    /* GNU union cast on bitfield union */
    union BitUnion cast_bu = (union BitUnion)5u;
    if (cast_bu.a != 5) abort();

    /* Runtime-valued compound literal read */
    unsigned int runtime_x = 0x246;
    if (((struct Span3){ .a = runtime_x, .b = -3, .c = 1 }).a != 0x246) abort();

    /* Volatile compound assign and inc/dec */
    vp->a = 2;
    vp->a += 3;
    vp->a++;
    if (vp->a != 6) abort();
    vp3->a = 100;
    vp3->a += 23;
    vp3->b = -5;
    vp3->b++;
    if (vp3->a != 123 || vp3->b != -4) abort();

    /* Full-width narrow signed bitfield wrap on increment */
    struct NarrowFullSigned nfs = { .x = 127 };
    nfs.x++;
    if (nfs.x != -128) abort();

    return 0;
}

// run
