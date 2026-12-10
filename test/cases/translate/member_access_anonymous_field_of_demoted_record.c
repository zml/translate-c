struct outer {
    _Atomic int a;
    union {
        int raw;
        struct {
            int x;
            int y;
        };
    };
};

int read_x(const struct outer *o) {
    return o->x;
}

union demoted_union {
    _Atomic int a;
    int b;
    struct {
        int x;
    };
};

void sink(const void *p);

void init_demoted_struct(void) {
    sink(&(struct outer){ 0 });
}

void init_demoted_union(void) {
    sink(&(union demoted_union){ .x = 1 });
}

void default_init_demoted_union(void) {
    sink(&(union demoted_union){});
}

void consume_union(int dummy, union demoted_union u);

void cast_demoted_union(int v) {
    consume_union(0, (union demoted_union)v);
}

// translate
//
// warning: struct demoted to opaque type - unable to translate type of field a
// pub const struct_outer = opaque {};
//
// warning: member access of demoted record
//
// warning: unable to translate function, demoted to extern
// pub extern fn read_x(arg_o: ?*const struct_outer) c_int;
//
// warning: union demoted to opaque type - unable to translate type of field a
// pub const union_demoted_union = opaque {};
//
// pub extern fn sink(p: ?*const anyopaque) void;
//
// warning: cannot initialize opaque struct
//
// warning: unable to translate function, demoted to extern
// pub extern fn init_demoted_struct() void;
//
// warning: cannot initialize opaque union
//
// warning: unable to translate function, demoted to extern
// pub extern fn init_demoted_union() void;
//
// warning: cannot initialize opaque union
//
// warning: unable to translate function, demoted to extern
// pub extern fn default_init_demoted_union() void;
//
// warning: cannot cast to opaque type
//
// warning: unable to translate function, demoted to extern
// pub extern fn cast_demoted_union(arg_v: c_int) void;
