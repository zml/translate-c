int nested_label(int x) {
    if (x) {
        goto inner;
    }
    if (x > 1) {
    inner:
        return 1;
    }
    return 0;
}

int cross_segment_var(int x) {
    if (x)
        goto skip;
    int y = 42;
skip:
    y = 7;
    return y;
}

int cross_segment_return(int x) {
    if (x)
        goto skip;
    int y = 42;
skip:
    return y;
}

static void noop_cleanup(int *p) {
    (void)p;
}

int cleanup_in_goto_segment(int x) {
    if (x)
        goto done;
    int y __attribute__((cleanup(noop_cleanup))) = 1;
    (void)y;
done:
    return x;
}

// translate
//
// warning: TODO goto
//
// warning: unable to translate function, demoted to extern
// pub extern fn nested_label(arg_x: c_int) c_int;
//
// warning: TODO goto
//
// warning: unable to translate function, demoted to extern
// pub extern fn cross_segment_var(arg_x: c_int) c_int;
//
// warning: TODO goto
//
// warning: unable to translate function, demoted to extern
// pub extern fn cross_segment_return(arg_x: c_int) c_int;
//
// warning: TODO goto
//
// warning: unable to translate function, demoted to extern
// pub extern fn cleanup_in_goto_segment(arg_x: c_int) c_int;
