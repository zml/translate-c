#include <stdint.h>

struct Span3 {
    unsigned int a : 12;
    unsigned int b : 12;
    unsigned char c;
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

union __attribute__((packed)) PackedUnion5 {
    uint64_t a : 40;
};

// translate
// target = x86_64-linux
//
// pub const struct_Span3 = extern struct {
//     _bitfield_0: [3]u8 align(4),
//     c: u8,
//     pub inline fn get_a(_self: anytype) c_uint {
//         return __helpers.readBitfield(c_uint, 0, 12, &_self._bitfield_0);
//     }
//     pub inline fn set_a(_self: anytype, _val: c_uint) void {
//         _ = __helpers.writeBitfield(c_uint, 0, 12, &_self._bitfield_0, _val);
//     }
//     pub inline fn get_b(_self: anytype) c_uint {
//         return __helpers.readBitfield(c_uint, 12, 12, &_self._bitfield_0);
//     }
//     pub inline fn set_b(_self: anytype, _val: c_uint) void {
//         _ = __helpers.writeBitfield(c_uint, 12, 12, &_self._bitfield_0, _val);
//     }
// };
//
// pub const struct_Span7 = extern struct {
//     _bitfield_0: [7]u8 align(8),
//     c: u8,
//
// pub const struct_Span5Middle = extern struct {
//     x: u8 align(8),
//     _bitfield_0: [5]u8,
//     y: u16,
//
// pub const union_PackedUnion5 = extern union {
//     a: [5]u8,
//     pub inline fn get_a(_self: anytype) c_ulong {
//         return __helpers.readBitfield(c_ulong, 0, 40, &_self.a);
//     }
//     pub inline fn set_a(_self: anytype, _val: c_ulong) void {
//         _ = __helpers.writeBitfield(c_ulong, 0, 40, &_self.a, _val);
//     }
// };
