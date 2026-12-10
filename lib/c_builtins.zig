const std = @import("std");
const builtin = @import("builtin");

pub const c = std.c;

/// Standard C Library bug: The absolute value of the most negative integer remains negative.
pub inline fn abs(val: c_int) c_int {
    return if (val == std.math.minInt(c_int)) val else @intCast(@abs(val));
}

pub fn add_overflow(a: anytype, b: anytype, result: *@TypeOf(a, b)) bool {
    const res = @addWithOverflow(a, b);
    result.* = res[0];
    return res[1] == 1;
}

pub inline fn assume(cond: bool) void {
    if (!cond) unreachable;
}

pub inline fn bswap16(val: u16) u16 {
    return @byteSwap(val);
}

pub inline fn bswap32(val: u32) u32 {
    return @byteSwap(val);
}

pub inline fn bswap64(val: u64) u64 {
    return @byteSwap(val);
}

pub inline fn ceilf(val: f32) f32 {
    return @ceil(val);
}

pub inline fn ceil(val: f64) f64 {
    return @ceil(val);
}

/// Returns the number of leading 0-bits in `val`, starting at the most significant bit position.
/// In C if `val` is 0, the result is undefined; in Zig it is the bit width of the integer type.
pub inline fn clzs(val: c_ushort) c_int {
    return @as(c_int, @clz(val));
}

pub inline fn clz(val: c_uint) c_int {
    @setRuntimeSafety(false);
    return @as(c_int, @bitCast(@as(c_uint, @clz(val))));
}

pub inline fn clzl(val: c_ulong) c_int {
    return @as(c_int, @clz(val));
}

pub inline fn clzll(val: c_ulonglong) c_int {
    return @as(c_int, @clz(val));
}

pub inline fn constant_p(expr: anytype) c_int {
    _ = expr;
    return @intFromBool(false);
}

pub inline fn cosf(val: f32) f32 {
    return @cos(val);
}

pub inline fn cos(val: f64) f64 {
    return @cos(val);
}

/// Returns the number of trailing 0-bits in `val`, starting at the least significant bit position.
/// In C if `val` is 0, the result is undefined; in Zig it is the bit width of the integer type.
pub inline fn ctzs(val: c_ushort) c_int {
    return @as(c_int, @ctz(val));
}

pub inline fn ctz(val: c_uint) c_int {
    @setRuntimeSafety(false);
    return @as(c_int, @bitCast(@as(c_uint, @ctz(val))));
}

pub inline fn ctzl(val: c_ulong) c_int {
    return @as(c_int, @ctz(val));
}

pub inline fn ctzll(val: c_ulonglong) c_int {
    return @as(c_int, @ctz(val));
}

pub inline fn exp2f(val: f32) f32 {
    return @exp2(val);
}

pub inline fn exp2(val: f64) f64 {
    return @exp2(val);
}

pub inline fn expf(val: f32) f32 {
    return @exp(val);
}

pub inline fn exp(val: f64) f64 {
    return @exp(val);
}

/// The return value of __builtin_expect is `expr`. `val` is the expected value
/// of `expr` and is used as a hint to the compiler in C. Here it is unused.
pub inline fn expect(expr: c_long, val: c_long) c_long {
    _ = val;
    return expr;
}

pub inline fn fabsf(val: f32) f32 {
    return @abs(val);
}

pub inline fn fabs(val: f64) f64 {
    return @abs(val);
}

/// Returns one plus the index of the least significant 1-bit of `val`, or 0 if `val == 0`.
pub inline fn ffs(val: c_int) c_int {
    comptime std.debug.assert(@bitSizeOf(c_uint) < std.math.maxInt(c_int));
    if (val == 0) return 0;
    const res = @as(c_int, @ctz(@as(c_uint, @bitCast(val)))) + 1;
    std.debug.assert(res >= 1);
    return res;
}

pub inline fn ffsl(val: c_long) c_int {
    comptime std.debug.assert(@bitSizeOf(c_ulong) < std.math.maxInt(c_int));
    if (val == 0) return 0;
    const res = @as(c_int, @ctz(@as(c_ulong, @bitCast(val)))) + 1;
    std.debug.assert(res >= 1);
    return res;
}

pub inline fn ffsll(val: c_longlong) c_int {
    comptime std.debug.assert(@bitSizeOf(c_ulonglong) < std.math.maxInt(c_int));
    if (val == 0) return 0;
    const res = @as(c_int, @ctz(@as(c_ulonglong, @bitCast(val)))) + 1;
    std.debug.assert(res >= 1);
    return res;
}

pub inline fn floorf(val: f32) f32 {
    return @floor(val);
}

pub inline fn floor(val: f64) f64 {
    return @floor(val);
}

// Single argument variant is mapped to @clz
pub inline fn elementwise_clzg(x: anytype, y: anytype) @TypeOf(x, y) {
    switch (@typeInfo(@TypeOf(x, y))) {
        .int => |int| {
            const U = @Int(.unsigned, int.bits);
            const value: U = @bitCast(x);
            if (value == 0) return y;

            const result: U = @clz(value);
            return @bitCast(result);
        },
        .vector => |vector| {
            const Elem = @Int(.unsigned, @bitSizeOf(vector.child));
            const U = @Vector(vector.len, Elem);
            const value: U = @bitCast(x);
            const fallback: U = @bitCast(y);
            const zero: U = @splat(0);
            const count: U = @clz(value);
            const result: U = @select(Elem, value == zero, fallback, count);
            return @bitCast(result);
        },
        else => unreachable,
    }
}

// Single argument variant is mapped to @ctz
pub inline fn elementwise_ctzg(x: anytype, y: anytype) @TypeOf(x, y) {
    switch (@typeInfo(@TypeOf(x, y))) {
        .int => |int| {
            const U = @Int(.unsigned, int.bits);
            const value: U = @bitCast(x);
            if (value == 0) return y;

            const result: U = @ctz(value);
            return @bitCast(result);
        },
        .vector => |vector| {
            const Elem = @Int(.unsigned, @bitSizeOf(vector.child));
            const U = @Vector(vector.len, Elem);
            const value: U = @bitCast(x);
            const fallback: U = @bitCast(y);
            const zero: U = @splat(0);
            const count: U = @ctz(value);
            const result: U = @select(Elem, value == zero, fallback, count);
            return @bitCast(result);
        },
        else => unreachable,
    }
}

pub inline fn elementwise_fshl(x: anytype, y: anytype, z: anytype) @TypeOf(x, y, z) {
    switch (@typeInfo(@TypeOf(x, y, z))) {
        .int => |int| {
            const U = @Int(.unsigned, int.bits);
            const lhs: U = @bitCast(x);
            const rhs: U = @bitCast(y);
            const bits = @bitSizeOf(U);
            const shift = @as(U, @bitCast(z)) % bits;
            if (shift == 0) return x;

            const inverse_shift: U = @as(U, bits) - shift;
            const result: U = (lhs << @intCast(shift)) | (rhs >> @intCast(inverse_shift));
            return @bitCast(result);
        },
        .vector => |vector| {
            const Elem = @Int(.unsigned, @bitSizeOf(vector.child));
            const U = @Vector(vector.len, Elem);
            const lhs: U = @bitCast(x);
            const rhs: U = @bitCast(y);
            const bits: U = @splat(@bitSizeOf(vector.child));
            const zero: U = @splat(0);
            const shift = @as(U, @bitCast(z)) % bits;
            const inverse_shift = @select(Elem, shift == zero, zero, bits - shift);

            const rhs_term = @select(Elem, shift == zero, zero, rhs >> @intCast(inverse_shift));
            const result: U = (lhs << @intCast(shift)) | rhs_term;
            return @bitCast(result);
        },
        else => unreachable,
    }
}

pub inline fn elementwise_fshr(x: anytype, y: anytype, z: anytype) @TypeOf(x, y, z) {
    switch (@typeInfo(@TypeOf(x, y, z))) {
        .int => |int| {
            const U = @Int(.unsigned, int.bits);
            const lhs: U = @bitCast(x);
            const rhs: U = @bitCast(y);
            const bits = @bitSizeOf(U);
            const shift = @as(U, @bitCast(z)) % bits;
            if (shift == 0) return y;

            const inverse_shift: U = @as(U, bits) - shift;
            const result: U = (lhs << @intCast(inverse_shift)) | (rhs >> @intCast(shift));
            return @bitCast(result);
        },
        .vector => |vector| {
            const Elem = @Int(.unsigned, @bitSizeOf(vector.child));
            const U = @Vector(vector.len, Elem);
            const lhs: U = @bitCast(x);
            const rhs: U = @bitCast(y);
            const bits: U = @splat(@bitSizeOf(vector.child));
            const zero: U = @splat(0);
            const shift = @as(U, @bitCast(z)) % bits;
            const inverse_shift = @select(Elem, shift == zero, zero, bits - shift);

            const lhs_term = @select(Elem, shift == zero, zero, lhs << @intCast(inverse_shift));
            const result: U = lhs_term | (rhs >> @intCast(shift));
            return @bitCast(result);
        },
        else => unreachable,
    }
}

pub inline fn has_builtin(func: anytype) c_int {
    _ = func;
    return @intFromBool(true);
}

pub inline fn huge_valf() f32 {
    return std.math.inf(f32);
}

pub inline fn inff() f32 {
    return std.math.inf(f32);
}

/// Similar to isinf, except the return value is -1 for an argument of -Inf and 1 for an argument of +Inf.
pub inline fn isinf_sign(x: anytype) c_int {
    if (!std.math.isInf(x)) return 0;
    return if (std.math.isPositiveInf(x)) 1 else -1;
}

pub inline fn isinf(x: anytype) c_int {
    return @intFromBool(std.math.isInf(x));
}

pub inline fn isnan(x: anytype) c_int {
    return @intFromBool(std.math.isNan(x));
}

/// Standard C Library bug: The absolute value of the most negative integer remains negative.
pub inline fn labs(val: c_long) c_long {
    return if (val == std.math.minInt(c_long)) val else @intCast(@abs(val));
}

/// Standard C Library bug: The absolute value of the most negative integer remains negative.
pub inline fn llabs(val: c_longlong) c_longlong {
    return if (val == std.math.minInt(c_longlong)) val else @intCast(@abs(val));
}

pub inline fn log10f(val: f32) f32 {
    return @log10(val);
}

pub inline fn log10(val: f64) f64 {
    return @log10(val);
}

pub inline fn log2f(val: f32) f32 {
    return @log2(val);
}

pub inline fn log2(val: f64) f64 {
    return @log2(val);
}

pub inline fn logf(val: f32) f32 {
    return @log(val);
}

pub inline fn log(val: f64) f64 {
    return @log(val);
}

pub inline fn memcpy_chk(
    noalias dst: ?*anyopaque,
    noalias src: ?*const anyopaque,
    len: usize,
    remaining: usize,
) ?*anyopaque {
    if (len > remaining) @panic("__builtin___memcpy_chk called with len > remaining");
    if (len > 0) @memcpy(
        @as([*]u8, @ptrCast(dst.?))[0..len],
        @as([*]const u8, @ptrCast(src.?)),
    );
    return dst;
}

pub inline fn memcpy(
    noalias dst: ?*anyopaque,
    noalias src: ?*const anyopaque,
    len: usize,
) ?*anyopaque {
    if (len > 0) @memcpy(
        @as([*]u8, @ptrCast(dst.?))[0..len],
        @as([*]const u8, @ptrCast(src.?)),
    );
    return dst;
}

pub inline fn memset_chk(
    dst: ?*anyopaque,
    val: c_int,
    len: usize,
    remaining: usize,
) ?*anyopaque {
    if (len > remaining) @panic("__builtin___memset_chk called with len > remaining");
    const dst_cast = @as([*c]u8, @ptrCast(dst));
    @memset(dst_cast[0..len], @as(u8, @bitCast(@as(i8, @truncate(val)))));
    return dst;
}

pub inline fn memset(dst: ?*anyopaque, val: c_int, len: usize) ?*anyopaque {
    const dst_cast = @as([*c]u8, @ptrCast(dst));
    @memset(dst_cast[0..len], @as(u8, @bitCast(@as(i8, @truncate(val)))));
    return dst;
}

pub fn mul_overflow(a: anytype, b: anytype, result: *@TypeOf(a, b)) bool {
    const res = @mulWithOverflow(a, b);
    result.* = res[0];
    return res[1] == 1;
}

/// returns a quiet NaN. Quiet NaNs have many representations; tagp is used to select one in an
/// implementation-defined way.
/// This implementation is based on the description for nan provided in the GCC docs at
/// https://gcc.gnu.org/onlinedocs/gcc/Other-Builtins.html#index-_005f_005fbuiltin_005fnan
/// Comment is reproduced below:
/// Since ISO C99 defines this function in terms of strtod, which we do not implement, a description
/// of the parsing is in order.
/// The string is parsed as by strtol; that is, the base is recognized by leading ‘0’ or ‘0x’ prefixes.
/// The number parsed is placed in the significand such that the least significant bit of the number is
///    at the least significant bit of the significand.
/// The number is truncated to fit the significand field provided.
/// The significand is forced to be a quiet NaN.
///
/// If tagp contains any non-numeric characters, the function returns a NaN whose significand is zero.
/// If tagp is empty, the function returns a NaN whose significand is zero.
pub inline fn nanf(tagp: anytype) f32 {
    const parsed = std.fmt.parseUnsigned(c_ulong, @ptrCast(tagp), 0) catch 0;
    const bits: u23 = @truncate(parsed); // single-precision float trailing significand is 23 bits
    return @bitCast(@as(u32, bits) | @as(u32, @bitCast(std.math.nan(f32))));
}

pub inline fn object_size(ptr: ?*const anyopaque, ty: c_int) usize {
    _ = ptr;
    // clang semantics match gcc's: https://gcc.gnu.org/onlinedocs/gcc/Object-Size-Checking.html
    // If it is not possible to determine which objects ptr points to at compile time,
    // object_size should return (size_t) -1 for type 0 or 1 and (size_t) 0
    // for type 2 or 3.
    if (ty == 0 or ty == 1) return @as(usize, @bitCast(-@as(isize, 1)));
    if (ty == 2 or ty == 3) return 0;
    unreachable;
}

/// The popcount of `c_uint`, `c_ulong`, or `c_ulonglong` never exceeds `maxInt(c_int)`.
pub inline fn popcount(val: c_uint) c_int {
    @setRuntimeSafety(false);
    return @as(c_int, @bitCast(@as(c_uint, @popCount(val))));
}

pub inline fn popcountl(val: c_ulong) c_int {
    return @as(c_int, @popCount(val));
}

pub inline fn popcountll(val: c_ulonglong) c_int {
    return @as(c_int, @popCount(val));
}

pub inline fn popcountg(val: anytype) c_int {
    comptime std.debug.assert(@bitSizeOf(@TypeOf(val)) <= std.math.maxInt(c_int));
    return @as(c_int, @intCast(@popCount(val)));
}

/// Emits a data-cache prefetch hint for `addr`, silently ignoring null pointers.
/// `rw` must be 0 (read) or 1 (write), and `locality` must be in `0..3`.
pub inline fn prefetch(addr: anytype, comptime rw: anytype, comptime locality: anytype) void {
    const rw_int: i64 = comptime switch (@typeInfo(@TypeOf(rw))) {
        .int, .comptime_int => @intCast(rw),
        .bool => @intFromBool(rw),
        else => @compileError("expected integer rw in __builtin_prefetch"),
    };
    const loc_int: i64 = comptime switch (@typeInfo(@TypeOf(locality))) {
        .int, .comptime_int => @intCast(locality),
        .bool => @intFromBool(locality),
        else => @compileError("expected integer locality in __builtin_prefetch"),
    };
    comptime {
        if (rw_int != 0 and rw_int != 1) {
            @compileError("__builtin_prefetch rw argument must be 0 or 1");
        }
        if (loc_int < 0 or loc_int > 3) {
            @compileError("__builtin_prefetch locality argument must be between 0 and 3");
        }
    }
    const ptr = switch (@typeInfo(@TypeOf(addr))) {
        .null => return,
        .optional => |opt| blk: {
            const child_info = @typeInfo(opt.child);
            if (child_info != .pointer or child_info.pointer.size == .slice) {
                @compileError("expected non-slice pointer in __builtin_prefetch");
            }
            break :blk addr orelse return;
        },
        .pointer => |ptr_info| blk: {
            if (ptr_info.size == .slice) {
                @compileError("expected non-slice pointer in __builtin_prefetch");
            }
            break :blk addr;
        },
        else => @compileError("expected pointer in __builtin_prefetch"),
    };
    const maybe_ptr: ?*const anyopaque = @ptrCast(@volatileCast(ptr));
    const raw_ptr = maybe_ptr orelse return;
    @prefetch(raw_ptr, .{
        .rw = if (rw_int != 0) .write else .read,
        .locality = @intCast(loc_int),
        .cache = .data,
    });
}

/// Reads the x86/x86_64 time-stamp counter via the `rdtsc` instruction.
pub inline fn rdtsc() c_ulonglong {
    comptime std.debug.assert(@bitSizeOf(c_ulonglong) >= 64);
    switch (builtin.cpu.arch) {
        .x86, .x86_64 => {
            var lo: u32 = undefined;
            var hi: u32 = undefined;
            asm volatile ("rdtsc"
                : [lo] "={eax}" (lo),
                  [hi] "={edx}" (hi),
            );
            return (@as(c_ulonglong, hi) << 32) | @as(c_ulonglong, lo);
        },
        else => @compileError("__rdtsc is only supported on x86 and x86_64 targets"),
    }
}

pub inline fn roundf(val: f32) f32 {
    return @round(val);
}

pub inline fn round(val: f64) f64 {
    return @round(val);
}

pub inline fn signbitf(val: f32) c_int {
    return @intFromBool(std.math.signbit(val));
}

pub inline fn signbit(val: f64) c_int {
    return @intFromBool(std.math.signbit(val));
}

pub inline fn sinf(val: f32) f32 {
    return @sin(val);
}

pub inline fn sin(val: f64) f64 {
    return @sin(val);
}

pub inline fn sqrtf(val: f32) f32 {
    return @sqrt(val);
}

pub inline fn sqrt(val: f64) f64 {
    return @sqrt(val);
}

pub inline fn strcmp(s1: anytype, s2: anytype) c_int {
    return switch (std.mem.orderZ(@TypeOf(s1[0]), s1, s2)) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

pub inline fn strlen(s: anytype) usize {
    return std.mem.sliceTo(s, 0).len;
}

pub fn sub_overflow(a: anytype, b: anytype, result: *@TypeOf(a, b)) bool {
    const res = @subWithOverflow(a, b);
    result.* = res[0];
    return res[1] == 1;
}

pub inline fn truncf(val: f32) f32 {
    return @trunc(val);
}

pub inline fn trunc(val: f64) f64 {
    return @trunc(val);
}

pub inline fn @"unreachable"() noreturn {
    unreachable;
}
