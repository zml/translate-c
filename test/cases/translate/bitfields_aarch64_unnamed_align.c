struct EmptyZero {
    int : 0;
};

struct UnnamedInt {
    unsigned int : 1;
};

// translate
// target = aarch64-linux
//
// pub const struct_EmptyZero = extern struct {
//     _pad_0: [0]u8 align(4),
// };
//
// pub const struct_UnnamedInt = extern struct {
//     _pad_0: [4]u8 align(4),
// };
