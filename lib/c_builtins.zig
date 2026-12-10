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

pub inline fn atomic_add_fetch(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwDispatch(T, atomicMutPtr(T, ptr), .Add, val, memorder);
    return atomicApplyOp(T, old, .Add, val);
}

pub inline fn atomic_always_lock_free(size: anytype, ptr: anytype) bool {
    const sz = atomicCoerceInt(usize, size);
    if (!atomicSizeLockFree(sz)) return false;
    return switch (@typeInfo(@TypeOf(ptr))) {
        .null => true,
        .comptime_int, .int => blk: {
            const addr = atomicCoerceInt(usize, ptr);
            break :blk addr == 0 or (addr % sz) == 0;
        },
        .pointer => |p| blk: {
            if (p.size == .slice) {
                @compileError("expected non-slice pointer in __atomic_always_lock_free");
            }
            if (atomicPtrAlign(p) >= sz) break :blk true;
            // Aro implicitly casts the pointer parameter to `const volatile void *`,
            // erasing the pointee alignment; fall back to checking the address alignment.
            if (p.child == anyopaque) {
                const addr = @intFromPtr(ptr);
                break :blk addr == 0 or (addr % sz) == 0;
            }
            if (p.size == .c) break :blk ptr == null;
            break :blk false;
        },
        .optional => |opt| blk: {
            const child = @typeInfo(opt.child);
            if (child != .pointer or child.pointer.size == .slice) {
                @compileError("expected non-slice pointer in __atomic_always_lock_free");
            }
            if (atomicPtrAlign(child.pointer) >= sz) break :blk true;
            if (child.pointer.child == anyopaque) {
                const addr = @intFromPtr(ptr);
                break :blk addr == 0 or (addr % sz) == 0;
            }
            break :blk ptr == null;
        },
        else => @compileError("expected pointer or null in __atomic_always_lock_free"),
    };
}

pub inline fn atomic_and_fetch(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwDispatch(T, atomicMutPtr(T, ptr), .And, val, memorder);
    return atomicApplyOp(T, old, .And, val);
}

pub inline fn atomic_clear(ptr: anytype, memorder: anytype) void {
    atomic_store_n(atomicMutPtr(u8, ptr), @as(u8, 0), memorder);
}

pub inline fn atomic_compare_exchange(
    ptr: anytype,
    expected: anytype,
    desired_ptr: anytype,
    weak: anytype,
    success_memorder: anytype,
    failure_memorder: anytype,
) bool {
    const T = AtomicElem(@TypeOf(ptr));
    return atomic_compare_exchange_n(
        ptr,
        expected,
        atomicConstPtr(T, desired_ptr).*,
        weak,
        success_memorder,
        failure_memorder,
    );
}

pub inline fn atomic_compare_exchange_n(
    ptr: anytype,
    expected: anytype,
    desired: anytype,
    weak: anytype,
    success_memorder: anytype,
    failure_memorder: anytype,
) bool {
    const T = AtomicElem(@TypeOf(ptr));
    const args: AtomicCmpXchgArgs(T) = .{
        .ptr = atomicMutPtr(T, ptr),
        .expected = atomicMutPtr(T, expected),
        .desired = atomicCoerce(T, desired),
        .is_weak = if (@TypeOf(weak) == bool) weak else weak != 0,
    };
    const succ = normalizeAtomicOrder(success_memorder);
    const fail = normalizeAtomicOrder(failure_memorder);

    // LLVM and Zig require failure ordering to be load-valid and no stronger than success
    // ordering. Strengthen success when needed instead of weakening the caller's failure order.
    return switch (fail) {
        .monotonic => switch (succ) {
            .monotonic => atomicCmpXchgOrder(T, &args, .monotonic, .monotonic),
            .acquire => atomicCmpXchgOrder(T, &args, .acquire, .monotonic),
            .release => atomicCmpXchgOrder(T, &args, .release, .monotonic),
            .acq_rel => atomicCmpXchgOrder(T, &args, .acq_rel, .monotonic),
            .seq_cst => atomicCmpXchgOrder(T, &args, .seq_cst, .monotonic),
        },
        .acquire => switch (succ) {
            .monotonic, .acquire => atomicCmpXchgOrder(T, &args, .acquire, .acquire),
            .release, .acq_rel => atomicCmpXchgOrder(T, &args, .acq_rel, .acquire),
            .seq_cst => atomicCmpXchgOrder(T, &args, .seq_cst, .acquire),
        },
        .release, .acq_rel, .seq_cst => atomicCmpXchgOrder(T, &args, .seq_cst, .seq_cst),
    };
}

pub inline fn atomic_exchange(
    ptr: anytype,
    val_ptr: anytype,
    ret_ptr: anytype,
    memorder: anytype,
) void {
    const T = AtomicElem(@TypeOf(ptr));
    const ret = atomicMutPtr(T, ret_ptr);
    ret.* = atomic_exchange_n(ptr, atomicConstPtr(T, val_ptr).*, memorder);
}

pub inline fn atomic_exchange_n(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const raw_ptr = atomicMutPtr(T, ptr);
    const coerced = atomicCoerce(T, val);
    return switch (normalizeAtomicOrder(memorder)) {
        .monotonic => atomicXchgOrder(T, raw_ptr, coerced, .monotonic),
        .acquire => atomicXchgOrder(T, raw_ptr, coerced, .acquire),
        .release => atomicXchgOrder(T, raw_ptr, coerced, .release),
        .acq_rel => atomicXchgOrder(T, raw_ptr, coerced, .acq_rel),
        .seq_cst => atomicXchgOrder(T, raw_ptr, coerced, .seq_cst),
    };
}

pub inline fn atomic_fetch_add(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwDispatch(T, atomicMutPtr(T, ptr), .Add, val, memorder);
}

pub inline fn atomic_fetch_and(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwDispatch(T, atomicMutPtr(T, ptr), .And, val, memorder);
}

pub inline fn atomic_fetch_nand(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwDispatch(T, atomicMutPtr(T, ptr), .Nand, val, memorder);
}

pub inline fn atomic_fetch_or(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwDispatch(T, atomicMutPtr(T, ptr), .Or, val, memorder);
}

pub inline fn atomic_fetch_sub(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwDispatch(T, atomicMutPtr(T, ptr), .Sub, val, memorder);
}

pub inline fn atomic_fetch_xor(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwDispatch(T, atomicMutPtr(T, ptr), .Xor, val, memorder);
}

pub inline fn atomic_is_lock_free(size: anytype, ptr: anytype) bool {
    const sz = atomicCoerceInt(usize, size);
    if (!atomicSizeLockFree(sz)) return false;
    return switch (@typeInfo(@TypeOf(ptr))) {
        .null => true,
        .comptime_int, .int => blk: {
            const addr = atomicCoerceInt(usize, ptr);
            break :blk addr == 0 or (addr % sz) == 0;
        },
        .pointer => |p| blk: {
            if (p.size == .slice) {
                @compileError("expected non-slice pointer in __atomic_is_lock_free");
            }
            if (atomicPtrAlign(p) >= sz) break :blk true;
            const addr = @intFromPtr(ptr);
            break :blk addr == 0 or (addr % sz) == 0;
        },
        .optional => |opt| blk: {
            const child = @typeInfo(opt.child);
            if (child != .pointer or child.pointer.size == .slice) {
                @compileError("expected non-slice pointer in __atomic_is_lock_free");
            }
            if (atomicPtrAlign(child.pointer) >= sz) break :blk true;
            const addr = @intFromPtr(ptr);
            break :blk addr == 0 or (addr % sz) == 0;
        },
        else => @compileError("expected pointer or null in __atomic_is_lock_free"),
    };
}

pub inline fn atomic_load(ptr: anytype, ret: anytype, memorder: anytype) void {
    const T = AtomicElem(@TypeOf(ptr));
    const ret_ptr = atomicMutPtr(T, ret);
    ret_ptr.* = atomic_load_n(ptr, memorder);
}

pub inline fn atomic_load_n(ptr: anytype, memorder: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const raw_ptr = atomicConstPtr(T, ptr);
    return switch (normalizeAtomicOrder(memorder)) {
        .monotonic => atomicLoadOrder(T, raw_ptr, .monotonic),
        .acquire => atomicLoadOrder(T, raw_ptr, .acquire),
        .release, .acq_rel, .seq_cst => atomicLoadOrder(T, raw_ptr, .seq_cst),
    };
}

pub inline fn atomic_nand_fetch(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwDispatch(T, atomicMutPtr(T, ptr), .Nand, val, memorder);
    return atomicApplyOp(T, old, .Nand, val);
}

pub inline fn atomic_or_fetch(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwDispatch(T, atomicMutPtr(T, ptr), .Or, val, memorder);
    return atomicApplyOp(T, old, .Or, val);
}

pub inline fn atomic_signal_fence(memorder: anytype) void {
    if (normalizeAtomicOrder(memorder) != .monotonic) {
        asm volatile ("" ::: .{ .memory = true });
    }
}

pub inline fn atomic_store(ptr: anytype, val_ptr: anytype, memorder: anytype) void {
    const T = AtomicElem(@TypeOf(ptr));
    atomic_store_n(ptr, atomicConstPtr(T, val_ptr).*, memorder);
}

pub inline fn atomic_store_n(ptr: anytype, val: anytype, memorder: anytype) void {
    const T = AtomicElem(@TypeOf(ptr));
    const raw_ptr = atomicMutPtr(T, ptr);
    const coerced = atomicCoerce(T, val);
    switch (normalizeAtomicOrder(memorder)) {
        .monotonic => atomicStoreOrder(T, raw_ptr, coerced, .monotonic),
        .release => atomicStoreOrder(T, raw_ptr, coerced, .release),
        .acquire, .acq_rel, .seq_cst => atomicStoreOrder(T, raw_ptr, coerced, .seq_cst),
    }
}

pub inline fn atomic_sub_fetch(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwDispatch(T, atomicMutPtr(T, ptr), .Sub, val, memorder);
    return atomicApplyOp(T, old, .Sub, val);
}

pub inline fn atomic_test_and_set(ptr: anytype, memorder: anytype) bool {
    return atomicRmwDispatch(u8, atomicMutPtr(u8, ptr), .Xchg, @as(u8, 1), memorder) != 0;
}

pub inline fn atomic_thread_fence(memorder: anytype) void {
    const order = normalizeAtomicOrder(memorder);
    if (order == .monotonic) return;
    switch (builtin.cpu.arch) {
        .x86_64 => switch (order) {
            .seq_cst => asm volatile ("mfence" ::: .{ .memory = true }),
            .acquire, .release, .acq_rel => asm volatile ("" ::: .{ .memory = true }),
            .monotonic => unreachable,
        },
        .x86 => switch (order) {
            // `lock orl` modifies EFLAGS, so clobber `.cc` in addition to `.memory`.
            .seq_cst => asm volatile ("lock orl $0, (%%esp)" ::: .{ .memory = true, .cc = true }),
            .acquire, .release, .acq_rel => asm volatile ("" ::: .{ .memory = true }),
            .monotonic => unreachable,
        },
        .aarch64, .aarch64be => switch (order) {
            .acquire => asm volatile ("dmb ishld" ::: .{ .memory = true }),
            .release, .acq_rel, .seq_cst => asm volatile ("dmb ish" ::: .{ .memory = true }),
            .monotonic => unreachable,
        },
        .arm, .armeb, .thumb, .thumbeb => {
            if (comptime std.Target.arm.featureSetHasAny(builtin.cpu.features, .{ .db, .v7 })) {
                asm volatile ("dmb ish" ::: .{ .memory = true });
            } else {
                var dummy: u32 = 0;
                _ = @atomicRmw(u32, &dummy, .Xchg, 0, .seq_cst);
                asm volatile ("" ::: .{ .memory = true });
            }
        },
        .riscv32, .riscv32be, .riscv64, .riscv64be => switch (order) {
            .acquire => asm volatile ("fence r, rw" ::: .{ .memory = true }),
            .release => asm volatile ("fence rw, w" ::: .{ .memory = true }),
            .acq_rel, .seq_cst => asm volatile ("fence rw, rw" ::: .{ .memory = true }),
            .monotonic => unreachable,
        },
        .powerpc64, .powerpc64le => switch (order) {
            .seq_cst => asm volatile ("sync" ::: .{ .memory = true }),
            .acquire, .release, .acq_rel => asm volatile ("lwsync" ::: .{ .memory = true }),
            .monotonic => unreachable,
        },
        .loongarch32, .loongarch64 => {
            asm volatile ("dbar 0" ::: .{ .memory = true });
        },
        .s390x => switch (order) {
            .seq_cst => {
                if (comptime std.Target.s390x.featureSetHas(builtin.cpu.features, .fbcrs)) {
                    asm volatile ("bcr 14, 0" ::: .{ .memory = true });
                } else {
                    asm volatile ("bcr 15, 0" ::: .{ .memory = true });
                }
            },
            .acquire, .release, .acq_rel => asm volatile ("" ::: .{ .memory = true }),
            .monotonic => unreachable,
        },
        else => {
            var dummy: u32 = 0;
            _ = @atomicRmw(u32, &dummy, .Xchg, 0, .seq_cst);
            asm volatile ("" ::: .{ .memory = true });
        },
    }
}

pub inline fn atomic_xor_fetch(
    ptr: anytype,
    val: anytype,
    memorder: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwDispatch(T, atomicMutPtr(T, ptr), .Xor, val, memorder);
    return atomicApplyOp(T, old, .Xor, val);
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

pub inline fn sync_add_and_fetch(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwOrder(T, atomicMutPtr(T, ptr), .Add, val, .seq_cst);
    return atomicApplyOp(T, old, .Add, val);
}

pub inline fn sync_and_and_fetch(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwOrder(T, atomicMutPtr(T, ptr), .And, val, .seq_cst);
    return atomicApplyOp(T, old, .And, val);
}

pub inline fn sync_bool_compare_and_swap(ptr: anytype, oldval: anytype, newval: anytype) bool {
    const T = AtomicElem(@TypeOf(ptr));
    var expected = atomicCoerce(T, oldval);
    const args: AtomicCmpXchgArgs(T) = .{
        .ptr = atomicMutPtr(T, ptr),
        .expected = &expected,
        .desired = atomicCoerce(T, newval),
        .is_weak = false,
    };
    return atomicCmpXchgOrder(T, &args, .seq_cst, .seq_cst);
}

pub inline fn sync_fetch_and_add(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwOrder(T, atomicMutPtr(T, ptr), .Add, val, .seq_cst);
}

pub inline fn sync_fetch_and_and(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwOrder(T, atomicMutPtr(T, ptr), .And, val, .seq_cst);
}

pub inline fn sync_fetch_and_nand(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwOrder(T, atomicMutPtr(T, ptr), .Nand, val, .seq_cst);
}

pub inline fn sync_fetch_and_or(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwOrder(T, atomicMutPtr(T, ptr), .Or, val, .seq_cst);
}

pub inline fn sync_fetch_and_sub(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwOrder(T, atomicMutPtr(T, ptr), .Sub, val, .seq_cst);
}

pub inline fn sync_fetch_and_xor(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicRmwOrder(T, atomicMutPtr(T, ptr), .Xor, val, .seq_cst);
}

pub inline fn sync_lock_release(ptr: anytype) void {
    const T = AtomicElem(@TypeOf(ptr));
    atomicStoreOrder(T, atomicMutPtr(T, ptr), atomicCoerce(T, @as(u8, 0)), .release);
}

pub inline fn sync_lock_test_and_set(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    return atomicXchgOrder(T, atomicMutPtr(T, ptr), atomicCoerce(T, val), .acquire);
}

pub inline fn sync_nand_and_fetch(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwOrder(T, atomicMutPtr(T, ptr), .Nand, val, .seq_cst);
    return atomicApplyOp(T, old, .Nand, val);
}

pub inline fn sync_or_and_fetch(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwOrder(T, atomicMutPtr(T, ptr), .Or, val, .seq_cst);
    return atomicApplyOp(T, old, .Or, val);
}

pub inline fn sync_sub_and_fetch(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwOrder(T, atomicMutPtr(T, ptr), .Sub, val, .seq_cst);
    return atomicApplyOp(T, old, .Sub, val);
}

pub inline fn sync_synchronize() void {
    atomic_thread_fence(atomic_order_seq_cst);
}

pub inline fn sync_val_compare_and_swap(
    ptr: anytype,
    oldval: anytype,
    newval: anytype,
) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    var expected = atomicCoerce(T, oldval);
    const args: AtomicCmpXchgArgs(T) = .{
        .ptr = atomicMutPtr(T, ptr),
        .expected = &expected,
        .desired = atomicCoerce(T, newval),
        .is_weak = false,
    };
    _ = atomicCmpXchgOrder(T, &args, .seq_cst, .seq_cst);
    return expected;
}

pub inline fn sync_xor_and_fetch(ptr: anytype, val: anytype) AtomicElem(@TypeOf(ptr)) {
    const T = AtomicElem(@TypeOf(ptr));
    const old = atomicRmwOrder(T, atomicMutPtr(T, ptr), .Xor, val, .seq_cst);
    return atomicApplyOp(T, old, .Xor, val);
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

const atomic_order_relaxed: c_int = 0;
const atomic_order_consume: c_int = 1;
const atomic_order_acquire: c_int = 2;
const atomic_order_release: c_int = 3;
const atomic_order_acq_rel: c_int = 4;
const atomic_order_seq_cst: c_int = 5;
const atomic_order_mask: c_int = 0xFFFF;

const CAtomicOrder = enum {
    monotonic,
    acquire,
    release,
    acq_rel,
    seq_cst,
};

fn normalizeAtomicOrder(memorder: anytype) CAtomicOrder {
    // Mask off GCC HLE hint bits in upper bits before mapping to C11 orderings.
    const raw = atomicCoerceInt(c_int, memorder) & atomic_order_mask;
    return switch (raw) {
        atomic_order_relaxed => .monotonic,
        atomic_order_consume, atomic_order_acquire => .acquire,
        atomic_order_release => .release,
        atomic_order_acq_rel => .acq_rel,
        else => .seq_cst,
    };
}

fn AtomicElem(comptime Ptr: type) type {
    const ptr_type = switch (@typeInfo(Ptr)) {
        .optional => |opt| opt.child,
        .pointer => Ptr,
        else => @compileError("expected pointer in atomic builtin, found " ++ @typeName(Ptr)),
    };
    return switch (@typeInfo(ptr_type)) {
        .pointer => |ptr| blk: {
            if (ptr.size == .slice) {
                @compileError("expected non-slice pointer in atomic builtin, found " ++
                    @typeName(Ptr));
            }
            break :blk ptr.child;
        },
        else => @compileError("expected pointer in atomic builtin, found " ++ @typeName(Ptr)),
    };
}

fn atomicConstPtr(comptime T: type, ptr: anytype) *const T {
    const non_opt = switch (@typeInfo(@TypeOf(ptr))) {
        .optional => ptr.?,
        .pointer => ptr,
        else => @compileError("expected pointer in atomic builtin, found " ++
            @typeName(@TypeOf(ptr))),
    };
    return @ptrCast(@alignCast(@volatileCast(non_opt)));
}

fn atomicMutPtr(comptime T: type, ptr: anytype) *T {
    const non_opt = switch (@typeInfo(@TypeOf(ptr))) {
        .optional => ptr.?,
        .pointer => ptr,
        else => @compileError("expected pointer in atomic builtin, found " ++
            @typeName(@TypeOf(ptr))),
    };
    return @ptrCast(@alignCast(@volatileCast(non_opt)));
}

fn atomicPtrCast(comptime T: type, val: anytype) T {
    const V = @TypeOf(val);
    const v_is_opt = @typeInfo(V) == .optional;
    const t_is_opt = @typeInfo(T) == .optional;
    const v_ptr = if (v_is_opt)
        @typeInfo(@typeInfo(V).optional.child).pointer
    else
        @typeInfo(V).pointer;
    const T_NonOpt = if (t_is_opt) @typeInfo(T).optional.child else T;
    const t_ptr = @typeInfo(T_NonOpt).pointer;

    const non_null = if (v_is_opt)
        (val orelse {
            if (t_is_opt or t_ptr.size == .c) return null;
            @panic("null pointer passed to non-nullable atomic pointer");
        })
    else blk: {
        if (v_ptr.size == .c and val == null) {
            if (t_is_opt or t_ptr.size == .c) return null;
            @panic("null pointer passed to non-nullable atomic pointer");
        }
        break :blk val;
    };

    const p1 = if (v_ptr.attrs.@"const" and !t_ptr.attrs.@"const")
        @constCast(non_null)
    else
        non_null;
    const p2 = if (v_ptr.attrs.@"volatile" and !t_ptr.attrs.@"volatile")
        @volatileCast(p1)
    else
        p1;
    const casted: T_NonOpt = @ptrCast(@alignCast(p2));
    return casted;
}

fn atomicCoerceInt(comptime T: type, val: anytype) T {
    const V = @TypeOf(val);
    if (V == T) return val;
    const t_info = @typeInfo(T).int;
    return switch (@typeInfo(V)) {
        .comptime_int => blk: {
            const Wide = if (val < 0) i128 else u128;
            const wide: Wide = val;
            const U = @Int(.unsigned, t_info.bits);
            const truncated: U = @truncate(@as(u128, @bitCast(wide)));
            break :blk @bitCast(truncated);
        },
        .bool => @intFromBool(val),
        .int => |v_info| blk: {
            if (t_info.bits == v_info.bits) break :blk @bitCast(val);
            if (t_info.bits < v_info.bits) {
                const U = @Int(.unsigned, t_info.bits);
                const VU = @Int(.unsigned, v_info.bits);
                const truncated: U = @truncate(@as(VU, @bitCast(val)));
                break :blk @bitCast(truncated);
            }
            if (v_info.signedness == .signed) {
                const S = @Int(.signed, t_info.bits);
                break :blk @bitCast(@as(S, val));
            }
            const U = @Int(.unsigned, t_info.bits);
            break :blk @bitCast(@as(U, val));
        },
        .pointer, .optional => atomicCoerceInt(T, @intFromPtr(val)),
        .null => 0,
        else => @as(T, val),
    };
}

fn atomicCoercePtr(comptime T: type, val: anytype) T {
    const V = @TypeOf(val);
    return switch (@typeInfo(V)) {
        .pointer, .optional => atomicPtrCast(T, val),
        .@"fn" => atomicPtrCast(T, &val),
        .null => blk: {
            if (@typeInfo(T) == .optional or @typeInfo(T).pointer.size == .c) break :blk null;
            @compileError("cannot coerce null to non-nullable pointer " ++ @typeName(T));
        },
        .int, .comptime_int => @ptrFromInt(atomicCoerceInt(usize, val)),
        else => @as(T, val),
    };
}

fn atomicCoerce(comptime T: type, val: anytype) T {
    const V = @TypeOf(val);
    if (V == T) return val;
    return switch (@typeInfo(T)) {
        .bool => switch (@typeInfo(V)) {
            .bool => val,
            .int, .comptime_int => val != 0,
            .pointer, .optional => @intFromPtr(val) != 0,
            .null => false,
            else => @compileError("cannot coerce " ++ @typeName(V) ++ " to bool"),
        },
        .int => atomicCoerceInt(T, val),
        .pointer => atomicCoercePtr(T, val),
        .optional => |opt| switch (@typeInfo(opt.child)) {
            .pointer => atomicCoercePtr(T, val),
            else => @as(T, val),
        },
        else => @as(T, val),
    };
}

fn AtomicBackingInt(comptime T: type) type {
    const size = @sizeOf(T);
    if (size == 0 or size > 16 or (size & (size - 1)) != 0) {
        @compileError("atomic operation requires power-of-two type up to 16 bytes, found " ++
            @typeName(T));
    }
    return @Int(.unsigned, size * 8);
}

/// Converts a value of type `T` into its unsigned backing integer without requiring
/// `val` to be over-aligned to `@alignOf(AtomicBackingInt(T))`.
fn atomicToInt(comptime T: type, val: T) AtomicBackingInt(T) {
    var raw: AtomicBackingInt(T) = undefined;
    @memcpy(std.mem.asBytes(&raw), std.mem.asBytes(&val));
    return raw;
}

/// Converts an unsigned backing integer back into `T` without requiring over-alignment.
fn atomicFromInt(comptime T: type, raw: AtomicBackingInt(T)) T {
    var val: T = undefined;
    @memcpy(std.mem.asBytes(&val), std.mem.asBytes(&raw));
    return val;
}

fn isDirectlyAtomicType(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int => |info| info.bits > 0 and info.bits <= 128 and
            (info.bits & (info.bits - 1)) == 0 and @sizeOf(T) * 8 == info.bits,
        // Exclude padded floats such as f80 whose bit size differs from their ABI size.
        .float => @sizeOf(T) > 0 and @sizeOf(T) <= 16 and
            (@sizeOf(T) & (@sizeOf(T) - 1)) == 0 and @sizeOf(T) * 8 == @bitSizeOf(T),
        .bool, .@"enum", .pointer => true,
        .optional => |opt| @typeInfo(opt.child) == .pointer,
        .@"struct" => |s| s.layout == .@"bitpack" and @sizeOf(T) > 0 and @sizeOf(T) <= 16 and
            (@sizeOf(T) & (@sizeOf(T) - 1)) == 0 and @sizeOf(T) * 8 == @bitSizeOf(T),
        else => false,
    };
}

fn atomicPtrAlign(comptime ptr: std.builtin.Type.Pointer) usize {
    if (ptr.attrs.@"align") |a| return a;
    if (ptr.child == anyopaque or @typeInfo(ptr.child) == .@"opaque") return 1;
    return @alignOf(ptr.child);
}

fn atomicSizeLockFree(size: usize) bool {
    return switch (size) {
        1, 2, 4 => true,
        8 => switch (builtin.cpu.arch) {
            .x86 => std.Target.x86.featureSetHas(builtin.cpu.features, .cx8),
            .arm, .armeb, .thumb, .thumbeb => std.Target.arm.featureSetHasAny(
                builtin.cpu.features,
                .{ .v6k, .v7 },
            ),
            else => @sizeOf(usize) >= 8,
        },
        16 => switch (builtin.cpu.arch) {
            .x86_64 => std.Target.x86.featureSetHas(builtin.cpu.features, .cx16),
            .aarch64, .aarch64be, .s390x => true,
            else => false,
        },
        else => false,
    };
}

fn atomicLoadOrder(comptime T: type, ptr: *const T, comptime order: std.builtin.AtomicOrder) T {
    if (comptime isDirectlyAtomicType(T)) {
        return @atomicLoad(T, ptr, order);
    }
    const Int = AtomicBackingInt(T);
    const raw = @atomicLoad(Int, @as(*const Int, @ptrCast(@alignCast(ptr))), order);
    return atomicFromInt(T, raw);
}

fn atomicStoreOrder(
    comptime T: type,
    ptr: *T,
    val: T,
    comptime order: std.builtin.AtomicOrder,
) void {
    if (comptime isDirectlyAtomicType(T)) {
        @atomicStore(T, ptr, val, order);
        return;
    }
    const Int = AtomicBackingInt(T);
    const raw = atomicToInt(T, val);
    @atomicStore(Int, @as(*Int, @ptrCast(@alignCast(ptr))), raw, order);
}

fn atomicXchgOrder(
    comptime T: type,
    ptr: *T,
    val: T,
    comptime order: std.builtin.AtomicOrder,
) T {
    if (comptime isDirectlyAtomicType(T)) {
        return @atomicRmw(T, ptr, .Xchg, val, order);
    }
    const Int = AtomicBackingInt(T);
    const raw_in = atomicToInt(T, val);
    const raw_out = @atomicRmw(Int, @as(*Int, @ptrCast(@alignCast(ptr))), .Xchg, raw_in, order);
    return atomicFromInt(T, raw_out);
}

fn AtomicCmpXchgArgs(comptime T: type) type {
    return struct {
        ptr: *T,
        expected: *T,
        desired: T,
        is_weak: bool,
    };
}

fn atomicCmpXchgOrder(
    comptime T: type,
    args: *const AtomicCmpXchgArgs(T),
    comptime succ: std.builtin.AtomicOrder,
    comptime fail: std.builtin.AtomicOrder,
) bool {
    if (comptime isDirectlyAtomicType(T)) {
        const res = if (args.is_weak)
            @cmpxchgWeak(T, args.ptr, args.expected.*, args.desired, succ, fail)
        else
            @cmpxchgStrong(T, args.ptr, args.expected.*, args.desired, succ, fail);
        if (res) |actual| {
            args.expected.* = actual;
            return false;
        }
        return true;
    }
    const Int = AtomicBackingInt(T);
    const exp_raw = atomicToInt(T, args.expected.*);
    const des_raw = atomicToInt(T, args.desired);
    const int_ptr: *Int = @ptrCast(@alignCast(args.ptr));
    const res = if (args.is_weak)
        @cmpxchgWeak(Int, int_ptr, exp_raw, des_raw, succ, fail)
    else
        @cmpxchgStrong(Int, int_ptr, exp_raw, des_raw, succ, fail);
    if (res) |actual_raw| {
        args.expected.* = atomicFromInt(T, actual_raw);
        return false;
    }
    return true;
}

fn atomicRmwOrder(
    comptime T: type,
    ptr: *T,
    comptime op: std.builtin.AtomicRmwOp,
    val: anytype,
    comptime order: std.builtin.AtomicOrder,
) T {
    switch (@typeInfo(T)) {
        // GCC and Clang treat pointer operands to __atomic_* and __sync_* RMW builtins as
        // unscaled byte-address integers (unlike C11 <stdatomic.h> scaled pointer arithmetic).
        .pointer, .optional => {
            const rhs = atomicCoerceInt(usize, val);
            const usize_ptr: *usize = @ptrCast(@alignCast(ptr));
            const old_addr = @atomicRmw(usize, usize_ptr, op, rhs, order);
            return @ptrFromInt(old_addr);
        },
        else => return @atomicRmw(T, ptr, op, atomicCoerce(T, val), order),
    }
}

fn atomicRmwDispatch(
    comptime T: type,
    ptr: *T,
    comptime op: std.builtin.AtomicRmwOp,
    val: anytype,
    memorder: anytype,
) T {
    return switch (normalizeAtomicOrder(memorder)) {
        .monotonic => atomicRmwOrder(T, ptr, op, val, .monotonic),
        .acquire => atomicRmwOrder(T, ptr, op, val, .acquire),
        .release => atomicRmwOrder(T, ptr, op, val, .release),
        .acq_rel => atomicRmwOrder(T, ptr, op, val, .acq_rel),
        .seq_cst => atomicRmwOrder(T, ptr, op, val, .seq_cst),
    };
}

fn atomicApplyIntOp(
    comptime Int: type,
    old: Int,
    comptime op: std.builtin.AtomicRmwOp,
    rhs: Int,
) Int {
    return switch (op) {
        .Add => old +% rhs,
        .Sub => old -% rhs,
        .And => old & rhs,
        .Or => old | rhs,
        .Xor => old ^ rhs,
        .Nand => ~(old & rhs),
        else => @compileError("unsupported atomic RMW op"),
    };
}

fn atomicApplyOp(comptime T: type, old: T, comptime op: std.builtin.AtomicRmwOp, val: anytype) T {
    return switch (@typeInfo(T)) {
        .pointer, .optional => @ptrFromInt(
            atomicApplyIntOp(usize, @intFromPtr(old), op, atomicCoerceInt(usize, val)),
        ),
        else => atomicApplyIntOp(T, old, op, atomicCoerce(T, val)),
    };
}
