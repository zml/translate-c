typedef char __attribute__((aligned(4))) AlignedChar;

struct OverAlignedBf {
    char x : 1;
    AlignedChar a : 3;
};

_Static_assert(sizeof(struct OverAlignedBf) == 4, "clang layout");

// translate
// target = x86_64-linux
// args = --emulate=clang
//
// pub const struct_OverAlignedBf = extern struct {
//     _bitfield_0: bitpack struct(u8) {
//         x: i1,
//         a: i3,
//         _pad_0: u4 = 0,
//     } align(4),
