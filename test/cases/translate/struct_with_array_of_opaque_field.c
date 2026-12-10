struct inner {
    _Atomic int x;
};

struct outer {
    struct inner items[4];
};

struct outer_2d {
    struct inner mat[2][4];
};

extern struct inner ext_arr[];
extern struct inner ext_fixed[4];
extern struct inner ext_2d[][4];

// translate
//
// warning: struct demoted to opaque type - unable to translate type of field x
// pub const struct_inner = opaque {};
//
// warning: struct demoted to opaque type - has opaque field
// pub const struct_outer = opaque {};
//
// warning: struct demoted to opaque type - has opaque field
// pub const struct_outer_2d = opaque {};
// pub const ext_arr: ?*struct_inner = @extern(*struct_inner, .{
//     .name = "ext_arr",
// });
// pub const ext_fixed = @compileError("extern array variable has opaque element type");
//
// pub const ext_2d = @compileError("extern array variable has opaque element type");
