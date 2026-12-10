#include <stdbool.h>
#include <stdint.h>

enum Color {
    RED = 0,
    GREEN = 1,
    BLUE = 2,
};

struct Basic {
    unsigned int a : 3;
    int b : 1;
    int c : 4;
    _Bool flag : 1;
    enum Color color : 2;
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

struct BitIntField {
    unsigned _BitInt(20) x : 12;
    signed _BitInt(20) y : 12;
};

// translate
// target = x86_64-linux
//
// pub const struct_Basic = extern struct {
//     _bitfield_0: bitpack struct(u16) {
//         a: u3,
//         b: i1,
//         c: i4,
//         flag: bool,
//         color: u2,
//         _pad_0: u5 = 0,
//     } align(4),
//     pub inline fn get_a(_self: anytype) c_uint {
//         return @as(c_uint, _self._bitfield_0.a);
//     }
//     pub inline fn set_a(_self: anytype, _val: c_uint) void {
//         _self._bitfield_0.a = @truncate(_val);
//     }
//     pub inline fn get_b(_self: anytype) c_int {
//         return @as(c_int, _self._bitfield_0.b);
//     }
//     pub inline fn set_b(_self: anytype, _val: c_int) void {
//         _self._bitfield_0.b = @truncate(_val);
//     }
//     pub inline fn get_c(_self: anytype) c_int {
//         return @as(c_int, _self._bitfield_0.c);
//     }
//     pub inline fn set_c(_self: anytype, _val: c_int) void {
//         _self._bitfield_0.c = @truncate(_val);
//     }
//     pub inline fn get_flag(_self: anytype) bool {
//         return _self._bitfield_0.flag;
//     }
//     pub inline fn set_flag(_self: anytype, _val: bool) void {
//         _self._bitfield_0.flag = _val;
//     }
//     pub inline fn get_color(_self: anytype) c_uint {
//         return @as(c_uint, _self._bitfield_0.color);
//     }
//     pub inline fn set_color(_self: anytype, _val: c_uint) void {
//         _self._bitfield_0.color = @truncate(_val);
//     }
// };
//
// pub const struct_ZeroWidthGap = extern struct {
//     a: c_char,
//     _pad_0: [3]u8,
//     b: c_char,
// };
//
// pub const struct_TrailingUnnamed = extern struct {
//     a: u8,
//     _pad_0: [3]u8,
// };
//
// pub const struct_BitIntField = extern struct {
//     _bitfield_0: bitpack struct(u32) {
//         x: u12,
//         y: i12,
//         _pad_0: u8 = 0,
//     },
//     pub inline fn get_x(_self: anytype) u20 {
//         return @as(u20, _self._bitfield_0.x);
//     }
//     pub inline fn set_x(_self: anytype, _val: u20) void {
//         _self._bitfield_0.x = @truncate(_val);
//     }
//     pub inline fn get_y(_self: anytype) i20 {
//         return @as(i20, _self._bitfield_0.y);
//     }
//     pub inline fn set_y(_self: anytype, _val: i20) void {
//         _self._bitfield_0.y = @truncate(_val);
//     }
// };
