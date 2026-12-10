int signed_offset(int *p, unsigned i) {
    return p[(int)i];
}

int unsigned_offset(int *p, long long i) {
    return p[(unsigned long long)i];
}

// translate
//
// pub export fn signed_offset(arg_p: [*c]c_int, arg_i: c_uint) c_int {
//     var p = arg_p;
//     _ = &p;
//     var i = arg_i;
//     _ = &i;
//     return p[@bitCast(@as(isize, @intCast(@as(c_int, @bitCast(i)))))];
// }
// pub export fn unsigned_offset(arg_p: [*c]c_int, arg_i: c_longlong) c_int {
//     var p = arg_p;
//     _ = &p;
//     var i = arg_i;
//     _ = &i;
//     return p[@intCast(@as(c_ulonglong, @bitCast(i)))];
// }
