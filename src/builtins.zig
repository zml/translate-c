const std = @import("std");

const aro = @import("aro");

const ast = @import("ast.zig");

pub const LibFunction = std.meta.DeclEnum(std.c);
pub const CustomFunction = std.meta.DeclEnum(@import("c_builtins"));

/// All builtins need to have a source so that macros can reference them
/// but for some it is possible to directly call an equivalent Zig builtin
/// which is preferrable.
pub const Builtin = struct {
    /// The name of the builtin in `c_builtins.zig`.
    name: CustomFunction,
    tag: ?ast.Node.Tag = null,
    /// If non-null this a reference to __builtins.c
    lib_name: ?LibFunction = null,
};

const map = std.StaticStringMap(Builtin).initComptime([_]struct { []const u8, Builtin }{
    .{ "__atomic_add_fetch", .{ .name = .atomic_add_fetch } },
    .{ "__atomic_always_lock_free", .{ .name = .atomic_always_lock_free } },
    .{ "__atomic_and_fetch", .{ .name = .atomic_and_fetch } },
    .{ "__atomic_clear", .{ .name = .atomic_clear } },
    .{ "__atomic_compare_exchange", .{ .name = .atomic_compare_exchange } },
    .{ "__atomic_compare_exchange_n", .{ .name = .atomic_compare_exchange_n } },
    .{ "__atomic_exchange", .{ .name = .atomic_exchange } },
    .{ "__atomic_exchange_n", .{ .name = .atomic_exchange_n } },
    .{ "__atomic_fetch_add", .{ .name = .atomic_fetch_add } },
    .{ "__atomic_fetch_and", .{ .name = .atomic_fetch_and } },
    .{ "__atomic_fetch_nand", .{ .name = .atomic_fetch_nand } },
    .{ "__atomic_fetch_or", .{ .name = .atomic_fetch_or } },
    .{ "__atomic_fetch_sub", .{ .name = .atomic_fetch_sub } },
    .{ "__atomic_fetch_xor", .{ .name = .atomic_fetch_xor } },
    .{ "__atomic_is_lock_free", .{ .name = .atomic_is_lock_free } },
    .{ "__atomic_load", .{ .name = .atomic_load } },
    .{ "__atomic_load_n", .{ .name = .atomic_load_n } },
    .{ "__atomic_nand_fetch", .{ .name = .atomic_nand_fetch } },
    .{ "__atomic_or_fetch", .{ .name = .atomic_or_fetch } },
    .{ "__atomic_signal_fence", .{ .name = .atomic_signal_fence } },
    .{ "__atomic_store", .{ .name = .atomic_store } },
    .{ "__atomic_store_n", .{ .name = .atomic_store_n } },
    .{ "__atomic_sub_fetch", .{ .name = .atomic_sub_fetch } },
    .{ "__atomic_test_and_set", .{ .name = .atomic_test_and_set } },
    .{ "__atomic_thread_fence", .{ .name = .atomic_thread_fence } },
    .{ "__atomic_xor_fetch", .{ .name = .atomic_xor_fetch } },
    .{ "__builtin_abs", .{ .name = .abs } },
    .{ "__builtin_add_overflow", .{ .name = .add_overflow } },
    .{ "__builtin_assume", .{ .name = .assume } },
    .{ "__builtin_bswap16", .{ .name = .bswap16, .tag = .byte_swap } },
    .{ "__builtin_bswap32", .{ .name = .bswap32, .tag = .byte_swap } },
    .{ "__builtin_bswap64", .{ .name = .bswap64, .tag = .byte_swap } },
    .{ "__builtin_ceilf", .{ .name = .ceilf, .tag = .ceil } },
    .{ "__builtin_ceil", .{ .name = .ceil, .tag = .ceil } },
    .{ "__builtin_clzs", .{ .name = .clzs } },
    .{ "__builtin_clz", .{ .name = .clz } },
    .{ "__builtin_clzl", .{ .name = .clzl } },
    .{ "__builtin_clzll", .{ .name = .clzll } },
    .{ "__builtin_constant_p", .{ .name = .constant_p } },
    .{ "__builtin_cosf", .{ .name = .cosf, .tag = .cos } },
    .{ "__builtin_cos", .{ .name = .cos, .tag = .cos } },
    .{ "__builtin_ctzs", .{ .name = .ctzs } },
    .{ "__builtin_ctz", .{ .name = .ctz } },
    .{ "__builtin_ctzl", .{ .name = .ctzl } },
    .{ "__builtin_ctzll", .{ .name = .ctzll } },
    .{ "__builtin_exp2f", .{ .name = .exp2f, .tag = .exp2 } },
    .{ "__builtin_exp2", .{ .name = .exp2, .tag = .exp2 } },
    .{ "__builtin_expf", .{ .name = .expf, .tag = .exp } },
    .{ "__builtin_exp", .{ .name = .exp, .tag = .exp } },
    .{ "__builtin_expect", .{ .name = .expect } },
    .{ "__builtin_fabsf", .{ .name = .fabsf, .tag = .abs } },
    .{ "__builtin_fabs", .{ .name = .fabs, .tag = .abs } },
    .{ "__builtin_ffs", .{ .name = .ffs } },
    .{ "__builtin_ffsl", .{ .name = .ffsl } },
    .{ "__builtin_ffsll", .{ .name = .ffsll } },
    .{ "__builtin_floorf", .{ .name = .floorf, .tag = .floor } },
    .{ "__builtin_floor", .{ .name = .floor, .tag = .floor } },
    .{ "__builtin_elementwise_clzg", .{ .name = .elementwise_clzg, .tag = .clz } },
    .{ "__builtin_elementwise_ctzg", .{ .name = .elementwise_ctzg, .tag = .ctz } },
    .{ "__builtin_elementwise_fshl", .{ .name = .elementwise_fshl } },
    .{ "__builtin_elementwise_fshr", .{ .name = .elementwise_fshr } },
    .{ "__builtin_huge_valf", .{ .name = .huge_valf } },
    .{ "__builtin_inff", .{ .name = .inff } },
    .{ "__builtin_isinf_sign", .{ .name = .isinf_sign } },
    .{ "__builtin_isinf", .{ .name = .isinf } },
    .{ "__builtin_isnan", .{ .name = .isnan } },
    .{ "__builtin_labs", .{ .name = .labs } },
    .{ "__builtin_llabs", .{ .name = .llabs } },
    .{ "__builtin_log10f", .{ .name = .log10f, .tag = .log10 } },
    .{ "__builtin_log10", .{ .name = .log10, .tag = .log10 } },
    .{ "__builtin_log2f", .{ .name = .log2f, .tag = .log2 } },
    .{ "__builtin_log2", .{ .name = .log2, .tag = .log2 } },
    .{ "__builtin_logf", .{ .name = .logf, .tag = .log } },
    .{ "__builtin_log", .{ .name = .log, .tag = .log } },
    .{ "__builtin___memcpy_chk", .{ .name = .memcpy_chk } },
    .{ "__builtin_memcpy", .{ .name = .memcpy } },
    .{ "__builtin___memset_chk", .{ .name = .memset_chk } },
    .{ "__builtin_memset", .{ .name = .memset } },
    .{ "__builtin_mul_overflow", .{ .name = .mul_overflow } },
    .{ "__builtin_nanf", .{ .name = .nanf } },
    .{ "__builtin_object_size", .{ .name = .object_size } },
    .{ "__builtin_popcount", .{ .name = .popcount } },
    .{ "__builtin_popcountl", .{ .name = .popcountl } },
    .{ "__builtin_popcountll", .{ .name = .popcountll } },
    .{ "__builtin_popcountg", .{ .name = .popcountg } },
    .{ "__builtin_prefetch", .{ .name = .prefetch } },
    .{ "__builtin_roundf", .{ .name = .roundf, .tag = .round } },
    .{ "__builtin_round", .{ .name = .round, .tag = .round } },
    .{ "__builtin_signbitf", .{ .name = .signbitf } },
    .{ "__builtin_signbit", .{ .name = .signbit } },
    .{ "__builtin_sinf", .{ .name = .sinf, .tag = .sin } },
    .{ "__builtin_sin", .{ .name = .sin, .tag = .sin } },
    .{ "__builtin_sqrtf", .{ .name = .sqrtf, .tag = .sqrt } },
    .{ "__builtin_sqrt", .{ .name = .sqrt, .tag = .sqrt } },
    .{ "__builtin_strcmp", .{ .name = .strcmp } },
    .{ "__builtin_strlen", .{ .name = .strlen } },
    .{ "__builtin_sub_overflow", .{ .name = .sub_overflow } },
    .{ "__builtin_truncf", .{ .name = .truncf, .tag = .trunc } },
    .{ "__builtin_trunc", .{ .name = .trunc, .tag = .trunc } },
    .{ "__builtin_unreachable", .{ .name = .@"unreachable", .tag = .@"unreachable" } },
    .{ "__has_builtin", .{ .name = .has_builtin } },
    .{ "__rdtsc", .{ .name = .rdtsc } },
    .{ "__sync_add_and_fetch", .{ .name = .sync_add_and_fetch } },
    .{ "__sync_and_and_fetch", .{ .name = .sync_and_and_fetch } },
    .{ "__sync_bool_compare_and_swap", .{ .name = .sync_bool_compare_and_swap } },
    .{ "__sync_fetch_and_add", .{ .name = .sync_fetch_and_add } },
    .{ "__sync_fetch_and_and", .{ .name = .sync_fetch_and_and } },
    .{ "__sync_fetch_and_nand", .{ .name = .sync_fetch_and_nand } },
    .{ "__sync_fetch_and_or", .{ .name = .sync_fetch_and_or } },
    .{ "__sync_fetch_and_sub", .{ .name = .sync_fetch_and_sub } },
    .{ "__sync_fetch_and_xor", .{ .name = .sync_fetch_and_xor } },
    .{ "__sync_lock_release", .{ .name = .sync_lock_release } },
    .{ "__sync_lock_test_and_set", .{ .name = .sync_lock_test_and_set } },
    .{ "__sync_nand_and_fetch", .{ .name = .sync_nand_and_fetch } },
    .{ "__sync_or_and_fetch", .{ .name = .sync_or_and_fetch } },
    .{ "__sync_sub_and_fetch", .{ .name = .sync_sub_and_fetch } },
    .{ "__sync_synchronize", .{ .name = .sync_synchronize } },
    .{ "__sync_val_compare_and_swap", .{ .name = .sync_val_compare_and_swap } },
    .{ "__sync_xor_and_fetch", .{ .name = .sync_xor_and_fetch } },

    // __builtin_alloca_with_align is not currently implemented.
    // It is used in a run and a translate test to ensure that non-implemented
    // builtins are correctly demoted. If you implement __builtin_alloca_with_align,
    // please update the tests to use a different non-implemented builtin.
});

pub fn get(comp: *const aro.Compilation, name: []const u8) ?Builtin {
    if (map.get(name)) |builtin| return builtin;

    const info = comp.builtinFromName(name) orelse return null;
    const bare_name = if (info.attributes.lib_function_with_builtin_prefix)
        name["__builtin_".len..]
    else if (info.attributes.lib_function_without_prefix)
        name
    else
        return null;

    return .{
        .name = .c,
        .lib_name = std.meta.stringToEnum(LibFunction, bare_name) orelse return null,
    };
}
