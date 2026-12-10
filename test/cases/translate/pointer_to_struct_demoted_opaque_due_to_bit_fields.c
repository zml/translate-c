struct Foo {
    unsigned int: 1;
};
struct Bar {
    struct Foo *foo;
};

// translate
//
// pub const struct_Foo = extern struct {
//
// pub const struct_Bar = extern struct {
//     foo: [*c]struct_Foo,
// };
