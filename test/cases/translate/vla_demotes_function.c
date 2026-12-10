int uses_vla(int n) {
    int arr[n];
    arr[0] = n;
    return arr[0];
}

int bad_local_init(void) {
    void *p = __builtin_alloca_with_align(4, 8);
    return p != 0;
}

int bad_self_ref_init(void) {
    int x = x + (__builtin_alloca_with_align(4, 8) != 0);
    return x;
}

// translate
//
// warning: VLA unsupported 'int [<expr>]'
//
// warning: unable to translate function, demoted to extern
// pub extern fn uses_vla(arg_n: c_int) c_int;
//
// warning: TODO implement function '__builtin_alloca_with_align' in std.zig.c_builtins
//
// warning: unable to translate function, demoted to extern
// pub extern fn bad_local_init() c_int;
//
// warning: unable to translate function, demoted to extern
// pub extern fn bad_self_ref_init() c_int;
