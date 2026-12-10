struct my_struct {
    _Atomic int a;
    int b;
};
void initialize(void) {
    struct my_struct S = {.a = 1, .b = 2};
}

// translate
//
// warning: struct demoted to opaque type - unable to translate type of field a
// pub const struct_my_struct = opaque {};
// pub export fn initialize() void {
//     const S = if (true) @compileError("local variable has opaque type");
//     _ = &S;
// }
