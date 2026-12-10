#include <stdbool.h>

struct WithDefaults {
    unsigned int a : 3;
    _Bool flag : 1;
    int : 0;
    unsigned char mid;
    unsigned int b : 12;
    unsigned int c : 12;
    unsigned char tail;
};

struct TrailingPadDefaults {
    unsigned char head;
    unsigned int : 17;
};

// translate
// target = x86_64-linux
// args = -fdefault-init
//
// pub const struct_WithDefaults = extern struct {
//     _bitfield_0: bitpack struct(u8) {
//         a: u3 = 0,
//         flag: bool = false,
//         _pad_0: u4 = 0,
//     } = .{},
//     mid: u8 align(4) = 0,
//     _bitfield_1: [3]u8 = __helpers.zeroes([3]u8),
//     tail: u8 = 0,
//
// pub const struct_TrailingPadDefaults = extern struct {
//     head: u8 = 0,
//     _pad_0: [3]u8 = __helpers.zeroes([3]u8),
// };
