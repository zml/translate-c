#include <stdint.h>

struct Ipv4Head {
    uint8_t version : 4;
    uint8_t ihl : 4;
};

struct MultiByte {
    unsigned int a : 12;
    int b : 12;
};

union BitUnion {
    unsigned int a : 3;
};

struct Span3 {
    unsigned int a : 12;
    int b : 12;
    unsigned char c;
};

struct Span3 g_span3 = { .a = 0xabc, .b = -5, .c = 0x77 };

int read_span3_b(const struct Span3 *s) {
    return s->b;
}

// translate
// target = s390x-linux
//
// pub const struct_Ipv4Head = extern struct {
//     _bitfield_0: bitpack struct(u8) {
//         ihl: u4,
//         version: u4,
//     },
//
// pub const struct_MultiByte = extern struct {
//     _bitfield_0: bitpack struct(u32) {
//         _pad_0: u8 = 0,
//         b: i12,
//         a: u12,
//     },
//
// pub const union_BitUnion = extern union {
//     a: bitpack struct(u32) {
//         _pad_0: u29 = 0,
//         value: u3,
//     },
//
// pub const struct_Span3 = extern struct {
//     _bitfield_0: [3]u8 align(4),
//     c: u8,
//
// pub export var g_span3: struct_Span3 = struct_Span3{
//     ._bitfield_0 = __helpers.bitfieldBytes(3, bitpack struct(u24) {
//         b: i12,
//         a: u12,
//     }{
//         .a = @truncate(@as(c_uint, 0xabc)),
//         .b = @truncate(@as(c_int, -@as(c_int, 5))),
//     }),
//     .c = 0x77,
// };
// pub export fn read_span3_b(arg_s: [*c]const struct_Span3) c_int {
//     var s = arg_s;
//     _ = &s;
//     return __helpers.readBitfield(c_int, 12, 12, &s.*._bitfield_0);
// }
