struct my_struct {
    _Atomic int a;
};
void deref(struct my_struct *s) {
    *s;
}

// translate
//
// warning: cannot dereference opaque type
//
// warning: unable to translate function, demoted to extern
// pub extern fn deref(arg_s: ?*struct_my_struct) void;
