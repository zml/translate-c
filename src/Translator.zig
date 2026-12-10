const std = @import("std");
const mem = std.mem;
const assert = std.debug.assert;
const CallingConvention = std.builtin.CallingConvention;

const aro = @import("aro");
const CToken = aro.Tokenizer.Token;
const Tree = aro.Tree;
const Node = Tree.Node;
const TokenIndex = Tree.TokenIndex;
const QualType = aro.QualType;
const Type = aro.TypeStore.Type;

const ast = @import("ast.zig");
const ZigNode = ast.Node;
const ZigTag = ZigNode.Tag;
const builtins = @import("builtins.zig");
const helpers = @import("helpers.zig");
const MacroTranslator = @import("MacroTranslator.zig");
const PatternList = @import("PatternList.zig");
const Scope = @import("Scope.zig");

const AnonymousRecordFieldNames = struct {
    pub const Key = struct {
        parent: QualType,
        field: QualType,
    };

    pub const Context = struct {
        pub fn hash(ctx: Context, key: Key) u64 {
            const auto_hash = std.hash_map.getAutoHashFn(Key, Context);
            return auto_hash(ctx, .{
                .parent = key.parent.unqualified(),
                .field = key.field.unqualified(),
            });
        }

        pub fn eql(ctx: Context, a: Key, b: Key) bool {
            const auto_eql = std.hash_map.getAutoEqlFn(Key, Context);
            return auto_eql(ctx, .{
                .parent = a.parent.unqualified(),
                .field = a.field.unqualified(),
            }, .{
                .parent = b.parent.unqualified(),
                .field = b.field.unqualified(),
            });
        }
    };
};

pub const QualTypeHashContext = struct {
    pub fn hash(ctx: QualTypeHashContext, key: QualType) u64 {
        const auto_hash = std.hash_map.getAutoHashFn(QualType, QualTypeHashContext);
        return auto_hash(ctx, key.unqualified());
    }

    pub fn eql(ctx: QualTypeHashContext, a: QualType, b: QualType) bool {
        const auto_eql = std.hash_map.getAutoEqlFn(QualType, QualTypeHashContext);
        return auto_eql(ctx, a.unqualified(), b.unqualified());
    }
};

/// Maximum byte length of a `bitpack struct(u{8*N})` backed by a Zig integer (`u65535`).
const max_bitpack_bytes: u64 = @divFloor(std.math.maxInt(u16), 8);

comptime {
    assert(max_bitpack_bytes * 8 <= std.math.maxInt(u16));
    assert((max_bitpack_bytes + 1) * 8 > std.math.maxInt(u16));
}

const BitfieldFieldKey = struct {
    record: QualType,
    field_index: u32,
};

const BitfieldFieldContext = struct {
    pub fn hash(ctx: BitfieldFieldContext, key: BitfieldFieldKey) u64 {
        const auto_hash = std.hash_map.getAutoHashFn(BitfieldFieldKey, BitfieldFieldContext);
        return auto_hash(ctx, .{
            .record = key.record.unqualified(),
            .field_index = key.field_index,
        });
    }

    pub fn eql(ctx: BitfieldFieldContext, a: BitfieldFieldKey, b: BitfieldFieldKey) bool {
        const auto_eql = std.hash_map.getAutoEqlFn(BitfieldFieldKey, BitfieldFieldContext);
        return auto_eql(ctx, .{
            .record = a.record.unqualified(),
            .field_index = a.field_index,
        }, .{
            .record = b.record.unqualified(),
            .field_index = b.field_index,
        });
    }
};

const BitfieldLocation = struct {
    /// Name of the enclosing field in the translated extern struct/union (e.g. "_bitfield_0" or
    /// the C field name in a union).
    storage_field_name: []const u8,
    kind: union(enum) {
        /// Direct field inside a `bitpack struct(uN)`.
        bitpack_struct: struct {
            field_name: []const u8,
        },
        /// Byte-array fallback `[L]u8` for indivisible non-ABI byte spans.
        byte_array: struct {
            rel_bit_offset: u64,
        },
    },
    bit_width: u32,
    chunk_byte_len: u64,
    is_bool: bool,
    signedness: std.builtin.Signedness,
};

const BitfieldSpec = struct {
    bit_width: u32,
    is_bool: bool,
    signedness: std.builtin.Signedness,
};

const BitfieldTruncateOptions = struct {
    type_mode: enum { inferred, explicit },
    val_is_typed: bool,
};

const BitfieldBytesMode = enum { by_value, by_address };

const BitfieldChunkField = struct {
    /// Name inside the `bitpack struct` (either the C bitfield name or `_pad_N`).
    name: []const u8,
    /// Index into `record_ty.fields`, or null for internal padding bits.
    c_field_index: ?u32,
    bit_width: u32,
    rel_bit_offset: u64,
    is_bool: bool,
    signedness: std.builtin.Signedness,
};

const BitfieldChunkInfo = struct {
    storage_field_name: []const u8,
    byte_offset: u64,
    byte_len: u64,
    storage_kind: enum { bitpack_struct, byte_array },
    /// Ordered in ascending `rel_bit_offset` (reversed when emitting on big-endian).
    sub_fields: []const BitfieldChunkField,
};

const RecordLayoutItem = union(enum) {
    regular: struct {
        c_field_index: u32,
        zig_field_name: []const u8,
    },
    bitfield_chunk: BitfieldChunkInfo,
    padding: struct {
        zig_field_name: []const u8,
        byte_len: u64,
    },
};

const NamedBitfield = struct {
    c_field_index: u32,
    name: []const u8,
    name_tok: TokenIndex,
    qt: QualType,
    c_type_node: ZigNode,
    offset_bits: u64,
    bit_width: u32,
    type_size_bytes: u64,
    is_bool: bool,
    signedness: std.builtin.Signedness,
    preceded_by_zero_width: bool,
};

const RegularFieldPlan = struct {
    c_field_index: u32,
    zig_field_name: []const u8,
    field_type: ZigNode,
    default_value: ?ZigNode,
    target_byte: u64,
    size_bytes: u64,
    nat_align: u32,
};

const StructRawItem = union(enum) {
    regular: RegularFieldPlan,
    bitfield_run: struct {
        start_idx: u32,
        len: u32,
    },
};

const BitfieldAtom = struct {
    start_byte: u64,
    end_byte: u64,
    first_bf: u32,
    bf_count: u32,
    max_ty_bytes: u64,
    preceded_by_zero_width: bool,
};

const BitfieldChunk = struct {
    start_byte: u64,
    end_byte: u64,
    first_bf: u32,
    bf_count: u32,
};

const PlannedField = struct {
    zig_field_name: []const u8,
    field_type: ZigNode,
    default_value: ?ZigNode,
    target_byte: u64,
    size_bytes: u64,
    nat_align: u32,
    force_explicit_align: bool,
    layout_item: RecordLayoutItem,
};

const PendingBitfield = struct {
    c_field_index: u32,
    name: []const u8,
    field_bits: u64,
    c_type_node: ZigNode,
    loc: BitfieldLocation,
};

const ChunkAlignInfo = struct {
    align_bytes: u32,
    force_explicit: bool,
};

pub const Error = std.mem.Allocator.Error;
pub const MacroProcessingError = Error || error{UnexpectedMacroToken};
pub const TypeError = Error || error{UnsupportedType};
pub const TransError = TypeError || error{ UnsupportedTranslation, SelfReferential };

/// Control when to treat a trailing array as a flexible array member.
/// Mirrors the -fstrict-flex-arrays=<n> compiler flag.
pub const StrictFlexArraysLevel = enum {
    /// Any trailing array member is a flexible array.
    @"0",
    /// Trailing arrays of size 0, 1, or undefined are flexible.
    @"1",
    /// Trailing arrays of size 0 or undefined are flexible (default).
    @"2",
    /// Only trailing arrays of undefined size are flexible.
    @"3",
};

const Translator = @This();

const GotoContext = struct {
    switch_label: []const u8,
    label_to_id: *const std.StringHashMapUnmanaged(u32),
    segment_count: u32,
    label_used: bool = false,
};

/// The C AST to be translated.
tree: *const Tree,
/// The compilation corresponding to the AST.
comp: *aro.Compilation,
/// The Preprocessor that produced the source for `tree`.
pp: *const aro.Preprocessor,

/// Should static functions be translated as `pub`.
pub_static: bool,
/// Should function bodies be translated.
func_bodies: bool,
/// Should macro names of literals be preserved.
keep_macro_literals: bool,
/// Should struct fields be default initialized.
default_init: bool,
/// Control when to treat a trailing array as a flexible array member.
strict_flex_arrays: StrictFlexArraysLevel,

gpa: mem.Allocator,
arena: mem.Allocator,

alias_list: Scope.AliasList,
global_scope: *Scope.Root,
/// Running number used for creating new unique identifiers.
mangle_count: u32 = 0,

/// Typedef decl to translated decl identifier.
typedef_decls: std.array_hash_map.Auto(Node.Index, []const u8) = .empty,
/// Enum, struct and union type to translated decl identifier.
container_types: std.array_hash_map.Auto(QualType, []const u8) = .empty,
/// Table of record decls that have been demoted to opaques.
opaque_demotes: std.HashMapUnmanaged(QualType, void, QualTypeHashContext, std.hash_map.default_max_load_percentage) = .empty,
/// Table of unnamed enums and records that are child types of typedefs.
unnamed_typedefs: std.HashMapUnmanaged(QualType, []const u8, QualTypeHashContext, std.hash_map.default_max_load_percentage) = .empty,
/// Table of anonymous record to generated field names.
anonymous_record_field_names: std.HashMapUnmanaged(
    AnonymousRecordFieldNames.Key,
    []const u8,
    AnonymousRecordFieldNames.Context,
    std.hash_map.default_max_load_percentage,
) = .empty,
/// Mapping from `(record_qt, field_index)` to lowered bitfield storage location.
bitfield_fields: std.HashMapUnmanaged(
    BitfieldFieldKey,
    BitfieldLocation,
    BitfieldFieldContext,
    std.hash_map.default_max_load_percentage,
) = .empty,
/// Emitted field layout for structs lowered with bitfields, used by `transStructInit`.
record_layout_items: std.HashMapUnmanaged(
    QualType,
    []const RecordLayoutItem,
    QualTypeHashContext,
    std.hash_map.default_max_load_percentage,
) = .empty,

/// This one is different than the root scope's name table. This contains
/// a list of names that we found by visiting all the top level decls without
/// translating them. The other maps are updated as we translate; this one is updated
/// up front in a pre-processing step.
global_names: std.array_hash_map.String(void) = .empty,

/// This is similar to `global_names`, but contains names which we would
/// *like* to use, but do not strictly *have* to if they are unavailable.
/// These are relevant to types, which ideally we would name like
/// 'struct_foo' with an alias 'foo', but if either of those names is taken,
/// may be mangled.
/// This is distinct from `global_names` so we can detect at a type
/// declaration whether or not the name is available.
weak_global_names: std.array_hash_map.String(void) = .empty,

/// Set of identifiers known to refer to typedef declarations.
/// Used when parsing macros.
typedefs: std.array_hash_map.String(void) = .empty,

/// The lhs lval of a compound assignment expression.
compound_assign_dummy: ?ZigNode = null,
/// Active labeled-switch goto context for the current function body.
goto_ctx: ?*GotoContext = null,

/// Set of variables whose initializers are currently being translated.
/// Used to detect self-referential initializers.
wip_var_inits: std.AutoHashMapUnmanaged(Node.Index, void) = .empty,

pub fn getMangle(t: *Translator) u32 {
    t.mangle_count += 1;
    return t.mangle_count;
}

/// Convert an `aro.Source.Location` to a 'file:line:column' string.
pub fn locStr(t: *Translator, loc: aro.Source.Location) ![]const u8 {
    const expanded = loc.expand(t.comp);
    const filename = expanded.path;

    const line = expanded.line_no;
    const col = expanded.col;

    return std.fmt.allocPrint(t.arena, "{s}:{d}:{d}", .{ filename, line, col });
}

fn finishExpr(
    t: *Translator,
    qt: QualType,
    used: ResultUsed,
    result: ZigNode,
) TransError!ZigNode {
    const used_as_bool = used.isBoolRes() orelse {
        return try ZigTag.discard.create(t.arena, .{ .should_skip = false, .value = result });
    };
    const is_bool = result.isBoolRes();
    if (used_as_bool == is_bool) return result;

    if (used_as_bool) {
        const sk = qt.scalarKind(t.comp);
        if (sk == .bool) return result;
        if (sk == .nullptr_t) {
            // node == null, always true
            return ZigTag.equal.create(t.arena, .{ .lhs = result, .rhs = .null_literal });
        }

        // Special case function pointers as @intFromPtr(expr) != 0
        if (qt.get(t.comp, .pointer)) |ptr_ty| if (ptr_ty.child.is(t.comp, .func)) {
            const ptr_node = if (result.tag() == .identifier)
                try ZigTag.address_of.create(t.arena, result)
            else
                result;
            const int_from_ptr = try ZigTag.int_from_ptr.create(t.arena, ptr_node);
            return ZigTag.not_equal.create(t.arena, .{ .lhs = int_from_ptr, .rhs = .zero_literal });
        };

        if (sk.isPointer()) {
            // node != null
            return ZigTag.not_equal.create(t.arena, .{ .lhs = result, .rhs = .null_literal });
        }
        assert(sk != .none);

        // node != 0
        return ZigTag.not_equal.create(t.arena, .{ .lhs = result, .rhs = .zero_literal });
    }

    const int_node = try ZigTag.int_from_bool.create(t.arena, result);
    if (used == .coerced) return int_node;

    return ZigTag.as.create(t.arena, .{ .lhs = .int, .rhs = int_node });
}

pub fn addTopLevelDecl(t: *Translator, name: []const u8, decl_node: ZigNode) !void {
    const gop = try t.global_scope.sym_table.getOrPut(t.gpa, name);
    if (gop.found_existing) return; // Any duplicate decls are equivalent
    gop.value_ptr.* = decl_node;
    try t.global_scope.nodes.append(t.gpa, decl_node);
}

fn fail(
    t: *Translator,
    err: anytype,
    source_loc: TokenIndex,
    comptime format: []const u8,
    args: anytype,
) (@TypeOf(err) || error{OutOfMemory}) {
    try t.warn(&t.global_scope.base, source_loc, format, args);
    return err;
}

pub fn failDecl(
    t: *Translator,
    scope: *Scope,
    tok_idx: TokenIndex,
    name: []const u8,
    comptime format: []const u8,
    args: anytype,
) Error!void {
    const loc = t.tree.tokens.items(.loc)[tok_idx];
    return t.failDeclExtra(scope, loc, name, format, args);
}

pub fn failDeclExtra(
    t: *Translator,
    scope: *Scope,
    loc: aro.Source.Location,
    name: []const u8,
    comptime format: []const u8,
    args: anytype,
) Error!void {
    // location
    // pub const name = @compileError(msg);
    const fail_msg = try std.fmt.allocPrint(t.arena, format, args);
    const fail_decl = try ZigTag.fail_decl.create(t.arena, .{
        .actual = name,
        .mangled = fail_msg,
        .local = scope.id != .root,
    });

    const str = try t.locStr(loc);
    const location_comment = try std.fmt.allocPrint(t.arena, "// {s}", .{str});
    const loc_node = try ZigTag.warning.create(t.arena, location_comment);

    if (scope.id == .root) {
        try t.addTopLevelDecl(name, fail_decl);
        try scope.appendNode(loc_node);
    } else {
        try scope.appendNode(fail_decl);
        try scope.appendNode(loc_node);

        const bs = try scope.findBlockScope(t);
        try bs.discardVariable(name);
    }
}

fn warn(t: *Translator, scope: *Scope, tok_idx: TokenIndex, comptime format: []const u8, args: anytype) !void {
    const loc = t.tree.tokens.items(.loc)[tok_idx];
    const str = try t.locStr(loc);
    const value = try std.fmt.allocPrint(t.arena, "// {s}: warning: " ++ format, .{str} ++ args);
    try scope.appendNode(try ZigTag.warning.create(t.arena, value));
}

pub const Options = struct {
    gpa: mem.Allocator,
    comp: *aro.Compilation,
    pp: *const aro.Preprocessor,
    tree: *const aro.Tree,
    module_libs: bool,
    pub_static: bool,
    func_bodies: bool,
    keep_macro_literals: bool,
    default_init: bool,
    strict_flex_arrays: StrictFlexArraysLevel,
};

pub fn translate(options: Options) mem.Allocator.Error![]u8 {
    const gpa = options.gpa;
    var arena_allocator = std.heap.ArenaAllocator.init(gpa);
    defer arena_allocator.deinit();
    const arena = arena_allocator.allocator();

    var translator: Translator = .{
        .gpa = gpa,
        .arena = arena,
        .alias_list = .empty,
        .global_scope = try arena.create(Scope.Root),
        .comp = options.comp,
        .pp = options.pp,
        .tree = options.tree,
        .pub_static = options.pub_static,
        .func_bodies = options.func_bodies,
        .keep_macro_literals = options.keep_macro_literals,
        .default_init = options.default_init,
        .strict_flex_arrays = options.strict_flex_arrays,
    };
    translator.global_scope.* = Scope.Root.init(&translator);
    defer {
        translator.typedef_decls.deinit(gpa);
        translator.container_types.deinit(gpa);
        translator.alias_list.deinit(gpa);
        translator.global_names.deinit(gpa);
        translator.weak_global_names.deinit(gpa);
        translator.opaque_demotes.deinit(gpa);
        translator.unnamed_typedefs.deinit(gpa);
        translator.anonymous_record_field_names.deinit(gpa);
        translator.bitfield_fields.deinit(gpa);
        translator.record_layout_items.deinit(gpa);
        translator.typedefs.deinit(gpa);
        translator.global_scope.deinit();
        translator.wip_var_inits.deinit(gpa);
    }

    try translator.prepopulateGlobalNameTable();
    try translator.transTopLevelDecls();

    // Insert empty line before macros.
    try translator.global_scope.nodes.append(gpa, try ZigTag.warning.create(arena, "\n"));

    try translator.transMacros();

    for (translator.alias_list.items) |alias| {
        if (!translator.global_scope.sym_table.contains(alias.alias)) {
            const node = try ZigTag.alias.create(arena, .{ .actual = alias.alias, .mangled = alias.name });
            try translator.addTopLevelDecl(alias.alias, node);
        }
    }

    try translator.global_scope.processContainerMemberFns();

    var allocating: std.Io.Writer.Allocating = .init(gpa);
    defer allocating.deinit();

    allocating.writer.writeAll(
        \\const __root = @This();
        \\
    ) catch return error.OutOfMemory;

    if (options.module_libs) {
        allocating.writer.writeAll(
            \\pub const __builtin = @import("c_builtins");
            \\pub const __helpers = @import("helpers");
            \\
            \\
        ) catch return error.OutOfMemory;
    } else {
        allocating.writer.writeAll(
            \\pub const __builtin = @import("c_builtins.zig");
            \\pub const __helpers = @import("helpers.zig");
            \\
            \\
        ) catch return error.OutOfMemory;
    }

    var zig_ast = try ast.render(gpa, translator.global_scope.nodes.items);
    defer {
        gpa.free(zig_ast.source);
        zig_ast.deinit(gpa);
    }
    zig_ast.render(gpa, &allocating.writer, .{}) catch return error.OutOfMemory;
    return allocating.toOwnedSlice();
}

fn prepopulateGlobalNameTable(t: *Translator) !void {
    for (t.tree.root_decls.items) |decl| {
        switch (decl.get(t.tree)) {
            .typedef => |typedef_decl| {
                const decl_name = t.tree.tokSlice(typedef_decl.name_tok);
                try t.global_names.put(t.gpa, decl_name, {});

                // Check for typedefs with unnamed enum/record child types.
                const base = typedef_decl.qt.base(t.comp);
                switch (base.type) {
                    .@"enum" => |enum_ty| {
                        if (enum_ty.name.lookup(t.comp)[0] != '(') continue;
                    },
                    .@"struct", .@"union" => |record_ty| {
                        if (record_ty.name.lookup(t.comp)[0] != '(') continue;
                    },
                    else => continue,
                }

                const gop = try t.unnamed_typedefs.getOrPut(t.gpa, base.qt);
                if (gop.found_existing) {
                    // One typedef can declare multiple names.
                    // Don't put this one in `decl_table` so it's processed later.
                    continue;
                }
                gop.value_ptr.* = decl_name;
                try t.typedef_decls.put(t.gpa, decl, decl_name);
                try t.typedefs.put(t.gpa, decl_name, {});
            },

            .struct_decl,
            .union_decl,
            .struct_forward_decl,
            .union_forward_decl,
            .enum_decl,
            .enum_forward_decl,
            => {
                const decl_qt = decl.qt(t.tree);
                const prefix, const name = switch (decl_qt.base(t.comp).type) {
                    .@"struct" => |struct_ty| .{ "struct", struct_ty.name.lookup(t.comp) },
                    .@"union" => |union_ty| .{ "union", union_ty.name.lookup(t.comp) },
                    .@"enum" => |enum_ty| .{ "enum", enum_ty.name.lookup(t.comp) },
                    else => unreachable,
                };
                const prefixed_name = try std.fmt.allocPrint(t.arena, "{s}_{s}", .{ prefix, name });
                // `name` and `prefixed_name` are the preferred names for this type.
                // However, we can name it anything else if necessary, so these are "weak names".
                try t.weak_global_names.ensureUnusedCapacity(t.gpa, 2);
                t.weak_global_names.putAssumeCapacity(name, {});
                t.weak_global_names.putAssumeCapacity(prefixed_name, {});
            },

            .function, .variable => {
                const decl_name = t.tree.tokSlice(decl.tok(t.tree));
                try t.global_names.put(t.gpa, decl_name, {});
            },
            .static_assert => {},
            .empty_decl => {},
            .global_asm => {},
            else => unreachable,
        }
    }

    for (t.pp.defines.keys(), t.pp.defines.values()) |name, macro| {
        if (macro.isBuiltin()) continue;
        if (!t.isSelfDefinedMacro(name, macro)) {
            try t.global_names.put(t.gpa, name, {});
        }
    }
}

/// Determines whether macro is of the form: `#define FOO FOO` (Possibly with trailing tokens)
/// Macros of this form will not be translated.
fn isSelfDefinedMacro(t: *Translator, name: []const u8, macro: aro.Preprocessor.Macro) bool {
    if (macro.is_func) return false;

    if (macro.tokens.len < 1) return false;
    const first_tok = macro.tokens[0];

    const source = t.comp.getSource(macro.loc.id);
    const slice = source.buf[first_tok.start..first_tok.end];

    return std.mem.eql(u8, name, slice);
}

fn unparenNode(t: *const Translator, node: Node.Index, comptime target: std.meta.Tag(Node)) ?struct { @FieldType(Node, @tagName(target)), Node.Index } {
    var cur = node;
    while (true) switch (cur.get(t.tree)) {
        .paren_expr => |paren_expr| cur = paren_expr.operand,
        .generic_expr => |generic| cur = generic.chosen,
        .generic_association_expr => |generic| cur = generic.expr,
        .generic_default_expr => |generic| cur = generic.expr,
        target => |payload| return .{ payload, cur },
        else => return null,
    };
}

// =======================
// Declaration translation
// =======================

fn transTopLevelDecls(t: *Translator) !void {
    for (t.tree.root_decls.items) |decl| {
        try t.transDecl(&t.global_scope.base, decl);
    }
}

fn transDecl(t: *Translator, scope: *Scope, decl: Node.Index) !void {
    switch (decl.get(t.tree)) {
        .typedef => |typedef_decl| {
            // Implicit typedefs are translated only if referenced.
            if (typedef_decl.implicit) return;
            try t.transTypeDef(scope, decl);
        },

        .struct_decl, .union_decl => |record_decl| {
            try t.transRecordDecl(scope, record_decl.container_qt);
        },

        .struct_forward_decl, .union_forward_decl => |record_decl| {
            if (record_decl.definition) |some| {
                return t.transDecl(scope, some);
            }
            try t.transRecordDecl(scope, record_decl.container_qt);
        },

        .enum_decl => |enum_decl| {
            try t.transEnumDecl(scope, enum_decl.container_qt);
        },

        .enum_forward_decl => |enum_decl| {
            if (enum_decl.definition) |some| {
                return t.transDecl(scope, some);
            }
            try t.transEnumDecl(scope, enum_decl.container_qt);
        },

        .enum_field,
        .record_field,
        => return,

        .function => |function| {
            // If there is going to be a definition later, wait until we reach it before
            // generating it. This works because Zig has order independent analysis and
            // is fine with the definition appearing later. However, since C has order
            // dependent analysis, we cannot safely emit the definition yet, since we
            // first need to translate any declarations that appear before the definition.
            if (function.definition == null) {
                try t.transFnDecl(scope, function, decl);
            }
        },

        .variable => |variable| {
            if (variable.definition != null) return;
            // `transDecl` only runs at root scope where `transVarDecl` demotes failures
            // via `failDecl` instead of returning `TransError` variants.
            assert(scope.id == .root);
            t.transVarDecl(scope, variable, decl) catch |err| switch (err) {
                error.OutOfMemory => |e| return e,
                error.UnsupportedTranslation,
                error.UnsupportedType,
                error.SelfReferential,
                => unreachable,
            };
        },
        .static_assert => |static_assert| {
            try t.transStaticAssert(&t.global_scope.base, static_assert);
        },
        .global_asm => |global_asm| {
            try t.transGlobalAsm(&t.global_scope.base, global_asm);
        },
        .empty_decl => {},
        else => unreachable,
    }
}

pub const builtin_typedef_map = std.StaticStringMap(ZigNode).initComptime(.{
    .{ "uint8_t", ZigNode.u8 },
    .{ "int8_t", ZigNode.i8 },
    .{ "uint16_t", ZigNode.u16 },
    .{ "int16_t", ZigNode.i16 },
    .{ "uint24_t", ZigNode.u24 },
    .{ "int24_t", ZigNode.i24 },
    .{ "uint32_t", ZigNode.u32 },
    .{ "int32_t", ZigNode.i32 },
    .{ "uint48_t", ZigNode.u48 },
    .{ "int48_t", ZigNode.i48 },
    .{ "uint64_t", ZigNode.u64 },
    .{ "int64_t", ZigNode.i64 },
    .{ "intptr_t", ZigNode.isize },
    .{ "uintptr_t", ZigNode.usize },
    .{ "ssize_t", ZigNode.isize },
    .{ "size_t", ZigNode.usize },
});

fn transTypeDef(t: *Translator, scope: *Scope, typedef_node: Node.Index) Error!void {
    const typedef_decl = typedef_node.get(t.tree).typedef;
    if (t.typedef_decls.get(typedef_node)) |_|
        return; // Avoid processing this decl twice

    const toplevel = scope.id == .root;
    const bs: *Scope.Block = if (!toplevel) try scope.findBlockScope(t) else undefined;

    var name: []const u8 = t.tree.tokSlice(typedef_decl.name_tok);
    try t.typedefs.put(t.gpa, name, {});

    if (builtin_typedef_map.get(name)) |builtin| {
        if (toplevel) try t.addTopLevelDecl(
            name,
            try ZigTag.pub_var_simple.create(t.arena, .{
                .name = name,
                .init = builtin,
            }),
        );

        return;
    }
    if (!toplevel) name = try bs.makeMangledName(name);
    try t.typedef_decls.putNoClobber(t.gpa, typedef_node, name);

    const typedef_loc = typedef_decl.name_tok;
    const init_node = t.transType(scope, typedef_decl.qt, typedef_loc) catch |err| switch (err) {
        error.UnsupportedType => {
            return t.failDecl(scope, typedef_loc, name, "unable to resolve typedef child type", .{});
        },
        error.OutOfMemory => |e| return e,
    };

    const payload = try t.arena.create(ast.Payload.SimpleVarDecl);
    payload.* = .{
        .base = .{ .tag = if (toplevel) .pub_var_simple else .var_simple },
        .data = .{
            .name = name,
            .init = init_node,
        },
    };
    const node = ZigNode.initPayload(&payload.base);

    if (toplevel) {
        try t.addTopLevelDecl(name, node);
    } else {
        try scope.appendNode(node);
        try bs.discardVariable(name);
    }
}

fn mangleWeakGlobalName(t: *Translator, want_name: []const u8) Error![]const u8 {
    var cur_name = want_name;

    if (!t.weak_global_names.contains(want_name)) {
        // This type wasn't noticed by the name detection pass, so nothing has been treating this as
        // a weak global name. We must mangle it to avoid conflicts with locals.
        cur_name = try std.fmt.allocPrint(t.arena, "{s}_{d}", .{ want_name, t.getMangle() });
    }

    while (t.global_names.contains(cur_name)) {
        cur_name = try std.fmt.allocPrint(t.arena, "{s}_{d}", .{ want_name, t.getMangle() });
    }
    return cur_name;
}

fn transRecordDecl(t: *Translator, scope: *Scope, record_qt: QualType) Error!void {
    const base = record_qt.base(t.comp);
    const record_ty: Type.Record = switch (base.type) {
        .@"struct", .@"union" => |record_ty| record_ty,
        else => unreachable,
    };

    if (t.container_types.get(base.qt.unqualified())) |_|
        return; // Avoid processing this decl twice

    const toplevel = scope.id == .root;
    const bs: *Scope.Block = if (!toplevel) try scope.findBlockScope(t) else undefined;

    const container_kind: ZigTag = if (base.type == .@"union") .@"union" else .@"struct";
    const container_kind_name = @tagName(container_kind);

    var bare_name = record_ty.name.lookup(t.comp);
    var is_unnamed = false;
    var name = bare_name;

    if (t.unnamed_typedefs.get(base.qt)) |typedef_name| {
        bare_name = typedef_name;
        name = typedef_name;
    } else {
        if (record_ty.isAnonymous(t.comp)) {
            bare_name = try std.fmt.allocPrint(t.arena, "unnamed_{d}", .{t.getMangle()});
            is_unnamed = true;
        }
        name = try std.fmt.allocPrint(t.arena, "{s}_{s}", .{ container_kind_name, bare_name });
        if (toplevel and !is_unnamed) {
            name = try t.mangleWeakGlobalName(name);
        }
    }
    if (!toplevel) name = try bs.makeMangledName(name);
    try t.container_types.putNoClobber(t.gpa, base.qt.unqualified(), name);

    const is_pub = toplevel and !is_unnamed and !mem.eql(u8, name, "panic");
    const init_node: ZigNode = init: {
        if (record_ty.layout == null) {
            try t.opaque_demotes.put(t.gpa, base.qt, {});
            break :init .opaque_literal;
        }

        if (t.hasUnsupportedRecordAttr(record_ty)) {
            const warn_loc = if (record_ty.decl_node.unpack()) |decl_node|
                decl_node.tok(t.tree)
            else
                0;
            break :init try t.demoteRecordToOpaque(
                scope,
                base.qt,
                warn_loc,
                container_kind_name,
                "has scalar_storage_order attribute",
            );
        }

        const has_bitfield = for (record_ty.fields) |field| {
            if (field.bit_width != .null) break true;
        } else false;

        if (has_bitfield) {
            break :init switch (container_kind) {
                .@"struct" => try t.transStructWithBitfields(scope, base.qt, record_ty),
                .@"union" => try t.transUnionWithBitfields(scope, base.qt, record_ty),
                else => unreachable,
            };
        }

        var fields: std.ArrayList(ast.Payload.Container.Field) = .empty;
        defer fields.deinit(t.gpa);
        try fields.ensureUnusedCapacity(t.gpa, record_ty.fields.len);

        var functions: std.ArrayList(ZigNode) = .empty;
        defer functions.deinit(t.gpa);

        const head_field_alignment = t.headFieldAlignment(record_ty);
        var unnamed_field_count: u32 = 0;
        for (record_ty.fields, 0..) |field, field_index| {
            const field_loc = field.name_tok;

            var field_name = field.name.lookup(t.comp);
            if (field.name_tok == 0) {
                field_name = try std.fmt.allocPrint(t.arena, "unnamed_{d}", .{unnamed_field_count});
                unnamed_field_count += 1;
                try t.anonymous_record_field_names.put(t.gpa, .{
                    .parent = base.qt,
                    .field = field.qt,
                }, field_name);
            }

            const field_type = field_type: {
                // Check if this is a flexible array member.
                flexible: {
                    if (field_index != record_ty.fields.len - 1 and container_kind != .@"union") break :flexible;
                    const array_ty = field.qt.get(t.comp, .array) orelse break :flexible;
                    if (!t.isFlexibleArrayLen(array_ty.len)) break :flexible;
                    if (t.fieldContainsVector(array_ty.elem)) {
                        try t.opaque_demotes.put(t.gpa, base.qt, {});
                        try t.warn(
                            scope,
                            field.name_tok,
                            "{s} demoted to opaque type - flexible array member of vectors {s}",
                            .{ container_kind_name, field_name },
                        );
                        break :init .opaque_literal;
                    }

                    const elem_type = t.transType(scope, array_ty.elem, field_loc) catch |err| switch (err) {
                        error.UnsupportedType => break :flexible,
                        else => |e| return e,
                    };
                    const backing_array_len: usize = switch (array_ty.len) {
                        .fixed => |n| @intCast(n),
                        else => 0,
                    };
                    const backing_array = try ZigTag.array_type.create(t.arena, .{ .len = backing_array_len, .elem_type = elem_type });

                    const member_name = field_name;
                    field_name = try std.fmt.allocPrint(t.arena, "_{s}", .{field_name});

                    const member = try t.createFlexibleMemberFn(member_name, field_name);
                    try functions.append(t.gpa, member);

                    break :field_type backing_array;
                }

                break :field_type t.transRecordFieldType(
                    scope,
                    field.qt,
                    field_loc,
                ) catch |err| switch (err) {
                    error.UnsupportedType => {
                        try t.opaque_demotes.put(t.gpa, base.qt, {});
                        try t.warn(scope, field.name_tok, "{s} demoted to opaque type - unable to translate type of field {s}", .{
                            container_kind_name,
                            field_name,
                        });
                        break :init .opaque_literal;
                    },
                    else => |e| return e,
                };
            };

            // Demote record to opaque if it contains an opaque field
            if (t.typeWasDemotedToOpaque(field.qt)) {
                try t.opaque_demotes.put(t.gpa, base.qt, {});
                try t.warn(scope, field_loc, "{s} demoted to opaque type - has opaque field", .{container_kind_name});
                break :init .opaque_literal;
            }

            // C99 introduced designated initializers for structs. Omitted fields are implicitly
            // initialized to zero. Some C APIs are designed with this in mind. Defaulting to zero
            // values for translated struct fields permits Zig code to comfortably use such an API.
            const default_value = if (t.default_init and container_kind == .@"struct")
                try t.createZeroValueNode(field.qt, field_type, .coercedTo(t, field.qt))
            else
                null;

            fields.appendAssumeCapacity(.{
                .name = field_name,
                .type = field_type,
                .alignment = t.alignmentForField(record_ty, head_field_alignment, field_index),
                .default_value = default_value,
            });
        }

        // A record is empty if it has no fields or only flexible array fields.
        if (record_ty.fields.len == functions.items.len and
            t.comp.target.os.tag == .windows and t.comp.target.abi == .msvc)
        {
            // In MSVC empty records have the same size as their alignment.
            const padding_bits = record_ty.layout.?.size_bits;
            const alignment_bits = record_ty.layout.?.field_alignment_bits;

            try fields.append(t.gpa, .{
                .name = "_padding",
                .type = try ZigTag.type.create(t.arena, try std.fmt.allocPrint(t.arena, "u{d}", .{padding_bits})),
                .alignment = @divExact(alignment_bits, 8),
                .default_value = if (t.default_init and container_kind == .@"struct")
                    .zero_literal
                else
                    null,
            });
        }

        const container_payload = try t.arena.create(ast.Payload.Container);
        container_payload.* = .{
            .base = .{ .tag = container_kind },
            .data = .{
                .layout = .@"extern",
                .fields = try t.arena.dupe(ast.Payload.Container.Field, fields.items),
                .decls = try t.arena.dupe(ZigNode, functions.items),
            },
        };
        break :init ZigNode.initPayload(&container_payload.base);
    };

    const payload = try t.arena.create(ast.Payload.SimpleVarDecl);
    payload.* = .{
        .base = .{ .tag = if (is_pub) .pub_var_simple else .var_simple },
        .data = .{
            .name = name,
            .init = init_node,
        },
    };
    const node = ZigNode.initPayload(&payload.base);
    if (toplevel) {
        try t.addTopLevelDecl(name, node);
        // Only add the alias if the name is available *and* it was caught by
        // name detection. Don't bother performing a weak mangle, since a
        // mangled name is of no real use here.
        if (!is_unnamed and !t.global_names.contains(bare_name) and t.weak_global_names.contains(bare_name))
            try t.alias_list.append(t.gpa, .{ .alias = bare_name, .name = name });
        try t.global_scope.container_member_fns_map.put(t.gpa, record_qt, .{
            .container_decl_ptr = &payload.data.init,
        });
    } else {
        try scope.appendNode(node);
        try bs.discardVariable(name);
    }
}

fn hasUnsupportedRecordAttr(t: *const Translator, record_ty: Type.Record) bool {
    return t.tree.attr_map.hasAttribute(record_ty.decl_node, .scalar_storage_order);
}

fn isValidRecordLayout(layout: Type.Record.Layout) bool {
    if (layout.size_bits % 8 != 0) return false;
    if (layout.pointer_alignment_bits == 0) return false;
    if (layout.pointer_alignment_bits % 8 != 0) return false;
    return std.math.isPowerOfTwo(@divExact(layout.pointer_alignment_bits, 8));
}

fn demoteRecordToOpaque(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    warn_loc: TokenIndex,
    kind_name: []const u8,
    reason: []const u8,
) Error!ZigNode {
    assert(kind_name.len > 0);
    assert(reason.len > 0);
    try t.opaque_demotes.put(t.gpa, record_base_qt, {});
    try t.warn(scope, warn_loc, "{s} demoted to opaque type - {s}", .{ kind_name, reason });
    return .opaque_literal;
}

fn isAbiBitfieldChunkBytes(byte_len: u64) bool {
    return switch (byte_len) {
        1, 2, 4, 8, 16 => true,
        else => false,
    };
}

fn nextAbiBitfieldChunkBytes(byte_len: u64) ?u64 {
    assert(byte_len > 0);
    if (byte_len <= 1) return 1;
    if (byte_len <= 2) return 2;
    if (byte_len <= 4) return 4;
    if (byte_len <= 8) return 8;
    if (byte_len <= 16) return 16;
    return null;
}

fn bitsToBytesCeil(bits: u64) u64 {
    return std.math.divCeil(u64, bits, 8) catch unreachable;
}

fn nextUniqueName(
    t: *Translator,
    used_names: *std.StringHashMapUnmanaged(void),
    prefix: []const u8,
    counter: *u32,
) Error![]const u8 {
    assert(prefix.len > 0);
    // By pigeonhole principle, at most `used_names.count() + 1` candidates are needed.
    const max_attempts = used_names.count() + 1;
    for (0..max_attempts) |_| {
        const candidate = try std.fmt.allocPrint(t.arena, "{s}_{d}", .{ prefix, counter.* });
        counter.* += 1;
        const gop = try used_names.getOrPut(t.gpa, candidate);
        if (!gop.found_existing) {
            return candidate;
        }
    }
    unreachable;
}

/// Returns the natural alignment (and whether an explicit `align(...)` qualifier is needed) of a
/// `bitpack struct(u{8*byte_len})` field inside an `extern struct` on the target architecture.
/// On `<64`-bit targets, Zig's `@alignOf(u64)` can differ from C's `alignof(long long)`, and for
/// 16-byte chunks `@alignOf(u128)` varies across ABIs, so explicit alignment is always emitted.
fn bitpackChunkNaturalAlign(t: *const Translator, byte_len: u64) ChunkAlignInfo {
    assert(isAbiBitfieldChunkBytes(byte_len));
    return switch (byte_len) {
        1 => .{ .align_bytes = 1, .force_explicit = false },
        2 => blk: {
            const align_bytes: u32 = @intCast(t.comp.target.cTypeAlignment(.short));
            break :blk .{ .align_bytes = align_bytes, .force_explicit = align_bytes != 2 };
        },
        4 => blk: {
            const align_bytes: u32 = @intCast(t.comp.target.cTypeAlignment(.int));
            break :blk .{ .align_bytes = align_bytes, .force_explicit = align_bytes != 4 };
        },
        8 => .{
            .align_bytes = @intCast(t.comp.target.cTypeAlignment(.longlong)),
            .force_explicit = t.comp.target.ptrBitWidth() < 64,
        },
        16 => .{ .align_bytes = 16, .force_explicit = true },
        else => unreachable,
    };
}

/// Returns the primitive Zig integer or bool type corresponding to a C bitfield's declared type.
/// Using primitive types ensures container-level accessor functions cannot suffer identifier
/// shadowing from sibling struct declarations. Inline enum declarations are still emitted so their
/// enumerator constants remain in scope.
fn transBitfieldCType(
    t: *Translator,
    scope: *Scope,
    qt: QualType,
    source_loc: TokenIndex,
) TypeError!ZigNode {
    const base = qt.base(t.comp);
    return loop: switch (base.type) {
        .bool => .bool,
        .int => |int_ty| switch (int_ty) {
            .char => if (t.comp.langopts.char_signedness_override) |sign| switch (sign) {
                .unsigned => .u8,
                .signed => .i8,
            } else .char,
            .schar => .i8,
            .uchar => .u8,
            .short => .short,
            .ushort => .ushort,
            .int => .int,
            .uint => .uint,
            .long => .long,
            .ulong => .ulong,
            .long_long => .longlong,
            .ulong_long => .ulonglong,
            .int128 => .i128,
            .uint128 => .u128,
            .int24 => .i24,
            .uint24 => .u24,
        },
        .bit_int => |bit_int_ty| {
            if (bit_int_ty.bits == 0 or bit_int_ty.bits > std.math.maxInt(u16)) {
                return t.fail(
                    error.UnsupportedType,
                    source_loc,
                    "unsupported _BitInt width: {d}",
                    .{bit_int_ty.bits},
                );
            }
            const prefix: []const u8 = if (bit_int_ty.signedness == .signed) "i" else "u";
            const ty_name = try std.fmt.allocPrint(t.arena, "{s}{d}", .{ prefix, bit_int_ty.bits });
            break :loop ZigTag.type.create(t.arena, ty_name);
        },
        .@"enum" => |enum_ty| {
            var trans_scope = scope;
            if (!enum_ty.isAnonymous(t.comp)) {
                if (t.weak_global_names.contains(enum_ty.name.lookup(t.comp))) {
                    trans_scope = &t.global_scope.base;
                }
            }
            try t.transEnumDecl(trans_scope, base.qt);
            const tag_ty = enum_ty.tag orelse break :loop .int;
            continue :loop tag_ty.base(t.comp).type;
        },
        else => t.fail(
            error.UnsupportedType,
            source_loc,
            "unsupported bitfield type: '{s}'",
            .{try t.getTypeStr(qt)},
        ),
    };
}

fn createBitfieldStorageFieldType(
    t: *Translator,
    bit_width: u32,
    is_bool: bool,
    sign: std.builtin.Signedness,
) Error!ZigNode {
    assert(bit_width > 0);
    assert(bit_width <= std.math.maxInt(u16));
    if (is_bool and bit_width == 1) return .bool;
    const prefix: []const u8 = if (!is_bool and sign == .signed) "i" else "u";
    const type_name = try std.fmt.allocPrint(t.arena, "{s}{d}", .{ prefix, bit_width });
    return ZigTag.type.create(t.arena, type_name);
}

fn buildBitpackStructType(
    t: *Translator,
    byte_len: u64,
    sub_fields: []const BitfieldChunkField,
    options: struct { default_init_all: bool },
) Error!ZigNode {
    assert(byte_len > 0);
    assert(byte_len <= max_bitpack_bytes);
    assert(sub_fields.len > 0);

    const is_big_endian = t.comp.target.cpu.arch.endian() == .big;
    const bp_fields = try t.arena.alloc(ast.Payload.Container.Field, sub_fields.len);
    var total_bits: u64 = 0;

    for (0..sub_fields.len) |idx| {
        const src_idx = if (is_big_endian) sub_fields.len - 1 - idx else idx;
        const sf = &sub_fields[src_idx];
        assert(sf.bit_width > 0);
        total_bits += sf.bit_width;

        const sf_type = if (sf.c_field_index == null) blk: {
            const name = try std.fmt.allocPrint(t.arena, "u{d}", .{sf.bit_width});
            break :blk try ZigTag.type.create(t.arena, name);
        } else try t.createBitfieldStorageFieldType(sf.bit_width, sf.is_bool, sf.signedness);

        const default_val: ?ZigNode = if (sf.c_field_index == null)
            .zero_literal
        else if (options.default_init_all) blk: {
            break :blk if (sf.is_bool and sf.bit_width == 1) .false_literal else .zero_literal;
        } else null;

        bp_fields[idx] = .{
            .name = sf.name,
            .type = sf_type,
            .alignment = null,
            .default_value = default_val,
        };
    }
    assert(total_bits == byte_len * 8);

    const container_payload = try t.arena.create(ast.Payload.Container);
    container_payload.* = .{
        .base = .{ .tag = .@"struct" },
        .data = .{
            .layout = .@"bitpack",
            .backing_int = @intCast(byte_len * 8),
            .fields = bp_fields,
            .decls = &.{},
        },
    };
    return ZigNode.initPayload(&container_payload.base);
}

fn createBitfieldStorageAccess(
    t: *Translator,
    lhs: ZigNode,
    loc: *const BitfieldLocation,
) Error!ZigNode {
    assert(loc.storage_field_name.len > 0);
    assert(loc.bit_width > 0);
    return ZigTag.field_access.create(t.arena, .{
        .lhs = lhs,
        .field_name = loc.storage_field_name,
    });
}

fn createBitfieldWriteCall(
    t: *Translator,
    storage_access: ZigNode,
    loc: *const BitfieldLocation,
    field_c_type: ZigNode,
    val_node: ZigNode,
) Error!ZigNode {
    assert(loc.kind == .byte_array);
    const ba = loc.kind.byte_array;
    assert(loc.bit_width > 0);
    assert(ba.rel_bit_offset + loc.bit_width <= loc.chunk_byte_len * 8);

    const bytes_ptr = try ZigTag.address_of.create(t.arena, storage_access);
    return t.createHelperCallNode(.writeBitfield, &.{
        field_c_type,
        try t.createNumberNode(ba.rel_bit_offset),
        try t.createNumberNode(loc.bit_width),
        bytes_ptr,
        val_node,
    });
}

fn createBitfieldTruncatedValue(
    t: *Translator,
    field_bits: u64,
    field_c_type: ZigNode,
    spec: BitfieldSpec,
    val_node: ZigNode,
    opts: BitfieldTruncateOptions,
) Error!ZigNode {
    assert(spec.bit_width > 0);
    assert(spec.bit_width <= std.math.maxInt(u16));
    if (spec.is_bool) assert(spec.signedness == .unsigned);

    if (spec.is_bool) {
        if (spec.bit_width == 1) return val_node;
        const int_val = try ZigTag.int_from_bool.create(t.arena, val_node);
        return switch (opts.type_mode) {
            .inferred => int_val,
            .explicit => ZigTag.as.create(t.arena, .{
                .lhs = try t.createBitfieldStorageFieldType(spec.bit_width, true, .unsigned),
                .rhs = int_val,
            }),
        };
    }

    assert(field_bits > 0);
    if (spec.bit_width >= field_bits) {
        return switch (opts.type_mode) {
            .inferred => val_node,
            .explicit => ZigTag.as.create(t.arena, .{
                .lhs = try t.createBitfieldStorageFieldType(spec.bit_width, false, spec.signedness),
                .rhs = val_node,
            }),
        };
    }

    // Ensure `@truncate` never receives untyped `comptime_int` (literals or char-literal macros).
    const needs_as = switch (val_node.tag()) {
        .integer_literal, .zero_literal, .one_literal, .negate, .char_literal => true,
        .identifier => !opts.val_is_typed,
        else => false,
    };
    const typed_val = if (needs_as)
        try ZigTag.as.create(t.arena, .{ .lhs = field_c_type, .rhs = val_node })
    else
        val_node;
    const truncated = try ZigTag.truncate.create(t.arena, typed_val);
    return switch (opts.type_mode) {
        .inferred => truncated,
        .explicit => ZigTag.as.create(t.arena, .{
            .lhs = try t.createBitfieldStorageFieldType(spec.bit_width, false, spec.signedness),
            .rhs = truncated,
        }),
    };
}

fn createBitfieldWidenedValue(
    t: *Translator,
    loc: *const BitfieldLocation,
    field_bits: u64,
    field_c_type: ZigNode,
    raw_bf_val: ZigNode,
) Error!ZigNode {
    assert(loc.bit_width > 0);
    assert(loc.bit_width <= loc.chunk_byte_len * 8);

    if (loc.is_bool) {
        if (loc.bit_width == 1) return raw_bf_val;
        // Wrap in `@as(bool, ...)` so `isBoolRes()` is false: otherwise `finishExpr` in
        // `.used_non_bool` contexts (such as `(int)s.flag`) would wrap `.not_equal` in
        // `@as(c_int, @intFromBool(...))` and break downstream `@intFromBool` casts.
        const neq = try t.createBinOpNode(.not_equal, raw_bf_val, .zero_literal);
        return ZigTag.as.create(t.arena, .{ .lhs = .bool, .rhs = neq });
    }
    assert(field_bits > 0);
    const widened = if (loc.bit_width > field_bits)
        try ZigTag.truncate.create(t.arena, raw_bf_val)
    else
        raw_bf_val;
    return ZigTag.as.create(t.arena, .{ .lhs = field_c_type, .rhs = widened });
}

fn createBitfieldReadExpr(
    t: *Translator,
    lhs: ZigNode,
    loc: *const BitfieldLocation,
    field_bits: u64,
    field_c_type: ZigNode,
    bytes_mode: BitfieldBytesMode,
) Error!ZigNode {
    const storage_access = try t.createBitfieldStorageAccess(lhs, loc);
    switch (loc.kind) {
        .bitpack_struct => |bp| {
            assert(bp.field_name.len > 0);
            const bf_access = try ZigTag.field_access.create(t.arena, .{
                .lhs = storage_access,
                .field_name = bp.field_name,
            });
            return t.createBitfieldWidenedValue(loc, field_bits, field_c_type, bf_access);
        },
        .byte_array => |ba| {
            assert(ba.rel_bit_offset + loc.bit_width <= loc.chunk_byte_len * 8);
            const bytes_arg = switch (bytes_mode) {
                .by_address => try ZigTag.address_of.create(t.arena, storage_access),
                .by_value => storage_access,
            };
            return t.createHelperCallNode(.readBitfield, &.{
                field_c_type,
                try t.createNumberNode(ba.rel_bit_offset),
                try t.createNumberNode(loc.bit_width),
                bytes_arg,
            });
        },
    }
}

/// Emits `pub inline fn get_<name>(_self: anytype) FieldCType`.
/// `_self` uses `anytype` (matching `createFlexibleMemberFn`) so callers can pass values,
/// `*const T`, `*T`, `*volatile T`, or `*align(1) T`.
fn createBitfieldGetterFn(
    t: *Translator,
    fn_name: []const u8,
    loc: *const BitfieldLocation,
    field_bits: u64,
    field_c_type: ZigNode,
) Error!ZigNode {
    assert(fn_name.len > 0);
    const self_param_name = "_self";
    const self_param = try ZigTag.identifier.create(t.arena, self_param_name);

    const fn_params = try t.arena.alloc(ast.Payload.Param, 1);
    fn_params[0] = .{
        .name = self_param_name,
        .type = .@"anytype",
        .is_noalias = false,
    };

    const read_expr = try t.createBitfieldReadExpr(
        self_param,
        loc,
        field_bits,
        field_c_type,
        .by_address,
    );
    const return_stmt = try ZigTag.@"return".create(t.arena, read_expr);
    const body = try ZigTag.block_single.create(t.arena, return_stmt);

    return ZigTag.func.create(t.arena, .{
        .is_pub = true,
        .is_extern = false,
        .is_export = false,
        .is_inline = true,
        .is_var_args = false,
        .name = fn_name,
        .linksection_string = null,
        .explicit_callconv = null,
        .params = fn_params,
        .return_type = field_c_type,
        .body = body,
        .alignment = null,
    });
}

/// Emits `pub inline fn set_<name>(_self: anytype, _val: FieldCType) void`.
/// `_self` uses `anytype` so mutable pointer qualifiers (`*volatile T`, `*align(1) T`) are
/// preserved; Zig callers invoke this through a mutable pointer (`(&s).set_foo(v)`).
fn createBitfieldSetterFn(
    t: *Translator,
    fn_name: []const u8,
    loc: *const BitfieldLocation,
    field_bits: u64,
    field_c_type: ZigNode,
) Error!ZigNode {
    assert(fn_name.len > 0);
    const self_param_name = "_self";
    const val_param_name = "_val";
    const self_param = try ZigTag.identifier.create(t.arena, self_param_name);
    const val_param = try ZigTag.identifier.create(t.arena, val_param_name);

    const fn_params = try t.arena.alloc(ast.Payload.Param, 2);
    fn_params[0] = .{ .name = self_param_name, .type = .@"anytype", .is_noalias = false };
    fn_params[1] = .{ .name = val_param_name, .type = field_c_type, .is_noalias = false };

    const storage_access = try t.createBitfieldStorageAccess(self_param, loc);
    const stmt: ZigNode = switch (loc.kind) {
        .bitpack_struct => |bp| blk: {
            const bf_access = try ZigTag.field_access.create(t.arena, .{
                .lhs = storage_access,
                .field_name = bp.field_name,
            });
            const trunc_val = try t.createBitfieldTruncatedValue(
                field_bits,
                field_c_type,
                .{
                    .bit_width = loc.bit_width,
                    .is_bool = loc.is_bool,
                    .signedness = loc.signedness,
                },
                val_param,
                .{ .type_mode = .inferred, .val_is_typed = true },
            );
            break :blk try t.createBinOpNode(.assign, bf_access, trunc_val);
        },
        .byte_array => blk: {
            const write_call = try t.createBitfieldWriteCall(
                storage_access,
                loc,
                field_c_type,
                val_param,
            );
            break :blk try ZigTag.discard.create(t.arena, .{
                .should_skip = false,
                .value = write_call,
            });
        },
    };
    const body = try ZigTag.block_single.create(t.arena, stmt);

    return ZigTag.func.create(t.arena, .{
        .is_pub = true,
        .is_extern = false,
        .is_export = false,
        .is_inline = true,
        .is_var_args = false,
        .name = fn_name,
        .linksection_string = null,
        .explicit_callconv = null,
        .params = fn_params,
        .return_type = .void,
        .body = body,
        .alignment = null,
    });
}

fn reserveRecordFieldNames(
    t: *Translator,
    record_ty: Type.Record,
    is_union: bool,
    used_names: *std.StringHashMapUnmanaged(void),
) Error!void {
    for (record_ty.fields, 0..) |field, field_index| {
        if (field.name_tok == 0) continue;
        const c_name = field.name.lookup(t.comp);
        try used_names.put(t.gpa, c_name, {});
        const can_be_flex = is_union or field_index == record_ty.fields.len - 1;
        if (field.bit_width == .null and can_be_flex) {
            if (field.qt.get(t.comp, .array)) |array_ty| {
                if (t.isFlexibleArrayLen(array_ty.len)) {
                    const backing = try std.fmt.allocPrint(t.arena, "_{s}", .{c_name});
                    try used_names.put(t.gpa, backing, {});
                }
            }
        }
    }
}

const FlexArrayResult = union(enum) {
    not_flex,
    demoted,
    flex: struct {
        backing_name: []const u8,
        field_type: ZigNode,
    },
};

fn tryTransFlexibleArrayField(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    field: *const Type.Record.Field,
    field_name: []const u8,
    kind_name: []const u8,
    functions: *std.ArrayList(ZigNode),
) Error!FlexArrayResult {
    const array_ty = field.qt.get(t.comp, .array) orelse return .not_flex;
    if (!t.isFlexibleArrayLen(array_ty.len)) return .not_flex;
    if (t.fieldContainsVector(array_ty.elem)) {
        _ = try t.demoteRecordToOpaque(
            scope,
            record_base_qt,
            field.name_tok,
            kind_name,
            "flexible array member of vectors",
        );
        return .demoted;
    }
    const elem_type = t.transType(scope, array_ty.elem, field.name_tok) catch |err| switch (err) {
        error.UnsupportedType => return .not_flex,
        else => |e| return e,
    };
    const backing_len: usize = switch (array_ty.len) {
        .fixed => |n| @intCast(n),
        else => 0,
    };
    const backing = try ZigTag.array_type.create(t.arena, .{
        .len = backing_len,
        .elem_type = elem_type,
    });
    const backing_name = try std.fmt.allocPrint(t.arena, "_{s}", .{field_name});
    try functions.append(t.gpa, try t.createFlexibleMemberFn(field_name, backing_name));
    return .{ .flex = .{ .backing_name = backing_name, .field_type = backing } };
}

fn resolveRegularFieldType(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    record_ty: Type.Record,
    field_index: u32,
    is_union: bool,
    field_name: *[]const u8,
    is_flex_array: *bool,
    functions: *std.ArrayList(ZigNode),
) Error!?ZigNode {
    const field = &record_ty.fields[field_index];
    const kind_name: []const u8 = if (is_union) "union" else "struct";
    if (is_union or field_index == record_ty.fields.len - 1) {
        switch (try t.tryTransFlexibleArrayField(
            scope,
            record_base_qt,
            field,
            field_name.*,
            kind_name,
            functions,
        )) {
            .not_flex => {},
            .demoted => return null,
            .flex => |flex| {
                field_name.* = flex.backing_name;
                is_flex_array.* = true;
                return flex.field_type;
            },
        }
    }
    return t.transRecordFieldType(scope, field.qt, field.name_tok) catch |err| switch (err) {
        error.UnsupportedType => {
            try t.opaque_demotes.put(t.gpa, record_base_qt, {});
            try t.warn(
                scope,
                field.name_tok,
                "{s} demoted to opaque type - unable to translate type of field {s}",
                .{ kind_name, field_name.* },
            );
            return null;
        },
        else => |e| return e,
    };
}

fn transRecordRegularField(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    record_ty: Type.Record,
    field_index: u32,
    is_union: bool,
    used_names: *std.StringHashMapUnmanaged(void),
    unnamed_field_count: *u32,
    functions: *std.ArrayList(ZigNode),
) Error!?RegularFieldPlan {
    assert(field_index < record_ty.fields.len);
    const field = &record_ty.fields[field_index];
    assert(field.bit_width == .null);

    const kind_name: []const u8 = if (is_union) "union" else "struct";
    const field_loc = field.name_tok;
    var field_name = field.name.lookup(t.comp);
    if (field.name_tok == 0) {
        field_name = try t.nextUniqueName(used_names, "unnamed", unnamed_field_count);
        try t.anonymous_record_field_names.put(t.gpa, .{
            .parent = record_base_qt,
            .field = field.qt,
        }, field_name);
    }

    var is_flex_array = false;
    const field_type = try t.resolveRegularFieldType(
        scope,
        record_base_qt,
        record_ty,
        field_index,
        is_union,
        &field_name,
        &is_flex_array,
        functions,
    ) orelse return null;

    const bad_reason: ?[]const u8 = if (t.typeWasDemotedToOpaque(field.qt))
        "has opaque field"
    else if (field.layout.offset_bits % 8 != 0 or field.layout.size_bits % 8 != 0)
        "misaligned field layout"
    else
        null;
    if (bad_reason) |reason| {
        _ = try t.demoteRecordToOpaque(scope, record_base_qt, field_loc, kind_name, reason);
        return null;
    }

    const default_value = if (t.default_init and !is_union)
        try t.createZeroValueNode(field.qt, field_type, .coercedTo(t, field.qt))
    else
        null;
    const nat_align: u32 = if (is_flex_array)
        @intCast(@max(1, field.qt.childType(t.comp).alignof(t.comp)))
    else
        @intCast(@max(1, t.zigNaturalAlignOfField(field.qt)));

    return .{
        .c_field_index = field_index,
        .zig_field_name = field_name,
        .field_type = field_type,
        .default_value = default_value,
        .target_byte = @divExact(field.layout.offset_bits, 8),
        .size_bytes = @divExact(field.layout.size_bits, 8),
        .nat_align = nat_align,
    };
}

fn appendRecordPaddingField(
    t: *Translator,
    emitted_fields: *std.ArrayList(ast.Payload.Container.Field),
    layout_items: ?*std.ArrayList(RecordLayoutItem),
    used_names: *std.StringHashMapUnmanaged(void),
    pad_counter: *u32,
    byte_len: u64,
    alignment: ?u32,
    allow_default_init: bool,
) Error!void {
    if (alignment) |a| assert(std.math.isPowerOfTwo(a));
    const pad_name = try t.nextUniqueName(used_names, "_pad", pad_counter);
    const pad_type = try ZigTag.array_type.create(t.arena, .{
        .len = byte_len,
        .elem_type = .u8,
    });
    const default_value = if (t.default_init and allow_default_init)
        try t.createHelperCallNode(.zeroes, &.{pad_type})
    else
        null;
    try emitted_fields.append(t.gpa, .{
        .name = pad_name,
        .type = pad_type,
        .alignment = alignment,
        .default_value = default_value,
    });
    if (layout_items) |items| {
        try items.append(t.gpa, .{ .padding = .{
            .zig_field_name = pad_name,
            .byte_len = byte_len,
        } });
    }
}

fn emitBitfieldAccessors(
    t: *Translator,
    pending_bfs: []const PendingBitfield,
    used_names: *std.StringHashMapUnmanaged(void),
    functions: *std.ArrayList(ZigNode),
) Error!void {
    for (pending_bfs) |*entry| {
        const getter_name = try std.fmt.allocPrint(t.arena, "get_{s}", .{entry.name});
        const getter_gop = try used_names.getOrPut(t.gpa, getter_name);
        if (!getter_gop.found_existing) {
            const getter_fn = try t.createBitfieldGetterFn(
                getter_name,
                &entry.loc,
                entry.field_bits,
                entry.c_type_node,
            );
            try functions.append(t.gpa, getter_fn);
        }
        const setter_name = try std.fmt.allocPrint(t.arena, "set_{s}", .{entry.name});
        const setter_gop = try used_names.getOrPut(t.gpa, setter_name);
        if (!setter_gop.found_existing) {
            const setter_fn = try t.createBitfieldSetterFn(
                setter_name,
                &entry.loc,
                entry.field_bits,
                entry.c_type_node,
            );
            try functions.append(t.gpa, setter_fn);
        }
    }
}

fn commitBitfieldLocations(
    t: *Translator,
    record_base_qt: QualType,
    pending_bfs: []const PendingBitfield,
) Error!void {
    for (pending_bfs) |*entry| {
        assert(entry.loc.bit_width > 0);
        try t.bitfield_fields.put(t.gpa, .{
            .record = record_base_qt,
            .field_index = entry.c_field_index,
        }, entry.loc);
    }
}

fn translateNamedStructBitfield(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    field: *const Type.Record.Field,
    field_index: u32,
    bit_width: u32,
    prev_end_bits: u64,
    record_size_bits: u64,
    preceded_by_zero_width: bool,
) Error!?NamedBitfield {
    const bad_width = bit_width == 0 or bit_width > std.math.maxInt(u16);
    const bad_offset = field.layout.offset_bits == std.math.maxInt(u64) or
        field.layout.offset_bits < prev_end_bits or
        field.layout.offset_bits + bit_width > record_size_bits;
    if (bad_width or bad_offset) {
        _ = try t.demoteRecordToOpaque(
            scope,
            record_base_qt,
            field.name_tok,
            "struct",
            "invalid bitfield layout",
        );
        return null;
    }

    const bf_c_type = t.transBitfieldCType(
        scope,
        field.qt,
        field.name_tok,
    ) catch |err| switch (err) {
        error.UnsupportedType => {
            try t.opaque_demotes.put(t.gpa, record_base_qt, {});
            try t.warn(
                scope,
                field.name_tok,
                "struct demoted to opaque type - unable to translate bitfield {s}",
                .{field.name.lookup(t.comp)},
            );
            return null;
        },
        error.OutOfMemory => |e| return e,
    };

    return .{
        .c_field_index = field_index,
        .name = field.name.lookup(t.comp),
        .name_tok = field.name_tok,
        .qt = field.qt,
        .c_type_node = bf_c_type,
        .offset_bits = field.layout.offset_bits,
        .bit_width = bit_width,
        .type_size_bytes = field.qt.sizeof(t.comp),
        .is_bool = field.qt.is(t.comp, .bool),
        .signedness = t.signedness(field.qt).?,
        .preceded_by_zero_width = preceded_by_zero_width,
    };
}

fn flushBitfieldRun(
    gpa: std.mem.Allocator,
    raw_items: *std.ArrayList(StructRawItem),
    bf_count: usize,
    current_run_start: *?u32,
) Error!void {
    const run_start = current_run_start.* orelse return;
    assert(bf_count > run_start);
    try raw_items.append(gpa, .{ .bitfield_run = .{
        .start_idx = run_start,
        .len = @as(u32, @intCast(bf_count)) - run_start,
    } });
    current_run_start.* = null;
}

fn collectStructRawItems(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    record_ty: Type.Record,
    used_names: *std.StringHashMapUnmanaged(void),
    all_named_bfs: *std.ArrayList(NamedBitfield),
    raw_items: *std.ArrayList(StructRawItem),
    functions: *std.ArrayList(ZigNode),
) Error!bool {
    const record_size_bits = record_ty.layout.?.size_bits;
    var unnamed_field_count: u32 = 0;
    var pending_zero_width = false;
    var current_run_start: ?u32 = null;
    var prev_bf_end_bits: u64 = 0;

    for (record_ty.fields, 0..) |*field, field_index| {
        if (field.bit_width.unpack()) |bit_width| {
            if (field.name_tok == 0) {
                if (bit_width == 0) pending_zero_width = true;
                continue;
            }
            const bf = try t.translateNamedStructBitfield(
                scope,
                record_base_qt,
                field,
                @intCast(field_index),
                bit_width,
                prev_bf_end_bits,
                record_size_bits,
                pending_zero_width,
            ) orelse return false;
            if (current_run_start == null) {
                current_run_start = @intCast(all_named_bfs.items.len);
            }
            prev_bf_end_bits = bf.offset_bits + bf.bit_width;
            try all_named_bfs.append(t.gpa, bf);
            pending_zero_width = false;
            continue;
        }

        try flushBitfieldRun(t.gpa, raw_items, all_named_bfs.items.len, &current_run_start);
        pending_zero_width = false;

        const reg = try t.transRecordRegularField(
            scope,
            record_base_qt,
            record_ty,
            @intCast(field_index),
            false,
            used_names,
            &unnamed_field_count,
            functions,
        ) orelse return false;
        prev_bf_end_bits = @max(prev_bf_end_bits, (reg.target_byte + reg.size_bytes) * 8);
        try raw_items.append(t.gpa, .{ .regular = reg });
    }
    try flushBitfieldRun(t.gpa, raw_items, all_named_bfs.items.len, &current_run_start);
    return true;
}

/// Splits a contiguous run of named bitfields into indivisible atoms at clean byte boundaries.
fn extractBitfieldAtoms(
    gpa: std.mem.Allocator,
    bfs: []const NamedBitfield,
) Error!std.ArrayList(BitfieldAtom) {
    assert(bfs.len > 0);
    var atoms: std.ArrayList(BitfieldAtom) = .empty;
    errdefer atoms.deinit(gpa);

    var bf_i: u32 = 0;
    while (bf_i < bfs.len) {
        const atom_first = bf_i;
        const atom_start_byte = @divFloor(bfs[bf_i].offset_bits, 8);
        var atom_end_bits = bfs[bf_i].offset_bits + bfs[bf_i].bit_width;
        var atom_end_byte = bitsToBytesCeil(atom_end_bits);
        var max_ty_bytes = bfs[bf_i].type_size_bytes;
        bf_i += 1;

        // Absorb subsequent bitfields that start strictly before `atom_end_byte * 8`.
        while (bf_i < bfs.len and bfs[bf_i].offset_bits < atom_end_byte * 8) {
            atom_end_bits = @max(atom_end_bits, bfs[bf_i].offset_bits + bfs[bf_i].bit_width);
            atom_end_byte = bitsToBytesCeil(atom_end_bits);
            max_ty_bytes = @max(max_ty_bytes, bfs[bf_i].type_size_bytes);
            bf_i += 1;
        }
        assert(atom_end_byte > atom_start_byte);

        try atoms.append(gpa, .{
            .start_byte = atom_start_byte,
            .end_byte = atom_end_byte,
            .first_bf = atom_first,
            .bf_count = bf_i - atom_first,
            .max_ty_bytes = max_ty_bytes,
            .preceded_by_zero_width = bfs[atom_first].preceded_by_zero_width,
        });
    }
    assert(atoms.items.len > 0);
    return atoms;
}

/// Coalesces adjacent atoms into ABI-sized chunks without degrading ABI atoms into non-ABI
/// chunks or merging across `: 0` zero-width memory-location boundaries (C11 3.14).
fn coalesceBitfieldAtoms(
    gpa: std.mem.Allocator,
    atoms: []const BitfieldAtom,
    record_align_bytes: u32,
) Error!std.ArrayList(BitfieldChunk) {
    assert(atoms.len > 0);
    assert(std.math.isPowerOfTwo(record_align_bytes));

    var chunks: std.ArrayList(BitfieldChunk) = .empty;
    errdefer chunks.deinit(gpa);

    var a_i: usize = 0;
    while (a_i < atoms.len) {
        const first_atom = atoms[a_i];
        const first_len = first_atom.end_byte - first_atom.start_byte;
        const first_is_abi = isAbiBitfieldChunkBytes(first_len);

        var best_j: ?usize = if (first_is_abi) a_i else null;
        var max_ty_bytes = first_atom.max_ty_bytes;
        var j: usize = a_i + 1;
        while (j < atoms.len) : (j += 1) {
            const next_atom = atoms[j];
            assert(next_atom.start_byte >= atoms[j - 1].end_byte);
            // Zero-width bitfields separate C11 memory locations; never merge across them.
            if (next_atom.preceded_by_zero_width) break;

            const span = next_atom.end_byte - first_atom.start_byte;
            if (span > 16) break;

            max_ty_bytes = @max(max_ty_bytes, next_atom.max_ty_bytes);
            const gap = next_atom.start_byte - atoms[j - 1].end_byte;
            // Avoid spanning large unnamed-bitfield gaps or exceeding natural storage alignment
            // when the opening atom is already ABI-sized.
            if (gap > 0 and first_is_abi) {
                if (gap >= 8 or span > record_align_bytes or span > max_ty_bytes) break;
            }

            var target_cap: u64 = nextAbiBitfieldChunkBytes(@min(max_ty_bytes, 16)).?;
            if (!first_is_abi) {
                if (nextAbiBitfieldChunkBytes(first_len)) |needed| {
                    target_cap = @max(target_cap, needed);
                }
            }
            assert(target_cap <= 16);
            if (span > target_cap) break;

            if (isAbiBitfieldChunkBytes(span)) {
                best_j = j;
            }
        }

        const end_j = best_j orelse a_i;
        var total_bfs: u32 = 0;
        for (atoms[a_i .. end_j + 1]) |atom| total_bfs += atom.bf_count;
        try chunks.append(gpa, .{
            .start_byte = first_atom.start_byte,
            .end_byte = atoms[end_j].end_byte,
            .first_bf = first_atom.first_bf,
            .bf_count = total_bfs,
        });
        a_i = end_j + 1;
    }
    assert(chunks.items.len > 0);
    return chunks;
}

/// Widens non-ABI chunks (e.g. 3-, 5-, 6-, or 7-byte spans) into adjacent unused padding bytes
/// when doing so yields an ABI-sized `bitpack struct(uN)`.
fn widenNonAbiBitfieldChunks(
    chunks: []BitfieldChunk,
    prev_bound_byte: u64,
    limit_byte: u64,
) void {
    assert(prev_bound_byte <= limit_byte);
    for (chunks, 0..) |*chunk, ci| {
        const len = chunk.end_byte - chunk.start_byte;
        assert(len > 0);
        if (isAbiBitfieldChunkBytes(len)) continue;
        const target_len = nextAbiBitfieldChunkBytes(len) orelse continue;

        const free_left: u64 = if (ci == 0) prev_bound_byte else chunks[ci - 1].end_byte;
        const free_right: u64 = if (ci + 1 == chunks.len) limit_byte else chunks[ci + 1].start_byte;

        if (chunk.start_byte + target_len <= free_right) {
            chunk.end_byte = chunk.start_byte + target_len;
        } else if (chunk.end_byte >= target_len and chunk.end_byte - target_len >= free_left) {
            chunk.start_byte = chunk.end_byte - target_len;
        } else if (free_right >= free_left and free_right - free_left >= target_len) {
            chunk.start_byte = free_left;
            chunk.end_byte = free_left + target_len;
        }
    }
}

fn appendBitfieldPadSubField(
    t: *Translator,
    local_names: *std.StringHashMapUnmanaged(void),
    local_pad_counter: *u32,
    sub_fields: *std.ArrayList(BitfieldChunkField),
    rel_bit_offset: u64,
    pad_bits: u64,
) Error!void {
    if (pad_bits == 0) return;
    const pad_name = try t.nextUniqueName(local_names, "_pad", local_pad_counter);
    try sub_fields.append(t.gpa, .{
        .name = pad_name,
        .c_field_index = null,
        .bit_width = @intCast(pad_bits),
        .rel_bit_offset = rel_bit_offset,
        .is_bool = false,
        .signedness = .unsigned,
    });
}

fn makePendingBitfield(args: struct {
    c_field_index: u32,
    name: []const u8,
    field_bits: u64,
    c_type_node: ZigNode,
    storage_name: []const u8,
    bitpack_field_name: []const u8,
    rel_bit_offset: u64,
    chunk_byte_len: u64,
    is_byte_array: bool,
    spec: BitfieldSpec,
}) PendingBitfield {
    assert(args.spec.bit_width > 0);
    assert(args.chunk_byte_len > 0);
    return .{
        .c_field_index = args.c_field_index,
        .name = args.name,
        .field_bits = args.field_bits,
        .c_type_node = args.c_type_node,
        .loc = .{
            .storage_field_name = args.storage_name,
            .kind = if (args.is_byte_array)
                .{ .byte_array = .{ .rel_bit_offset = args.rel_bit_offset } }
            else
                .{ .bitpack_struct = .{ .field_name = args.bitpack_field_name } },
            .bit_width = args.spec.bit_width,
            .chunk_byte_len = args.chunk_byte_len,
            .is_bool = args.spec.is_bool,
            .signedness = args.spec.signedness,
        },
    };
}

fn populateBitfieldChunkSubFields(
    t: *Translator,
    chunk: *const BitfieldChunk,
    chunk_bfs: []const NamedBitfield,
    storage_name: []const u8,
    is_byte_array: bool,
    local_names: *std.StringHashMapUnmanaged(void),
    sub_fields: *std.ArrayList(BitfieldChunkField),
    pending_bf_locs: *std.ArrayList(PendingBitfield),
) Error!void {
    const byte_len = chunk.end_byte - chunk.start_byte;
    const chunk_bits = byte_len * 8;
    assert(byte_len > 0);
    assert(chunk_bfs.len > 0);

    local_names.clearRetainingCapacity();
    sub_fields.clearRetainingCapacity();
    for (chunk_bfs) |bf| try local_names.put(t.gpa, bf.name, {});

    var bit_cursor: u64 = 0;
    var local_pad_counter: u32 = 0;
    for (chunk_bfs) |bf| {
        assert(bf.offset_bits >= chunk.start_byte * 8);
        const rel_offset = bf.offset_bits - chunk.start_byte * 8;
        assert(rel_offset >= bit_cursor);
        try t.appendBitfieldPadSubField(
            local_names,
            &local_pad_counter,
            sub_fields,
            bit_cursor,
            rel_offset - bit_cursor,
        );
        try sub_fields.append(t.gpa, .{
            .name = bf.name,
            .c_field_index = bf.c_field_index,
            .bit_width = bf.bit_width,
            .rel_bit_offset = rel_offset,
            .is_bool = bf.is_bool,
            .signedness = bf.signedness,
        });
        bit_cursor = rel_offset + bf.bit_width;
        try pending_bf_locs.append(t.gpa, makePendingBitfield(.{
            .c_field_index = bf.c_field_index,
            .name = bf.name,
            .field_bits = bf.qt.bitSizeof(t.comp),
            .c_type_node = bf.c_type_node,
            .storage_name = storage_name,
            .bitpack_field_name = bf.name,
            .rel_bit_offset = rel_offset,
            .chunk_byte_len = byte_len,
            .is_byte_array = is_byte_array,
            .spec = .{
                .bit_width = bf.bit_width,
                .is_bool = bf.is_bool,
                .signedness = bf.signedness,
            },
        }));
    }
    assert(bit_cursor <= chunk_bits);
    try t.appendBitfieldPadSubField(
        local_names,
        &local_pad_counter,
        sub_fields,
        bit_cursor,
        chunk_bits - bit_cursor,
    );
}

fn materializeBitfieldChunk(
    t: *Translator,
    chunk: *const BitfieldChunk,
    bfs: []const NamedBitfield,
    used_names: *std.StringHashMapUnmanaged(void),
    bf_chunk_counter: *u32,
    local_names: *std.StringHashMapUnmanaged(void),
    sub_fields: *std.ArrayList(BitfieldChunkField),
    pending_bf_locs: *std.ArrayList(PendingBitfield),
) Error!PlannedField {
    assert(chunk.end_byte > chunk.start_byte);
    const byte_len = chunk.end_byte - chunk.start_byte;
    const is_byte_array = !isAbiBitfieldChunkBytes(byte_len);
    const storage_name = try t.nextUniqueName(used_names, "_bitfield", bf_chunk_counter);
    const chunk_bfs = bfs[chunk.first_bf .. chunk.first_bf + chunk.bf_count];

    try t.populateBitfieldChunkSubFields(
        chunk,
        chunk_bfs,
        storage_name,
        is_byte_array,
        local_names,
        sub_fields,
        pending_bf_locs,
    );

    const owned_sub_fields = try t.arena.dupe(BitfieldChunkField, sub_fields.items);
    const chunk_type: ZigNode = if (is_byte_array)
        try ZigTag.array_type.create(t.arena, .{ .len = byte_len, .elem_type = .u8 })
    else
        try t.buildBitpackStructType(byte_len, owned_sub_fields, .{
            .default_init_all = t.default_init,
        });
    const default_val: ?ZigNode = if (t.default_init) blk: {
        break :blk if (is_byte_array)
            try t.createHelperCallNode(.zeroes, &.{chunk_type})
        else
            try ZigTag.container_init_dot.create(t.arena, &.{});
    } else null;
    const align_info: ChunkAlignInfo = if (is_byte_array)
        .{ .align_bytes = 1, .force_explicit = false }
    else
        t.bitpackChunkNaturalAlign(byte_len);

    return .{
        .zig_field_name = storage_name,
        .field_type = chunk_type,
        .default_value = default_val,
        .target_byte = chunk.start_byte,
        .size_bytes = byte_len,
        .nat_align = align_info.align_bytes,
        .force_explicit_align = align_info.force_explicit,
        .layout_item = .{ .bitfield_chunk = .{
            .storage_field_name = storage_name,
            .byte_offset = chunk.start_byte,
            .byte_len = byte_len,
            .storage_kind = if (is_byte_array) .byte_array else .bitpack_struct,
            .sub_fields = owned_sub_fields,
        } },
    };
}

fn planBitfieldRun(
    t: *Translator,
    bfs: []const NamedBitfield,
    prev_bound_byte: u64,
    limit_byte: u64,
    record_align_bytes: u32,
    used_names: *std.StringHashMapUnmanaged(void),
    bf_chunk_counter: *u32,
    planned_fields: *std.ArrayList(PlannedField),
    pending_bf_locs: *std.ArrayList(PendingBitfield),
) Error!void {
    var atoms = try extractBitfieldAtoms(t.gpa, bfs);
    defer atoms.deinit(t.gpa);

    var chunks = try coalesceBitfieldAtoms(t.gpa, atoms.items, record_align_bytes);
    defer chunks.deinit(t.gpa);

    widenNonAbiBitfieldChunks(chunks.items, prev_bound_byte, limit_byte);

    var local_names: std.StringHashMapUnmanaged(void) = .empty;
    defer local_names.deinit(t.gpa);

    var sub_fields: std.ArrayList(BitfieldChunkField) = .empty;
    defer sub_fields.deinit(t.gpa);

    for (chunks.items) |*chunk| {
        const planned = try t.materializeBitfieldChunk(
            chunk,
            bfs,
            used_names,
            bf_chunk_counter,
            &local_names,
            &sub_fields,
            pending_bf_locs,
        );
        try planned_fields.append(t.gpa, planned);
    }
}

/// Finds an exact power-of-two alignment in `[clamped_nat, max_legal_align]` that advances
/// `cursor_bytes` directly to `target_byte`, or returns `null` if explicit padding bytes are
/// required instead.
fn computeFieldPlacementAlign(
    cursor_bytes: u64,
    target_byte: u64,
    clamped_nat: u32,
    max_legal_align: u32,
) ?u32 {
    assert(cursor_bytes <= target_byte);
    assert(std.math.isPowerOfTwo(clamped_nat));
    assert(std.math.isPowerOfTwo(max_legal_align));
    assert(clamped_nat <= max_legal_align);

    if (target_byte == cursor_bytes) return clamped_nat;
    var candidate: u64 = clamped_nat;
    while (candidate <= max_legal_align) : (candidate *= 2) {
        if (mem.alignForward(u64, cursor_bytes, candidate) == target_byte) {
            return @intCast(candidate);
        }
    }
    return null;
}

fn enforceStructAlignAndSize(
    t: *Translator,
    record_size_bytes: u64,
    record_align_bytes: u32,
    cursor_bytes: *u64,
    max_emitted_align: *u32,
    used_names: *std.StringHashMapUnmanaged(void),
    pad_counter: *u32,
    emitted_fields: *std.ArrayList(ast.Payload.Container.Field),
    layout_items: *std.ArrayList(RecordLayoutItem),
) Error!void {
    assert(std.math.isPowerOfTwo(record_align_bytes));
    if (max_emitted_align.* < record_align_bytes) {
        if (emitted_fields.items.len > 0) {
            emitted_fields.items[0].alignment = record_align_bytes;
        } else {
            try t.appendRecordPaddingField(
                emitted_fields,
                layout_items,
                used_names,
                pad_counter,
                record_size_bytes,
                if (record_align_bytes > 1) record_align_bytes else null,
                true,
            );
            cursor_bytes.* = record_size_bytes;
        }
        max_emitted_align.* = record_align_bytes;
    }

    // Enforce total record size (e.g. trailing unnamed bitfields without matching alignment).
    if (mem.alignForward(u64, cursor_bytes.*, record_align_bytes) < record_size_bytes) {
        const pad_len = record_size_bytes - cursor_bytes.*;
        try t.appendRecordPaddingField(
            emitted_fields,
            layout_items,
            used_names,
            pad_counter,
            pad_len,
            null,
            true,
        );
        cursor_bytes.* = record_size_bytes;
    }

    assert(max_emitted_align.* == record_align_bytes);
    assert(mem.alignForward(u64, cursor_bytes.*, record_align_bytes) == record_size_bytes);
}

const StructPlacementState = struct {
    record_align_bytes: u32,
    cursor_bytes: u64 = 0,
    max_emitted_align: u32 = 1,
    pad_counter: u32 = 0,
    used_names: *std.StringHashMapUnmanaged(void),
    emitted_fields: *std.ArrayList(ast.Payload.Container.Field),
    layout_items: *std.ArrayList(RecordLayoutItem),
};

fn placeSinglePlannedField(
    t: *Translator,
    pf: *const PlannedField,
    state: *StructPlacementState,
) Error!void {
    assert(std.math.isPowerOfTwo(pf.nat_align));
    assert(pf.target_byte >= state.cursor_bytes);

    const max_legal_align: u32 = if (pf.target_byte == 0)
        state.record_align_bytes
    else
        @intCast(@min(@as(u64, state.record_align_bytes), largestPow2Dividing(pf.target_byte)));
    const clamped_nat: u32 = @min(pf.nat_align, max_legal_align);
    const eff_align: u32 = computeFieldPlacementAlign(
        state.cursor_bytes,
        pf.target_byte,
        clamped_nat,
        max_legal_align,
    ) orelse blk: {
        try t.appendRecordPaddingField(
            state.emitted_fields,
            state.layout_items,
            state.used_names,
            &state.pad_counter,
            pf.target_byte - state.cursor_bytes,
            null,
            true,
        );
        state.cursor_bytes = pf.target_byte;
        break :blk clamped_nat;
    };
    assert(eff_align <= state.record_align_bytes);
    const emit_align: ?u32 = if (eff_align != pf.nat_align or pf.force_explicit_align)
        eff_align
    else
        null;
    try state.emitted_fields.append(t.gpa, .{
        .name = pf.zig_field_name,
        .type = pf.field_type,
        .alignment = emit_align,
        .default_value = pf.default_value,
    });
    try state.layout_items.append(t.gpa, pf.layout_item);
    state.cursor_bytes = pf.target_byte + pf.size_bytes;
    state.max_emitted_align = @max(state.max_emitted_align, eff_align);
}

fn placePlannedStructFields(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    record_ty: Type.Record,
    planned_fields: []const PlannedField,
    state: *StructPlacementState,
) Error!bool {
    const record_size_bytes = @divExact(record_ty.layout.?.size_bits, 8);
    assert(std.math.isPowerOfTwo(state.record_align_bytes));

    for (planned_fields) |*pf| {
        if (pf.target_byte < state.cursor_bytes) {
            const warn_loc = if (record_ty.decl_node.unpack()) |d| d.tok(t.tree) else 0;
            _ = try t.demoteRecordToOpaque(
                scope,
                record_base_qt,
                warn_loc,
                "struct",
                "overlapping field layout",
            );
            return false;
        }
        try t.placeSinglePlannedField(pf, state);
    }

    try t.enforceStructAlignAndSize(
        record_size_bytes,
        state.record_align_bytes,
        &state.cursor_bytes,
        &state.max_emitted_align,
        state.used_names,
        &state.pad_counter,
        state.emitted_fields,
        state.layout_items,
    );
    return true;
}

fn planStructRawItems(
    t: *Translator,
    all_named_bfs: []const NamedBitfield,
    raw_items: []const StructRawItem,
    record_size_bytes: u64,
    record_align_bytes: u32,
    used_names: *std.StringHashMapUnmanaged(void),
    planned_fields: *std.ArrayList(PlannedField),
    pending_bf_locs: *std.ArrayList(PendingBitfield),
) Error!void {
    var bf_chunk_counter: u32 = 0;
    for (raw_items, 0..) |raw_item, raw_idx| {
        switch (raw_item) {
            .regular => |reg| try planned_fields.append(t.gpa, .{
                .zig_field_name = reg.zig_field_name,
                .field_type = reg.field_type,
                .default_value = reg.default_value,
                .target_byte = reg.target_byte,
                .size_bytes = reg.size_bytes,
                .nat_align = reg.nat_align,
                .force_explicit_align = false,
                .layout_item = .{ .regular = .{
                    .c_field_index = reg.c_field_index,
                    .zig_field_name = reg.zig_field_name,
                } },
            }),
            .bitfield_run => |run| {
                const bfs = all_named_bfs[run.start_idx .. run.start_idx + run.len];
                const prev_bound: u64 = if (raw_idx == 0) 0 else blk: {
                    const prev = raw_items[raw_idx - 1].regular;
                    break :blk prev.target_byte + prev.size_bytes;
                };
                const limit: u64 = if (raw_idx + 1 == raw_items.len)
                    record_size_bytes
                else
                    raw_items[raw_idx + 1].regular.target_byte;
                try t.planBitfieldRun(
                    bfs,
                    prev_bound,
                    limit,
                    record_align_bytes,
                    used_names,
                    &bf_chunk_counter,
                    planned_fields,
                    pending_bf_locs,
                );
            },
        }
    }
}

fn finishExternRecordContainer(
    t: *Translator,
    tag: ZigTag,
    emitted_fields: []const ast.Payload.Container.Field,
    functions: []const ZigNode,
) Error!ZigNode {
    assert(tag == .@"struct" or tag == .@"union");
    const container_payload = try t.arena.create(ast.Payload.Container);
    container_payload.* = .{
        .base = .{ .tag = tag },
        .data = .{
            .layout = .@"extern",
            .fields = try t.arena.dupe(ast.Payload.Container.Field, emitted_fields),
            .decls = try t.arena.dupe(ZigNode, functions),
        },
    };
    return ZigNode.initPayload(&container_payload.base);
}

fn collectAndPlanStructFields(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    record_ty: Type.Record,
    used_names: *std.StringHashMapUnmanaged(void),
    functions: *std.ArrayList(ZigNode),
    planned_fields: *std.ArrayList(PlannedField),
    pending_bf_locs: *std.ArrayList(PendingBitfield),
) Error!bool {
    const layout = record_ty.layout.?;
    var all_named_bfs: std.ArrayList(NamedBitfield) = .empty;
    defer all_named_bfs.deinit(t.gpa);

    var raw_items: std.ArrayList(StructRawItem) = .empty;
    defer raw_items.deinit(t.gpa);

    if (!try t.collectStructRawItems(
        scope,
        record_base_qt,
        record_ty,
        used_names,
        &all_named_bfs,
        &raw_items,
        functions,
    )) return false;

    try t.planStructRawItems(
        all_named_bfs.items,
        raw_items.items,
        @divExact(layout.size_bits, 8),
        @divExact(layout.pointer_alignment_bits, 8),
        used_names,
        planned_fields,
        pending_bf_locs,
    );
    return true;
}

fn transStructWithBitfields(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    record_ty: Type.Record,
) Error!ZigNode {
    const layout = record_ty.layout.?;
    if (!isValidRecordLayout(layout)) {
        const warn_loc = if (record_ty.decl_node.unpack()) |d| d.tok(t.tree) else 0;
        return t.demoteRecordToOpaque(
            scope,
            record_base_qt,
            warn_loc,
            "struct",
            "unsupported layout",
        );
    }

    var used_names: std.StringHashMapUnmanaged(void) = .empty;
    defer used_names.deinit(t.gpa);
    try t.reserveRecordFieldNames(record_ty, false, &used_names);

    var functions: std.ArrayList(ZigNode) = .empty;
    defer functions.deinit(t.gpa);

    var planned_fields: std.ArrayList(PlannedField) = .empty;
    defer planned_fields.deinit(t.gpa);

    var pending_bf_locs: std.ArrayList(PendingBitfield) = .empty;
    defer pending_bf_locs.deinit(t.gpa);

    if (!try t.collectAndPlanStructFields(
        scope,
        record_base_qt,
        record_ty,
        &used_names,
        &functions,
        &planned_fields,
        &pending_bf_locs,
    )) return .opaque_literal;

    var emitted_fields: std.ArrayList(ast.Payload.Container.Field) = .empty;
    defer emitted_fields.deinit(t.gpa);

    var layout_items: std.ArrayList(RecordLayoutItem) = .empty;
    defer layout_items.deinit(t.gpa);

    var placement: StructPlacementState = .{
        .record_align_bytes = @divExact(layout.pointer_alignment_bits, 8),
        .used_names = &used_names,
        .emitted_fields = &emitted_fields,
        .layout_items = &layout_items,
    };
    if (!try t.placePlannedStructFields(
        scope,
        record_base_qt,
        record_ty,
        planned_fields.items,
        &placement,
    )) return .opaque_literal;

    try t.emitBitfieldAccessors(pending_bf_locs.items, &used_names, &functions);
    try t.commitBitfieldLocations(record_base_qt, pending_bf_locs.items);
    try t.record_layout_items.put(
        t.gpa,
        record_base_qt,
        try t.arena.dupe(RecordLayoutItem, layout_items.items),
    );
    return t.finishExternRecordContainer(.@"struct", emitted_fields.items, functions.items);
}

fn chooseUnionBitfieldChunkBytes(bit_width: u32, ty_bytes: u64, union_size_bytes: u64) u64 {
    assert(bit_width > 0);
    const min_bytes = bitsToBytesCeil(bit_width);
    assert(min_bytes <= union_size_bytes);
    const ty_fits = ty_bytes >= min_bytes and ty_bytes <= union_size_bytes;
    if (isAbiBitfieldChunkBytes(ty_bytes) and ty_fits) {
        return ty_bytes;
    }
    if (nextAbiBitfieldChunkBytes(min_bytes)) |abi_bytes| {
        if (abi_bytes <= union_size_bytes) return abi_bytes;
    }
    return min_bytes;
}

fn buildUnionBitfieldSubFields(
    c_field_index: u32,
    spec: BitfieldSpec,
    chunk_bytes: u64,
    out_buf: *[2]BitfieldChunkField,
) []const BitfieldChunkField {
    assert(spec.bit_width > 0);
    const total_bits = chunk_bytes * 8;
    assert(spec.bit_width <= total_bits);

    out_buf[0] = .{
        .name = "value",
        .c_field_index = c_field_index,
        .bit_width = spec.bit_width,
        .rel_bit_offset = 0,
        .is_bool = spec.is_bool,
        .signedness = spec.signedness,
    };
    if (spec.bit_width < total_bits) {
        out_buf[1] = .{
            .name = "_pad_0",
            .c_field_index = null,
            .bit_width = @intCast(total_bits - spec.bit_width),
            .rel_bit_offset = spec.bit_width,
            .is_bool = false,
            .signedness = .unsigned,
        };
        return out_buf[0..2];
    }
    return out_buf[0..1];
}

fn createUnionBitfieldType(
    t: *Translator,
    field_index: u32,
    spec: BitfieldSpec,
    chunk_bytes: u64,
    is_byte_array: bool,
) Error!ZigNode {
    if (is_byte_array) {
        return ZigTag.array_type.create(t.arena, .{ .len = chunk_bytes, .elem_type = .u8 });
    }
    var sub_buf: [2]BitfieldChunkField = undefined;
    const sub_fields = buildUnionBitfieldSubFields(field_index, spec, chunk_bytes, &sub_buf);
    return t.buildBitpackStructType(chunk_bytes, sub_fields, .{ .default_init_all = false });
}

const UnionBuildState = struct {
    union_size_bytes: u64,
    union_align_bytes: u32,
    used_names: *std.StringHashMapUnmanaged(void),
    emitted_fields: *std.ArrayList(ast.Payload.Container.Field),
    functions: *std.ArrayList(ZigNode),
    pending_bfs: *std.ArrayList(PendingBitfield),
    unnamed_field_count: u32 = 0,
    pad_counter: u32 = 0,
    max_emitted_size: u64 = 0,
    max_emitted_align: u32 = 1,
};

fn transUnionBitfieldCType(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    field: *const Type.Record.Field,
) Error!?ZigNode {
    return t.transBitfieldCType(scope, field.qt, field.name_tok) catch |err| switch (err) {
        error.UnsupportedType => {
            try t.opaque_demotes.put(t.gpa, record_base_qt, {});
            try t.warn(
                scope,
                field.name_tok,
                "union demoted to opaque type - unable to translate bitfield {s}",
                .{field.name.lookup(t.comp)},
            );
            return null;
        },
        error.OutOfMemory => |e| return e,
    };
}

fn transUnionBitfieldField(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    field: *const Type.Record.Field,
    field_index: u32,
    bit_width: u32,
    state: *UnionBuildState,
) Error!bool {
    const invalid = bit_width == 0 or bit_width > std.math.maxInt(u16) or
        field.layout.offset_bits != 0 or bitsToBytesCeil(bit_width) > state.union_size_bytes;
    if (invalid) {
        _ = try t.demoteRecordToOpaque(
            scope,
            record_base_qt,
            field.name_tok,
            "union",
            "invalid bitfield layout",
        );
        return false;
    }

    const bf_c_type = try t.transUnionBitfieldCType(scope, record_base_qt, field) orelse
        return false;
    const field_name = field.name.lookup(t.comp);
    const chunk_bytes = chooseUnionBitfieldChunkBytes(
        bit_width,
        field.qt.sizeof(t.comp),
        state.union_size_bytes,
    );
    assert(chunk_bytes > 0);
    assert(chunk_bytes <= state.union_size_bytes);

    const is_byte_array = !isAbiBitfieldChunkBytes(chunk_bytes);
    const spec: BitfieldSpec = .{
        .bit_width = bit_width,
        .is_bool = field.qt.is(t.comp, .bool),
        .signedness = t.signedness(field.qt).?,
    };
    const field_type = try t.createUnionBitfieldType(field_index, spec, chunk_bytes, is_byte_array);
    const align_info: ChunkAlignInfo = if (is_byte_array)
        .{ .align_bytes = 1, .force_explicit = false }
    else
        t.bitpackChunkNaturalAlign(chunk_bytes);
    const eff_align: u32 = @min(align_info.align_bytes, state.union_align_bytes);
    const explicit_align = eff_align != align_info.align_bytes or align_info.force_explicit;

    try state.emitted_fields.append(t.gpa, .{
        .name = field_name,
        .type = field_type,
        .alignment = if (explicit_align) eff_align else null,
        .default_value = null,
    });
    state.max_emitted_size = @max(state.max_emitted_size, chunk_bytes);
    state.max_emitted_align = @max(state.max_emitted_align, eff_align);

    try state.pending_bfs.append(t.gpa, makePendingBitfield(.{
        .c_field_index = field_index,
        .name = field_name,
        .field_bits = field.qt.bitSizeof(t.comp),
        .c_type_node = bf_c_type,
        .storage_name = field_name,
        .bitpack_field_name = "value",
        .rel_bit_offset = 0,
        .chunk_byte_len = chunk_bytes,
        .is_byte_array = is_byte_array,
        .spec = spec,
    }));
    return true;
}

fn transUnionRegularField(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    record_ty: Type.Record,
    field_index: u32,
    state: *UnionBuildState,
) Error!bool {
    const reg = try t.transRecordRegularField(
        scope,
        record_base_qt,
        record_ty,
        field_index,
        true,
        state.used_names,
        &state.unnamed_field_count,
        state.functions,
    ) orelse return false;
    if (reg.target_byte != 0) {
        _ = try t.demoteRecordToOpaque(
            scope,
            record_base_qt,
            record_ty.fields[field_index].name_tok,
            "union",
            "misaligned field layout",
        );
        return false;
    }
    const eff_align: u32 = @min(reg.nat_align, state.union_align_bytes);
    try state.emitted_fields.append(t.gpa, .{
        .name = reg.zig_field_name,
        .type = reg.field_type,
        .alignment = if (eff_align != reg.nat_align) eff_align else null,
        .default_value = null,
    });
    state.max_emitted_size = @max(state.max_emitted_size, reg.size_bytes);
    state.max_emitted_align = @max(state.max_emitted_align, eff_align);
    return true;
}

fn transUnionBitfieldMembers(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    record_ty: Type.Record,
    state: *UnionBuildState,
) Error!bool {
    for (record_ty.fields, 0..) |*field, field_index| {
        const idx: u32 = @intCast(field_index);
        const ok = if (field.bit_width.unpack()) |bit_width|
            if (field.name_tok == 0)
                true
            else
                try t.transUnionBitfieldField(scope, record_base_qt, field, idx, bit_width, state)
        else
            try t.transUnionRegularField(scope, record_base_qt, record_ty, idx, state);
        if (!ok) return false;
    }
    const req_align = @max(state.max_emitted_align, state.union_align_bytes);
    const padded_size = mem.alignForward(u64, state.max_emitted_size, req_align);
    if (state.max_emitted_align < state.union_align_bytes or padded_size < state.union_size_bytes) {
        try t.appendRecordPaddingField(
            state.emitted_fields,
            null,
            state.used_names,
            &state.pad_counter,
            state.union_size_bytes,
            if (state.union_align_bytes > 1) state.union_align_bytes else null,
            false,
        );
    }
    return true;
}

fn transUnionWithBitfields(
    t: *Translator,
    scope: *Scope,
    record_base_qt: QualType,
    record_ty: Type.Record,
) Error!ZigNode {
    const layout = record_ty.layout.?;
    if (!isValidRecordLayout(layout)) {
        const warn_loc = if (record_ty.decl_node.unpack()) |d| d.tok(t.tree) else 0;
        return t.demoteRecordToOpaque(
            scope,
            record_base_qt,
            warn_loc,
            "union",
            "unsupported layout",
        );
    }

    const union_size_bytes = @divExact(layout.size_bits, 8);
    const union_align_bytes = @divExact(layout.pointer_alignment_bits, 8);
    assert(std.math.isPowerOfTwo(union_align_bytes));

    var used_names: std.StringHashMapUnmanaged(void) = .empty;
    defer used_names.deinit(t.gpa);
    try t.reserveRecordFieldNames(record_ty, true, &used_names);

    var emitted_fields: std.ArrayList(ast.Payload.Container.Field) = .empty;
    defer emitted_fields.deinit(t.gpa);

    var functions: std.ArrayList(ZigNode) = .empty;
    defer functions.deinit(t.gpa);

    var pending_bfs: std.ArrayList(PendingBitfield) = .empty;
    defer pending_bfs.deinit(t.gpa);

    var state: UnionBuildState = .{
        .union_size_bytes = union_size_bytes,
        .union_align_bytes = union_align_bytes,
        .used_names = &used_names,
        .emitted_fields = &emitted_fields,
        .functions = &functions,
        .pending_bfs = &pending_bfs,
    };
    if (!try t.transUnionBitfieldMembers(scope, record_base_qt, record_ty, &state)) {
        return .opaque_literal;
    }

    try t.emitBitfieldAccessors(pending_bfs.items, &used_names, &functions);
    try t.commitBitfieldLocations(record_base_qt, pending_bfs.items);
    return t.finishExternRecordContainer(.@"union", emitted_fields.items, functions.items);
}

fn transFnDecl(t: *Translator, scope: *Scope, function: Node.Function, decl_node: Node.Index) Error!void {
    const func_ty = function.qt.get(t.comp, .func).?;

    const fn_name = t.tree.tokSlice(function.name_tok);
    if (scope.getAlias(fn_name) != null or t.global_scope.containsNow(fn_name))
        return; // Avoid processing this decl twice

    const fn_decl_loc = function.name_tok;
    const has_body = function.body != null and func_ty.kind != .variadic and t.func_bodies;
    if (function.body != null and func_ty.kind == .variadic) {
        try t.warn(scope, function.name_tok, "TODO unable to translate variadic function, demoted to extern", .{});
    }

    // TODO actually set with @export/@extern
    const linkage = t.declLinkage(decl_node);
    if (linkage != .strong) {
        try t.warn(scope, fn_decl_loc, "TODO {s} linkage ignored", .{@tagName(linkage)});
    }

    const is_always_inline = has_body and t.tree.attr_map.getAttribute(decl_node, .always_inline) != null;
    const proto_ctx: FnProtoContext = .{
        .fn_name = fn_name,
        .is_always_inline = is_always_inline,
        .is_extern = !has_body,
        .is_export = !function.static and has_body and !is_always_inline and !function.@"inline" and linkage == .strong,
        .is_pub = scope.id == .root and (!function.static or t.pub_static) and !mem.eql(u8, fn_name, "panic"),
        .has_body = has_body,
        .cc = if (is_always_inline) .c else t.transCallingConvention(func_ty.cc) catch
            return t.failDecl(scope, fn_decl_loc, fn_name, "TODO {s}", .{@tagName(func_ty.cc)}),
        .linksection_string = if (t.tree.attr_map.getAttribute(decl_node, .section)) |attr| attr.args.section else null,
        .alignment = t.tree.attr_map.requestedAlignment(decl_node, t.comp) orelse null,
        .noreturn = t.tree.attr_map.hasAttribute(decl_node, .noreturn),
    };

    const proto_node = t.transFnType(&t.global_scope.base, func_ty, fn_decl_loc, proto_ctx) catch |err| switch (err) {
        error.UnsupportedType => {
            return t.failDecl(scope, fn_decl_loc, fn_name, "unable to resolve prototype of function", .{});
        },
        error.OutOfMemory => |e| return e,
    };

    if (is_always_inline and func_ty.cc != .default) {
        try t.warn(&t.global_scope.base, fn_decl_loc, "{s} calling convention ignored on inline function", .{@tagName(func_ty.cc)});
    }

    const proto_payload = proto_node.castTag(.func).?;
    if (!has_body) {
        if (scope.id != .root) {
            const bs: *Scope.Block = try scope.findBlockScope(t);
            const mangled_name = try bs.createMangledName(fn_name, false, Scope.Block.extern_local_prefix);
            const wrapped = try ZigTag.wrapped_local.create(t.arena, .{ .name = mangled_name, .init = proto_node });
            try scope.appendNode(wrapped);
            try bs.discardVariable(mangled_name);
            return;
        }
        try t.global_scope.addMemberFunction(func_ty, proto_payload);
        return t.addTopLevelDecl(fn_name, proto_node);
    }

    // actual function definition with body
    const body_stmt = function.body.?.get(t.tree).compound_stmt;
    var block_scope = try Scope.Block.init(t, &t.global_scope.base, false);
    block_scope.return_type = func_ty.return_type;
    defer block_scope.deinit();

    var param_id: u32 = 0;
    for (proto_payload.data.params, func_ty.params) |*param, param_info| {
        const param_name = param.name orelse {
            proto_payload.data.is_extern = true;
            proto_payload.data.is_export = false;
            proto_payload.data.is_inline = false;
            try t.warn(&t.global_scope.base, fn_decl_loc, "function {s} parameter has no name, demoted to extern", .{fn_name});
            return t.addTopLevelDecl(fn_name, proto_node);
        };

        const is_const = param_info.qt.@"const";

        const mangled_param_name = try block_scope.makeMangledName(param_name);
        param.name = mangled_param_name;

        if (!is_const) {
            const bare_arg_name = try std.fmt.allocPrint(t.arena, "arg_{s}", .{mangled_param_name});
            const arg_name = try block_scope.makeMangledName(bare_arg_name);
            param.name = arg_name;

            const redecl_node = try ZigTag.arg_redecl.create(t.arena, .{ .actual = mangled_param_name, .mangled = arg_name });
            try block_scope.statements.append(t.gpa, redecl_node);
        }
        try block_scope.discardVariable(mangled_param_name);

        param_id += 1;
    }

    t.transFnBodyCompoundStmt(body_stmt, &block_scope) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        error.SelfReferential => unreachable,
        error.UnsupportedTranslation,
        error.UnsupportedType,
        => {
            proto_payload.data.is_extern = true;
            proto_payload.data.is_export = false;
            proto_payload.data.is_inline = false;
            try t.warn(&t.global_scope.base, fn_decl_loc, "unable to translate function, demoted to extern", .{});
            return t.addTopLevelDecl(fn_name, proto_node);
        },
    };

    try t.global_scope.addMemberFunction(func_ty, proto_payload);
    proto_payload.data.body = try block_scope.complete();
    return t.addTopLevelDecl(fn_name, proto_node);
}

fn transVarDecl(
    t: *Translator,
    scope: *Scope,
    variable: Node.Variable,
    decl_node: Node.Index,
) TransError!void {
    const base_name = t.tree.tokSlice(variable.name_tok);
    const toplevel = scope.id == .root;
    const bs: *Scope.Block = if (!toplevel) try scope.findBlockScope(t) else undefined;
    const name, const use_base_name = blk: {
        if (toplevel) break :blk .{ base_name, false };

        // Local extern and static variables are wrapped in a struct.
        const prefix: ?[]const u8 = switch (variable.storage_class) {
            .@"extern" => Scope.Block.extern_local_prefix,
            .static => Scope.Block.static_local_prefix,
            else => null,
        };
        break :blk .{ try bs.createMangledName(base_name, false, prefix), prefix != null };
    };

    const array_ty = variable.qt.get(t.comp, .array);
    if (t.typeWasDemotedToOpaque(variable.qt)) {
        switch (scope.id) {
            .root => {
                if (variable.storage_class != .@"extern") {
                    return t.failDecl(
                        scope,
                        variable.name_tok,
                        name,
                        "non-extern variable has opaque type",
                        .{},
                    );
                }
                if (array_ty) |arr| {
                    // Only 1D incomplete extern arrays lower to `@extern(*T, ...)`.
                    if (arr.len != .incomplete or arr.elem.is(t.comp, .array)) {
                        return t.failDecl(
                            scope,
                            variable.name_tok,
                            name,
                            "extern array variable has opaque element type",
                            .{},
                        );
                    }
                }
            },
            else => return t.failDecl(
                scope,
                variable.name_tok,
                name,
                "local variable has opaque type",
                .{},
            ),
        }
    }

    const type_node = t.transType(scope, variable.qt, variable.name_tok) catch |err| switch (err) {
        error.UnsupportedType => {
            if (!toplevel) return error.UnsupportedType;
            return t.failDecl(scope, variable.name_tok, name, "unable to translate variable declaration type", .{});
        },
        else => |e| return e,
    };

    var is_const = variable.qt.@"const" or (array_ty != null and array_ty.?.elem.@"const");
    var is_extern = variable.storage_class == .@"extern";

    var self_referential = false;
    const init_node: ?ZigNode = init: {
        if (variable.initializer) |init| {
            if (!toplevel) try t.wip_var_inits.putNoClobber(t.gpa, decl_node, {});
            defer _ = t.wip_var_inits.remove(decl_node);

            const init_node = t.transInitializerExpr(scope, init, variable.qt) catch |err| switch (err) {
                error.SelfReferential => {
                    self_referential = true;
                    break :init .undefined_literal;
                },
                error.UnsupportedTranslation, error.UnsupportedType => |e| {
                    if (!toplevel) return e;
                    return t.failDecl(scope, variable.name_tok, name, "unable to resolve var init expr", .{});
                },
                else => |e| return e,
            };

            break :init init_node;
        }
        if (variable.storage_class == .@"extern") {
            if (array_ty != null and array_ty.?.len == .incomplete) {
                // Oh no, an extern array of unknown size! These are really fun because there's no
                // direct equivalent in Zig. To translate correctly, we'll have to create a C-pointer
                // to the data initialized via @extern.

                // Since this is really a pointer to the underlying data, we tweak a few properties.
                is_extern = false;
                is_const = true;

                // `@extern` requires a non-optional pointer type; incomplete opaque arrays
                // translate to `?*T`, so unwrap `.optional_type` to `*T` for the builtin call.
                const extern_type = if (type_node.castTag(.optional_type)) |opt|
                    opt.data
                else
                    type_node;
                const name_str = try std.fmt.allocPrint(t.arena, "\"{s}\"", .{base_name});
                break :init try ZigTag.builtin_extern.create(t.arena, .{
                    .type = extern_type,
                    .name = try ZigTag.string_literal.create(t.arena, name_str),
                });
            }
            break :init null;
        }
        if (toplevel or variable.storage_class == .static or variable.thread_local) {
            // The C language specification states that variables with static or threadlocal
            // storage without an initializer are initialized to a zero value.
            break :init try t.createZeroValueNode(variable.qt, type_node, .coercedTo(t, variable.qt));
        }
        break :init .undefined_literal;
    };

    const linksection_string = if (t.tree.attr_map.getAttribute(decl_node, .section)) |attr| attr.args.section else null;

    // TODO actually set with @export/@extern
    const linkage = t.declLinkage(decl_node);
    if (linkage != .strong) {
        try t.warn(scope, variable.name_tok, "TODO {s} linkage ignored", .{@tagName(linkage)});
    }

    var node = try ZigTag.var_decl.create(t.arena, .{
        .is_pub = toplevel and !mem.eql(u8, name, "panic"),
        .is_const = is_const and !self_referential,
        .is_extern = is_extern,
        .is_export = toplevel and variable.storage_class == .auto and linkage == .strong,
        .is_threadlocal = variable.thread_local,
        .linksection_string = linksection_string,
        .alignment = t.tree.attr_map.requestedAlignment(decl_node, t.comp) orelse null,
        .name = if (use_base_name) base_name else name,
        .type = type_node,
        .init = init_node,
    });

    if (toplevel) {
        try t.addTopLevelDecl(name, node);
    } else {
        if (use_base_name) {
            node = try ZigTag.wrapped_local.create(t.arena, .{ .name = name, .init = node });
        }
        try scope.appendNode(node);
        if (self_referential) {
            assert(!toplevel);
            const deferred_init = t.transExpr(
                scope,
                variable.initializer.?,
                .coercedTo(t, variable.qt),
            ) catch |err| switch (err) {
                error.SelfReferential => unreachable,
                error.UnsupportedTranslation, error.UnsupportedType => |e| return e,
                error.OutOfMemory => |e| return e,
            };

            const assign = try ZigTag.assign.create(t.arena, .{
                .lhs = try ZigTag.identifier.create(t.arena, name),
                .rhs = deferred_init,
            });
            try scope.appendNode(assign);
        }
        try bs.discardVariable(name);

        if (t.tree.attr_map.getAttribute(decl_node, .cleanup)) |attr| {
            const cleanup_func = attr.args.cleanup.function;
            const cleanup_fn_name = t.tree.tokSlice(cleanup_func.tok(t.tree));
            const mangled_fn_name = scope.getAlias(cleanup_fn_name) orelse cleanup_fn_name;
            const fn_id = try ZigTag.identifier.create(t.arena, mangled_fn_name);

            const varname = try ZigTag.identifier.create(t.arena, name);
            const args = try t.arena.alloc(ZigNode, 1);
            args[0] = try ZigTag.address_of.create(t.arena, varname);

            const cleanup_call = try ZigTag.call.create(t.arena, .{ .lhs = fn_id, .args = args });
            const discard = try ZigTag.discard.create(t.arena, .{ .should_skip = false, .value = cleanup_call });
            const deferred_cleanup = try ZigTag.@"defer".create(t.arena, discard);

            try bs.statements.append(t.gpa, deferred_cleanup);
        }
    }
}

fn declLinkage(t: *const Translator, node: Node.Index) std.builtin.GlobalLinkage {
    const am = &t.tree.attr_map;
    if (am.hasAttribute(node, .weak)) return .weak;
    if (am.hasAttribute(node, .selectany)) return .weak;
    return .strong;
}

fn transEnumDecl(t: *Translator, scope: *Scope, enum_qt: QualType) Error!void {
    const base = enum_qt.base(t.comp);
    const enum_ty = base.type.@"enum";

    if (t.container_types.get(base.qt.unqualified())) |_|
        return; // Avoid processing this decl twice

    const toplevel = scope.id == .root;
    const bs: *Scope.Block = if (!toplevel) try scope.findBlockScope(t) else undefined;

    var bare_name = enum_ty.name.lookup(t.comp);
    var is_unnamed = false;
    var name = bare_name;
    if (t.unnamed_typedefs.get(base.qt)) |typedef_name| {
        bare_name = typedef_name;
        name = typedef_name;
    } else {
        if (enum_ty.isAnonymous(t.comp)) {
            bare_name = try std.fmt.allocPrint(t.arena, "unnamed_{d}", .{t.getMangle()});
            is_unnamed = true;
        }
        name = try std.fmt.allocPrint(t.arena, "enum_{s}", .{bare_name});
    }
    if (!toplevel) name = try bs.makeMangledName(name);
    try t.container_types.putNoClobber(t.gpa, base.qt.unqualified(), name);

    const enum_type_node: ZigNode = if (!base.qt.hasIncompleteSize(t.comp)) blk: {
        const enum_decl = enum_ty.decl_node.get(t.tree).enum_decl;
        for (enum_ty.fields, enum_decl.fields) |field, field_node| {
            var enum_val_name = field.name.lookup(t.comp);
            if (!toplevel) {
                enum_val_name = try bs.makeMangledName(enum_val_name);
            }

            const enum_const_type_node: ?ZigNode = t.transType(scope, field.qt, field.name_tok) catch |err| switch (err) {
                error.UnsupportedType => null,
                else => |e| return e,
            };

            const val = t.tree.value_map.get(field_node).?;
            const enum_const_def = try ZigTag.enum_constant.create(t.arena, .{
                .name = enum_val_name,
                .is_public = toplevel and !mem.eql(u8, enum_val_name, "panic"),
                .type = enum_const_type_node,
                .value = try t.createIntNode(val),
            });
            if (toplevel)
                try t.addTopLevelDecl(enum_val_name, enum_const_def)
            else {
                try scope.appendNode(enum_const_def);
                try bs.discardVariable(enum_val_name);
            }
        }

        break :blk t.transType(scope, enum_ty.tag.?, enum_decl.name_or_kind_tok) catch |err| switch (err) {
            error.UnsupportedType => {
                return t.failDecl(scope, enum_decl.name_or_kind_tok, name, "unable to translate enum integer type", .{});
            },
            else => |e| return e,
        };
    } else blk: {
        try t.opaque_demotes.put(t.gpa, base.qt, {});
        break :blk .opaque_literal;
    };

    const is_pub = toplevel and !is_unnamed and !mem.eql(u8, name, "panic");
    const payload = try t.arena.create(ast.Payload.SimpleVarDecl);
    payload.* = .{
        .base = .{ .tag = if (is_pub) .pub_var_simple else .var_simple },
        .data = .{
            .init = enum_type_node,
            .name = name,
        },
    };
    const node = ZigNode.initPayload(&payload.base);
    if (toplevel) {
        try t.addTopLevelDecl(name, node);
        if (!is_unnamed)
            try t.alias_list.append(t.gpa, .{ .alias = bare_name, .name = name });
    } else {
        try scope.appendNode(node);
        try bs.discardVariable(name);
    }
}

fn transStaticAssert(t: *Translator, scope: *Scope, static_assert: Node.StaticAssert) Error!void {
    const condition = t.transExpr(scope, static_assert.cond, .used_bool) catch |err| switch (err) {
        error.SelfReferential => unreachable,
        error.UnsupportedTranslation, error.UnsupportedType => {
            return try t.warn(&t.global_scope.base, static_assert.cond.tok(t.tree), "unable to translate _Static_assert condition", .{});
        },
        error.OutOfMemory => |e| return e,
    };

    // generate @compileError message that matches C compiler output
    const diagnostic = if (static_assert.message) |message| str: {
        // Aro guarantees this to be a string literal.
        const str_val = t.tree.value_map.get(message).?;
        const str_qt = message.qt(t.tree);

        const bytes = t.comp.interner.get(str_val.ref()).bytes;
        var allocating: std.Io.Writer.Allocating = .init(t.gpa);
        defer allocating.deinit();

        allocating.writer.writeAll("\"static assertion failed \\\"") catch return error.OutOfMemory;

        aro.Value.printString(bytes, str_qt, t.comp, &allocating.writer, .bare) catch return error.OutOfMemory;
        allocating.writer.writeAll("\\\"\"") catch return error.OutOfMemory;

        break :str try ZigTag.string_literal.create(t.arena, try t.arena.dupe(u8, allocating.written()));
    } else try ZigTag.string_literal.create(t.arena, "\"static assertion failed\"");

    const assert_node = try ZigTag.static_assert.create(t.arena, .{ .lhs = condition, .rhs = diagnostic });
    try scope.appendNode(assert_node);
}

fn transGlobalAsm(t: *Translator, scope: *Scope, global_asm: Node.GlobalAsm) Error!void {
    const asm_string = t.tree.value_map.get(global_asm.asm_str).?;
    const bytes = t.comp.interner.get(asm_string.ref()).bytes;

    var allocating: std.Io.Writer.Allocating = try .initCapacity(t.gpa, bytes.len);
    defer allocating.deinit();
    aro.Value.printString(bytes, global_asm.asm_str.qt(t.tree), t.comp, &allocating.writer, .quoted) catch return error.OutOfMemory;

    const str_node = try ZigTag.string_literal.create(t.arena, try t.arena.dupe(u8, allocating.written()));

    const asm_node = try ZigTag.asm_simple.create(t.arena, str_node);
    const block = try ZigTag.block_single.create(t.arena, asm_node);
    const comptime_node = try ZigTag.@"comptime".create(t.arena, block);

    try scope.appendNode(comptime_node);
}

// ================
// Type translation
// ================

fn getTypeStr(t: *Translator, qt: QualType) ![]const u8 {
    var allocating: std.Io.Writer.Allocating = .init(t.gpa);
    defer allocating.deinit();
    qt.print(t.comp, &allocating.writer) catch return error.OutOfMemory;
    return t.arena.dupe(u8, allocating.written());
}

fn transType(t: *Translator, scope: *Scope, qt: QualType, source_loc: TokenIndex) TypeError!ZigNode {
    switch (qt.type(t.comp)) {
        .atomic => {
            const type_name = try t.getTypeStr(qt);
            return t.fail(error.UnsupportedType, source_loc, "TODO support atomic type: '{s}'", .{type_name});
        },
        .void => return .anyopaque,
        .bool => return .bool,
        .int => |int_ty| switch (int_ty) {
            .char => return if (t.comp.langopts.char_signedness_override) |sign| switch (sign) {
                .unsigned => .u8,
                .signed => .i8,
            } else .char,
            .schar => return .i8,
            .uchar => return .u8,
            .short => return .short,
            .ushort => return .ushort,
            .int => return .int,
            .uint => return .uint,
            .long => return .long,
            .ulong => return .ulong,
            .long_long => return .longlong,
            .ulong_long => return .ulonglong,
            .int128 => return .i128,
            .uint128 => return .u128,
            .int24 => return .i24,
            .uint24 => return .u24,
        },
        .float => |float_ty| switch (float_ty) {
            .fp16, .float16 => return .f16,
            .float, .float32 => return .f32,
            .double, .float64, .float32x => return .f64,
            .long_double, .float64x => return .longdouble,
            .float128 => return .f128,
            .bf16 => return t.fail(error.UnsupportedType, source_loc, "TODO support bfloat16", .{}),
            .dfloat32,
            .dfloat64,
            .dfloat128,
            .dfloat64x,
            => return t.fail(error.UnsupportedType, source_loc, "TODO support decimal float type: '{s}'", .{try t.getTypeStr(qt)}),
            .float128x => unreachable, // Unsupported on all targets
        },
        .pointer => |pointer_ty| {
            const child_qt = pointer_ty.child;

            const is_fn_proto = child_qt.is(t.comp, .func);
            const is_const = is_fn_proto or child_qt.@"const";
            const is_volatile = child_qt.@"volatile";
            const elem_type = try t.transType(scope, child_qt, source_loc);
            const ptr_info: @FieldType(ast.Payload.Pointer, "data") = .{
                .is_const = is_const,
                .is_volatile = is_volatile,
                .elem_type = elem_type,
                .is_allowzero = false,
            };
            if (t.childNeedsOptionalSinglePtr(child_qt)) {
                const ptr = try ZigTag.single_pointer.create(t.arena, ptr_info);
                return ZigTag.optional_type.create(t.arena, ptr);
            }

            return ZigTag.c_pointer.create(t.arena, ptr_info);
        },
        .array => |array_ty| {
            const elem_qt = array_ty.elem;
            switch (array_ty.len) {
                .incomplete, .unspecified_variable => {
                    const elem_type = try t.transType(scope, elem_qt, source_loc);
                    const ptr_info: @FieldType(ast.Payload.Pointer, "data") = .{
                        .is_const = elem_qt.@"const",
                        .is_volatile = elem_qt.@"volatile",
                        .is_allowzero = false,
                        .elem_type = elem_type,
                    };
                    if (t.typeIsOpaque(elem_qt) or t.typeWasDemotedToOpaque(elem_qt)) {
                        const ptr = try ZigTag.single_pointer.create(t.arena, ptr_info);
                        return ZigTag.optional_type.create(t.arena, ptr);
                    }
                    return ZigTag.c_pointer.create(t.arena, ptr_info);
                },
                .fixed, .static => |len| {
                    const elem_type = try t.transType(scope, elem_qt, source_loc);
                    return ZigTag.array_type.create(t.arena, .{ .len = len, .elem_type = elem_type });
                },
                .variable => return t.fail(error.UnsupportedType, source_loc, "VLA unsupported '{s}'", .{try t.getTypeStr(qt)}),
            }
        },
        .func => |func_ty| {
            return t.transFnType(scope, func_ty, source_loc, .{
                .cc = t.transCallingConvention(func_ty.cc) catch return t.fail(error.UnsupportedType, source_loc, "TODO {s}", .{@tagName(func_ty.cc)}),
            });
        },
        .@"struct", .@"union" => |record_ty| {
            var trans_scope = scope;
            if (!record_ty.isAnonymous(t.comp)) {
                if (t.weak_global_names.contains(record_ty.name.lookup(t.comp))) trans_scope = &t.global_scope.base;
            }
            try t.transRecordDecl(trans_scope, qt);
            const name = t.container_types.get(qt.unqualified()).?;
            return ZigTag.identifier.create(t.arena, name);
        },
        .@"enum" => |enum_ty| {
            var trans_scope = scope;
            const is_anonymous = enum_ty.isAnonymous(t.comp);
            if (!is_anonymous) {
                if (t.weak_global_names.contains(enum_ty.name.lookup(t.comp))) trans_scope = &t.global_scope.base;
            }
            try t.transEnumDecl(trans_scope, qt);
            const name = t.container_types.get(qt.unqualified()).?;
            return ZigTag.identifier.create(t.arena, name);
        },
        .typedef => |typedef_ty| {
            var trans_scope = scope;
            const typedef_name = typedef_ty.name.lookup(t.comp);
            if (builtin_typedef_map.get(typedef_name)) |builtin| return builtin;
            if (t.global_names.contains(typedef_name)) trans_scope = &t.global_scope.base;

            try t.transTypeDef(trans_scope, typedef_ty.decl_node);
            const name = t.typedef_decls.get(typedef_ty.decl_node).?;
            return ZigTag.identifier.create(t.arena, name);
        },
        .typeof => |typeof_ty| {
            if (typeof_ty.expr) |expr| {
                if (t.transExpr(scope, expr, .usedAs(t, typeof_ty.base))) |node| {
                    return ZigTag.typeof.create(t.arena, node);
                } else |err| switch (err) {
                    error.SelfReferential => {},
                    error.UnsupportedTranslation => {},
                    error.UnsupportedType => {},
                    error.OutOfMemory => return error.OutOfMemory,
                }
            }
            return t.transType(scope, typeof_ty.base, source_loc);
        },
        .vector => |vector_ty| {
            const len = try t.createNumberNode(vector_ty.len);
            const elem_type = try t.transType(scope, vector_ty.elem, source_loc);
            return ZigTag.vector.create(t.arena, .{ .lhs = len, .rhs = elem_type });
        },
        else => return t.fail(error.UnsupportedType, source_loc, "unsupported type: '{s}'", .{try t.getTypeStr(qt)}),
    }
}

fn largestPow2Dividing(n: u64) u64 {
    assert(n > 0);
    return n & (~n +% 1);
}

/// Lower a record field's C type to a Zig type allowed inside `extern struct` / `extern union`.
/// Zig forbids `@Vector` inside extern records, so vector fields (and arrays of vectors) are
/// stored as `[N]Elem` arrays with the exact ABI alignment from Aro's record layout.
fn transRecordFieldType(
    t: *Translator,
    scope: *Scope,
    qt: QualType,
    source_loc: TokenIndex,
) TypeError!ZigNode {
    if (!t.fieldContainsVector(qt)) {
        return t.transType(scope, qt, source_loc);
    }

    const max_array_depth = 64;
    var dims: [max_array_depth]u64 = undefined;
    var depth: u32 = 0;
    var cur = qt;
    for (0..max_array_depth) |_| {
        const array_ty = cur.get(t.comp, .array) orelse break;
        switch (array_ty.len) {
            .fixed, .static => |len| {
                dims[depth] = len;
                depth += 1;
                cur = array_ty.elem;
            },
            else => return t.transType(scope, qt, source_loc),
        }
    }
    const vector_ty = cur.get(t.comp, .vector) orelse {
        return t.transType(scope, qt, source_loc);
    };
    assert(vector_ty.len > 0);

    const elem_type = try t.transType(scope, vector_ty.elem, source_loc);
    var result = try ZigTag.array_type.create(t.arena, .{
        .len = vector_ty.len,
        .elem_type = elem_type,
    });
    while (depth > 0) {
        depth -= 1;
        result = try ZigTag.array_type.create(t.arena, .{
            .len = dims[depth],
            .elem_type = result,
        });
    }
    return result;
}

fn fieldContainsVector(t: *const Translator, qt: QualType) bool {
    return t.unwrapArrayElem(qt).is(t.comp, .vector);
}

/// Returns the natural Zig alignment (in bytes) of the Zig type emitted for a record field.
/// For vector fields stored as `[N]Elem`, Zig's natural alignment is `@alignOf(Elem)` rather
/// than the vector's C alignment. Unwraps typedef/attributed wrappers because Zig type aliases
/// cannot carry alignment attributes.
fn zigNaturalAlignOfField(t: *const Translator, qt: QualType) u64 {
    const elem = t.unwrapArrayElem(qt);
    const align_bytes = if (elem.get(t.comp, .vector)) |vector_ty|
        vector_ty.elem.alignof(t.comp)
    else
        elem.base(t.comp).qt.alignof(t.comp);
    assert(align_bytes > 0);
    assert(std.math.isPowerOfTwo(align_bytes));
    return align_bytes;
}

/// Look ahead through the fields of the record to determine what the alignment of the record
/// would be without any align/packed/etc. attributes. This helps us determine whether or not
/// the fields with 0 offset need an `align` qualifier. Strictly speaking, we could just
/// pedantically assign those fields the same alignment as the parent's pointer alignment,
/// but this helps the generated code to be a little less verbose.
fn headFieldAlignment(t: *Translator, record_decl: aro.Type.Record) ?u32 {
    const bits_per_byte = 8;
    const parent_ptr_alignment_bits = record_decl.layout.?.pointer_alignment_bits;
    const parent_ptr_alignment = parent_ptr_alignment_bits / bits_per_byte;
    var max_field_alignment_bits: u64 = 0;
    for (record_decl.fields) |field| {
        const nat_bits = bits_per_byte * t.zigNaturalAlignOfField(field.qt);
        max_field_alignment_bits = @max(max_field_alignment_bits, nat_bits);
    }
    if (max_field_alignment_bits != parent_ptr_alignment_bits) {
        return parent_ptr_alignment;
    } else {
        return null;
    }
}

/// This function inspects the generated layout of a record to determine the alignment for a
/// particular field. This approach is necessary because unlike Zig, a C compiler is not
/// required to fulfill the requested alignment, which means we'd risk generating different code
/// if we only look at the user-requested alignment.
///
/// A null value indicates that a field is 'naturally aligned'.
fn alignmentForField(t: *Translator, record_decl: aro.Type.Record, head_field_alignment: ?u32, field_index: usize) ?u32 {
    const fields = record_decl.fields;
    assert(fields.len != 0);
    const field = fields[field_index];
    const bits_per_byte = 8;
    const parent_ptr_alignment_bits = record_decl.layout.?.pointer_alignment_bits;
    const parent_ptr_alignment = parent_ptr_alignment_bits / bits_per_byte;

    // Bitfield records are lowered via `transStructWithBitfields` / `transUnionWithBitfields`.
    assert(field.bit_width == .null);

    const field_offset_bits: u64 = field.layout.offset_bits;

    // Union and struct fields with zero width always have an alignment of 1
    if (field.layout.size_bits == 0 and field.qt.getRecord(t.comp) != null) {
        return 1;
    }

    // Fields with 0 offset inherit the parent's pointer alignment.
    if (field_offset_bits == 0) {
        return head_field_alignment;
    }

    // Records have a natural alignment when used as a field, and their size is
    // a multiple of this alignment value. For all other types, the natural alignment
    // is their size.
    const field_natural_alignment_bits: u64 = bits_per_byte * t.zigNaturalAlignOfField(field.qt);
    const rem_bits = field_offset_bits % field_natural_alignment_bits;

    // If there's a remainder, then the alignment is smaller than the field's
    // natural alignment
    if (rem_bits > 0) {
        const rem_alignment = rem_bits / bits_per_byte;
        if (rem_alignment > 0 and std.math.isPowerOfTwo(rem_alignment)) {
            const actual_alignment = @min(rem_alignment, parent_ptr_alignment);
            return @truncate(actual_alignment);
        } else {
            return 1;
        }
    }

    // A field may have an offset which positions it to be naturally aligned, but the
    // parent's pointer alignment determines if this is actually true, so we take the minimum
    // value.
    // For example, a float field (4 bytes wide) with a 4 byte offset is positioned to have natural
    // alignment, but if the parent pointer alignment is 2, then the actual alignment of the
    // float is 2.
    const field_natural_alignment: u64 = @divExact(field_natural_alignment_bits, bits_per_byte);
    const offset_bytes = @divExact(field_offset_bits, bits_per_byte);
    const offset_alignment = largestPow2Dividing(offset_bytes);
    const possible_alignment = @min(parent_ptr_alignment, offset_alignment);
    if (possible_alignment == field_natural_alignment) {
        return null;
    } else if (possible_alignment < field_natural_alignment) {
        assert(std.math.isPowerOfTwo(possible_alignment));
        return @intCast(possible_alignment);
    } else { // possible_alignment > field_natural_alignment
        // Find the minimal power-of-two alignment in [field_natural_alignment, possible_alignment]
        // that places this field at `offset_bytes` after the previous field.
        assert(field_index > 0);
        const previous_field = fields[field_index - 1];
        const prev_end_bytes = @divExact(
            previous_field.layout.offset_bits + previous_field.layout.size_bits,
            bits_per_byte,
        );
        var candidate = field_natural_alignment;
        while (candidate <= possible_alignment) : (candidate *= 2) {
            if (mem.alignForward(u64, prev_end_bytes, candidate) == offset_bytes) {
                if (candidate == field_natural_alignment) return null;
                return @intCast(candidate);
            }
        }
        return @intCast(possible_alignment);
    }
}

fn transCallingConvention(t: *Translator, cc: aro.Type.Func.CallingConvention) !ast.Payload.Func.CallingConvention {
    return switch (cc) {
        .default, .cdecl => .c,
        .stdcall => .x86_stdcall,
        .thiscall => .x86_thiscall,
        .fastcall => .x86_fastcall,
        .regcall => .x86_regcall,
        .riscv_vector_cc => switch (t.comp.target.cpu.arch) {
            .riscv32, .riscv32be => .riscv32_ilp32_v,
            .riscv64, .riscv64be => .riscv64_lp64_v,
            else => unreachable,
        },
        .riscv_vls_cc => return error.UnsupportedCallingConvention,
        .aarch64_sve_pcs => .aarch64_sve_pcs,
        .aarch64_vector_pcs => .aarch64_vfabi,
        .arm_aapcs => .arm_aapcs,
        .arm_aapcs_vfp => .arm_aapcs_vfp,
        .vectorcall => switch (t.comp.target.cpu.arch) {
            .x86 => .x86_vectorcall,
            .x86_64 => .x86_64_vectorcall,
            .aarch64, .aarch64_be => .aarch64_vfabi,
            else => .c,
        },
        .ms_abi => switch (t.comp.target.cpu.arch) {
            .x86_64 => .x86_64_win,
            .aarch64, .aarch64_be => .aarch64_aapcs_win,
            else => .c,
        },
        .sysv_abi => .x86_64_sysv,
    };
}

const FnProtoContext = struct {
    is_pub: bool = false,
    is_export: bool = false,
    is_extern: bool = false,
    is_always_inline: bool = false,
    fn_name: ?[]const u8 = null,
    has_body: bool = false,
    cc: ast.Payload.Func.CallingConvention = .c,
    alignment: ?u32 = null,
    noreturn: bool = false,
    linksection_string: ?[]const u8 = null,
};

fn transFnType(
    t: *Translator,
    scope: *Scope,
    func_ty: aro.Type.Func,
    source_loc: TokenIndex,
    ctx: FnProtoContext,
) !ZigNode {
    const param_count: usize = func_ty.params.len;
    const fn_params = try t.arena.alloc(ast.Payload.Param, param_count);

    for (func_ty.params, fn_params) |param_info, *param_node| {
        const param_qt = param_info.qt;
        const is_noalias = param_qt.restrict;

        const param_name: ?[]const u8 = if (param_info.name == .empty)
            null
        else
            param_info.name.lookup(t.comp);

        const type_node = try t.transType(scope, param_qt, param_info.name_tok);
        param_node.* = .{
            .is_noalias = is_noalias,
            .name = param_name,
            .type = type_node,
        };
    }

    const explicit_callconv = if ((ctx.is_always_inline or ctx.is_export or ctx.is_extern) and ctx.cc == .c) null else ctx.cc;

    const return_type_node: ZigNode = blk: {
        if (ctx.noreturn) {
            break :blk .noreturn;
        } else {
            const return_qt = func_ty.return_type;
            if (return_qt.is(t.comp, .void)) {
                // convert primitive anyopaque to actual void (only for return type)
                break :blk .void;
            } else {
                break :blk t.transType(scope, return_qt, source_loc) catch |err| switch (err) {
                    error.UnsupportedType => {
                        try t.warn(scope, source_loc, "unsupported function proto return type", .{});
                        return err;
                    },
                    error.OutOfMemory => |e| return e,
                };
            }
        }
    };

    const payload = try t.arena.create(ast.Payload.Func);
    payload.* = .{
        .base = .{ .tag = .func },
        .data = .{
            .is_pub = ctx.is_pub,
            .is_extern = ctx.is_extern,
            .is_export = ctx.is_export,
            .is_inline = ctx.is_always_inline,
            .is_var_args = switch (func_ty.kind) {
                .normal => false,
                .variadic => true,
                .old_style => if (t.comp.target.cpu.arch.isWasm())
                    false
                else
                    !ctx.is_export and !ctx.is_always_inline and !ctx.has_body,
            },
            .name = ctx.fn_name,
            .linksection_string = ctx.linksection_string,
            .explicit_callconv = explicit_callconv,
            .params = fn_params,
            .return_type = return_type_node,
            .body = null,
            .alignment = ctx.alignment,
        },
    };
    return ZigNode.initPayload(&payload.base);
}

/// Produces a Zig AST node by translating a Type, respecting the width, but modifying the signed-ness.
/// Asserts the type is an integer.
fn transTypeIntWidthOf(t: *Translator, qt: QualType, is_signed: bool) TypeError!ZigNode {
    return loop: switch (qt.base(t.comp).type) {
        .int => |int_ty| switch (int_ty) {
            .char, .schar, .uchar => if (is_signed) .i8 else .u8,
            .short, .ushort => if (is_signed) .short else .ushort,
            .int, .uint => if (is_signed) .int else .uint,
            .long, .ulong => if (is_signed) .long else .ulong,
            .long_long, .ulong_long => if (is_signed) .longlong else .ulonglong,
            .int128, .uint128 => if (is_signed) .i128 else .u128,
            .int24, .uint24 => if (is_signed) .i24 else .u24,
        },
        .bit_int => |bit_int_ty| ZigTag.type.create(t.arena, try std.fmt.allocPrint(t.arena, "{s}{d}", .{
            if (is_signed) "i" else "u",
            bit_int_ty.bits,
        })),
        .@"enum" => |enum_ty| {
            const tag_ty = enum_ty.tag orelse
                break :loop if (is_signed) .int else .uint;

            continue :loop tag_ty.base(t.comp).type;
        },
        else => unreachable, // only call this function when it has already been determined the type is int
    };
}

// ============
// Type helpers
// ============

fn typeIsOpaque(t: *const Translator, qt: QualType) bool {
    return switch (qt.base(t.comp).type) {
        .void => true,
        .@"struct", .@"union" => |record_ty| {
            if (record_ty.layout == null) return true;
            if (t.hasUnsupportedRecordAttr(record_ty)) return true;
            return false;
        },
        else => false,
    };
}

fn unwrapArrayElem(t: *const Translator, qt: QualType) QualType {
    const max_array_depth = 1024;
    var cur = qt;
    for (0..max_array_depth) |_| {
        const array_ty = cur.get(t.comp, .array) orelse break;
        assert(array_ty.elem != cur);
        cur = array_ty.elem;
    }
    assert(!cur.is(t.comp, .array));
    return cur;
}

fn typeWasDemotedToOpaque(t: *const Translator, qt: QualType) bool {
    const elem = t.unwrapArrayElem(qt);
    return t.opaque_demotes.contains(elem.base(t.comp).qt);
}

fn typeHasWrappingOverflow(t: *Translator, qt: QualType) bool {
    if (t.signedness(qt) == .unsigned) {
        // unsigned integer overflow wraps around.
        return true;
    } else {
        // float, signed integer, and pointer overflow is undefined behavior.
        return false;
    }
}

/// Signedness of type when translated to Zig.
/// Different from `QualType.signedness()` for `char` and enums.
/// Returns null for non-int types.
fn signedness(t: *Translator, qt: QualType) ?std.builtin.Signedness {
    return loop: switch (qt.base(t.comp).type) {
        .bool => .unsigned,
        .bit_int => |bit_int| bit_int.signedness,
        .int => |int_ty| switch (int_ty) {
            .char => t.comp.getCharSignedness(),
            .schar, .short, .int, .long, .long_long, .int128, .int24 => .signed,
            .uchar, .ushort, .uint, .ulong, .ulong_long, .uint128, .uint24 => .unsigned,
        },
        .@"enum" => |enum_ty| {
            const tag_qt = enum_ty.tag orelse return .signed;
            continue :loop tag_qt.base(t.comp).type;
        },
        else => return null,
    };
}

// =====================
// Statement translation
// =====================

fn transStmt(t: *Translator, scope: *Scope, stmt: Node.Index) TransError!ZigNode {
    switch (stmt.get(t.tree)) {
        .compound_stmt => |compound| {
            return t.transCompoundStmt(scope, compound);
        },
        .static_assert => |static_assert| {
            try t.transStaticAssert(scope, static_assert);
            return .declaration;
        },
        .return_stmt => |return_stmt| return t.transReturnStmt(scope, return_stmt),
        .null_stmt => return .empty_block,
        .if_stmt => |if_stmt| return t.transIfStmt(scope, if_stmt),
        .while_stmt => |while_stmt| return t.transWhileStmt(scope, while_stmt),
        .do_while_stmt => |do_while_stmt| return t.transDoWhileStmt(scope, do_while_stmt),
        .for_stmt => |for_stmt| return t.transForStmt(scope, for_stmt),
        .continue_stmt => return .@"continue",
        .break_stmt => return t.transBreakStmt(scope),
        .typedef => |typedef_decl| {
            assert(!typedef_decl.implicit);
            try t.transTypeDef(scope, stmt);
            return .declaration;
        },
        .struct_decl, .union_decl => |record_decl| {
            try t.transRecordDecl(scope, record_decl.container_qt);
            return .declaration;
        },
        .struct_forward_decl, .union_forward_decl => |record_decl| {
            if (record_decl.definition) |some| {
                return t.transStmt(scope, some);
            }
            try t.transRecordDecl(scope, record_decl.container_qt);
            return .declaration;
        },
        .enum_decl => |enum_decl| {
            try t.transEnumDecl(scope, enum_decl.container_qt);
            return .declaration;
        },
        .enum_forward_decl => |enum_decl| {
            if (enum_decl.definition) |some| {
                return t.transStmt(scope, some);
            }
            try t.transEnumDecl(scope, enum_decl.container_qt);
            return .declaration;
        },
        .function => |function| {
            try t.transFnDecl(scope, function, stmt);
            return .declaration;
        },
        .variable => |variable| {
            try t.transVarDecl(scope, variable, stmt);
            return .declaration;
        },
        .switch_stmt => |switch_stmt| return t.transSwitch(scope, switch_stmt),
        .case_stmt, .default_stmt => {
            return t.fail(error.UnsupportedTranslation, stmt.tok(t.tree), "TODO complex switch", .{});
        },
        .goto_stmt => |goto_stmt| {
            if (t.goto_ctx) |ctx| {
                const label_name = t.tree.tokSlice(goto_stmt.label_tok);
                if (ctx.label_to_id.get(label_name)) |seg_id| {
                    assert(seg_id < ctx.segment_count);
                    ctx.label_used = true;
                    return ZigTag.continue_val.create(t.arena, .{
                        .label = ctx.switch_label,
                        .val = try t.createNumberNode(seg_id),
                    });
                }
            }
            return t.fail(error.UnsupportedTranslation, goto_stmt.label_tok, "TODO goto", .{});
        },
        .computed_goto_stmt, .labeled_stmt => {
            return t.fail(error.UnsupportedTranslation, stmt.tok(t.tree), "TODO goto", .{});
        },
        .asm_stmt => |asm_stmt| return t.transAsmStmt(scope, asm_stmt),
        .codegen_diagnostic => {
            // Could be translated as `if (true) @compileError(...)`, ignore for now.
            return t.fail(error.UnsupportedTranslation, stmt.tok(t.tree), "TODO codegen diagnostic", .{});
        },
        .decl_stmt => |decl_stmt| {
            for (decl_stmt.decls) |decl| {
                _ = try t.transStmt(scope, decl);
            }
            return .declaration;
        },
        else => return t.transExpr(scope, stmt, .unused),
    }
}

fn typeContainsNodeIndex(comptime T: type) bool {
    if (T == Node.Index) return true;
    return switch (@typeInfo(T)) {
        .optional => |opt| typeContainsNodeIndex(opt.child),
        .pointer => |ptr| typeContainsNodeIndex(ptr.child),
        .array => |arr| typeContainsNodeIndex(arr.child),
        .@"struct" => |s| blk: {
            inline for (s.field_types) |FT| {
                if (typeContainsNodeIndex(FT)) break :blk true;
            }
            break :blk false;
        },
        .@"union" => |u| blk: {
            inline for (u.field_types) |FT| {
                if (typeContainsNodeIndex(FT)) break :blk true;
            }
            break :blk false;
        },
        else => false,
    };
}

/// Iteratively walks an Aro AST subtree starting at `root`, invoking `visitor.check(t, node)`
/// on each node and stopping as soon as it returns `true`.
fn visitAroNode(t: *const Translator, root: Node.Index, visitor: anytype) Error!bool {
    @setEvalBranchQuota(10_000);
    assert(t.tree.nodes.len > 0);
    var stack: std.ArrayList(Node.Index) = .empty;
    defer stack.deinit(t.gpa);
    try stack.append(t.gpa, root);

    while (stack.pop()) |node| {
        if (visitor.check(t, node)) return true;
        switch (node.get(t.tree)) {
            .decl_ref_expr,
            .enumeration_ref,
            .function,
            .struct_decl,
            .union_decl,
            .enum_decl,
            .struct_forward_decl,
            .union_forward_decl,
            .enum_forward_decl,
            .typedef,
            .builtin_ref,
            .addr_of_label,
            => {},
            .variable => |v| {
                if (v.initializer) |init| try stack.append(t.gpa, init);
            },
            .return_stmt => |rs| switch (rs.operand) {
                .expr => |expr| try stack.append(t.gpa, expr),
                .implicit, .none => {},
            },
            .asm_stmt => |a| {
                for (a.outputs) |out| try stack.append(t.gpa, out.expr);
                for (a.inputs) |inp| try stack.append(t.gpa, inp.expr);
            },
            inline else => |payload| {
                const P = @TypeOf(payload);
                if (@typeInfo(P) == .@"struct") {
                    inline for (comptime std.meta.fieldNames(P)) |fname| {
                        const fval = @field(payload, fname);
                        const FT = @TypeOf(fval);
                        if (FT == Node.Index) {
                            try stack.append(t.gpa, fval);
                        } else if (FT == ?Node.Index) {
                            if (fval) |child| try stack.append(t.gpa, child);
                        } else if (FT == []const Node.Index) {
                            try stack.appendSlice(t.gpa, fval);
                        } else if (comptime typeContainsNodeIndex(FT)) {
                            @compileError("visitAroNode: unhandled field " ++
                                @typeName(P) ++ "." ++ fname);
                        }
                    }
                }
            },
        }
    }
    return false;
}

fn stmtContainsGoto(t: *const Translator, node: Node.Index) Error!bool {
    const Visitor = struct {
        fn check(_: @This(), tr: *const Translator, n: Node.Index) bool {
            return switch (n.get(tr.tree)) {
                .goto_stmt, .computed_goto_stmt => true,
                else => false,
            };
        }
    };
    return t.visitAroNode(node, Visitor{});
}

fn whileLoopHasUnlabeledBreak(gpa: mem.Allocator, body: ZigNode) Error!bool {
    var stack: std.ArrayList(ZigNode) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, body);

    while (stack.pop()) |node| {
        switch (node.tag()) {
            .@"break", .if_not_break => return true,
            .break_val => {
                if (node.castTag(.break_val).?.data.label == null) return true;
            },
            // Unlabeled breaks inside nested loops target those inner loops, not the outer one.
            .while_true, .@"while" => {},
            .block => try stack.appendSlice(gpa, node.castTag(.block).?.data.stmts),
            .block_single => try stack.append(gpa, node.castTag(.block_single).?.data),
            .@"if" => {
                const if_node = node.castTag(.@"if").?.data;
                try stack.append(gpa, if_node.then);
                if (if_node.@"else") |e| try stack.append(gpa, e);
            },
            .@"switch" => {
                for (node.castTag(.@"switch").?.data.cases) |case| {
                    const case_body = if (case.castTag(.switch_else)) |some|
                        some.data
                    else if (case.castTag(.switch_prong)) |some|
                        some.data.cond
                    else
                        unreachable;
                    try stack.append(gpa, case_body);
                }
            },
            else => {},
        }
    }
    return false;
}

fn isGotoSegmentTerminator(gpa: mem.Allocator, root: ZigNode) Error!bool {
    var stack: std.ArrayList(ZigNode) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, root);

    while (stack.pop()) |node| {
        switch (node.tag()) {
            .@"return",
            .return_void,
            .@"break",
            .break_label,
            .break_val,
            .@"continue",
            .continue_val,
            .@"unreachable",
            => {},
            .block => {
                const blk = node.castTag(.block).?.data;
                // A labeled block can exit early via `break :label`.
                if (blk.label != null or blk.stmts.len == 0) return false;
                try stack.append(gpa, blk.stmts[blk.stmts.len - 1]);
            },
            .block_single => try stack.append(gpa, node.castTag(.block_single).?.data),
            .@"if" => {
                const if_node = node.castTag(.@"if").?.data;
                const else_node = if_node.@"else" orelse return false;
                try stack.append(gpa, if_node.then);
                try stack.append(gpa, else_node);
            },
            .@"switch" => {
                const sw = node.castTag(.@"switch").?.data;
                if (sw.label != null or sw.cases.len == 0) return false;
                for (sw.cases) |case| {
                    const body = if (case.castTag(.switch_else)) |some|
                        some.data
                    else if (case.castTag(.switch_prong)) |some|
                        some.data.cond
                    else
                        unreachable;
                    try stack.append(gpa, body);
                }
            },
            .while_true => {
                if (try whileLoopHasUnlabeledBreak(gpa, node.castTag(.while_true).?.data)) {
                    return false;
                }
            },
            .@"while" => {
                const w = node.castTag(.@"while").?.data;
                if (w.cond.tag() != .true_literal) return false;
                if (try whileLoopHasUnlabeledBreak(gpa, w.body)) return false;
            },
            else => return false,
        }
    }
    return true;
}

fn isAroNoreturnCall(t: *const Translator, stmt: Node.Index) bool {
    assert(t.tree.nodes.len > 0);
    var cur = stmt;
    for (0..t.tree.nodes.len) |_| {
        switch (cur.get(t.tree)) {
            .paren_expr => |un| cur = un.operand,
            .cast => |c| {
                if (c.kind == .to_void or c.kind == .no_op) {
                    cur = c.operand;
                } else {
                    return false;
                }
            },
            .call_expr => |call| {
                const callee_node = if (t.unparenNode(call.callee, .cast)) |pair|
                    pair[0].operand
                else
                    call.callee;
                const ref, _ = t.unparenNode(callee_node, .decl_ref_expr) orelse return false;
                if (t.tree.attr_map.hasAttribute(ref.decl, .noreturn)) return true;
                if (ref.decl.get(t.tree) == .function) {
                    if (ref.decl.get(t.tree).function.definition) |def| {
                        return t.tree.attr_map.hasAttribute(def, .noreturn);
                    }
                }
                return false;
            },
            .builtin_call_expr => |call| {
                return mem.eql(u8, t.tree.tokSlice(call.builtin_tok), "__builtin_unreachable");
            },
            else => return false,
        }
    } else unreachable;
}

fn stripTopLabels(t: *const Translator, stmt: Node.Index) Node.Index {
    assert(t.tree.nodes.len > 0);
    var cur = stmt;
    for (0..t.tree.nodes.len) |_| {
        switch (cur.get(t.tree)) {
            .labeled_stmt => |ls| cur = ls.body,
            else => return cur,
        }
    } else unreachable;
}

const GotoSegment = struct {
    stmts: std.ArrayList(Node.Index) = .empty,
};

fn findFirstGotoSplit(t: *const Translator, body: []const Node.Index) Error!usize {
    assert(body.len > 0);
    for (body, 0..) |stmt, idx| {
        if (stmt.get(t.tree) == .labeled_stmt or try t.stmtContainsGoto(stmt)) return idx;
    }
    return body.len;
}

fn buildGotoSegments(
    t: *Translator,
    stmts: []const Node.Index,
    segments: *std.ArrayList(GotoSegment),
    label_to_id: *std.StringHashMapUnmanaged(u32),
) TransError!void {
    assert(stmts.len > 0);
    assert(segments.items.len == 0);

    for (stmts) |stmt| {
        if (stmt.get(t.tree) == .labeled_stmt) {
            const seg_id: u32 = @intCast(segments.items.len);
            try segments.append(t.gpa, .{});
            var cur = stmt;
            for (0..t.tree.nodes.len) |_| {
                if (cur.get(t.tree) != .labeled_stmt) break;
                const ls = cur.get(t.tree).labeled_stmt;
                const label_name = t.tree.tokSlice(ls.label_tok);
                const gop = try label_to_id.getOrPut(t.gpa, label_name);
                if (gop.found_existing) {
                    return t.fail(
                        error.UnsupportedTranslation,
                        ls.label_tok,
                        "duplicate label '{s}'",
                        .{label_name},
                    );
                }
                gop.value_ptr.* = seg_id;
                cur = ls.body;
            } else unreachable;

            if (cur.get(t.tree) != .null_stmt) {
                try segments.items[seg_id].stmts.append(t.gpa, cur);
            }
        } else {
            if (segments.items.len == 0) try segments.append(t.gpa, .{});
            try segments.items[segments.items.len - 1].stmts.append(t.gpa, stmt);
        }
    }
    assert(segments.items.len > 0);
}

fn recordSegmentVarDecl(
    t: *Translator,
    var_node: Node.Index,
    seg_idx: u32,
    decl_to_seg: *std.AutoHashMapUnmanaged(Node.Index, u32),
) TransError!void {
    assert(var_node.get(t.tree) == .variable);
    // Cleanup attributes run at function-scope exit in C, not at the end of a switch prong.
    if (t.tree.attr_map.hasAttribute(var_node, .cleanup)) {
        return t.fail(error.UnsupportedTranslation, var_node.tok(t.tree), "TODO goto", .{});
    }
    try decl_to_seg.put(t.gpa, var_node, seg_idx);
}

fn collectSegmentDecls(
    t: *Translator,
    segments: []const GotoSegment,
    decl_to_seg: *std.AutoHashMapUnmanaged(Node.Index, u32),
) TransError!void {
    assert(segments.len > 0);
    for (segments, 0..) |seg, seg_idx_usize| {
        const seg_idx: u32 = @intCast(seg_idx_usize);
        const is_final = seg_idx_usize + 1 == segments.len;
        for (seg.stmts.items) |stmt| {
            switch (stmt.get(t.tree)) {
                .variable => try t.recordSegmentVarDecl(stmt, seg_idx, decl_to_seg),
                .decl_stmt => |ds| {
                    for (ds.decls) |d| {
                        switch (d.get(t.tree)) {
                            .variable => try t.recordSegmentVarDecl(d, seg_idx, decl_to_seg),
                            else => if (!is_final) {
                                return t.fail(
                                    error.UnsupportedTranslation,
                                    d.tok(t.tree),
                                    "TODO goto",
                                    .{},
                                );
                            },
                        }
                    }
                },
                .typedef,
                .struct_decl,
                .union_decl,
                .enum_decl,
                .struct_forward_decl,
                .union_forward_decl,
                .enum_forward_decl,
                .function,
                => if (!is_final) {
                    return t.fail(
                        error.UnsupportedTranslation,
                        stmt.tok(t.tree),
                        "TODO goto",
                        .{},
                    );
                },
                else => {},
            }
        }
    }
}

/// Verifies in O(N) time that no local variable or type declared inside one goto segment
/// is referenced from another segment (which would be out of scope across switch prongs).
fn validateGotoSegments(t: *Translator, segments: []const GotoSegment) TransError!void {
    assert(segments.len > 0);
    var decl_to_seg: std.AutoHashMapUnmanaged(Node.Index, u32) = .empty;
    defer decl_to_seg.deinit(t.gpa);

    try t.collectSegmentDecls(segments, &decl_to_seg);
    if (decl_to_seg.count() == 0) return;

    const CrossRefVisitor = struct {
        decl_to_seg: *const std.AutoHashMapUnmanaged(Node.Index, u32),
        current_seg: u32,
        bad_tok: TokenIndex = 0,

        fn check(self: *@This(), tr: *const Translator, n: Node.Index) bool {
            switch (n.get(tr.tree)) {
                .decl_ref_expr => |dr| {
                    if (self.decl_to_seg.get(dr.decl)) |decl_seg| {
                        if (decl_seg != self.current_seg) {
                            self.bad_tok = dr.name_tok;
                            return true;
                        }
                    }
                },
                else => {},
            }
            return false;
        }
    };

    for (segments, 0..) |seg, seg_idx_usize| {
        var visitor: CrossRefVisitor = .{
            .decl_to_seg = &decl_to_seg,
            .current_seg = @intCast(seg_idx_usize),
        };
        for (seg.stmts.items) |stmt| {
            if (try t.visitAroNode(stmt, &visitor)) {
                assert(visitor.bad_tok != 0);
                return t.fail(error.UnsupportedTranslation, visitor.bad_tok, "TODO goto", .{});
            }
        }
    }
}

fn transStmtSliceInline(
    t: *Translator,
    stmts: []const Node.Index,
    block: *Scope.Block,
    strip_labels: bool,
) TransError!bool {
    for (stmts) |raw_stmt| {
        const stmt = if (strip_labels) t.stripTopLabels(raw_stmt) else raw_stmt;
        const result = try t.transStmt(&block.base, stmt);
        switch (result.tag()) {
            .declaration, .empty_block => {},
            else => {
                try block.statements.append(t.gpa, result);
                if (try isGotoSegmentTerminator(t.gpa, result) or t.isAroNoreturnCall(stmt)) {
                    return true;
                }
            },
        }
    }
    return false;
}

fn transGotoSwitch(
    t: *Translator,
    block: *Scope.Block,
    segments: []const GotoSegment,
    label_to_id: *const std.StringHashMapUnmanaged(u32),
) TransError!void {
    assert(segments.len > 0);
    const sw_label = try block.reserveMangledName("goto_sw");
    var goto_ctx: GotoContext = .{
        .switch_label = sw_label,
        .label_to_id = label_to_id,
        .segment_count = @intCast(segments.len),
    };
    const prev_goto = t.goto_ctx;
    t.goto_ctx = &goto_ctx;
    defer t.goto_ctx = prev_goto;

    const cases = try t.arena.alloc(ZigNode, segments.len + 1);
    for (segments, 0..) |seg, seg_idx| {
        var prong_block = try Scope.Block.init(t, &block.base, false);
        defer prong_block.deinit();

        const exited = try t.transStmtSliceInline(seg.stmts.items, &prong_block, false);
        if (!exited and seg_idx + 1 < segments.len) {
            goto_ctx.label_used = true;
            try prong_block.statements.append(t.gpa, try ZigTag.continue_val.create(t.arena, .{
                .label = sw_label,
                .val = try t.createNumberNode(seg_idx + 1),
            }));
        }

        const prong_cases = try t.arena.alloc(ZigNode, 1);
        prong_cases[0] = try t.createNumberNode(seg_idx);
        cases[seg_idx] = try ZigTag.switch_prong.create(t.arena, .{
            .cases = prong_cases,
            .cond = try prong_block.complete(),
        });
    }
    cases[segments.len] = try ZigTag.switch_else.create(t.arena, .@"unreachable");

    const init_state = try ZigTag.as.create(t.arena, .{
        .lhs = .u32,
        .rhs = .zero_literal,
    });
    const sw_node = try ZigTag.@"switch".create(t.arena, .{
        .label = if (goto_ctx.label_used) sw_label else null,
        .cond = init_state,
        .cases = cases,
    });
    try block.statements.append(t.gpa, sw_node);
}

fn transFnBodyCompoundStmt(
    t: *Translator,
    compound: Node.CompoundStmt,
    block: *Scope.Block,
) TransError!void {
    const prev_goto = t.goto_ctx;
    t.goto_ctx = null;
    defer t.goto_ctx = prev_goto;

    var has_top_level_label = false;
    var has_any_goto = false;
    for (compound.body) |stmt| {
        if (stmt.get(t.tree) == .labeled_stmt) has_top_level_label = true;
        if (!has_any_goto and try t.stmtContainsGoto(stmt)) has_any_goto = true;
    }
    if (!has_top_level_label) {
        return t.transCompoundStmtInline(compound, block);
    }
    if (!has_any_goto) {
        // Unused top-level labels require no labeled switch; strip them linearly.
        _ = try t.transStmtSliceInline(compound.body, block, true);
        return;
    }

    // Statements before the first top-level label or goto stay in the outer block
    // so variables declared there remain in scope across all switch segments.
    const first_split = try t.findFirstGotoSplit(compound.body);
    assert(first_split < compound.body.len);

    var segments: std.ArrayList(GotoSegment) = .empty;
    defer {
        for (segments.items) |*seg| seg.stmts.deinit(t.gpa);
        segments.deinit(t.gpa);
    }

    var label_to_id: std.StringHashMapUnmanaged(u32) = .empty;
    defer label_to_id.deinit(t.gpa);

    try t.buildGotoSegments(compound.body[first_split..], &segments, &label_to_id);
    try t.validateGotoSegments(segments.items);

    const leading_exited = try t.transStmtSliceInline(compound.body[0..first_split], block, false);
    if (leading_exited) return;

    try t.transGotoSwitch(block, segments.items, &label_to_id);
}

fn transCompoundStmtInline(t: *Translator, compound: Node.CompoundStmt, block: *Scope.Block) TransError!void {
    for (compound.body) |stmt| {
        const result = try t.transStmt(&block.base, stmt);
        switch (result.tag()) {
            .declaration, .empty_block => {},
            else => {
                try block.statements.append(t.gpa, result);
                if (result.isNoreturn()) return;
            },
        }
    }
}

fn transCompoundStmt(t: *Translator, scope: *Scope, compound: Node.CompoundStmt) TransError!ZigNode {
    var block_scope = try Scope.Block.init(t, scope, false);
    defer block_scope.deinit();
    try t.transCompoundStmtInline(compound, &block_scope);
    return try block_scope.complete();
}

fn transReturnStmt(t: *Translator, scope: *Scope, return_stmt: Node.ReturnStmt) TransError!ZigNode {
    switch (return_stmt.operand) {
        .none => return .return_void,
        .expr => |operand| {
            const return_qt = scope.findBlockReturnType();
            const rhs = try t.transExpr(scope, operand, .coercedTo(t, return_qt));
            return ZigTag.@"return".create(t.arena, rhs);
        },
        .implicit => |zero| {
            if (zero) return ZigTag.@"return".create(t.arena, .zero_literal);

            const return_qt = scope.findBlockReturnType();
            if (return_qt.is(t.comp, .void)) return .empty_block;

            return ZigTag.@"return".create(t.arena, .undefined_literal);
        },
    }
}

/// If a statement can possibly translate to a Zig assignment (either directly because it's
/// an assignment in C or indirectly via result assignment to `_`) AND it's the sole statement
/// in the body of an if statement or loop, then we need to put the statement into its own block.
/// The `else` case here corresponds to statements that could result in an assignment. If a statement
/// class never needs a block, add its enum to the top prong.
fn maybeBlockify(t: *Translator, scope: *Scope, stmt: Node.Index) TransError!ZigNode {
    switch (stmt.get(t.tree)) {
        .break_stmt,
        .continue_stmt,
        .compound_stmt,
        .decl_ref_expr,
        .enumeration_ref,
        .do_while_stmt,
        .for_stmt,
        .if_stmt,
        .return_stmt,
        .null_stmt,
        .while_stmt,
        => return t.transStmt(scope, stmt),
        else => return t.blockify(scope, stmt),
    }
}

/// Translate statement and place it in its own block.
fn blockify(t: *Translator, scope: *Scope, stmt: Node.Index) TransError!ZigNode {
    var block_scope = try Scope.Block.init(t, scope, false);
    defer block_scope.deinit();
    const result = try t.transStmt(&block_scope.base, stmt);
    try block_scope.statements.append(t.gpa, result);
    return block_scope.complete();
}

fn transIfStmt(t: *Translator, scope: *Scope, if_stmt: Node.IfStmt) TransError!ZigNode {
    var cond_scope: Scope.Condition = .{
        .base = .{
            .parent = scope,
            .id = .condition,
        },
    };
    defer cond_scope.deinit();
    const cond = try t.transExpr(&cond_scope.base, if_stmt.cond, .used_bool);

    // block needed to keep else statement from attaching to inner while
    const must_blockify = (if_stmt.else_body != null) and switch (if_stmt.then_body.get(t.tree)) {
        .while_stmt, .do_while_stmt, .for_stmt => true,
        else => false,
    };

    const then_node = if (must_blockify)
        try t.blockify(scope, if_stmt.then_body)
    else
        try t.maybeBlockify(scope, if_stmt.then_body);

    const else_node = if (if_stmt.else_body) |stmt|
        try t.maybeBlockify(scope, stmt)
    else
        null;
    return ZigTag.@"if".create(t.arena, .{ .cond = cond, .then = then_node, .@"else" = else_node });
}

fn transWhileStmt(t: *Translator, scope: *Scope, while_stmt: Node.WhileStmt) TransError!ZigNode {
    var cond_scope: Scope.Condition = .{
        .base = .{
            .parent = scope,
            .id = .condition,
        },
    };
    defer cond_scope.deinit();
    const cond = try t.transExpr(&cond_scope.base, while_stmt.cond, .used_bool);

    var loop_scope: Scope = .{
        .parent = scope,
        .id = .loop,
    };
    const body = try t.maybeBlockify(&loop_scope, while_stmt.body);
    return ZigTag.@"while".create(t.arena, .{ .cond = cond, .body = body, .cont_expr = null });
}

fn transDoWhileStmt(t: *Translator, scope: *Scope, do_stmt: Node.DoWhileStmt) TransError!ZigNode {
    var loop_scope: Scope = .{
        .parent = scope,
        .id = .do_loop,
    };

    // if (!cond) break;
    var cond_scope: Scope.Condition = .{
        .base = .{
            .parent = scope,
            .id = .condition,
        },
    };
    defer cond_scope.deinit();
    const cond = try t.transExpr(&cond_scope.base, do_stmt.cond, .used_bool);
    const if_not_break = switch (cond.tag()) {
        .true_literal => {
            const body_node = try t.maybeBlockify(&loop_scope, do_stmt.body);
            return ZigTag.while_true.create(t.arena, body_node);
        },
        else => try ZigTag.if_not_break.create(t.arena, cond),
    };

    var body_node = try t.transStmt(&loop_scope, do_stmt.body);
    if (body_node.isNoreturn()) {
        // The body node ends in a noreturn statement. Simply put it in a while (true)
        // in case it contains breaks or continues.
    } else if (do_stmt.body.get(t.tree) == .compound_stmt) {
        // there's already a block in C, so we'll append our condition to it.
        // c: do {
        // c:   a;
        // c:   b;
        // c: } while(c);
        // zig: while (true) {
        // zig:   a;
        // zig:   b;
        // zig:   if (!cond) break;
        // zig: }
        const block = body_node.castTag(.block).?;
        block.data.stmts.len += 1; // This is safe since we reserve one extra space in Scope.Block.complete.
        block.data.stmts[block.data.stmts.len - 1] = if_not_break;
    } else {
        // the C statement is without a block, so we need to create a block to contain it.
        // c: do
        // c:   a;
        // c: while(c);
        // zig: while (true) {
        // zig:   a;
        // zig:   if (!cond) break;
        // zig: }
        const statements = try t.arena.alloc(ZigNode, 2);
        statements[0] = body_node;
        statements[1] = if_not_break;
        body_node = try ZigTag.block.create(t.arena, .{ .label = null, .stmts = statements });
    }
    return ZigTag.while_true.create(t.arena, body_node);
}

fn transForStmt(t: *Translator, scope: *Scope, for_stmt: Node.ForStmt) TransError!ZigNode {
    var loop_scope: Scope = .{
        .parent = scope,
        .id = .loop,
    };

    var block_scope: ?Scope.Block = null;
    defer if (block_scope) |*bs| bs.deinit();

    if (for_stmt.init) |init| {
        block_scope = try Scope.Block.init(t, scope, false);
        loop_scope.parent = &block_scope.?.base;
        const init_node = try t.transStmt(&block_scope.?.base, init);
        if (init_node.tag() != .declaration) try loop_scope.appendNode(init_node);
    }

    var cond_scope: Scope.Condition = .{
        .base = .{
            .parent = &loop_scope,
            .id = .condition,
        },
    };
    defer cond_scope.deinit();

    const cond: ZigNode = if (for_stmt.cond) |cond|
        try t.transExpr(&cond_scope.base, cond, .used_bool)
    else
        .true_literal;

    var incr_scope = try Scope.Block.init(t, &cond_scope.base, false);
    defer incr_scope.deinit();
    const cont_expr = if (for_stmt.incr) |incr| blk: {
        const last = try t.transExpr(&incr_scope.base, incr, .unused);
        if (incr_scope.statements.items.len == 0) break :blk last;
        try incr_scope.statements.append(t.gpa, last);
        break :blk try incr_scope.complete();
    } else null;

    const body = try t.maybeBlockify(&loop_scope, for_stmt.body);
    const while_node = try ZigTag.@"while".create(t.arena, .{ .cond = cond, .body = body, .cont_expr = cont_expr });
    if (block_scope) |*bs| {
        try bs.statements.append(t.gpa, while_node);
        return try bs.complete();
    } else {
        return while_node;
    }
}

const AsmError = Error || error{UnsupportedTranslation};

const AsmOperandKind = enum {
    output,
    input,
};

/// Normalizes a GCC/Clang inline-asm clobber string to a valid Zig `std.lang.assembly.Clobbers`
/// field name, mapping `"cc"` to the target architecture's condition-code field.
pub fn normalizeAsmClobber(arch: std.Target.Cpu.Arch, raw_clobber: []const u8) ?[]const u8 {
    const trimmed = mem.trim(u8, raw_clobber, " \t");
    const name = if (trimmed.len > 0 and trimmed[0] == '%') trimmed[1..] else trimmed;
    if (name.len == 0) return null;
    if (!std.ascii.isAlphabetic(name[0]) and name[0] != '_') return null;
    for (name[1..]) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '_') return null;
    }
    if (mem.eql(u8, name, "cc")) {
        return switch (arch) {
            .x86_16, .x86, .x86c16, .x86_64 => "cc",
            .aarch64, .aarch64be => "nzcv",
            .arm, .armeb, .thumb, .thumbeb => "cpsr",
            .powerpc, .powerpcle, .powerpc64, .powerpc64le => "cr0",
            .m68k => "ccr",
            .avr => "flags",
            else => null,
        };
    }
    return name;
}

fn getAsmStringBytes(t: *const Translator, node: Node.Index) ?[]const u8 {
    switch (node.get(t.tree)) {
        .string_literal_expr => |lit| {
            if (lit.kind != .ascii and lit.kind != .utf8) return null;
        },
        else => return null,
    }
    const val = t.tree.value_map.get(node) orelse return null;
    const raw = switch (t.comp.interner.get(val.ref())) {
        .bytes => |b| b,
        else => return null,
    };
    return if (raw.len > 0 and raw[raw.len - 1] == 0) raw[0 .. raw.len - 1] else raw;
}

fn isBasicAsmStmt(t: *const Translator, asm_stmt: Node.AsmStmt) bool {
    if (asm_stmt.outputs.len > 0 or asm_stmt.inputs.len > 0 or
        asm_stmt.clobbers.len > 0 or asm_stmt.labels.len > 0)
    {
        return false;
    }
    const tok_ids = t.tree.tokens.items(.id);
    var tok_i = asm_stmt.asm_str.tok(t.tree);
    assert(tok_i < tok_ids.len);
    while (tok_i < tok_ids.len and tok_ids[tok_i] == .string_literal) : (tok_i += 1) {}
    return tok_i < tok_ids.len and tok_ids[tok_i] == .r_paren;
}

fn isAsmScalarType(t: *const Translator, qt: QualType) bool {
    if (qt.hasIncompleteSize(t.comp)) return false;
    return switch (qt.scalarKind(t.comp)) {
        .bool, .@"enum", .int, .float, .pointer, .void_pointer, .nullptr_t => true,
        .block_pointer, .complex_int, .complex_float, .none => false,
    };
}

fn isAsmGprType(t: *const Translator, qt: QualType) bool {
    if (qt.hasIncompleteSize(t.comp)) return false;
    return switch (qt.scalarKind(t.comp)) {
        .bool, .@"enum", .int, .pointer, .void_pointer, .nullptr_t => true,
        .float, .block_pointer, .complex_int, .complex_float, .none => false,
    };
}

fn mapX86FixedAsmRegister(arch: std.Target.Cpu.Arch, reg_char: u8, bits: u64) ?[]const u8 {
    assert(arch == .x86 or arch == .x86_64);
    assert(bits > 0);
    return switch (reg_char) {
        'a' => switch (bits) {
            8 => "{al}",
            16 => "{ax}",
            32 => "{eax}",
            64 => if (arch == .x86_64) "{rax}" else null,
            else => null,
        },
        'b' => switch (bits) {
            8 => "{bl}",
            16 => "{bx}",
            32 => "{ebx}",
            64 => if (arch == .x86_64) "{rbx}" else null,
            else => null,
        },
        'c' => switch (bits) {
            8 => "{cl}",
            16 => "{cx}",
            32 => "{ecx}",
            64 => if (arch == .x86_64) "{rcx}" else null,
            else => null,
        },
        'd' => switch (bits) {
            8 => "{dl}",
            16 => "{dx}",
            32 => "{edx}",
            64 => if (arch == .x86_64) "{rdx}" else null,
            else => null,
        },
        'S' => switch (bits) {
            8 => if (arch == .x86_64) "{sil}" else null,
            16 => "{si}",
            32 => "{esi}",
            64 => if (arch == .x86_64) "{rsi}" else null,
            else => null,
        },
        'D' => switch (bits) {
            8 => if (arch == .x86_64) "{dil}" else null,
            16 => "{di}",
            32 => "{edi}",
            64 => if (arch == .x86_64) "{rdi}" else null,
            else => null,
        },
        else => null,
    };
}

const AsmConstraintPrefix = struct {
    buf: [2]u8,
    len: u8,
    body: []const u8,
};

fn parseAsmConstraintPrefix(
    trimmed: []const u8,
    kind: AsmOperandKind,
) ?AsmConstraintPrefix {
    assert(trimmed.len > 0);
    var res: AsmConstraintPrefix = .{ .buf = undefined, .len = 0, .body = "" };
    var i: usize = 0;
    if (kind == .output) {
        if (trimmed[i] != '=' and trimmed[i] != '+') return null;
        res.buf[0] = trimmed[i];
        res.len = 1;
        i += 1;
        var has_earlyclobber = false;
        while (i < trimmed.len) : (i += 1) {
            if (trimmed[i] == '&') {
                if (has_earlyclobber) return null;
                has_earlyclobber = true;
                res.buf[res.len] = '&';
                res.len += 1;
            } else if (trimmed[i] != '%') {
                break;
            }
        }
    } else if (trimmed[i] == '%') {
        i += 1;
    }
    res.body = trimmed[i..];
    if (res.body.len == 0) return null;
    assert(res.len <= res.buf.len);
    return res;
}

fn translateAsmConstraint(
    t: *Translator,
    raw_constraint: []const u8,
    kind: AsmOperandKind,
    op_qt: QualType,
    out_constraints: []const []const u8,
) AsmError![]const u8 {
    const trimmed = mem.trim(u8, raw_constraint, " \t");
    if (trimmed.len == 0) return error.UnsupportedTranslation;

    const prefix = parseAsmConstraintPrefix(trimmed, kind) orelse
        return error.UnsupportedTranslation;
    const body = prefix.body;
    const arch = t.comp.target.cpu.arch;
    const mapped_body: []const u8 = blk: {
        if (mem.eql(u8, body, "r")) {
            if (!t.isAsmScalarType(op_qt)) return error.UnsupportedTranslation;
            break :blk "r";
        }
        if (kind == .input and (mem.eql(u8, body, "i") or mem.eql(u8, body, "n"))) {
            if (!t.isAsmScalarType(op_qt)) return error.UnsupportedTranslation;
            break :blk body;
        }
        if (kind == .input and arch.isAarch64() and mem.eql(u8, body, "rZ")) {
            if (!t.isAsmScalarType(op_qt)) return error.UnsupportedTranslation;
            break :blk "r";
        }
        // Tied input operand referring to a write-only output by canonical decimal index.
        if (kind == .input and (body.len == 1 or body[0] != '0')) {
            if (std.fmt.parseUnsigned(u32, body, 10)) |idx| {
                if (idx < out_constraints.len) {
                    const out_c = out_constraints[idx];
                    if (out_c.len == 0 or out_c[0] == '+') return error.UnsupportedTranslation;
                    break :blk body;
                }
            } else |_| {}
        }
        if (body.len == 1 and (arch == .x86 or arch == .x86_64) and t.isAsmGprType(op_qt)) {
            const bits = op_qt.bitSizeof(t.comp);
            if (bits > 0) {
                if (mapX86FixedAsmRegister(arch, body[0], bits)) |rn| break :blk rn;
            }
        }
        return error.UnsupportedTranslation;
    };

    return std.fmt.allocPrint(t.arena, "{s}{s}", .{ prefix.buf[0..prefix.len], mapped_body });
}

fn hasAsmOpName(op_names: []const []const u8, sym: []const u8) bool {
    assert(sym.len > 0);
    for (op_names) |name| {
        if (mem.eql(u8, name, sym)) return true;
    }
    return false;
}

fn parseAsmOpIndex(
    raw: []const u8,
    start: usize,
    op_count: usize,
) ?struct { idx: u32, end: usize } {
    assert(start < raw.len);
    assert(std.ascii.isDigit(raw[start]));
    var end = start;
    while (end < raw.len and std.ascii.isDigit(raw[end])) : (end += 1) {}
    const idx = std.fmt.parseUnsigned(u32, raw[start..end], 10) catch return null;
    if (idx >= op_count) return null;
    return .{ .idx = idx, .end = end };
}

fn appendAsmNamedRef(
    gpa: mem.Allocator,
    out: *std.ArrayList(u8),
    name: []const u8,
    modifier: ?u8,
) mem.Allocator.Error!void {
    assert(name.len > 0);
    try out.appendSlice(gpa, "%[");
    try out.appendSlice(gpa, name);
    if (modifier) |mod| {
        try out.append(gpa, ':');
        try out.append(gpa, mod);
    }
    try out.append(gpa, ']');
}

fn rewriteAsmOperandRef(
    gpa: mem.Allocator,
    out: *std.ArrayList(u8),
    raw_template: []const u8,
    ref_start: usize,
    modifier: ?u8,
    op_names: []const []const u8,
) AsmError!usize {
    assert(ref_start < raw_template.len);
    assert(op_names.len > 0);
    const ch = raw_template[ref_start];
    if (ch == '[') {
        const close = mem.indexOfScalarPos(u8, raw_template, ref_start + 1, ']') orelse
            return error.UnsupportedTranslation;
        const sym = raw_template[ref_start + 1 .. close];
        if (sym.len == 0 or !hasAsmOpName(op_names, sym)) return error.UnsupportedTranslation;
        try appendAsmNamedRef(gpa, out, sym, modifier);
        return close + 1;
    }
    if (std.ascii.isDigit(ch)) {
        const parsed = parseAsmOpIndex(raw_template, ref_start, op_names.len) orelse
            return error.UnsupportedTranslation;
        try appendAsmNamedRef(gpa, out, op_names[parsed.idx], modifier);
        return parsed.end;
    }
    return error.UnsupportedTranslation;
}

fn rewriteAsmTemplate(
    t: *Translator,
    raw_template: []const u8,
    op_names: []const []const u8,
    is_basic_asm: bool,
) AsmError![]const u8 {
    assert(!is_basic_asm or op_names.len == 0);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.gpa);
    try out.ensureUnusedCapacity(t.gpa, raw_template.len);

    var i: usize = 0;
    while (i < raw_template.len) {
        if (raw_template[i] != '%') {
            try out.append(t.gpa, raw_template[i]);
            i += 1;
            continue;
        }
        // C basic asm treats `%` literally, whereas Zig always requires `%%` for a literal `%`.
        if (is_basic_asm) {
            try out.appendSlice(t.gpa, "%%");
            i += 1;
            continue;
        }
        if (i + 1 >= raw_template.len) return error.UnsupportedTranslation;
        const next = raw_template[i + 1];
        if (next == '%') {
            try out.appendSlice(t.gpa, "%%");
            i += 2;
            continue;
        }
        if (op_names.len == 0) return error.UnsupportedTranslation;

        if (std.ascii.isAlphabetic(next)) {
            if (i + 2 >= raw_template.len) return error.UnsupportedTranslation;
            i = try rewriteAsmOperandRef(t.gpa, &out, raw_template, i + 2, next, op_names);
        } else {
            i = try rewriteAsmOperandRef(t.gpa, &out, raw_template, i + 1, null, op_names);
        }
    }

    return t.arena.dupe(u8, out.items);
}

fn collectAsmOpNames(t: *Translator, asm_stmt: Node.AsmStmt) TransError![]const []const u8 {
    const total_ops = asm_stmt.outputs.len + asm_stmt.inputs.len;
    const op_names = try t.arena.alloc([]const u8, total_ops);
    if (total_ops == 0) return op_names;

    var used_op_names: std.StringHashMapUnmanaged(void) = .empty;
    defer used_op_names.deinit(t.gpa);

    for (asm_stmt.outputs) |out| {
        if (out.name != 0) {
            const name = t.tree.tokSlice(out.name);
            const gop = try used_op_names.getOrPut(t.gpa, name);
            if (gop.found_existing) {
                return t.fail(
                    error.UnsupportedTranslation,
                    out.name,
                    "duplicate asm operand name '{s}'",
                    .{name},
                );
            }
        }
    }
    for (asm_stmt.inputs) |inp| {
        if (inp.name != 0) {
            const name = t.tree.tokSlice(inp.name);
            const gop = try used_op_names.getOrPut(t.gpa, name);
            if (gop.found_existing) {
                return t.fail(
                    error.UnsupportedTranslation,
                    inp.name,
                    "duplicate asm operand name '{s}'",
                    .{name},
                );
            }
        }
    }

    var op_name_counter: u32 = 0;
    for (asm_stmt.outputs, 0..) |out, idx| {
        op_names[idx] = if (out.name != 0)
            t.tree.tokSlice(out.name)
        else
            try t.nextUniqueName(&used_op_names, "op", &op_name_counter);
    }
    for (asm_stmt.inputs, 0..) |inp, idx| {
        op_names[asm_stmt.outputs.len + idx] = if (inp.name != 0)
            t.tree.tokSlice(inp.name)
        else
            try t.nextUniqueName(&used_op_names, "op", &op_name_counter);
    }
    return op_names;
}

fn collectAsmClobbers(t: *Translator, asm_stmt: Node.AsmStmt) TransError![]const []const u8 {
    if (asm_stmt.clobbers.len == 0) return &.{};

    var clobbers: std.ArrayList([]const u8) = .empty;
    defer clobbers.deinit(t.gpa);
    var seen_clobbers: std.StringHashMapUnmanaged(void) = .empty;
    defer seen_clobbers.deinit(t.gpa);

    const arch = t.comp.target.cpu.arch;
    for (asm_stmt.clobbers) |clobber_node| {
        const raw_clobber = t.getAsmStringBytes(clobber_node) orelse {
            return t.fail(
                error.UnsupportedTranslation,
                clobber_node.tok(t.tree),
                "TODO unsupported asm clobber",
                .{},
            );
        };
        const clobber_name = normalizeAsmClobber(arch, raw_clobber) orelse {
            return t.fail(
                error.UnsupportedTranslation,
                clobber_node.tok(t.tree),
                "TODO unsupported asm clobber '{s}'",
                .{raw_clobber},
            );
        };
        const gop = try seen_clobbers.getOrPut(t.gpa, clobber_name);
        if (!gop.found_existing) {
            try clobbers.append(t.gpa, try t.arena.dupe(u8, clobber_name));
        }
    }
    return t.arena.dupe([]const u8, clobbers.items);
}

fn translateAsmConstraints(
    t: *Translator,
    asm_stmt: Node.AsmStmt,
) TransError!struct { out: []const []const u8, in: []const []const u8 } {
    const out_constraints = try t.arena.alloc([]const u8, asm_stmt.outputs.len);
    for (asm_stmt.outputs, out_constraints) |out, *c_out| {
        const raw_c = t.getAsmStringBytes(out.constraint) orelse {
            return t.fail(
                error.UnsupportedTranslation,
                out.constraint.tok(t.tree),
                "TODO unsupported asm constraint",
                .{},
            );
        };
        c_out.* = t.translateAsmConstraint(raw_c, .output, out.expr.qt(t.tree), &.{}) catch |err| {
            return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.UnsupportedTranslation => t.fail(
                    error.UnsupportedTranslation,
                    out.constraint.tok(t.tree),
                    "TODO unsupported asm constraint '{s}'",
                    .{raw_c},
                ),
            };
        };
    }

    const in_constraints = try t.arena.alloc([]const u8, asm_stmt.inputs.len);
    for (asm_stmt.inputs, in_constraints) |inp, *c_in| {
        const raw_c = t.getAsmStringBytes(inp.constraint) orelse {
            return t.fail(
                error.UnsupportedTranslation,
                inp.constraint.tok(t.tree),
                "TODO unsupported asm constraint",
                .{},
            );
        };
        c_in.* = t.translateAsmConstraint(
            raw_c,
            .input,
            inp.expr.qt(t.tree),
            out_constraints,
        ) catch |err| {
            return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.UnsupportedTranslation => t.fail(
                    error.UnsupportedTranslation,
                    inp.constraint.tok(t.tree),
                    "TODO unsupported asm constraint '{s}'",
                    .{raw_c},
                ),
            };
        };
    }

    assert(out_constraints.len == asm_stmt.outputs.len);
    assert(in_constraints.len == asm_stmt.inputs.len);
    return .{ .out = out_constraints, .in = in_constraints };
}

fn isVectorElementAccess(t: *const Translator, node: Node.Index) bool {
    const access, _ = t.unparenNode(node, .array_access_expr) orelse return false;
    return access.base.qt(t.tree).is(t.comp, .vector);
}

const AsmBlockBuildArgs = struct {
    asm_stmt: Node.AsmStmt,
    op_names: []const []const u8,
    out_constraints: []const []const u8,
    out_expr_nodes: []const ZigNode,
    zig_inputs: []const ast.Payload.Asm.Input,
    clobbers: []const []const u8,
    template_lit: ZigNode,
    is_volatile: bool,
};

const AsmWriteback = struct {
    ref_ident: ZigNode,
    tmp_ident: ZigNode,
};

fn createAsmTempOutput(
    t: *Translator,
    block_scope: *Scope.Block,
    out: Node.AsmStmt.Operand,
    expr_node: ZigNode,
    c_out: []const u8,
) TransError!struct { tmp_name: []const u8, wb: AsmWriteback } {
    assert(expr_node.tag() != .identifier);
    assert(c_out.len > 0);

    const ref_name = try block_scope.reserveMangledName("asm_ref");
    const ref_decl = try ZigTag.var_simple.create(t.arena, .{
        .name = ref_name,
        .init = try ZigTag.address_of.create(t.arena, expr_node),
    });
    try block_scope.statements.append(t.gpa, ref_decl);

    const ref_ident = try ZigTag.identifier.create(t.arena, ref_name);
    const tmp_name = try block_scope.reserveMangledName("asm_out");
    const out_ty = try t.transType(
        &block_scope.base,
        out.expr.qt(t.tree),
        out.expr.tok(t.tree),
    );
    const tmp_init: ZigNode = if (c_out[0] == '+')
        try ZigTag.deref.create(t.arena, ref_ident)
    else
        .undefined_literal;
    const tmp_decl = try ZigTag.var_decl.create(t.arena, .{
        .is_pub = false,
        .is_const = false,
        .is_extern = false,
        .is_export = false,
        .is_threadlocal = false,
        .alignment = null,
        .linksection_string = null,
        .name = tmp_name,
        .type = out_ty,
        .init = tmp_init,
    });
    try block_scope.statements.append(t.gpa, tmp_decl);

    return .{
        .tmp_name = tmp_name,
        .wb = .{
            .ref_ident = ref_ident,
            .tmp_ident = try ZigTag.identifier.create(t.arena, tmp_name),
        },
    };
}

fn buildAsmWithTempOutputs(
    t: *Translator,
    scope: *Scope,
    args: *const AsmBlockBuildArgs,
) TransError!ZigNode {
    const outputs = args.asm_stmt.outputs;
    assert(outputs.len > 0);
    assert(outputs.len == args.out_constraints.len);
    assert(outputs.len == args.out_expr_nodes.len);

    // Evaluate non-identifier output addresses once before the asm runs, store asm outputs
    // into local temporaries, and write them back through the saved pointers afterwards.
    var block_scope = try Scope.Block.init(t, scope, false);
    defer block_scope.deinit();

    const zig_outputs = try t.arena.alloc(ast.Payload.Asm.Output, outputs.len);
    const writebacks = try t.gpa.alloc(?AsmWriteback, outputs.len);
    defer t.gpa.free(writebacks);

    for (outputs, args.out_expr_nodes, args.out_constraints, zig_outputs, writebacks, 0..) |
        out,
        expr_node,
        c_out,
        *zig_out,
        *wb,
        idx,
    | {
        if (expr_node.tag() == .identifier) {
            zig_out.* = .{
                .symbolic_name = args.op_names[idx],
                .constraint = c_out,
                .ident = expr_node.castTag(.identifier).?.data,
            };
            wb.* = null;
            continue;
        }
        const temp = try t.createAsmTempOutput(&block_scope, out, expr_node, c_out);
        zig_out.* = .{
            .symbolic_name = args.op_names[idx],
            .constraint = c_out,
            .ident = temp.tmp_name,
        };
        wb.* = temp.wb;
    }

    const asm_node = try ZigTag.@"asm".create(t.arena, .{
        .is_volatile = args.is_volatile,
        .template = args.template_lit,
        .outputs = zig_outputs,
        .inputs = args.zig_inputs,
        .clobbers = args.clobbers,
    });
    try block_scope.statements.append(t.gpa, asm_node);

    for (writebacks) |maybe_wb| {
        const wb = maybe_wb orelse continue;
        const lhs = try ZigTag.deref.create(t.arena, wb.ref_ident);
        try block_scope.statements.append(t.gpa, try t.createBinOpNode(.assign, lhs, wb.tmp_ident));
    }
    return block_scope.complete();
}

fn translateAsmOutputs(
    t: *Translator,
    scope: *Scope,
    outputs: []const Node.AsmStmt.Operand,
) TransError!struct { nodes: []const ZigNode, need_block: bool } {
    const out_expr_nodes = try t.arena.alloc(ZigNode, outputs.len);
    var need_block = false;
    for (outputs, out_expr_nodes) |out, *expr_node| {
        if ((try t.unwrapBitfieldAccess(scope, out.expr)) != null) {
            return t.fail(
                error.UnsupportedTranslation,
                out.expr.tok(t.tree),
                "TODO bitfield asm output",
                .{},
            );
        }
        if (t.isRecordBackedVectorExpr(out.expr) or t.isVectorElementAccess(out.expr)) {
            return t.fail(
                error.UnsupportedTranslation,
                out.expr.tok(t.tree),
                "TODO vector asm output",
                .{},
            );
        }
        expr_node.* = try t.transExpr(scope, out.expr, .usedAs(t, out.expr.qt(t.tree)));
        if (expr_node.tag() != .identifier) need_block = true;
    }
    return .{ .nodes = out_expr_nodes, .need_block = need_block };
}

fn translateAsmInputs(
    t: *Translator,
    scope: *Scope,
    inputs: []const Node.AsmStmt.Operand,
    in_constraints: []const []const u8,
    op_names: []const []const u8,
    output_count: usize,
) TransError![]const ast.Payload.Asm.Input {
    assert(inputs.len == in_constraints.len);
    assert(output_count + inputs.len == op_names.len);
    const zig_inputs = try t.arena.alloc(ast.Payload.Asm.Input, inputs.len);
    for (inputs, in_constraints, zig_inputs, 0..) |inp, c_in, *zig_in, idx| {
        zig_in.* = .{
            .symbolic_name = op_names[output_count + idx],
            .constraint = c_in,
            .expr = try t.transExpr(scope, inp.expr, .usedAs(t, inp.expr.qt(t.tree))),
        };
    }
    return zig_inputs;
}

fn buildAsmDirect(t: *Translator, args: *const AsmBlockBuildArgs) Error!ZigNode {
    const outputs = args.asm_stmt.outputs;
    assert(outputs.len == args.out_constraints.len);
    assert(outputs.len == args.out_expr_nodes.len);
    const zig_outputs = try t.arena.alloc(ast.Payload.Asm.Output, outputs.len);
    for (
        args.out_expr_nodes,
        args.out_constraints,
        zig_outputs,
        0..,
    ) |expr_node, c_out, *zig_out, idx| {
        zig_out.* = .{
            .symbolic_name = args.op_names[idx],
            .constraint = c_out,
            .ident = expr_node.castTag(.identifier).?.data,
        };
    }
    return ZigTag.@"asm".create(t.arena, .{
        .is_volatile = args.is_volatile,
        .template = args.template_lit,
        .outputs = zig_outputs,
        .inputs = args.zig_inputs,
        .clobbers = args.clobbers,
    });
}

fn transAsmStmt(t: *Translator, scope: *Scope, asm_stmt: Node.AsmStmt) TransError!ZigNode {
    if (asm_stmt.quals.goto or asm_stmt.labels.len > 0) {
        return t.fail(error.UnsupportedTranslation, asm_stmt.asm_tok, "TODO asm goto", .{});
    }

    const raw_template = t.getAsmStringBytes(asm_stmt.asm_str) orelse {
        return t.fail(
            error.UnsupportedTranslation,
            asm_stmt.asm_str.tok(t.tree),
            "TODO non-literal asm template",
            .{},
        );
    };

    const op_names = try t.collectAsmOpNames(asm_stmt);
    const is_basic = t.isBasicAsmStmt(asm_stmt);
    const rewritten_template = t.rewriteAsmTemplate(raw_template, op_names, is_basic) catch |err| {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.UnsupportedTranslation => t.fail(
                error.UnsupportedTranslation,
                asm_stmt.asm_str.tok(t.tree),
                "TODO unsupported asm template",
                .{},
            ),
        };
    };

    const clobbers = try t.collectAsmClobbers(asm_stmt);
    const constraints = try t.translateAsmConstraints(asm_stmt);
    const outs = try t.translateAsmOutputs(scope, asm_stmt.outputs);
    const zig_inputs = try t.translateAsmInputs(
        scope,
        asm_stmt.inputs,
        constraints.in,
        op_names,
        asm_stmt.outputs.len,
    );

    const template_lit = try ZigTag.string_literal.create(
        t.arena,
        try std.fmt.allocPrint(t.arena, "\"{f}\"", .{std.zig.fmtString(rewritten_template)}),
    );
    // In GCC/Clang, asm statements with no output operands are implicitly volatile.
    const build_args: AsmBlockBuildArgs = .{
        .asm_stmt = asm_stmt,
        .op_names = op_names,
        .out_constraints = constraints.out,
        .out_expr_nodes = outs.nodes,
        .zig_inputs = zig_inputs,
        .clobbers = clobbers,
        .template_lit = template_lit,
        .is_volatile = asm_stmt.quals.@"volatile" or asm_stmt.outputs.len == 0,
    };
    return if (outs.need_block)
        t.buildAsmWithTempOutputs(scope, &build_args)
    else
        t.buildAsmDirect(&build_args);
}

fn transSwitch(t: *Translator, scope: *Scope, switch_stmt: Node.SwitchStmt) TransError!ZigNode {
    var block_scope = try Scope.Block.init(t, scope, true);
    defer block_scope.deinit();

    var switch_scope: Scope.Switch = .{
        .base = .{
            .parent = &block_scope.base,
            .id = .@"switch",
        },
        .label = block_scope.label.?,
    };

    const base_scope = &switch_scope.base;

    var cond_scope: Scope.Condition = .{
        .base = .{
            // The switch condition is not in the switch scope yet, so any `break`s
            // should apply to the outer scope e.g. `switch ({ if (x == 1) break; 0; })`.
            .parent = &block_scope.base,
            .id = .condition,
        },
    };
    defer cond_scope.deinit();
    const switch_expr = try t.transExpr(&cond_scope.base, switch_stmt.cond, .used_non_bool);

    var cases: std.ArrayList(ZigNode) = .empty;
    defer cases.deinit(t.gpa);
    var has_default = false;

    const body_node = switch_stmt.body.get(t.tree);
    if (body_node != .compound_stmt) {
        return t.fail(error.UnsupportedTranslation, switch_stmt.switch_tok, "TODO complex switch", .{});
    }
    const body = body_node.compound_stmt.body;
    // Iterate over switch body and collect all cases.
    // Fallthrough is handled by duplicating statements.
    for (body, 0..) |stmt, i| {
        switch (stmt.get(t.tree)) {
            .case_stmt => {
                var items: std.ArrayList(ZigNode) = .empty;
                defer items.deinit(t.gpa);
                const sub = try t.transCaseStmt(base_scope, stmt, &items);
                const res = try t.transSwitchProngStmt(base_scope, sub, body[i..]);

                if (items.items.len == 0) {
                    has_default = true;
                    const switch_else = try ZigTag.switch_else.create(t.arena, res);
                    try cases.append(t.gpa, switch_else);
                } else {
                    const switch_prong = try ZigTag.switch_prong.create(t.arena, .{
                        .cases = try t.arena.dupe(ZigNode, items.items),
                        .cond = res,
                    });
                    try cases.append(t.gpa, switch_prong);
                }
            },
            .default_stmt => |default_stmt| {
                has_default = true;

                var sub = default_stmt.body;
                while (true) switch (sub.get(t.tree)) {
                    .case_stmt => |sub_case| sub = sub_case.body,
                    .default_stmt => |sub_default| sub = sub_default.body,
                    else => break,
                };

                const res = try t.transSwitchProngStmt(base_scope, sub, body[i..]);

                const switch_else = try ZigTag.switch_else.create(t.arena, res);
                try cases.append(t.gpa, switch_else);
            },
            else => {}, // collected in transSwitchProngStmt
        }
    }

    if (!has_default) {
        const else_prong = try ZigTag.switch_else.create(t.arena, .empty_block);
        try cases.append(t.gpa, else_prong);
    }

    const switch_node = try ZigTag.@"switch".create(t.arena, .{
        .cond = switch_expr,
        .cases = try t.arena.dupe(ZigNode, cases.items),
    });
    if (!switch_scope.label_used) {
        block_scope.label = null;
    }
    try block_scope.statements.append(t.gpa, switch_node);
    return try block_scope.complete();
}

/// Collects all items for this case, returns the first statement after the labels.
/// If items ends up empty, the prong should be translated as an else.
fn transCaseStmt(
    t: *Translator,
    scope: *Scope,
    stmt: Node.Index,
    items: *std.ArrayList(ZigNode),
) TransError!Node.Index {
    var sub = stmt;
    var seen_default = false;
    while (true) {
        switch (sub.get(t.tree)) {
            .default_stmt => |default_stmt| {
                seen_default = true;
                items.items.len = 0;
                sub = default_stmt.body;
            },
            .case_stmt => |case_stmt| {
                if (seen_default) {
                    items.items.len = 0;
                    sub = case_stmt.body;
                    continue;
                }

                const expr = if (case_stmt.end) |end| blk: {
                    const start_node = try t.transExpr(scope, case_stmt.start, .used_non_bool);
                    const end_node = try t.transExpr(scope, end, .used_non_bool);

                    break :blk try ZigTag.ellipsis3.create(t.arena, .{ .lhs = start_node, .rhs = end_node });
                } else try t.transExpr(scope, case_stmt.start, .used_non_bool);

                try items.append(t.gpa, expr);
                sub = case_stmt.body;
            },
            else => return sub,
        }
    }
}

/// Collects all statements seen by this case into a block.
/// Avoids creating a block if the first statement is a break or return.
fn transSwitchProngStmt(
    t: *Translator,
    scope: *Scope,
    stmt: Node.Index,
    body: []const Node.Index,
) TransError!ZigNode {
    switch (stmt.get(t.tree)) {
        .case_stmt, .default_stmt => unreachable,
        else => {
            var block_scope = try Scope.Block.init(t, scope, false);
            defer block_scope.deinit();

            // we do not need to translate `stmt` since it is the first stmt of `body`
            try t.transSwitchProngStmtInline(&block_scope, body);
            return try block_scope.complete();
        },
    }
}

/// Collects all statements seen by this case into a block.
fn transSwitchProngStmtInline(
    t: *Translator,
    block: *Scope.Block,
    body: []const Node.Index,
) TransError!void {
    for (body) |stmt| {
        switch (stmt.get(t.tree)) {
            .case_stmt => |case_stmt| {
                var sub = case_stmt.body;
                while (true) switch (sub.get(t.tree)) {
                    .case_stmt => |sub_case| sub = sub_case.body,
                    .default_stmt => |sub_default| sub = sub_default.body,
                    else => break,
                };
                const result = try t.transStmt(&block.base, sub);
                assert(result.tag() != .declaration);
                try block.statements.append(t.gpa, result);
                if (result.isNoreturn()) return;
            },
            .default_stmt => |default_stmt| {
                var sub = default_stmt.body;
                while (true) switch (sub.get(t.tree)) {
                    .case_stmt => |sub_case| sub = sub_case.body,
                    .default_stmt => |sub_default| sub = sub_default.body,
                    else => break,
                };
                const result = try t.transStmt(&block.base, sub);
                assert(result.tag() != .declaration);
                try block.statements.append(t.gpa, result);
                if (result.isNoreturn()) return;
            },
            else => {
                const result = try t.transStmt(&block.base, stmt);
                switch (result.tag()) {
                    .declaration, .empty_block => {},
                    else => {
                        try block.statements.append(t.gpa, result);
                        if (result.isNoreturn()) return;
                    },
                }
            },
        }
    }
}

fn transBreakStmt(t: *Translator, inner: *Scope) TransError!ZigNode {
    var scope = inner;

    while (true) {
        switch (scope.id) {
            .root, .loop, .do_loop => {
                return .@"break";
            },
            .@"switch" => {
                const switch_scope: *Scope.Switch =
                    @fieldParentPtr("base", scope);

                switch_scope.label_used = true;
                return ZigTag.break_label.create(t.arena, .{
                    .label = switch_scope.label,
                });
            },
            .block, .condition => {
                scope = scope.parent.?;
            },
        }
    }
}

// ======================
// Expression translation
// ======================

const ResultUsed = union(enum) {
    unused,
    used: Bool,
    /// Same as `used` but with the knowledge that the operand will be type coerced, and therefore
    /// an `@as` would be redundant. This is used to prevent redundant `@as` in integer literals.
    coerced: Bool,

    const used_bool: ResultUsed = .{ .used = .bool };
    const used_non_bool: ResultUsed = .{ .used = .non_bool };
    const coerced_bool: ResultUsed = .{ .coerced = .bool };
    const coerced_non_bool: ResultUsed = .{ .coerced = .non_bool };

    fn coercedTo(t: *const Translator, qt: QualType) ResultUsed {
        return .{ .coerced = if (qt.is(t.comp, .bool)) .bool else .non_bool };
    }

    fn usedAs(t: *const Translator, qt: QualType) ResultUsed {
        return .{ .used = if (qt.is(t.comp, .bool)) .bool else .non_bool };
    }

    fn isBoolRes(res: ResultUsed) ?bool {
        return switch (res) {
            .unused => null,
            .used, .coerced => |b| b == .bool,
        };
    }

    /// Is the result used as a Zig bool.
    const Bool = enum { bool, non_bool };
};

fn transExpr(t: *Translator, scope: *Scope, expr: Node.Index, used: ResultUsed) TransError!ZigNode {
    const qt = expr.qt(t.tree);
    return t.finishExpr(qt, used, switch (expr.get(t.tree)) {
        .paren_expr => |paren_expr| {
            return t.transExpr(scope, paren_expr.operand, used);
        },
        .cast => |cast| {
            if (used == .unused) return t.transExpr(scope, cast.operand, used);

            return t.transCastExpr(scope, cast, cast.qt, used);
        },
        .decl_ref_expr => |decl_ref| try t.transDeclRefExpr(scope, decl_ref),
        .enumeration_ref => |enum_ref| try t.transDeclRefExpr(scope, enum_ref),
        .addr_of_expr => |addr_of_expr| res: {
            if (t.isRecordBackedVectorExpr(addr_of_expr.operand)) {
                break :res try t.transVectorFieldAddrOf(scope, addr_of_expr, qt);
            }
            const operand_qt = addr_of_expr.operand.qt(t.tree);
            const operand = try t.transExpr(scope, addr_of_expr.operand, .usedAs(t, operand_qt));
            break :res try ZigTag.address_of.create(t.arena, operand);
        },
        .deref_expr => |deref_expr| res: {
            if (t.typeWasDemotedToOpaque(qt))
                return t.fail(error.UnsupportedTranslation, deref_expr.op_tok, "cannot dereference opaque type", .{});

            // Dereferencing a function pointer is a no-op.
            if (qt.is(t.comp, .func)) return t.transExpr(scope, deref_expr.operand, used);

            const operand = try t.transExpr(scope, deref_expr.operand, .used_non_bool);
            break :res try ZigTag.deref.create(t.arena, operand);
        },
        .bool_not_expr => |bool_not_expr| try ZigTag.not.create(t.arena, try t.transExpr(scope, bool_not_expr.operand, .used_bool)),
        .bit_not_expr => |bit_not_expr| try ZigTag.bit_not.create(t.arena, try t.transExpr(scope, bit_not_expr.operand, .usedAs(t, qt))),
        .plus_expr => |plus_expr| return t.transExpr(scope, plus_expr.operand, used),
        .negate_expr => |negate_expr| res: {
            const operand_qt = negate_expr.operand.qt(t.tree);
            if (!t.typeHasWrappingOverflow(operand_qt)) {
                const sub_expr_node = try t.transExpr(scope, negate_expr.operand, .usedAs(t, qt));
                break :res try ZigTag.negate.create(t.arena, sub_expr_node);
            } else if (t.signedness(operand_qt) == .unsigned) {
                // use -% x for unsigned integers
                break :res try ZigTag.negate_wrap.create(t.arena, try t.transExpr(scope, negate_expr.operand, .usedAs(t, qt)));
            } else return t.fail(error.UnsupportedTranslation, negate_expr.op_tok, "C negation with non float non integer", .{});
        },
        .div_expr => |div_expr| res: {
            if (qt.isInt(t.comp) and t.signedness(qt) == .signed) {
                // signed integer division uses @divTrunc
                const lhs = try t.transExpr(scope, div_expr.lhs, .usedAs(t, qt));
                const rhs = try t.transExpr(scope, div_expr.rhs, .usedAs(t, qt));
                break :res try ZigTag.div_trunc.create(t.arena, .{ .lhs = lhs, .rhs = rhs });
            }
            // unsigned/float division uses the operator
            break :res try t.transBinExpr(scope, div_expr, .div);
        },
        .mod_expr => |mod_expr| res: {
            if (qt.isInt(t.comp) and t.signedness(qt) == .signed) {
                // signed integer remainder uses __helpers.signedRemainder
                const lhs = try t.transExpr(scope, mod_expr.lhs, .usedAs(t, qt));
                const rhs = try t.transExpr(scope, mod_expr.rhs, .usedAs(t, qt));
                break :res try t.createHelperCallNode(.signedRemainder, &.{ lhs, rhs });
            }
            // unsigned/float division uses the operator
            break :res try t.transBinExpr(scope, mod_expr, .mod);
        },
        .add_expr => |add_expr| res: {
            if (t.isVoidPtr(qt)) {
                break :res try t.transVoidPtrArithmetic(scope, add_expr, .add);
            }
            // `ptr + idx` and `idx + ptr` -> ptr + @as(usize, @bitCast(@as(isize, @intCast(idx))))
            const lhs_qt = add_expr.lhs.qt(t.tree);
            const rhs_qt = add_expr.rhs.qt(t.tree);
            if (qt.isPointer(t.comp) and (t.signedness(lhs_qt) == .signed or
                t.signedness(rhs_qt) == .signed))
            {
                break :res try t.transPointerArithmeticSignedOp(scope, add_expr, .add);
            }

            if (t.signedness(qt) == .unsigned) {
                break :res try t.transBinExpr(scope, add_expr, .add_wrap);
            } else {
                break :res try t.transBinExpr(scope, add_expr, .add);
            }
        },
        .sub_expr => |sub_expr| res: {
            if (t.isVoidPtr(qt)) {
                break :res try t.transVoidPtrArithmetic(scope, sub_expr, .sub);
            }
            // `ptr - idx` -> ptr - @as(usize, @bitCast(@as(isize, @intCast(idx))))
            const lhs_qt = sub_expr.lhs.qt(t.tree);
            const rhs_qt = sub_expr.rhs.qt(t.tree);
            if (qt.isPointer(t.comp) and (t.signedness(lhs_qt) == .signed or
                t.signedness(rhs_qt) == .signed))
            {
                break :res try t.transPointerArithmeticSignedOp(scope, sub_expr, .sub);
            }

            if (sub_expr.lhs.qt(t.tree).isPointer(t.comp) and sub_expr.rhs.qt(t.tree).isPointer(t.comp)) {
                break :res try t.transPtrDiffExpr(scope, sub_expr);
            } else if (t.signedness(qt) == .unsigned) {
                break :res try t.transBinExpr(scope, sub_expr, .sub_wrap);
            } else {
                break :res try t.transBinExpr(scope, sub_expr, .sub);
            }
        },
        .mul_expr => |mul_expr| if (t.signedness(qt) == .unsigned)
            try t.transBinExpr(scope, mul_expr, .mul_wrap)
        else
            try t.transBinExpr(scope, mul_expr, .mul),

        .less_than_expr => |lt| try t.transBinExpr(scope, lt, .less_than),
        .greater_than_expr => |gt| try t.transBinExpr(scope, gt, .greater_than),
        .less_than_equal_expr => |lte| try t.transBinExpr(scope, lte, .less_than_equal),
        .greater_than_equal_expr => |gte| try t.transBinExpr(scope, gte, .greater_than_equal),
        .equal_expr => |equal_expr| try t.transBinExpr(scope, equal_expr, .equal),
        .not_equal_expr => |not_equal_expr| try t.transBinExpr(scope, not_equal_expr, .not_equal),

        .bool_and_expr => |bool_and_expr| try t.transBoolBinExpr(scope, bool_and_expr, .@"and"),
        .bool_or_expr => |bool_or_expr| try t.transBoolBinExpr(scope, bool_or_expr, .@"or"),

        .bit_and_expr => |bit_and_expr| try t.transBinExpr(scope, bit_and_expr, .bit_and),
        .bit_or_expr => |bit_or_expr| try t.transBinExpr(scope, bit_or_expr, .bit_or),
        .bit_xor_expr => |bit_xor_expr| try t.transBinExpr(scope, bit_xor_expr, .bit_xor),

        .shl_expr => |shl_expr| try t.transShiftExpr(scope, shl_expr, .shl),
        .shr_expr => |shr_expr| try t.transShiftExpr(scope, shr_expr, .shr),

        .member_access_expr => |member_access| try t.transMemberAccess(scope, .normal, member_access, null, .accessor),
        .member_access_ptr_expr => |member_access| try t.transMemberAccess(scope, .ptr, member_access, null, .accessor),
        .array_access_expr => |access| try t.transArrayAccess(scope, access, null, .accessor),

        .builtin_ref => unreachable,
        .builtin_call_expr => |call| return t.transBuiltinCall(scope, expr, call, used),
        .call_expr => |call| return t.transCall(scope, call, used),

        .builtin_types_compatible_p => |compatible| blk: {
            const lhs = try t.transType(scope, compatible.lhs, compatible.builtin_tok);
            const rhs = try t.transType(scope, compatible.rhs, compatible.builtin_tok);

            break :blk try ZigTag.equal.create(t.arena, .{
                .lhs = lhs,
                .rhs = rhs,
            });
        },
        .builtin_choose_expr => |choose| return t.transCondExpr(scope, choose, used),
        .cond_expr => |cond_expr| return t.transCondExpr(scope, cond_expr, used),
        .binary_cond_expr => |conditional| return t.transBinaryCondExpr(scope, conditional, used),
        .cond_dummy_expr => unreachable,

        .assign_expr => |assign| return t.transAssignExpr(scope, assign, used),
        .add_assign_expr => |assign| return t.transCompoundAssign(scope, assign, used),
        .sub_assign_expr => |assign| return t.transCompoundAssign(scope, assign, used),
        .mul_assign_expr => |assign| return t.transCompoundAssign(scope, assign, used),
        .div_assign_expr => |assign| return t.transCompoundAssign(scope, assign, used),
        .mod_assign_expr => |assign| return t.transCompoundAssign(scope, assign, used),
        .shl_assign_expr => |assign| return t.transCompoundAssign(scope, assign, used),
        .shr_assign_expr => |assign| return t.transCompoundAssign(scope, assign, used),
        .bit_and_assign_expr => |assign| return t.transCompoundAssign(scope, assign, used),
        .bit_xor_assign_expr => |assign| return t.transCompoundAssign(scope, assign, used),
        .bit_or_assign_expr => |assign| return t.transCompoundAssign(scope, assign, used),
        .compound_assign_dummy_expr => {
            assert(used != .unused);
            return t.compound_assign_dummy.?;
        },

        .comma_expr => |comma_expr| return t.transCommaExpr(scope, comma_expr, used),
        .pre_inc_expr => |un| return t.transIncDecExpr(scope, un, .pre, .inc, used),
        .pre_dec_expr => |un| return t.transIncDecExpr(scope, un, .pre, .dec, used),
        .post_inc_expr => |un| return t.transIncDecExpr(scope, un, .post, .inc, used),
        .post_dec_expr => |un| return t.transIncDecExpr(scope, un, .post, .dec, used),

        .int_literal => return t.transIntLiteral(scope, expr, used),
        .char_literal => return t.transCharLiteral(scope, expr, used),
        .float_literal => return t.transFloatLiteral(scope, expr, used),
        .string_literal_expr => |literal| return t.transStringLiteral(scope, expr, literal, used),
        .bool_literal => res: {
            const val = t.tree.value_map.get(expr).?;
            break :res if (val.toBool(t.comp))
                .true_literal
            else
                .false_literal;
        },
        .nullptr_literal => .null_literal,
        .imaginary_literal => |literal| {
            return t.fail(error.UnsupportedTranslation, literal.op_tok, "TODO complex numbers", .{});
        },
        .compound_literal_expr => |literal| return t.transCompoundLiteral(scope, literal, used),

        .default_init_expr => |default_init| return t.transDefaultInit(scope, default_init, used),
        .array_init_expr => |array_init| return t.transArrayInit(scope, array_init, used),
        .union_init_expr => |union_init| return t.transUnionInit(scope, union_init, used),
        .struct_init_expr => |struct_init| return t.transStructInit(scope, struct_init, used),
        .array_filler_expr => unreachable,

        .sizeof_expr => |sizeof| return t.transTypeInfo(scope, .sizeof, sizeof, used),
        .alignof_expr => |alignof| return t.transTypeInfo(scope, .alignof, alignof, used),
        .countof_expr => |countof_expr| {
            return t.fail(error.UnsupportedTranslation, countof_expr.op_tok, "TODO _Countof", .{});
        },

        .imag_expr, .real_expr => |un| {
            return t.fail(error.UnsupportedTranslation, un.op_tok, "TODO complex numbers", .{});
        },
        .addr_of_label => |addr_of_label| {
            return t.fail(error.UnsupportedTranslation, addr_of_label.label_tok, "TODO computed goto", .{});
        },

        .generic_expr => |generic| return t.transExpr(scope, generic.chosen, used),
        .generic_association_expr => |generic| return t.transExpr(scope, generic.expr, used),
        .generic_default_expr => |generic| return t.transExpr(scope, generic.expr, used),

        .stmt_expr => |stmt_expr| return t.transStmtExpr(scope, stmt_expr, used),

        .builtin_convertvector => |convertvector| try t.transConvertvectorExpr(scope, convertvector),
        .builtin_shufflevector => |shufflevector| try t.transShufflevectorExpr(scope, shufflevector),

        .builtin_va_arg_pack, .builtin_va_arg_pack_len => |va_arg_pack| {
            return t.fail(error.UnsupportedTranslation, va_arg_pack.builtin_tok, "TODO va arg pack", .{});
        },

        .compound_stmt,
        .static_assert,
        .return_stmt,
        .null_stmt,
        .if_stmt,
        .while_stmt,
        .do_while_stmt,
        .for_stmt,
        .continue_stmt,
        .break_stmt,
        .labeled_stmt,
        .switch_stmt,
        .case_stmt,
        .default_stmt,
        .goto_stmt,
        .computed_goto_stmt,
        .asm_stmt,
        .decl_stmt,
        .global_asm,
        .typedef,
        .struct_decl,
        .union_decl,
        .enum_decl,
        .function,
        .param,
        .variable,
        .enum_field,
        .record_field,
        .struct_forward_decl,
        .union_forward_decl,
        .enum_forward_decl,
        .empty_decl,
        .codegen_diagnostic,
        .alignas_type,
        .identifier_arg,
        => unreachable, // not an expression
    });
}

const QualFlags = struct {
    @"const": bool = false,
    @"volatile": bool = false,

    fn merge(self: *QualFlags, qt: QualType) void {
        self.@"const" = self.@"const" or qt.@"const";
        self.@"volatile" = self.@"volatile" or qt.@"volatile";
    }
};

/// Computes effective const/volatile qualifiers of an lvalue expression,
/// propagating qualifiers from enclosing qualified structs/unions and arrays
/// when Aro's member access node only preserves the field's own qualifiers.
fn lvalQualifiers(t: *const Translator, node: Node.Index) QualFlags {
    assert(t.tree.nodes.len > 0);
    var cur = node;
    var res: QualFlags = .{};
    for (0..t.tree.nodes.len) |_| {
        var elem_qt = cur.qt(t.tree);
        res.merge(elem_qt);
        while (elem_qt.get(t.comp, .array)) |arr| {
            elem_qt = arr.elem;
            res.merge(elem_qt);
        }
        switch (cur.get(t.tree)) {
            .paren_expr => |un| cur = un.operand,
            .member_access_expr => |ma| cur = ma.base,
            .member_access_ptr_expr => |ma| {
                if (ma.base.qt(t.tree).get(t.comp, .pointer)) |ptr| res.merge(ptr.child);
                if (t.unparenNode(ma.base, .addr_of_expr)) |pair| {
                    cur = pair[0].operand;
                    continue;
                }
                break;
            },
            .array_access_expr => |aa| {
                if (aa.base.qt(t.tree).get(t.comp, .pointer)) |ptr| {
                    res.merge(ptr.child);
                    if (t.unparenNode(aa.base, .cast)) |pair| {
                        if (pair[0].kind == .array_to_pointer) {
                            cur = pair[0].operand;
                            continue;
                        }
                    }
                    if (t.unparenNode(aa.base, .addr_of_expr)) |pair| {
                        cur = pair[0].operand;
                        continue;
                    }
                    break;
                }
                cur = aa.base;
            },
            .deref_expr => |d| {
                if (d.operand.qt(t.tree).get(t.comp, .pointer)) |ptr| res.merge(ptr.child);
                if (t.unparenNode(d.operand, .cast)) |pair| {
                    if (pair[0].kind == .array_to_pointer) {
                        cur = pair[0].operand;
                        continue;
                    }
                }
                if (t.unparenNode(d.operand, .addr_of_expr)) |pair| {
                    cur = pair[0].operand;
                    continue;
                }
                break;
            },
            else => break,
        }
    } else unreachable;
    return res;
}

fn castAwayQualifiers(
    t: *Translator,
    node: ZigNode,
    src: QualFlags,
    dest_elem: QualType,
) Error!ZigNode {
    var res = node;
    if (src.@"const" and !dest_elem.@"const") {
        res = try ZigTag.const_cast.create(t.arena, res);
    }
    if (src.@"volatile" and !dest_elem.@"volatile") {
        res = try ZigTag.volatile_cast.create(t.arena, res);
    }
    return res;
}

fn transCastExpr(
    t: *Translator,
    scope: *Scope,
    cast: Node.Cast,
    dest_qt: QualType,
    used: ResultUsed,
) TransError!ZigNode {
    assert(used != .unused);
    const operand: ZigNode = switch (cast.kind) {
        .no_op => {
            const operand = cast.operand.get(t.tree);
            if (operand == .cast) {
                // A no-op cast adds qualifiers which matters when translating
                // string literals which are non-const in C but const in Zig.
                return t.transCastExpr(scope, operand.cast, cast.qt, used);
            }
            if (dest_qt.get(t.comp, .pointer)) |dest_ptr| {
                if (t.unparenNode(cast.operand, .addr_of_expr)) |pair| {
                    const lval_quals = t.lvalQualifiers(pair[0].operand);
                    const drops_qual = (lval_quals.@"const" and !dest_ptr.child.@"const") or
                        (lval_quals.@"volatile" and !dest_ptr.child.@"volatile");
                    if (drops_qual) {
                        const sub = try t.transExpr(scope, cast.operand, .used_non_bool);
                        const casted = try t.castAwayQualifiers(sub, lval_quals, dest_ptr.child);
                        return t.finishExpr(dest_qt, used, casted);
                    }
                }
            }
            return t.transExpr(scope, cast.operand, used);
        },
        .lval_to_rval => {
            // Type stays the same, the result can be returned as is.
            return t.transExpr(scope, cast.operand, used);
        },
        .function_to_pointer => {
            // The type changes to a pointer so the result needs to be finished
            // in case it is used as a bool.
            const sub_expr_node = try t.transExpr(scope, cast.operand, .used_non_bool);
            return t.finishExpr(dest_qt, used, sub_expr_node);
        },
        .int_cast => int_cast: {
            const src_qt = cast.operand.qt(t.tree);

            if (cast.implicit) {
                if (t.tree.value_map.get(cast.operand)) |val| {
                    const max_int = try aro.Value.maxInt(dest_qt, t.comp);
                    const min_int = try aro.Value.minInt(dest_qt, t.comp);

                    if (val.compare(.lte, max_int, t.comp) and val.compare(.gte, min_int, t.comp)) {
                        break :int_cast try t.transExpr(scope, cast.operand, .coercedTo(t, dest_qt));
                    }
                }
            }
            const operand = try t.transExpr(scope, cast.operand, .usedAs(t, dest_qt));
            break :int_cast try t.transIntCast(operand, src_qt, dest_qt);
        },
        .to_void => {
            return try t.transExpr(scope, cast.operand, used);
        },
        .null_to_pointer => .null_literal,
        .array_to_pointer => array_to_pointer: {
            const child_qt = dest_qt.childType(t.comp);

            if (t.unparenNode(cast.operand, .string_literal_expr)) |pair| {
                const literal, const index = pair;
                if (used.isBoolRes().?) {
                    // @intFromPtr("foo") != 0, always true
                    const str = switch (literal.kind) {
                        .ascii, .utf8 => try t.transNarrowStringLiteral(index, literal, .u8, .used_non_bool, .in_type),
                        .utf16, .utf32, .wide => try t.transStringLiteral(scope, index, literal, .used_non_bool),
                    };

                    const int_from_ptr = try ZigTag.int_from_ptr.create(t.arena, str);
                    return ZigTag.not_equal.create(t.arena, .{ .lhs = int_from_ptr, .rhs = .zero_literal });
                }
                const sub_expr_node = try t.transExpr(scope, cast.operand, .usedAs(t, dest_qt));

                const casted = if (child_qt.@"const")
                    sub_expr_node
                else
                    try ZigTag.const_cast.create(t.arena, sub_expr_node);

                return t.finishExpr(dest_qt, used, casted);
            }

            // Flexible array members are translated as member functions returning
            // [*c]T, so no address-of + @ptrCast wrapping is needed.
            flexible: {
                if (cast.operand.qt(t.tree).arrayLen(t.comp) == null) {
                    return try t.transExpr(scope, cast.operand, used);
                }

                const member_index, const base_qt = switch (cast.operand.get(t.tree)) {
                    .member_access_expr => |ma| .{ ma.member_index, ma.base.qt(t.tree) },
                    .member_access_ptr_expr => |ma| .{ ma.member_index, ma.base.qt(t.tree).childType(t.comp) },
                    else => break :flexible,
                };
                const record = base_qt.getRecord(t.comp) orelse break :flexible;
                if (member_index != record.fields.len - 1 and base_qt.base(t.comp).type != .@"union") break :flexible;
                const array_ty = record.fields[member_index].qt.get(t.comp, .array) orelse break :flexible;
                if (t.isFlexibleArrayLen(array_ty.len)) return try t.transExpr(scope, cast.operand, used);
            }

            const sub_expr_node = try t.transExpr(scope, cast.operand, .usedAs(t, dest_qt));
            const raw_ref = try ZigTag.address_of.create(t.arena, sub_expr_node);
            const ref = try t.castAwayQualifiers(raw_ref, t.lvalQualifiers(cast.operand), child_qt);
            const align_cast = try ZigTag.align_cast.create(t.arena, ref);
            break :array_to_pointer try ZigTag.ptr_cast.create(t.arena, align_cast);
        },
        .int_to_pointer => int_to_pointer: {
            var sub_expr_node = try t.transExpr(scope, cast.operand, .usedAs(t, dest_qt));
            const operand_qt = cast.operand.qt(t.tree);
            if (t.signedness(operand_qt) == .signed or operand_qt.bitSizeof(t.comp) > t.comp.target.ptrBitWidth()) {
                sub_expr_node = try ZigTag.as.create(t.arena, .{
                    .lhs = .usize,
                    .rhs = try ZigTag.int_cast.create(t.arena, sub_expr_node),
                });
            }
            break :int_to_pointer try ZigTag.ptr_from_int.create(t.arena, sub_expr_node);
        },
        .int_to_bool => return t.transExpr(scope, cast.operand, .used_bool),
        .float_to_bool => return t.transExpr(scope, cast.operand, .used_bool),
        .pointer_to_bool => return t.transExpr(scope, cast.operand, .used_bool),
        .bool_to_int => bool_to_int: {
            const sub_expr_node = try t.transExpr(scope, cast.operand, .used_non_bool);
            break :bool_to_int try ZigTag.int_from_bool.create(t.arena, sub_expr_node);
        },
        .bool_to_float => bool_to_float: {
            const sub_expr_node = try t.transExpr(scope, cast.operand, .used_non_bool);
            const int_from_bool = try ZigTag.int_from_bool.create(t.arena, sub_expr_node);
            break :bool_to_float try ZigTag.float_from_int.create(t.arena, int_from_bool);
        },
        .bool_to_pointer => bool_to_pointer: {
            const sub_expr_node = try t.transExpr(scope, cast.operand, .used_non_bool);
            const int_from_bool = try ZigTag.int_from_bool.create(t.arena, sub_expr_node);
            break :bool_to_pointer try ZigTag.ptr_from_int.create(t.arena, int_from_bool);
        },
        .float_cast => float_cast: {
            const sub_expr_node = try t.transExpr(scope, cast.operand, .used_non_bool);
            break :float_cast try ZigTag.float_cast.create(t.arena, sub_expr_node);
        },
        .int_to_float => int_to_float: {
            const sub_expr_node = try t.transExpr(scope, cast.operand, .used_non_bool);
            break :int_to_float try ZigTag.float_from_int.create(t.arena, sub_expr_node);
        },
        .float_to_int => float_to_int: {
            const sub_expr_node = try t.transExpr(scope, cast.operand, .used_non_bool);
            break :float_to_int try ZigTag.int_from_float.create(t.arena, sub_expr_node);
        },
        .pointer_to_int => pointer_to_int: {
            const sub_expr_node = try t.transPointerCastExpr(scope, cast.operand);
            const ptr_node = try ZigTag.int_from_ptr.create(t.arena, sub_expr_node);
            break :pointer_to_int try ZigTag.int_cast.create(t.arena, ptr_node);
        },
        .bitcast => bitcast: {
            // Check for '(unsigned char*)"foo"'
            str: {
                const operand_node = cast.operand.get(t.tree);
                if (operand_node != .cast) break :str;
                if (operand_node.cast.kind != .array_to_pointer) break :str;
                const str_node = operand_node.cast.operand;
                const literal = switch (str_node.get(t.tree)) {
                    .string_literal_expr => |literal| literal,
                    else => break :str,
                };
                const dest_ptr = dest_qt.get(t.comp, .pointer).?;
                const int_child = dest_ptr.child.get(t.comp, .int) orelse break :str;
                switch (int_child) {
                    .char, .schar, .uchar => {},
                    else => break :str,
                }

                const str = switch (literal.kind) {
                    .ascii, .utf8 => try t.transNarrowStringLiteral(
                        str_node,
                        literal,
                        try t.transType(scope, dest_ptr.child, cast.l_paren),
                        .used_non_bool,
                        .in_type,
                    ),
                    .utf16, .utf32, .wide => break :str,
                };

                if (dest_ptr.child.@"const") break :bitcast str;
                break :bitcast try ZigTag.const_cast.create(t.arena, str);
            }

            const sub_expr_node = try t.transPointerCastExpr(scope, cast.operand);
            const operand_qt = cast.operand.qt(t.tree);
            if (dest_qt.get(t.comp, .pointer)) |dest_ptr| if (operand_qt.get(t.comp, .pointer)) |src_pointer| {
                var casted = try ZigTag.align_cast.create(t.arena, sub_expr_node);
                casted = try ZigTag.ptr_cast.create(t.arena, casted);

                const src_elem = src_pointer.child;
                const dest_elem = dest_ptr.child;
                var src_quals: QualFlags = if (t.unparenNode(cast.operand, .addr_of_expr)) |pair|
                    t.lvalQualifiers(pair[0].operand)
                else
                    .{};
                src_quals.merge(src_elem);
                src_quals.@"const" = src_quals.@"const" or src_elem.is(t.comp, .func);
                casted = try t.castAwayQualifiers(casted, src_quals, dest_elem);
                break :bitcast casted;
            };

            break :bitcast try ZigTag.bit_cast.create(t.arena, sub_expr_node);
        },
        .union_cast => union_cast: {
            const union_type = try t.transType(scope, dest_qt, cast.l_paren);
            if (t.typeWasDemotedToOpaque(dest_qt)) {
                return t.fail(
                    error.UnsupportedTranslation,
                    cast.l_paren,
                    "cannot cast to opaque type",
                    .{},
                );
            }

            const operand_qt = cast.operand.qt(t.tree);
            const union_base = dest_qt.base(t.comp);
            const union_fields = union_base.type.@"union".fields;
            const field_index: u32, const field = for (union_fields, 0..) |f, i| {
                // Unnamed bitfields cannot be initialized via union cast.
                if (f.name_tok == 0 and f.bit_width != .null) continue;
                if (f.qt.eql(operand_qt, t.comp)) break .{ @as(u32, @intCast(i)), f };
            } else unreachable;
            if (field.bit_width != .null) {
                break :union_cast try t.transBitfieldUnionInit(
                    scope,
                    union_base.qt,
                    union_type,
                    field_index,
                    &field,
                    cast.operand,
                    cast.l_paren,
                );
            }
            const field_name = if (field.name_tok == 0) t.anonymous_record_field_names.get(.{
                .parent = union_base.qt,
                .field = field.qt,
            }).? else field.name.lookup(t.comp);

            const field_init = try t.arena.create(ast.Payload.ContainerInit.Initializer);
            const val = try t.transExpr(scope, cast.operand, .usedAs(t, field.qt));
            const init_val = if (field.qt.is(t.comp, .vector))
                try ZigTag.bit_cast.create(t.arena, val)
            else
                val;
            field_init.* = .{ .name = field_name, .value = init_val };
            break :union_cast try ZigTag.container_init.create(t.arena, .{
                .lhs = union_type,
                .inits = field_init[0..1],
            });
        },
        else => return t.fail(error.UnsupportedTranslation, cast.l_paren, "TODO translate {s} cast", .{@tagName(cast.kind)}),
    };
    if (used == .coerced) return t.finishExpr(dest_qt, used, operand);
    const as = try ZigTag.as.create(t.arena, .{
        .lhs = try t.transType(scope, dest_qt, cast.l_paren),
        .rhs = operand,
    });
    return t.finishExpr(dest_qt, used, as);
}

fn transIntCast(
    t: *Translator,
    operand: ZigNode,
    src_qt: QualType,
    dest_qt: QualType,
) TypeError!ZigNode {
    // Compare exact bit widths rather than C integer rank; e.g. on LP64, `unsigned long` and
    // `long long` have different ranks but both are 64-bit, so casting between them needs a
    // `@bitCast` with no widening `@as`. Note: `_BitInt` is rejected by `transType`, so
    // `bitSizeof` equals the semantic integer bit width here.
    const src_bits = src_qt.bitSizeof(t.comp);
    const dest_bits = dest_qt.bitSizeof(t.comp);
    assert(src_bits > 0);
    assert(dest_bits > 0);

    const src_sign = t.signedness(src_qt).?;
    const dest_sign = t.signedness(dest_qt).?;
    const src_dest_order = std.math.order(src_bits, dest_bits);
    const different_sign = src_sign != dest_sign;
    const needs_bitcast = different_sign and !(src_sign == .unsigned and src_dest_order == .lt);

    var casted = operand;
    if (src_dest_order == .gt) {
        // No C type is smaller than the 1 bit from `@intFromBool`.
        casted = try ZigTag.truncate.create(t.arena, casted);
    }
    if (needs_bitcast) {
        if (src_dest_order != .eq) {
            casted = try ZigTag.as.create(t.arena, .{
                .lhs = try t.transTypeIntWidthOf(dest_qt, src_sign == .signed),
                .rhs = casted,
            });
        }
        return ZigTag.bit_cast.create(t.arena, casted);
    }
    return casted;
}

/// Same as `transExpr` but adds a `&` if the expression is an identifier referencing a function type.
fn transPointerCastExpr(t: *Translator, scope: *Scope, expr: Node.Index) TransError!ZigNode {
    const sub_expr_node = try t.transExpr(scope, expr, .used_non_bool);
    switch (expr.get(t.tree)) {
        .cast => |cast| if (cast.kind == .function_to_pointer and sub_expr_node.tag() == .identifier) {
            return ZigTag.address_of.create(t.arena, sub_expr_node);
        },
        else => {},
    }
    return sub_expr_node;
}

fn transDeclRefExpr(t: *Translator, scope: *Scope, decl_ref: Node.DeclRef) TransError!ZigNode {
    if (t.wip_var_inits.contains(decl_ref.decl)) return error.SelfReferential;

    const name = t.tree.tokSlice(decl_ref.name_tok);
    const maybe_alias = scope.getAlias(name);
    const mangled_name = maybe_alias orelse name;

    switch (decl_ref.decl.get(t.tree)) {
        .function => |function| if (function.definition == null and function.body == null) {
            // Try translating the decl again in case of out of scope declaration.
            try t.transFnDecl(scope, function, decl_ref.decl);
        },
        else => {},
    }

    const decl = decl_ref.decl.get(t.tree);
    const ref_expr = blk: {
        const identifier = try ZigTag.identifier.create(t.arena, mangled_name);
        if (decl_ref.qt.is(t.comp, .func) and maybe_alias != null) {
            break :blk try ZigTag.field_access.create(t.arena, .{
                .lhs = identifier,
                .field_name = name,
            });
        }
        if (decl == .variable and maybe_alias != null) {
            switch (decl.variable.storage_class) {
                .@"extern", .static => {
                    break :blk try ZigTag.field_access.create(t.arena, .{
                        .lhs = identifier,
                        .field_name = name,
                    });
                },
                else => {},
            }
        }
        break :blk identifier;
    };

    scope.skipVariableDiscard(mangled_name);
    return ref_expr;
}

fn childNeedsOptionalSinglePtr(t: *const Translator, child_qt: QualType) bool {
    return child_qt.is(t.comp, .func) or
        t.typeIsOpaque(child_qt) or
        t.typeWasDemotedToOpaque(child_qt);
}

fn isOptionalSinglePtr(t: *const Translator, qt: QualType) bool {
    const ptr_ty = qt.get(t.comp, .pointer) orelse return false;
    return t.childNeedsOptionalSinglePtr(ptr_ty.child);
}

fn transBinExpr(t: *Translator, scope: *Scope, bin: Node.Binary, op_id: ZigTag) TransError!ZigNode {
    const lhs_qt = bin.lhs.qt(t.tree);
    const rhs_qt = bin.rhs.qt(t.tree);
    const is_rel = switch (op_id) {
        .less_than, .less_than_equal, .greater_than, .greater_than_equal => true,
        else => false,
    };
    if (is_rel and (t.isOptionalSinglePtr(lhs_qt) or t.isOptionalSinglePtr(rhs_qt))) {
        assert(lhs_qt.isPointer(t.comp) or rhs_qt.isPointer(t.comp));
        // Zig forbids relational operators on optional single-item pointers (`?*anyopaque`,
        // `?*Opaque`, `?*const fn(...)`). Compare pointer addresses via `@intFromPtr`.
        var lhs = try t.transPointerCastExpr(scope, bin.lhs);
        var rhs = try t.transPointerCastExpr(scope, bin.rhs);
        if (lhs_qt.isPointer(t.comp)) lhs = try ZigTag.int_from_ptr.create(t.arena, lhs);
        if (rhs_qt.isPointer(t.comp)) rhs = try ZigTag.int_from_ptr.create(t.arena, rhs);
        return t.createBinOpNode(op_id, lhs, rhs);
    }

    const lhs = try t.transExpr(scope, bin.lhs, .used_non_bool);
    const rhs = try t.transExpr(scope, bin.rhs, .used_non_bool);
    return t.createBinOpNode(op_id, lhs, rhs);
}

fn transBoolBinExpr(t: *Translator, scope: *Scope, bin: Node.Binary, op: ZigTag) !ZigNode {
    std.debug.assert(op == .@"and" or op == .@"or");

    const lhs = try t.transExpr(scope, bin.lhs, .used_bool);
    const rhs = try t.transExpr(scope, bin.rhs, .used_bool);

    return t.createBinOpNode(op, lhs, rhs);
}

fn transShiftExpr(t: *Translator, scope: *Scope, bin: Node.Binary, op_id: ZigTag) !ZigNode {
    std.debug.assert(op_id == .shl or op_id == .shr);

    // lhs >> @intCast(rh)
    const lhs = try t.transExpr(scope, bin.lhs, .used_non_bool);

    const rhs = try t.transExpr(scope, bin.rhs, .used_non_bool);
    const rhs_casted = try ZigTag.int_cast.create(t.arena, rhs);

    return t.createBinOpNode(op_id, lhs, rhs_casted);
}

fn transCondExpr(
    t: *Translator,
    scope: *Scope,
    conditional: Node.Conditional,
    used: ResultUsed,
) TransError!ZigNode {
    var cond_scope: Scope.Condition = .{
        .base = .{
            .parent = scope,
            .id = .condition,
        },
    };
    defer cond_scope.deinit();

    const cond = try t.transExpr(&cond_scope.base, conditional.cond, .used_bool);

    var then_body = try t.transExpr(scope, conditional.then_expr, used);
    if (used == .unused) {
        then_body = try ZigTag.block_single.create(t.arena, then_body);
    }

    const else_body = try t.transExpr(scope, conditional.else_expr, used);

    // The `ResultUsed` is forwarded to both branches so no need to suppress the result here.
    return ZigTag.@"if".create(t.arena, .{ .cond = cond, .then = then_body, .@"else" = else_body });
}

fn transBinaryCondExpr(
    t: *Translator,
    scope: *Scope,
    conditional: Node.Conditional,
    used: ResultUsed,
) TransError!ZigNode {
    // GNU extension of the ternary operator where the middle expression is
    // omitted (<foo> ?: <bar>), <foo> is returned if it evaluates to true, otherwise <bar> is returned.
    // see https://gcc.gnu.org/onlinedocs/gcc/Conditionals.html

    if (used == .unused) {
        // Result unused so this can be translated as
        // if (!condition) else_expr;
        // This is because if the first operand is nonzero, the expression short-circuits.
        // That means the else-case is evaluated if the first operand _is_ zero.
        var cond_scope: Scope.Condition = .{
            .base = .{
                .parent = scope,
                .id = .condition,
            },
        };
        defer cond_scope.deinit();
        const cond = try t.transExpr(&cond_scope.base, conditional.cond, .used_bool);
        const negated_cond = try ZigTag.not.create(t.arena, cond);

        return ZigTag.@"if".create(t.arena, .{
            .cond = negated_cond,
            .then = try t.transExpr(scope, conditional.else_expr, .unused),
            .@"else" = null,
        });
    }

    // c:   (condition)?:(else_expr)
    // zig: (blk: {
    //          const _cond_temp = (condition);
    //          break :blk if (_cond_temp) _cond_temp else (else_expr);
    //      })
    var block_scope = try Scope.Block.init(t, scope, true);
    defer block_scope.deinit();

    const cond_temp = try block_scope.reserveMangledName("cond_temp");
    const init_node = try t.transExpr(&block_scope.base, conditional.cond, used);
    const temp_decl = try ZigTag.var_simple.create(t.arena, .{ .name = cond_temp, .init = init_node });
    try block_scope.statements.append(t.gpa, temp_decl);

    var cond_scope: Scope.Condition = .{
        .base = .{
            .parent = &block_scope.base,
            .id = .condition,
        },
    };
    defer cond_scope.deinit();

    const cond_ident = try ZigTag.identifier.create(t.arena, cond_temp);
    const cond_node = if (used.isBoolRes() == false)
        try t.finishExpr(conditional.cond.qt(t.tree), .used_bool, cond_ident)
    else
        cond_ident;
    const then_body = cond_ident;

    const else_body = try t.transExpr(&block_scope.base, conditional.else_expr, used);
    const if_node = try ZigTag.@"if".create(t.arena, .{
        .cond = cond_node,
        .then = then_body,
        .@"else" = else_body,
    });
    const break_node = try ZigTag.break_val.create(t.arena, .{
        .label = block_scope.label,
        .val = if_node,
    });
    try block_scope.statements.append(t.gpa, break_node);
    return block_scope.complete();
}

fn transCommaExpr(t: *Translator, scope: *Scope, bin: Node.Binary, used: ResultUsed) TransError!ZigNode {
    if (used == .unused) {
        const lhs = try t.transExpr(scope, bin.lhs, .unused);
        try scope.appendNode(lhs);
        const rhs = try t.transExpr(scope, bin.rhs, .unused);
        return rhs;
    }

    var block_scope = try Scope.Block.init(t, scope, true);
    defer block_scope.deinit();

    const lhs = try t.transExpr(&block_scope.base, bin.lhs, .unused);
    try block_scope.statements.append(t.gpa, lhs);

    const rhs = try t.transExpr(&block_scope.base, bin.rhs, used);
    const break_node = try ZigTag.break_val.create(t.arena, .{
        .label = block_scope.label,
        .val = rhs,
    });
    try block_scope.statements.append(t.gpa, break_node);

    return try block_scope.complete();
}

fn transAssignExpr(t: *Translator, scope: *Scope, bin: Node.Binary, used: ResultUsed) !ZigNode {
    if (try t.transVectorIndexAssign(scope, bin, used, .standard)) |node| return node;
    if (try t.transVectorFieldAssign(scope, bin, used, .standard)) |node| return node;
    if (try t.transBitfieldAssign(scope, bin, used, .standard)) |node| return node;

    if (used == .unused) {
        const lhs = try t.transExpr(scope, bin.lhs, .usedAs(t, bin.qt));
        const rhs = try t.transExpr(scope, bin.rhs, .coercedTo(t, bin.qt));

        return t.createBinOpNode(.assign, lhs, rhs);
    }

    var block_scope = try Scope.Block.init(t, scope, true);
    defer block_scope.deinit();

    const tmp = try block_scope.reserveMangledName("tmp");

    const rhs = try t.transExpr(&block_scope.base, bin.rhs, .usedAs(t, bin.qt));
    const tmp_decl = try ZigTag.var_simple.create(t.arena, .{
        .name = tmp,
        .init = rhs,
    });
    try block_scope.statements.append(t.gpa, tmp_decl);

    const lhs = try t.transExpr(&block_scope.base, bin.lhs, .coercedTo(t, bin.qt));
    const tmp_ident = try ZigTag.identifier.create(t.arena, tmp);

    const assign = try t.createBinOpNode(.assign, lhs, tmp_ident);
    try block_scope.statements.append(t.gpa, assign);

    const break_node = try ZigTag.break_val.create(t.arena, .{
        .label = block_scope.label,
        .val = try t.finishExpr(bin.qt, used, tmp_ident),
    });
    try block_scope.statements.append(t.gpa, break_node);

    return try block_scope.complete();
}

fn transCompoundAssign(
    t: *Translator,
    scope: *Scope,
    assign: Node.Binary,
    used: ResultUsed,
) !ZigNode {
    if (try t.transVectorIndexAssign(scope, assign, used, .compound)) |node| return node;
    if (try t.transVectorFieldAssign(scope, assign, used, .compound)) |node| return node;
    if (try t.transBitfieldAssign(scope, assign, used, .compound)) |node| return node;

    // If the result is unused we can try using the equivalent Zig operator
    // without a block
    if (used == .unused) {
        if (try t.transCompoundAssignSimple(scope, null, assign)) |some| {
            return some;
        }
    }

    // Otherwise we need to wrap the the compound assignment in a block.
    var block_scope = try Scope.Block.init(t, scope, used != .unused);
    defer block_scope.deinit();
    const ref = try block_scope.reserveMangledName("ref");

    const lhs_expr = try t.transExpr(&block_scope.base, assign.lhs, .usedAs(t, assign.qt));
    const addr_of = try ZigTag.address_of.create(t.arena, lhs_expr);
    const ref_decl = try ZigTag.var_simple.create(t.arena, .{ .name = ref, .init = addr_of });
    try block_scope.statements.append(t.gpa, ref_decl);

    const lhs_node = try ZigTag.identifier.create(t.arena, ref);
    const ref_node = try ZigTag.deref.create(t.arena, lhs_node);

    // Use the equivalent Zig operator if possible.
    if (try t.transCompoundAssignSimple(&block_scope.base, ref_node, assign)) |some| {
        try block_scope.statements.append(t.gpa, some);
    } else {
        const old_dummy = t.compound_assign_dummy;
        defer t.compound_assign_dummy = old_dummy;
        t.compound_assign_dummy = ref_node;

        // Otherwise do the operation and assignment separately.
        const rhs_node = try t.transExpr(&block_scope.base, assign.rhs, .coercedTo(t, assign.qt));
        const assign_node = try t.createBinOpNode(.assign, ref_node, rhs_node);
        try block_scope.statements.append(t.gpa, assign_node);
    }

    if (used != .unused) {
        const break_node = try ZigTag.break_val.create(t.arena, .{
            .label = block_scope.label,
            .val = try t.finishExpr(assign.qt, used, ref_node),
        });
        try block_scope.statements.append(t.gpa, break_node);
    }
    return block_scope.complete();
}

/// Translates compound assignment using the equivalent Zig operator if possible.
fn transCompoundAssignSimple(t: *Translator, scope: *Scope, lhs_dummy_opt: ?ZigNode, assign: Node.Binary) TransError!?ZigNode {
    const assign_rhs = assign.rhs.get(t.tree);
    if (assign_rhs == .cast) return null;

    const is_signed = t.signedness(assign.qt) == .signed;
    switch (assign_rhs) {
        .div_expr, .mod_expr => if (is_signed) return null,
        else => {},
    }
    const lhs_ptr = assign.qt.isPointer(t.comp);
    if (t.isVoidPtr(assign.qt)) return null;

    const bin, const op: ZigTag, const cast: enum { none, shift, usize } = switch (assign_rhs) {
        .add_expr => |bin| .{
            bin,
            if (t.typeHasWrappingOverflow(bin.qt)) .add_wrap_assign else .add_assign,
            if (lhs_ptr and t.signedness(bin.rhs.qt(t.tree)) == .signed) .usize else .none,
        },
        .sub_expr => |bin| .{
            bin,
            if (t.typeHasWrappingOverflow(bin.qt)) .sub_wrap_assign else .sub_assign,
            if (lhs_ptr and t.signedness(bin.rhs.qt(t.tree)) == .signed) .usize else .none,
        },
        .mul_expr => |bin| .{
            bin,
            if (t.typeHasWrappingOverflow(bin.qt)) .mul_wrap_assign else .mul_assign,
            .none,
        },
        .mod_expr => |bin| .{ bin, .mod_assign, .none },
        .div_expr => |bin| .{ bin, .div_assign, .none },
        .shl_expr => |bin| .{ bin, .shl_assign, .shift },
        .shr_expr => |bin| .{ bin, .shr_assign, .shift },
        .bit_and_expr => |bin| .{ bin, .bit_and_assign, .none },
        .bit_xor_expr => |bin| .{ bin, .bit_xor_assign, .none },
        .bit_or_expr => |bin| .{ bin, .bit_or_assign, .none },
        else => unreachable,
    };

    const lhs_node = blk: {
        const old_dummy = t.compound_assign_dummy;
        defer t.compound_assign_dummy = old_dummy;
        t.compound_assign_dummy = lhs_dummy_opt orelse try t.transExpr(scope, assign.lhs, .usedAs(t, bin.qt));

        break :blk try t.transExpr(scope, bin.lhs, .usedAs(t, bin.qt));
    };

    const casted_rhs = switch (cast) {
        .none => try t.transExpr(scope, bin.rhs, .coercedTo(t, bin.qt)),
        .shift => try ZigTag.int_cast.create(t.arena, try t.transExpr(scope, bin.rhs, .usedAs(t, bin.qt))),
        .usize => try t.usizeCastForWrappingPtrArithmetic(try t.transExpr(scope, bin.rhs, .usedAs(t, bin.qt))),
    };
    return try t.createBinOpNode(op, lhs_node, casted_rhs);
}

const AssignKind = enum { standard, compound };

fn transVectorIndexAssign(
    t: *Translator,
    scope: *Scope,
    bin: Node.Binary,
    used: ResultUsed,
    kind: AssignKind,
) TransError!?ZigNode {
    const vector_access = if (t.unparenNode(bin.lhs, .array_access_expr)) |pair| access: {
        const array_access, _ = pair;
        const vec_base = array_access.base.qt(t.tree).is(t.comp, .vector);
        if (!vec_base) return null;
        if (t.isRecordBackedVectorExpr(array_access.base)) return null;
        if (t.tree.value_map.contains(array_access.index)) return null;
        break :access array_access;
    } else return null;

    // Simple vec[i] = val; => vectorIndexStore(&vec, i, val);
    if (kind == .standard and used == .unused) {
        const base_node = try t.transExpr(scope, vector_access.base, .used_non_bool);
        const base_ref = try ZigTag.address_of.create(t.arena, base_node);
        const index = try t.transExpr(scope, vector_access.index, .coerced_non_bool);
        const value = try t.transExpr(scope, bin.rhs, .coerced_non_bool);
        return try t.createHelperCallNode(.vectorIndexStore, &.{ base_ref, index, value });
    }

    // Value used or compound assign, either way needs a block.
    var block_scope = try Scope.Block.init(t, scope, used != .unused);
    defer block_scope.deinit();

    // const tmp_base = &<vector_access.base>;
    const tmp_base = try block_scope.reserveMangledName("tmp_base");
    try block_scope.statements.append(
        t.gpa,
        try ZigTag.var_simple.create(t.arena, .{
            .name = tmp_base,
            .init = try ZigTag.address_of.create(
                t.arena,
                try t.transExpr(scope, vector_access.base, .used_non_bool),
            ),
        }),
    );
    const tmp_base_node = try ZigTag.identifier.create(t.arena, tmp_base);

    // const tmp_index = <vector_access.index>;
    const tmp_index = try block_scope.reserveMangledName("tmp_index");
    try block_scope.statements.append(
        t.gpa,
        try ZigTag.var_simple.create(t.arena, .{
            .name = tmp_index,
            .init = try t.transExpr(scope, vector_access.index, .used_non_bool),
        }),
    );
    const tmp_index_node = try ZigTag.identifier.create(t.arena, tmp_index);

    // const new = (vectorIndexLoad(tmp_base.*, tmp_index) <operator>) rhs;
    const new = try block_scope.reserveMangledName("new");
    try block_scope.statements.append(
        t.gpa,
        try ZigTag.var_simple.create(t.arena, .{
            .name = new,
            .init = if (kind == .standard)
                try t.transExpr(&block_scope.base, bin.rhs, .used_non_bool)
            else expr: {
                const old_dummy = t.compound_assign_dummy;
                defer t.compound_assign_dummy = old_dummy;

                const base_deref = try ZigTag.deref.create(t.arena, tmp_base_node);
                t.compound_assign_dummy = try t.createHelperCallNode(.vectorIndexLoad, &.{ base_deref, tmp_index_node });

                break :expr try t.transExpr(&block_scope.base, bin.rhs, .coerced_non_bool);
            },
        }),
    );
    const new_node = try ZigTag.identifier.create(t.arena, new);

    try block_scope.statements.append(t.gpa, try t.createHelperCallNode(.vectorIndexStore, &.{ tmp_base_node, tmp_index_node, new_node }));

    if (used != .unused) {
        const break_node = try ZigTag.break_val.create(t.arena, .{
            .label = block_scope.label,
            .val = try t.finishExpr(bin.qt, used, new_node),
        });
        try block_scope.statements.append(t.gpa, break_node);
    }
    return try block_scope.complete();
}

const PtrArithOp = enum { add, sub };
const IncDecPosition = enum { pre, post };
const IncDecKind = enum { inc, dec };
const MemberAccessKind = enum { normal, ptr };
const MemberAccessMode = enum { accessor, backing };

fn isVoidPtr(t: *const Translator, qt: QualType) bool {
    return qt.isPointer(t.comp) and qt.childType(t.comp).is(t.comp, .void);
}

fn createIncDecEffect(
    t: *Translator,
    scope: *Scope,
    un: Node.Unary,
    ref_deref: ZigNode,
    kind: IncDecKind,
    op: ZigTag,
    is_void_ptr: bool,
) TransError!ZigNode {
    if (is_void_ptr) {
        const arith_op: PtrArithOp = switch (kind) {
            .inc => .add,
            .dec => .sub,
        };
        const stepped = try t.createVoidPtrStep(scope, .{
            .ptr_qt = un.qt,
            .source_loc = un.op_tok,
            .ptr_node = ref_deref,
            .offset_usize = .one_literal,
            .op = arith_op,
        });
        return t.createBinOpNode(.assign, ref_deref, stepped);
    }
    return t.createBinOpNode(op, ref_deref, .one_literal);
}

const VectorAccessInfo = struct {
    is_const: bool = false,
    is_volatile: bool = false,
};

/// Returns qualifier info if `node` roots in a record field lowered from `@Vector` (or array of
/// `@Vector`) to `[N]Elem`, otherwise `null`.
fn findVectorRecordFieldBase(t: *const Translator, node: Node.Index) ?VectorAccessInfo {
    const max_depth = 1024;
    var cur = node;
    var quals: VectorAccessInfo = .{};
    for (0..max_depth) |_| {
        const cur_qt = cur.qt(t.tree);
        quals.is_const = quals.is_const or cur_qt.@"const";
        quals.is_volatile = quals.is_volatile or cur_qt.@"volatile";

        if (t.unparenNode(cur, .array_access_expr)) |pair| {
            var base = pair[0].base;
            if (t.unparenNode(base, .cast)) |cast_pair| {
                if (cast_pair[0].kind == .array_to_pointer) {
                    base = cast_pair[0].operand;
                }
            }
            cur = base;
            continue;
        }
        const kind: MemberAccessKind, const access: Node.MemberAccess = blk: {
            if (t.unparenNode(cur, .member_access_expr)) |pair| break :blk .{ .normal, pair[0] };
            if (t.unparenNode(cur, .member_access_ptr_expr)) |pair| break :blk .{ .ptr, pair[0] };
            return null;
        };
        const base_info = switch (kind) {
            .normal => access.base.qt(t.tree),
            .ptr => access.base.qt(t.tree).childType(t.comp),
        };
        quals.is_const = quals.is_const or base_info.@"const";
        quals.is_volatile = quals.is_volatile or base_info.@"volatile";
        const record = base_info.getRecord(t.comp) orelse return null;
        assert(access.member_index < record.fields.len);
        if (!t.fieldContainsVector(record.fields[access.member_index].qt)) return null;
        return quals;
    }
    return null;
}

fn isRecordBackedVectorExpr(t: *const Translator, node: Node.Index) bool {
    if (!node.qt(t.tree).is(t.comp, .vector)) return false;
    return t.findVectorRecordFieldBase(node) != null;
}

fn transRecordBackedVectorBacking(
    t: *Translator,
    scope: *Scope,
    node: Node.Index,
) TransError!ZigNode {
    assert(t.isRecordBackedVectorExpr(node));
    if (t.unparenNode(node, .array_access_expr)) |pair| {
        return t.transArrayAccess(scope, pair[0], null, .backing);
    }
    if (t.unparenNode(node, .member_access_expr)) |pair| {
        return t.transMemberAccess(scope, .normal, pair[0], null, .backing);
    }
    if (t.unparenNode(node, .member_access_ptr_expr)) |pair| {
        return t.transMemberAccess(scope, .ptr, pair[0], null, .backing);
    }
    unreachable;
}

fn transVectorFieldAddrOf(
    t: *Translator,
    scope: *Scope,
    addr_of_expr: Node.Unary,
    qt: QualType,
) TransError!ZigNode {
    assert(qt.isPointer(t.comp));
    assert(t.isRecordBackedVectorExpr(addr_of_expr.operand));
    const quals = t.lvalQualifiers(addr_of_expr.operand);
    const backing = try t.transRecordBackedVectorBacking(scope, addr_of_expr.operand);
    const addr = try ZigTag.address_of.create(t.arena, backing);
    const elem_qt = qt.childType(t.comp);
    const elem_ty = try t.transType(scope, elem_qt, addr_of_expr.op_tok);
    const ptr_ty = try ZigTag.c_pointer.create(t.arena, .{
        .elem_type = elem_ty,
        .is_const = elem_qt.@"const" or quals.@"const",
        .is_volatile = elem_qt.@"volatile" or quals.@"volatile",
        .is_allowzero = false,
    });
    const aligned = try ZigTag.align_cast.create(t.arena, addr);
    const casted = try ZigTag.ptr_cast.create(t.arena, aligned);
    return ZigTag.as.create(t.arena, .{ .lhs = ptr_ty, .rhs = casted });
}

fn transVectorFieldAssign(
    t: *Translator,
    scope: *Scope,
    bin: Node.Binary,
    used: ResultUsed,
    kind: AssignKind,
) TransError!?ZigNode {
    if (!t.isRecordBackedVectorExpr(bin.lhs)) return null;
    assert(bin.qt.is(t.comp, .vector));

    if (kind == .standard and used == .unused) {
        const lhs_backing = try t.transRecordBackedVectorBacking(scope, bin.lhs);
        const rhs_val = try t.transExpr(scope, bin.rhs, .usedAs(t, bin.qt));
        const rhs_casted = try ZigTag.bit_cast.create(t.arena, rhs_val);
        return try t.createBinOpNode(.assign, lhs_backing, rhs_casted);
    }

    var block_scope = try Scope.Block.init(t, scope, used != .unused);
    defer block_scope.deinit();

    // Evaluate the backing lvalue once (including any subscripts or pointer dereferences) by
    // capturing its address; this also preserves `align(1)` / `volatile` on packed records.
    const backing = try t.transRecordBackedVectorBacking(&block_scope.base, bin.lhs);
    const tmp_ref_name = try block_scope.reserveMangledName("tmp_ref");
    const tmp_ref_init = try ZigTag.address_of.create(t.arena, backing);
    try block_scope.statements.append(t.gpa, try ZigTag.var_simple.create(t.arena, .{
        .name = tmp_ref_name,
        .init = tmp_ref_init,
    }));
    const tmp_ref_ident = try ZigTag.identifier.create(t.arena, tmp_ref_name);
    const tmp_ref_deref = try ZigTag.deref.create(t.arena, tmp_ref_ident);

    const new_name = try block_scope.reserveMangledName("new");
    const new_init = if (kind == .standard)
        try t.transExpr(&block_scope.base, bin.rhs, .usedAs(t, bin.qt))
    else expr: {
        const old_dummy = t.compound_assign_dummy;
        defer t.compound_assign_dummy = old_dummy;

        const vec_ty = try t.transType(&block_scope.base, bin.qt, bin.op_tok);
        t.compound_assign_dummy = try ZigTag.as.create(t.arena, .{
            .lhs = vec_ty,
            .rhs = try ZigTag.bit_cast.create(t.arena, tmp_ref_deref),
        });
        break :expr try t.transExpr(&block_scope.base, bin.rhs, .usedAs(t, bin.qt));
    };
    try block_scope.statements.append(t.gpa, try ZigTag.var_simple.create(t.arena, .{
        .name = new_name,
        .init = new_init,
    }));
    const new_ident = try ZigTag.identifier.create(t.arena, new_name);

    const rhs_casted = try ZigTag.bit_cast.create(t.arena, new_ident);
    const store = try t.createBinOpNode(.assign, tmp_ref_deref, rhs_casted);
    try block_scope.statements.append(t.gpa, store);

    if (used != .unused) {
        const break_node = try ZigTag.break_val.create(t.arena, .{
            .label = block_scope.label,
            .val = try t.finishExpr(bin.qt, used, new_ident),
        });
        try block_scope.statements.append(t.gpa, break_node);
    }
    return try block_scope.complete();
}
const BitfieldAccess = struct {
    kind: MemberAccessKind,
    access: Node.MemberAccess,
    field_qt: QualType,
    loc: BitfieldLocation,
};

fn ensureRecordTranslated(t: *Translator, scope: *Scope, record_base_qt: QualType) Error!void {
    if (t.container_types.get(record_base_qt.unqualified()) != null) return;
    const record_ty = record_base_qt.getRecord(t.comp).?;
    var trans_scope = scope;
    if (!record_ty.isAnonymous(t.comp)) {
        if (t.weak_global_names.contains(record_ty.name.lookup(t.comp))) {
            trans_scope = &t.global_scope.base;
        }
    }
    try t.transRecordDecl(trans_scope, record_base_qt);
}

fn resolveBitfieldLocation(
    t: *Translator,
    scope: *Scope,
    base_info: QualType,
    member_index: u32,
) Error!?BitfieldLocation {
    const record = base_info.getRecord(t.comp) orelse return null;
    assert(member_index < record.fields.len);
    const field = record.fields[member_index];
    const bit_width = field.bit_width.unpack() orelse return null;

    const record_base_qt = base_info.base(t.comp).qt;
    try t.ensureRecordTranslated(scope, record_base_qt);
    const loc = t.bitfield_fields.get(.{
        .record = record_base_qt,
        .field_index = member_index,
    }) orelse return null;
    assert(loc.bit_width == bit_width);
    return loc;
}

fn unwrapBitfieldAccess(t: *Translator, scope: *Scope, node: Node.Index) Error!?BitfieldAccess {
    const kind: MemberAccessKind, const access: Node.MemberAccess = blk: {
        if (t.unparenNode(node, .member_access_expr)) |pair| break :blk .{ .normal, pair[0] };
        if (t.unparenNode(node, .member_access_ptr_expr)) |pair| break :blk .{ .ptr, pair[0] };
        return null;
    };
    const base_info = switch (kind) {
        .normal => access.base.qt(t.tree),
        .ptr => access.base.qt(t.tree).childType(t.comp),
    };
    const loc = (try t.resolveBitfieldLocation(scope, base_info, access.member_index)) orelse {
        return null;
    };
    const record = base_info.getRecord(t.comp).?;
    return .{
        .kind = kind,
        .access = access,
        .field_qt = record.fields[access.member_index].qt,
        .loc = loc,
    };
}

fn bindBitfieldBaseRef(
    t: *Translator,
    block_scope: *Scope.Block,
    bf: *const BitfieldAccess,
) TransError!ZigNode {
    const base_expr = try t.transExpr(&block_scope.base, bf.access.base, .used_non_bool);
    const tmp_base_name = try block_scope.reserveMangledName("tmp_base");
    const tmp_base_init = switch (bf.kind) {
        .normal => try ZigTag.address_of.create(t.arena, base_expr),
        .ptr => base_expr,
    };
    try block_scope.statements.append(t.gpa, try ZigTag.var_simple.create(t.arena, .{
        .name = tmp_base_name,
        .init = tmp_base_init,
    }));
    const tmp_base_ident = try ZigTag.identifier.create(t.arena, tmp_base_name);
    return ZigTag.deref.create(t.arena, tmp_base_ident);
}

/// Appends the store of `val_node` into a bitfield on `lhs_record` inside `block_scope`.
/// When `capture_result` is true, returns a node evaluating to the truncated, widened stored value
/// (otherwise discards any helper call result and returns `null`).
fn appendBitfieldBlockStore(
    t: *Translator,
    block_scope: *Scope.Block,
    lhs_record: ZigNode,
    bf: *const BitfieldAccess,
    field_c_type: ZigNode,
    val_node: ZigNode,
    opts: struct { capture_result: bool, val_is_typed: bool },
) Error!?ZigNode {
    const storage = try t.createBitfieldStorageAccess(lhs_record, &bf.loc);
    const field_bits = bf.field_qt.bitSizeof(t.comp);
    const spec: BitfieldSpec = .{
        .bit_width = bf.loc.bit_width,
        .is_bool = bf.loc.is_bool,
        .signedness = bf.loc.signedness,
    };

    switch (bf.loc.kind) {
        .bitpack_struct => |bp| {
            const bf_field = try ZigTag.field_access.create(t.arena, .{
                .lhs = storage,
                .field_name = bp.field_name,
            });
            if (opts.capture_result) {
                const tmp = try block_scope.reserveMangledName("tmp");
                const trunc_val = try t.createBitfieldTruncatedValue(
                    field_bits,
                    field_c_type,
                    spec,
                    val_node,
                    .{ .type_mode = .explicit, .val_is_typed = opts.val_is_typed },
                );
                try block_scope.statements.append(t.gpa, try ZigTag.var_simple.create(t.arena, .{
                    .name = tmp,
                    .init = trunc_val,
                }));
                const tmp_ident = try ZigTag.identifier.create(t.arena, tmp);
                const assign = try t.createBinOpNode(.assign, bf_field, tmp_ident);
                try block_scope.statements.append(t.gpa, assign);
                return try t.createBitfieldWidenedValue(
                    &bf.loc,
                    field_bits,
                    field_c_type,
                    tmp_ident,
                );
            }
            const trunc_val = try t.createBitfieldTruncatedValue(
                field_bits,
                field_c_type,
                spec,
                val_node,
                .{ .type_mode = .inferred, .val_is_typed = opts.val_is_typed },
            );
            try block_scope.statements.append(
                t.gpa,
                try t.createBinOpNode(.assign, bf_field, trunc_val),
            );
            return null;
        },
        .byte_array => {
            const write_call = try t.createBitfieldWriteCall(
                storage,
                &bf.loc,
                field_c_type,
                val_node,
            );
            if (opts.capture_result) return write_call;
            try block_scope.statements.append(t.gpa, try ZigTag.discard.create(t.arena, .{
                .should_skip = false,
                .value = write_call,
            }));
            return null;
        },
    }
}

fn transBitfieldRecordLhs(
    t: *Translator,
    scope: *Scope,
    bf: *const BitfieldAccess,
) TransError!ZigNode {
    const base_node = try t.transExpr(scope, bf.access.base, .used_non_bool);
    return switch (bf.kind) {
        .normal => base_node,
        .ptr => ZigTag.deref.create(t.arena, base_node),
    };
}

fn transBitfieldStandardAssign(
    t: *Translator,
    scope: *Scope,
    bin: Node.Binary,
    bf: *const BitfieldAccess,
    field_c_type: ZigNode,
    used: ResultUsed,
) TransError!ZigNode {
    const field_bits = bf.field_qt.bitSizeof(t.comp);
    if (bf.loc.kind == .bitpack_struct and used == .unused) {
        const lhs_record = try t.transBitfieldRecordLhs(scope, bf);
        const storage = try t.createBitfieldStorageAccess(lhs_record, &bf.loc);
        const bf_field = try ZigTag.field_access.create(t.arena, .{
            .lhs = storage,
            .field_name = bf.loc.kind.bitpack_struct.field_name,
        });
        const rhs_val = try t.transExpr(scope, bin.rhs, .usedAs(t, bin.qt));
        const trunc_val = try t.createBitfieldTruncatedValue(
            field_bits,
            field_c_type,
            .{
                .bit_width = bf.loc.bit_width,
                .is_bool = bf.loc.is_bool,
                .signedness = bf.loc.signedness,
            },
            rhs_val,
            .{ .type_mode = .inferred, .val_is_typed = false },
        );
        return t.createBinOpNode(.assign, bf_field, trunc_val);
    }

    if (bf.loc.kind == .byte_array) {
        const lhs_record = try t.transBitfieldRecordLhs(scope, bf);
        const storage = try t.createBitfieldStorageAccess(lhs_record, &bf.loc);
        const rhs_val = try t.transExpr(scope, bin.rhs, .coercedTo(t, bin.qt));
        const write_call = try t.createBitfieldWriteCall(storage, &bf.loc, field_c_type, rhs_val);
        return t.finishExpr(bin.qt, used, write_call);
    }

    // Standard assignment to a bitpack bitfield whose result value is used.
    var block_scope = try Scope.Block.init(t, scope, true);
    defer block_scope.deinit();

    const rhs_val = try t.transExpr(&block_scope.base, bin.rhs, .usedAs(t, bin.qt));
    const lhs_record = try t.transBitfieldRecordLhs(&block_scope.base, bf);
    const stored = (try t.appendBitfieldBlockStore(
        &block_scope,
        lhs_record,
        bf,
        field_c_type,
        rhs_val,
        .{ .capture_result = true, .val_is_typed = false },
    )).?;
    try block_scope.statements.append(t.gpa, try ZigTag.break_val.create(t.arena, .{
        .label = block_scope.label,
        .val = try t.finishExpr(bin.qt, used, stored),
    }));
    return block_scope.complete();
}

fn transBitfieldCompoundAssign(
    t: *Translator,
    scope: *Scope,
    bin: Node.Binary,
    bf: *const BitfieldAccess,
    field_c_type: ZigNode,
    used: ResultUsed,
) TransError!ZigNode {
    var block_scope = try Scope.Block.init(t, scope, used != .unused);
    defer block_scope.deinit();

    const lhs_record = try t.bindBitfieldBaseRef(&block_scope, bf);
    const field_bits = bf.field_qt.bitSizeof(t.comp);
    const new_val = expr: {
        const old_dummy = t.compound_assign_dummy;
        defer t.compound_assign_dummy = old_dummy;

        t.compound_assign_dummy = try t.createBitfieldReadExpr(
            lhs_record,
            &bf.loc,
            field_bits,
            field_c_type,
            .by_address,
        );
        break :expr try t.transExpr(&block_scope.base, bin.rhs, .usedAs(t, bin.qt));
    };

    const stored = try t.appendBitfieldBlockStore(
        &block_scope,
        lhs_record,
        bf,
        field_c_type,
        new_val,
        .{ .capture_result = used != .unused, .val_is_typed = false },
    );
    if (used != .unused) {
        try block_scope.statements.append(t.gpa, try ZigTag.break_val.create(t.arena, .{
            .label = block_scope.label,
            .val = try t.finishExpr(bin.qt, used, stored.?),
        }));
    }
    return block_scope.complete();
}

fn transBitfieldAssign(
    t: *Translator,
    scope: *Scope,
    bin: Node.Binary,
    used: ResultUsed,
    kind: AssignKind,
) TransError!?ZigNode {
    const bf = (try t.unwrapBitfieldAccess(scope, bin.lhs)) orelse return null;
    const field_c_type = try t.transBitfieldCType(scope, bf.field_qt, bf.access.access_tok);
    return switch (kind) {
        .standard => try t.transBitfieldStandardAssign(scope, bin, &bf, field_c_type, used),
        .compound => try t.transBitfieldCompoundAssign(scope, bin, &bf, field_c_type, used),
    };
}

fn createBitfieldIncDecValue(
    t: *Translator,
    un_qt: QualType,
    bf: *const BitfieldAccess,
    field_bits: u64,
    kind: IncDecKind,
    old_ident: ?ZigNode,
) Error!ZigNode {
    if (bf.loc.is_bool) {
        return switch (kind) {
            .inc => .true_literal,
            .dec => ZigTag.not.create(t.arena, old_ident.?),
        };
    }
    // Narrow signed bitfields promote to `int` in C before +1/-1 and wrap on conversion back, so
    // use wrapping arithmetic whenever unsigned or narrower than the underlying C type.
    const int_bits = QualType.int.bitSizeof(t.comp);
    const use_wrap = t.typeHasWrappingOverflow(un_qt) or
        bf.loc.bit_width < field_bits or
        field_bits < int_bits;
    const arith_op: ZigTag = switch (kind) {
        .inc => if (use_wrap) .add_wrap else .add,
        .dec => if (use_wrap) .sub_wrap else .sub,
    };
    return t.createBinOpNode(arith_op, old_ident.?, .one_literal);
}

fn transBitfieldIncDec(
    t: *Translator,
    scope: *Scope,
    un: Node.Unary,
    position: IncDecPosition,
    kind: IncDecKind,
    used: ResultUsed,
) TransError!?ZigNode {
    const bf = (try t.unwrapBitfieldAccess(scope, un.operand)) orelse return null;
    const field_c_type = try t.transBitfieldCType(scope, bf.field_qt, bf.access.access_tok);
    const field_bits = bf.field_qt.bitSizeof(t.comp);

    var block_scope = try Scope.Block.init(t, scope, used != .unused);
    defer block_scope.deinit();

    const lhs_record = try t.bindBitfieldBaseRef(&block_scope, &bf);
    const old_read = try t.createBitfieldReadExpr(
        lhs_record,
        &bf.loc,
        field_bits,
        field_c_type,
        .by_address,
    );
    const return_mode: enum { none, old, new } = if (used == .unused)
        .none
    else if (position == .pre)
        .new
    else
        .old;

    // `_Bool` increment unconditionally stores `true` without reading `old`; discard `old_read`
    // instead of binding an unused constant while preserving volatile read side effects.
    const needs_old = !bf.loc.is_bool or kind == .dec or return_mode == .old;
    const old_ident: ?ZigNode = if (needs_old) blk: {
        const old_name = try block_scope.reserveMangledName("old");
        try block_scope.statements.append(t.gpa, try ZigTag.var_simple.create(t.arena, .{
            .name = old_name,
            .init = old_read,
        }));
        break :blk try ZigTag.identifier.create(t.arena, old_name);
    } else blk: {
        try block_scope.statements.append(t.gpa, try ZigTag.discard.create(t.arena, .{
            .should_skip = false,
            .value = old_read,
        }));
        break :blk null;
    };

    const new_val = try t.createBitfieldIncDecValue(un.qt, &bf, field_bits, kind, old_ident);
    const stored = try t.appendBitfieldBlockStore(
        &block_scope,
        lhs_record,
        &bf,
        field_c_type,
        new_val,
        .{ .capture_result = return_mode == .new, .val_is_typed = true },
    );
    switch (return_mode) {
        .none => {},
        .old => try block_scope.statements.append(t.gpa, try ZigTag.break_val.create(t.arena, .{
            .label = block_scope.label,
            .val = try t.finishExpr(un.qt, used, old_ident.?),
        })),
        .new => try block_scope.statements.append(t.gpa, try ZigTag.break_val.create(t.arena, .{
            .label = block_scope.label,
            .val = try t.finishExpr(un.qt, used, stored.?),
        })),
    }
    return try block_scope.complete();
}

fn transIncDecExpr(
    t: *Translator,
    scope: *Scope,
    un: Node.Unary,
    position: IncDecPosition,
    kind: IncDecKind,
    used: ResultUsed,
) !ZigNode {
    if (try t.transBitfieldIncDec(scope, un, position, kind, used)) |node| return node;
    const is_void_ptr = t.isVoidPtr(un.qt);
    const is_wrapping = t.typeHasWrappingOverflow(un.qt);
    const op: ZigTag = switch (kind) {
        .inc => if (is_wrapping) .add_wrap_assign else .add_assign,
        .dec => if (is_wrapping) .sub_wrap_assign else .sub_assign,
    };

    if (used == .unused and !is_void_ptr) {
        const operand = try t.transExpr(scope, un.operand, .usedAs(t, un.qt));
        return try t.createBinOpNode(op, operand, .one_literal);
    }

    var block_scope = try Scope.Block.init(t, scope, used != .unused);
    defer block_scope.deinit();

    const ref = try block_scope.reserveMangledName("ref");
    const operand = try t.transExpr(&block_scope.base, un.operand, .coercedTo(t, un.qt));
    const operand_ref = try ZigTag.address_of.create(t.arena, operand);
    const ref_decl = try ZigTag.var_simple.create(t.arena, .{ .name = ref, .init = operand_ref });
    try block_scope.statements.append(t.gpa, ref_decl);

    const ref_ident = try ZigTag.identifier.create(t.arena, ref);
    const ref_deref = try ZigTag.deref.create(t.arena, ref_ident);
    const effect = try t.createIncDecEffect(
        &block_scope.base,
        un,
        ref_deref,
        kind,
        op,
        is_void_ptr,
    );

    if (used == .unused) {
        try block_scope.statements.append(t.gpa, effect);
        return try block_scope.complete();
    }

    switch (position) {
        .pre => {
            try block_scope.statements.append(t.gpa, effect);

            const break_node = try ZigTag.break_val.create(t.arena, .{
                .label = block_scope.label,
                .val = try t.finishExpr(un.qt, used, ref_deref),
            });
            try block_scope.statements.append(t.gpa, break_node);
        },
        .post => {
            const tmp = try block_scope.reserveMangledName("tmp");
            const tmp_decl = try ZigTag.var_simple.create(t.arena, .{ .name = tmp, .init = ref_deref });
            try block_scope.statements.append(t.gpa, tmp_decl);

            try block_scope.statements.append(t.gpa, effect);

            const tmp_ident = try ZigTag.identifier.create(t.arena, tmp);
            const break_node = try ZigTag.break_val.create(t.arena, .{
                .label = block_scope.label,
                .val = try t.finishExpr(un.qt, used, tmp_ident),
            });
            try block_scope.statements.append(t.gpa, break_node);
        },
    }

    return try block_scope.complete();
}

fn transPtrDiffExpr(t: *Translator, scope: *Scope, bin: Node.Binary) TransError!ZigNode {
    const lhs_uncasted = try t.transExpr(scope, bin.lhs, .used_non_bool);
    const rhs_uncasted = try t.transExpr(scope, bin.rhs, .used_non_bool);

    const lhs = try ZigTag.int_from_ptr.create(t.arena, lhs_uncasted);
    const rhs = try ZigTag.int_from_ptr.create(t.arena, rhs_uncasted);

    const sub_res = try t.createBinOpNode(.sub_wrap, lhs, rhs);

    // @divExact(@as(<platform-ptrdiff_t>, @bitCast(@intFromPtr(lhs)) -% @intFromPtr(rhs)), @sizeOf(<lhs target type>))
    const ptrdiff_type = try t.transTypeIntWidthOf(bin.qt, true);

    const bitcast = try ZigTag.as.create(t.arena, .{
        .lhs = ptrdiff_type,
        .rhs = try ZigTag.bit_cast.create(t.arena, sub_res),
    });

    // C standard requires that pointer subtraction operands are of the same type,
    // otherwise it is undefined behavior. So we can assume the left and right
    // sides are the same Type and arbitrarily choose left.
    const lhs_ty = try t.transType(scope, bin.lhs.qt(t.tree), bin.lhs.tok(t.tree));
    const c_pointer = t.getContainer(lhs_ty).?;

    if (c_pointer.castTag(.c_pointer)) |c_pointer_payload| {
        const sizeof = try ZigTag.sizeof.create(t.arena, c_pointer_payload.data.elem_type);
        return ZigTag.div_exact.create(t.arena, .{
            .lhs = bitcast,
            .rhs = sizeof,
        });
    } else {
        // This is an opaque/incomplete type. This subtraction exhibits Undefined Behavior by the C99 spec.
        // However, allowing subtraction on `void *` and function pointers is a commonly used extension.
        // So, just return the value in byte units, mirroring the behavior of this language extension as implemented by GCC and Clang.
        return bitcast;
    }
}

fn createVoidPtrStep(
    t: *Translator,
    scope: *Scope,
    args: struct {
        ptr_qt: QualType,
        source_loc: TokenIndex,
        ptr_node: ZigNode,
        offset_usize: ZigNode,
        op: PtrArithOp,
    },
) TransError!ZigNode {
    assert(args.ptr_qt.isPointer(t.comp));
    const child_qt = args.ptr_qt.childType(t.comp);
    assert(child_qt.is(t.comp, .void));

    const byte_ptr_ty = try ZigTag.c_pointer.create(t.arena, .{
        .elem_type = .u8,
        .is_const = child_qt.@"const",
        .is_volatile = child_qt.@"volatile",
        .is_allowzero = false,
    });
    const byte_ptr = try ZigTag.as.create(t.arena, .{
        .lhs = byte_ptr_ty,
        .rhs = try ZigTag.ptr_cast.create(t.arena, args.ptr_node),
    });
    const op_tag: ZigTag = switch (args.op) {
        .add => .add,
        .sub => .sub,
    };
    const arith = try t.createBinOpNode(op_tag, byte_ptr, args.offset_usize);
    const res_ty = try t.transType(scope, args.ptr_qt, args.source_loc);
    return try ZigTag.as.create(t.arena, .{
        .lhs = res_ty,
        .rhs = try ZigTag.ptr_cast.create(t.arena, arith),
    });
}

/// GNU extension: arithmetic on `void *` treats `sizeof(void) == 1`.
fn transVoidPtrArithmetic(
    t: *Translator,
    scope: *Scope,
    bin: Node.Binary,
    op: PtrArithOp,
) TransError!ZigNode {
    assert(t.isVoidPtr(bin.qt));
    const swap_operands = op == .add and !bin.lhs.qt(t.tree).isPointer(t.comp);
    const ptr_expr = if (swap_operands) bin.rhs else bin.lhs;
    const idx_expr = if (swap_operands) bin.lhs else bin.rhs;
    assert(ptr_expr.qt(t.tree).isPointer(t.comp));

    const ptr_node = try t.transExpr(scope, ptr_expr, .used_non_bool);
    const idx_node = try t.transExpr(scope, idx_expr, .used_non_bool);
    const idx_qt = idx_expr.qt(t.tree);
    const idx_sign = t.signedness(idx_qt).?;
    const offset_usize = if (idx_qt.is(t.comp, .bool))
        try ZigTag.as.create(t.arena, .{
            .lhs = .usize,
            .rhs = try ZigTag.int_from_bool.create(t.arena, idx_node),
        })
    else if (idx_sign == .signed)
        try t.usizeCastForWrappingPtrArithmetic(idx_node)
    else
        try ZigTag.as.create(t.arena, .{
            .lhs = .usize,
            .rhs = try ZigTag.int_cast.create(t.arena, idx_node),
        });

    return t.createVoidPtrStep(scope, .{
        .ptr_qt = bin.qt,
        .source_loc = bin.op_tok,
        .ptr_node = ptr_node,
        .offset_usize = offset_usize,
        .op = op,
    });
}

/// Translate an arithmetic expression with a pointer operand and a signed-integer operand.
/// Zig requires a usize argument for pointer arithmetic, so we intCast to isize and then
/// bitcast to usize; pointer wraparound makes the math work.
/// Zig pointer addition is not commutative (unlike C); the pointer operand needs to be on the left.
/// The + operator in C is not a sequence point so it should be safe to switch the order if necessary.
fn transPointerArithmeticSignedOp(t: *Translator, scope: *Scope, bin: Node.Binary, op_id: ZigTag) TransError!ZigNode {
    std.debug.assert(op_id == .add or op_id == .sub);

    const lhs_qt = bin.lhs.qt(t.tree);
    const swap_operands = op_id == .add and t.signedness(lhs_qt) == .signed;

    const swizzled_lhs = if (swap_operands) bin.rhs else bin.lhs;
    const swizzled_rhs = if (swap_operands) bin.lhs else bin.rhs;

    const lhs_node = try t.transExpr(scope, swizzled_lhs, .used_non_bool);
    const rhs_node = try t.transExpr(scope, swizzled_rhs, .used_non_bool);

    const bitcast_node = try t.usizeCastForWrappingPtrArithmetic(rhs_node);

    return t.createBinOpNode(op_id, lhs_node, bitcast_node);
}

fn transMemberAccess(
    t: *Translator,
    scope: *Scope,
    kind: MemberAccessKind,
    member_access: Node.MemberAccess,
    opt_base: ?ZigNode,
    access_mode: MemberAccessMode,
) TransError!ZigNode {
    const base_info = switch (kind) {
        .normal => member_access.base.qt(t.tree),
        .ptr => member_access.base.qt(t.tree).childType(t.comp),
    };
    if (t.typeWasDemotedToOpaque(base_info)) {
        return t.fail(
            error.UnsupportedTranslation,
            member_access.access_tok,
            "member access of demoted record",
            .{},
        );
    }

    const base_node = opt_base orelse blk: {
        const translated_base = try t.transExpr(scope, member_access.base, .used_non_bool);
        // Translating `member_access.base` may lazily lower the outer record and demote it to
        // opaque, so re-check before indexing `anonymous_record_field_names`.
        if (t.typeWasDemotedToOpaque(base_info)) {
            return t.fail(
                error.UnsupportedTranslation,
                member_access.access_tok,
                "member access of demoted record",
                .{},
            );
        }
        break :blk translated_base;
    };

    const record = base_info.getRecord(t.comp).?;
    const field = record.fields[member_access.member_index];
    const lhs = switch (kind) {
        .normal => base_node,
        .ptr => try ZigTag.deref.create(t.arena, base_node),
    };

    if (field.bit_width != .null) {
        const loc = (try t.resolveBitfieldLocation(
            scope,
            base_info,
            member_access.member_index,
        )) orelse return t.fail(
            error.UnsupportedTranslation,
            member_access.access_tok,
            "member access of demoted record",
            .{},
        );
        const field_c_type = try t.transBitfieldCType(scope, field.qt, member_access.access_tok);
        // Take `&storage` for lvalue bases to preserve `volatile` and avoid copying; pass `[N]u8`
        // by value for rvalue struct expressions (such as `make_span3().a`).
        const bytes_mode: BitfieldBytesMode = if (kind == .ptr or
            opt_base != null or
            t.tree.isLval(member_access.base)) .by_address else .by_value;
        return t.createBitfieldReadExpr(
            lhs,
            &loc,
            field.qt.bitSizeof(t.comp),
            field_c_type,
            bytes_mode,
        );
    }

    const field_name = if (field.name_tok == 0) t.anonymous_record_field_names.get(.{
        .parent = base_info.base(t.comp).qt,
        .field = field.qt,
    }).? else field.name.lookup(t.comp);
    const field_access = try ZigTag.field_access.create(t.arena, .{
        .lhs = lhs,
        .field_name = field_name,
    });

    // Flexible array members are translated as member functions.
    if (member_access.member_index == record.fields.len - 1 or base_info.base(t.comp).type == .@"union") {
        if (field.qt.get(t.comp, .array)) |array_ty| {
            if (t.isFlexibleArrayLen(array_ty.len)) {
                switch (access_mode) {
                    .accessor => return ZigTag.call.create(t.arena, .{ .lhs = field_access, .args = &.{} }),
                    .backing => {
                        const backing_name = try std.fmt.allocPrint(t.arena, "_{s}", .{field_name});
                        return ZigTag.field_access.create(t.arena, .{ .lhs = lhs, .field_name = backing_name });
                    },
                }
            }
        }
    }

    // Vector fields in extern records are stored as `[N]Elem` arrays.
    // Convert back to `@Vector(N, Elem)` when read in accessor mode.
    if (field.qt.is(t.comp, .vector) and access_mode == .accessor) {
        const vec_ty = try t.transType(scope, field.qt, member_access.access_tok);
        return ZigTag.as.create(t.arena, .{
            .lhs = vec_ty,
            .rhs = try ZigTag.bit_cast.create(t.arena, field_access),
        });
    }

    return field_access;
}

fn transArrayAccess(
    t: *Translator,
    scope: *Scope,
    array_access: Node.ArrayAccess,
    opt_base: ?ZigNode,
    access_mode: MemberAccessMode,
) TransError!ZigNode {
    // Unwrap the base statement if it's an array decayed to a bare pointer type
    // so that we index the array itself
    const base = base: {
        const base = array_access.base.get(t.tree);
        if (base != .cast) break :base array_access.base;
        if (base.cast.kind != .array_to_pointer) break :base array_access.base;
        break :base base.cast.operand;
    };

    const vec_field_base = t.isRecordBackedVectorExpr(base);
    const vec_base = !vec_field_base and base.qt(t.tree).is(t.comp, .vector);

    const base_node = opt_base orelse if (vec_field_base)
        try t.transRecordBackedVectorBacking(scope, base)
    else
        try t.transExpr(scope, base, .used_non_bool);
    const index = index: {
        if (vec_base and !t.tree.value_map.contains(array_access.index)) {
            // Runtime vector index
            const index = try t.transExpr(scope, array_access.index, .coerced_non_bool);
            return t.createHelperCallNode(.vectorIndexLoad, &.{ base_node, index });
        }

        const index_qt = array_access.index.qt(t.tree);
        const maybe_bigger_than_usize = type: switch (index_qt.base(t.comp).type) {
            .bool => {
                const index = try t.transExpr(scope, array_access.index, .coerced_non_bool);
                break :index try ZigTag.int_from_bool.create(t.arena, index);
            },
            .int => |int| switch (int) {
                .long_long, .ulong_long, .int128, .uint128 => true,
                else => false,
            },
            .bit_int => |bit_int| bit_int.bits > t.comp.target.ptrBitWidth(),
            .@"enum" => |e| if (e.tag) |tag| continue :type tag.base(t.comp).type else false,
            else => unreachable,
        };

        const is_nonnegative_int_literal = if (t.tree.value_map.get(array_access.index)) |val|
            val.compare(.gte, .zero, t.comp)
        else
            false;
        const is_signed = t.signedness(index_qt) == .signed;

        const sign_extend = is_signed and !is_nonnegative_int_literal;
        const index = try t.transExpr(scope, array_access.index, if (sign_extend or maybe_bigger_than_usize) .used_non_bool else .coerced_non_bool);
        if (sign_extend) {
            // First cast to `isize` to get proper sign extension and
            // then @bitCast to `usize` to satisfy the compiler.
            const index_isize = try ZigTag.as.create(t.arena, .{
                .lhs = .isize,
                .rhs = try ZigTag.int_cast.create(t.arena, index),
            });
            break :index try ZigTag.bit_cast.create(t.arena, index_isize);
        }

        if (maybe_bigger_than_usize) {
            break :index try ZigTag.int_cast.create(t.arena, index);
        }
        break :index index;
    };

    const access_node = try ZigTag.array_access.create(t.arena, .{
        .lhs = base_node,
        .rhs = index,
    });

    // Indexing into an array-of-vector record field yields `[N]Elem`; convert back to
    // `@Vector(N, Elem)` when read in accessor mode.
    if (access_mode == .accessor and
        array_access.qt.is(t.comp, .vector) and
        t.findVectorRecordFieldBase(base) != null)
    {
        const vec_ty = try t.transType(scope, array_access.qt, array_access.l_bracket_tok);
        return ZigTag.as.create(t.arena, .{
            .lhs = vec_ty,
            .rhs = try ZigTag.bit_cast.create(t.arena, access_node),
        });
    }

    return access_node;
}

fn transOffsetof(t: *Translator, scope: *Scope, arg: Node.Index) TransError!ZigNode {
    // Translate __builtin_offsetof(T, designator) as
    // @intFromPtr(&(@as(*allowzero T, @ptrFromInt(0)).designator))
    const member = try t.transMemberDesignator(scope, arg);
    const address = try ZigTag.address_of.create(t.arena, member);
    return ZigTag.int_from_ptr.create(t.arena, address);
}

fn transMemberDesignator(t: *Translator, scope: *Scope, arg: Node.Index) TransError!ZigNode {
    switch (arg.get(t.tree)) {
        .default_init_expr => |default| {
            const elem_node = try t.transType(scope, default.qt, default.last_tok);
            const ptr_ty = try ZigTag.single_pointer.create(t.arena, .{
                .elem_type = elem_node,
                .is_allowzero = true,
                .is_const = false,
                .is_volatile = false,
            });
            const zero = try ZigTag.ptr_from_int.create(t.arena, .zero_literal);
            return ZigTag.as.create(t.arena, .{ .lhs = ptr_ty, .rhs = zero });
        },
        .array_access_expr => |access| {
            const base = try t.transMemberDesignator(scope, access.base);
            return t.transArrayAccess(scope, access, base, .backing);
        },
        .member_access_expr => |access| {
            const base = try t.transMemberDesignator(scope, access.base);
            // In offsetof context, flexible array members must be accessed via
            // the backing field (`_name`) rather than the accessor function,
            // because you can't take the address of a function call result.
            return t.transMemberAccess(scope, .normal, access, base, .backing);
        },
        .cast => |cast| {
            assert(cast.kind == .array_to_pointer);
            return t.transMemberDesignator(scope, cast.operand);
        },
        else => unreachable,
    }
}

/// Normalizes C's variadic `__builtin_prefetch(addr [, rw [, locality]])` to 3 explicit
/// arguments using GCC/Clang defaults (`rw = 0`, `locality = 3`).
fn transPrefetchBuiltin(
    t: *Translator,
    scope: *Scope,
    call: Node.BuiltinCall,
) TransError!ZigNode {
    if (call.args.len < 1 or call.args.len > 3) {
        return t.fail(
            error.UnsupportedTranslation,
            call.builtin_tok,
            "invalid argument count for __builtin_prefetch",
            .{},
        );
    }
    assert(call.args.len >= 1);
    assert(call.args.len <= 3);

    const prefetch_args = try t.arena.alloc(ZigNode, 3);
    const addr_qt = call.args[0].qt(t.tree);
    prefetch_args[0] = try t.transExpr(scope, call.args[0], .usedAs(t, addr_qt));
    prefetch_args[1] = if (call.args.len >= 2)
        try t.transExpr(scope, call.args[1], .usedAs(t, call.args[1].qt(t.tree)))
    else
        .zero_literal;
    prefetch_args[2] = if (call.args.len >= 3)
        try t.transExpr(scope, call.args[2], .usedAs(t, call.args[2].qt(t.tree)))
    else
        try t.createNumberNode(3);

    const ref = try ZigTag.builtin_ref.create(t.arena, .{
        .name = .prefetch,
        .lib_name = null,
    });
    return ZigTag.call.create(t.arena, .{
        .lhs = ref,
        .args = prefetch_args,
    });
}

fn isAddressOfStringLiteral(t: *const Translator, node: Node.Index) bool {
    assert(t.tree.nodes.len > 0);
    var cur = node;
    for (0..t.tree.nodes.len) |_| {
        switch (cur.get(t.tree)) {
            .paren_expr => |un| cur = un.operand,
            .cast => |cast| switch (cast.kind) {
                .no_op, .bitcast, .array_to_pointer => cur = cast.operand,
                else => return false,
            },
            .generic_expr => |gen| cur = gen.chosen,
            .generic_association_expr => |assoc| cur = assoc.expr,
            .generic_default_expr => |def| cur = def.expr,
            .string_literal_expr => return true,
            else => return false,
        }
    } else unreachable;
}

/// Constant-folds `__builtin_constant_p(expr)` without evaluating `expr` at runtime.
fn transBuiltinConstantP(
    t: *Translator,
    scope: *Scope,
    call_node: Node.Index,
    call: Node.BuiltinCall,
    used: ResultUsed,
) TransError!ZigNode {
    assert(call_node.get(t.tree) == .builtin_call_expr);
    assert(call.args.len == 1);

    // Prefer Aro's pre-evaluated constant result; otherwise inspect the argument's evaluated
    // value (rejecting non-null pointers to globals, while allowing string literals).
    const is_const = if (t.tree.value_map.get(call_node)) |val|
        !val.isZero(t.comp)
    else if (t.tree.value_map.get(call.args[0])) |val|
        !val.isPointer(t.comp) or val.isZero(t.comp)
    else
        t.isAddressOfStringLiteral(call.args[0]);

    const lit: ZigNode = if (is_const) .one_literal else .zero_literal;
    return switch (used) {
        .unused => t.finishExpr(call.qt, used, lit),
        .used => |b| switch (b) {
            .bool => if (is_const) .true_literal else .false_literal,
            .non_bool => try ZigTag.as.create(t.arena, .{
                .lhs = try t.transType(scope, call.qt, call.builtin_tok),
                .rhs = lit,
            }),
        },
        .coerced => |b| switch (b) {
            .bool => if (is_const) .true_literal else .false_literal,
            .non_bool => lit,
        },
    };
}

fn transBuiltinCall(
    t: *Translator,
    scope: *Scope,
    call_node: Node.Index,
    call: Node.BuiltinCall,
    used: ResultUsed,
) TransError!ZigNode {
    const builtin_name = t.tree.tokSlice(call.builtin_tok);
    if (std.mem.eql(u8, builtin_name, "__builtin_offsetof")) {
        const res = try t.transOffsetof(scope, call.args[0]);
        return t.finishExpr(call.qt, used, res);
    }

    const builtin = builtins.get(t.comp, builtin_name) orelse
        return t.fail(error.UnsupportedTranslation, call.builtin_tok, "TODO implement function '{s}' in std.zig.c_builtins", .{builtin_name});

    if (builtin.name == .constant_p and call.args.len == 1) {
        return t.transBuiltinConstantP(scope, call_node, call, used);
    }

    if (builtin.tag) |tag| switch (tag) {
        .byte_swap, .ceil, .cos, .sin, .exp, .exp2, .exp10, .abs, .log, .log2, .log10, .round, .sqrt, .trunc, .floor => {
            assert(call.args.len == 1);
            const arg_qt = call.args[0].qt(t.tree);
            const arg = try t.transExpr(scope, call.args[0], .coercedTo(t, arg_qt));
            const arg_ty = try t.transType(scope, arg_qt, call.args[0].tok(t.tree));
            const coerced = try ZigTag.as.create(t.arena, .{ .lhs = arg_ty, .rhs = arg });

            const ptr = try t.arena.create(ast.Payload.UnOp);
            ptr.* = .{ .base = .{ .tag = tag }, .data = coerced };
            return t.finishExpr(call.qt, used, ZigNode.initPayload(&ptr.base));
        },
        .clz, .ctz => if (call.args.len == 1) { // elementwise ctz/clz with second argument requires special handling
            const arg_qt = call.args[0].qt(t.tree);
            const arg = try t.transExpr(scope, call.args[0], .coercedTo(t, arg_qt));
            const arg_ty = try t.transType(scope, arg_qt, call.args[0].tok(t.tree));
            const coerced = try ZigTag.as.create(t.arena, .{ .lhs = arg_ty, .rhs = arg });

            const ptr = try t.arena.create(ast.Payload.UnOp);
            ptr.* = .{ .base = .{ .tag = tag }, .data = coerced };
            return t.finishExpr(call.qt, used, ZigNode.initPayload(&ptr.base));
        },
        .@"unreachable" => return .@"unreachable",
        else => unreachable,
    };

    if (builtin.name == .prefetch) {
        return t.transPrefetchBuiltin(scope, call);
    }

    const arg_nodes = try t.arena.alloc(ZigNode, call.args.len);
    for (call.args, arg_nodes) |c_arg, *zig_arg| {
        zig_arg.* = try t.transExpr(scope, c_arg, .usedAs(t, c_arg.qt(t.tree)));
    }

    const ref = try ZigTag.builtin_ref.create(t.arena, .{
        .name = builtin.name,
        .lib_name = builtin.lib_name,
    });
    const res = try ZigTag.call.create(t.arena, .{
        .lhs = ref,
        .args = arg_nodes,
    });

    if (call.qt.is(t.comp, .void)) return res;
    return t.finishExpr(call.qt, used, res);
}

fn transCall(
    t: *Translator,
    scope: *Scope,
    call: Node.Call,
    used: ResultUsed,
) TransError!ZigNode {
    const raw_fn_expr = try t.transExpr(scope, call.callee, .used_non_bool);
    const fn_expr = blk: {
        loop: switch (call.callee.get(t.tree)) {
            .paren_expr => |paren_expr| {
                continue :loop paren_expr.operand.get(t.tree);
            },
            .decl_ref_expr => |decl_ref| {
                if (decl_ref.qt.is(t.comp, .func)) break :blk raw_fn_expr;
            },
            .cast => |cast| {
                if (cast.kind == .function_to_pointer) {
                    continue :loop cast.operand.get(t.tree);
                }
            },
            .deref_expr, .addr_of_expr => |un| {
                continue :loop un.operand.get(t.tree);
            },
            .generic_expr => |generic| {
                continue :loop generic.chosen.get(t.tree);
            },
            .generic_association_expr => |generic| {
                continue :loop generic.expr.get(t.tree);
            },
            .generic_default_expr => |generic| {
                continue :loop generic.expr.get(t.tree);
            },
            else => {},
        }
        break :blk try ZigTag.unwrap.create(t.arena, raw_fn_expr);
    };

    const callee_qt = call.callee.qt(t.tree);
    const maybe_ptr_ty = callee_qt.get(t.comp, .pointer);
    const func_qt = if (maybe_ptr_ty) |ptr| ptr.child else callee_qt;
    const func_ty = func_qt.get(t.comp, .func).?;

    const arg_nodes = try t.arena.alloc(ZigNode, call.args.len);
    for (call.args, arg_nodes, 0..) |c_arg, *zig_arg, i| {
        if (i < func_ty.params.len) {
            zig_arg.* = try t.transExpr(scope, c_arg, .coercedTo(t, func_ty.params[i].qt));
        } else {
            zig_arg.* = try t.transExpr(scope, c_arg, .used_non_bool);
        }
    }

    const res = try ZigTag.call.create(t.arena, .{
        .lhs = fn_expr,
        .args = arg_nodes,
    });
    if (call.qt.is(t.comp, .void)) return res;
    return t.finishExpr(call.qt, used, res);
}

/// Attempt to translate literal as the name of the simple macro
/// it was expanded from.
fn checkLiteralMacro(t: *Translator, tok: TokenIndex) !?ZigNode {
    if (!t.keep_macro_literals) return null;
    const expansion_locs = t.pp.expansionSlice(tok);
    if (expansion_locs.len == 0) return null;

    const last_expand = expansion_locs[0];
    const source = t.comp.getSource(last_expand.id);
    var tokenizer: aro.Tokenizer = .{
        .buf = source.buf,
        .langopts = t.comp.langopts,
        .source = last_expand.id,
        .index = last_expand.byte_offset,
        .splice_locs = &.{},
    };
    const name_tok = tokenizer.next();
    if (!name_tok.id.isMacroIdentifier()) return null;

    const name = t.pp.tokSlice(name_tok);
    if (t.global_scope.containsNow(name)) return null;
    const macro = t.pp.defines.get(name) orelse return null;
    if (macro.is_func) return null;
    if (macro.isBuiltin()) return null;

    var tok_count: u8 = 0;
    for (macro.tokens) |macro_tok| {
        switch (macro_tok.id) {
            .invalid => continue,
            .whitespace => continue,
            .comment => continue,
            .macro_ws => continue,
            else => {
                if (tok_count != 0) return null;
                tok_count += 1;
            },
        }
    }

    if (t.checkTranslatableMacro(macro.tokens, macro.params) != null) return null;

    return try ZigTag.identifier.create(t.arena, name);
}

fn transIntLiteral(
    t: *Translator,
    scope: *Scope,
    literal_index: Node.Index,
    used: ResultUsed,
) TransError!ZigNode {
    const int_literal = literal_index.get(t.tree).int_literal;
    const qt = int_literal.qt;
    const tok = int_literal.literal_tok;
    if (try t.checkLiteralMacro(tok)) |node| return t.finishExpr(qt, used, node);
    const val = t.tree.value_map.get(literal_index).?;
    if (used.isBoolRes() == true) {
        return if (val.isZero(t.comp))
            .false_literal
        else
            .true_literal;
    }
    const int_lit_node, _ = try t.parseNumber(t.tree.tokSlice(tok));
    if (used != .used) {
        return t.finishExpr(qt, used, int_lit_node);
    }

    // Integer literals in C have types, and this can matter for several reasons.
    // For example, this is valid C:
    //     unsigned char y = 256;
    // How this gets evaluated is the 256 is an integer, which gets truncated to signed char, then bit-casted
    // to unsigned char, resulting in 0. In order for this to work, we have to emit this zig code:
    //     var y = @as(u8, @bitCast(@as(i8, @truncate(@as(c_int, 256)))));

    // @as(T, x)
    const ty_node = try t.transType(scope, qt, tok);
    const as = try ZigTag.as.create(t.arena, .{ .lhs = ty_node, .rhs = int_lit_node });
    return t.finishExpr(qt, used, as);
}

fn transCharLiteral(
    t: *Translator,
    scope: *Scope,
    literal_index: Node.Index,
    used: ResultUsed,
) TransError!ZigNode {
    const char_literal = literal_index.get(t.tree).char_literal;
    const qt = char_literal.qt;
    const tok = char_literal.literal_tok;
    if (try t.checkLiteralMacro(tok)) |node| return t.finishExpr(qt, used, node);
    const val = t.tree.value_map.get(literal_index).?;
    const narrow = char_literal.kind == .ascii or char_literal.kind == .utf8;

    // C has a somewhat obscure feature called multi-character character constant
    // e.g. 'abcd'
    const int_value = val.toInt(u32, t.comp).?;
    const int_lit_node = if (char_literal.kind == .ascii and int_value > 255)
        try t.createNumberNode(int_value)
    else
        try t.createCharLiteralNode(narrow, int_value);

    if (used != .used) {
        return t.finishExpr(qt, used, int_lit_node);
    }

    // See comment in `transIntLiteral` for why this code is here.
    // @as(T, x)
    const as_node = try ZigTag.as.create(t.arena, .{
        .lhs = try t.transType(scope, qt, tok),
        .rhs = int_lit_node,
    });
    return t.finishExpr(qt, used, as_node);
}

fn transFloatLiteral(
    t: *Translator,
    scope: *Scope,
    literal_index: Node.Index,
    used: ResultUsed,
) TransError!ZigNode {
    const float_literal = literal_index.get(t.tree).float_literal;
    const qt = float_literal.qt;
    const tok = float_literal.literal_tok;
    if (try t.checkLiteralMacro(tok)) |node| return t.finishExpr(qt, used, node);

    const float_lit_node, _ = try t.parseNumber(t.tree.tokSlice(tok));
    if (used != .used) {
        return t.finishExpr(qt, used, float_lit_node);
    }

    const as_node = try ZigTag.as.create(t.arena, .{
        .lhs = try t.transType(scope, qt, tok),
        .rhs = float_lit_node,
    });
    return t.finishExpr(qt, used, as_node);
}

fn transStringLiteral(
    t: *Translator,
    scope: *Scope,
    expr: Node.Index,
    literal: Node.CharLiteral,
    used: ResultUsed,
) TransError!ZigNode {
    switch (literal.kind) {
        .ascii => {
            const elem_type = try t.transType(scope, literal.qt.childType(t.comp), literal.literal_tok);
            return t.transNarrowStringLiteral(expr, literal, elem_type, used, .in_type);
        },
        .utf8 => return t.transNarrowStringLiteral(expr, literal, .u8, used, .in_type),
        .utf16, .utf32, .wide => {
            const array_type = try t.transType(scope, literal.qt, literal.literal_tok);
            const lit_array = try t.transStringLiteralInitializer(expr, literal, array_type);
            const ref = try ZigTag.address_of.create(t.arena, lit_array);
            return t.finishExpr(literal.qt, used, ref);
        },
    }
}

fn transNarrowStringLiteral(
    t: *Translator,
    expr: Node.Index,
    literal: Node.CharLiteral,
    elem_type: ZigNode,
    used: ResultUsed,
    sentinel: enum { in_type, as_elem },
) TransError!ZigNode {
    const val = t.tree.value_map.get(expr).?;

    const bytes = t.comp.interner.get(val.ref()).bytes;
    var allocating: std.Io.Writer.Allocating = try .initCapacity(t.gpa, bytes.len);
    defer allocating.deinit();

    aro.Value.printString(bytes, literal.qt, t.comp, &allocating.writer, .quoted) catch return error.OutOfMemory;

    const str_node = try ZigTag.string_literal.create(t.arena, try t.arena.dupe(u8, allocating.written()));
    if ((elem_type.tag() == .u8_type or used == .unused) and sentinel == .in_type) {
        return t.finishExpr(literal.qt, used, str_node);
    }

    const array_type = blk: {
        var payload = try t.arena.create(ast.Payload.Array);
        payload.* = .{ .base = .{ .tag = switch (sentinel) {
            .as_elem => .array_type,
            .in_type => .null_sentinel_array_type,
        } }, .data = .{
            .elem_type = elem_type,
            .len = literal.qt.arrayLen(t.comp).? - @intFromBool(sentinel == .in_type),
        } };
        break :blk ZigNode.initPayload(&payload.base);
    };

    const ptr_type = try ZigTag.single_pointer.create(t.arena, .{
        .elem_type = array_type,
        .is_const = true,
        .is_volatile = false,
        .is_allowzero = false,
    });
    return t.finishExpr(literal.qt, used, try ZigTag.as.create(t.arena, .{
        .lhs = ptr_type,
        .rhs = try ZigTag.ptr_cast.create(t.arena, str_node),
    }));
}

/// Translate a string literal that is initializing an array. In general narrow string
/// literals become `"<string>".*` or `"<string>"[0..<size>].*` if they need truncation.
/// Wide string literals become an array of integers. zero-fillers pad out the array to
/// the appropriate length, if necessary.
fn transStringLiteralInitializer(
    t: *Translator,
    expr: Node.Index,
    literal: Node.CharLiteral,
    array_type: ZigNode,
) TransError!ZigNode {
    assert(array_type.tag() == .array_type or array_type.tag() == .null_sentinel_array_type);

    const is_narrow = literal.kind == .ascii or literal.kind == .utf8;

    // The length of the string literal excluding the sentinel.
    const str_length = literal.qt.arrayLen(t.comp).? - 1;

    const payload = (array_type.castTag(.array_type) orelse array_type.castTag(.null_sentinel_array_type).?).data;
    const array_size = payload.len;
    const elem_type = payload.elem_type;

    if (array_size == 0) return ZigTag.empty_array.create(t.arena, array_type);

    const num_inits = @min(str_length, array_size);
    if (num_inits == 0) {
        return ZigTag.array_filler.create(t.arena, .{
            .type = elem_type,
            .filler = .zero_literal,
            .count = array_size,
        });
    }
    const sentinel_as_elem = str_length + 1 == array_size and is_narrow;

    const init_node = if (is_narrow) blk: {
        // "string literal".* or string literal"[0..num_inits].*
        var str = try t.transNarrowStringLiteral(
            expr,
            literal,
            elem_type,
            .used_non_bool,
            if (sentinel_as_elem) .as_elem else .in_type,
        );
        if (str_length != num_inits and !sentinel_as_elem) {
            str = try ZigTag.string_slice.create(t.arena, .{ .string = str, .end = num_inits });
        }
        break :blk try ZigTag.deref.create(t.arena, str);
    } else blk: {
        const size = literal.qt.childType(t.comp).sizeof(t.comp);

        const val = t.tree.value_map.get(expr).?;
        const bytes = t.comp.interner.get(val.ref()).bytes;

        const init_list = try t.arena.alloc(ZigNode, @intCast(num_inits));
        for (init_list, 0..) |*item, i| {
            const codepoint = switch (size) {
                2 => @as(*const u16, @ptrCast(@alignCast(bytes.ptr + i * 2))).*,
                4 => @as(*const u32, @ptrCast(@alignCast(bytes.ptr + i * 4))).*,
                else => unreachable,
            };
            item.* = try t.createCharLiteralNode(false, codepoint);
        }
        const init_args: ast.Payload.Array.ArrayTypeInfo = .{ .len = num_inits, .elem_type = elem_type };
        const init_array_type = if (array_type.tag() == .array_type)
            try ZigTag.array_type.create(t.arena, init_args)
        else
            try ZigTag.null_sentinel_array_type.create(t.arena, init_args);
        break :blk try ZigTag.array_init.create(t.arena, .{
            .cond = init_array_type,
            .cases = init_list,
        });
    };

    if (num_inits == array_size or sentinel_as_elem) return init_node;
    assert(array_size > str_length); // If array_size <= str_length, `num_inits == array_size` and we've already returned.

    const filler_node = try ZigTag.array_filler.create(t.arena, .{
        .type = elem_type,
        .filler = .zero_literal,
        .count = array_size - str_length,
    });
    return ZigTag.cat.create(t.arena, .{ .lhs = init_node, .rhs = filler_node });
}

fn transCompoundLiteral(
    t: *Translator,
    scope: *Scope,
    literal: Node.CompoundLiteral,
    used: ResultUsed,
) TransError!ZigNode {
    if (used == .unused) {
        return t.transExpr(scope, literal.initializer, .unused);
    }

    // TODO taking a reference to a compound literal should result in a mutable
    // pointer (unless the literal is const).

    const initializer = try t.transInitializerExpr(scope, literal.initializer, literal.qt);
    const ty = try t.transType(scope, literal.qt, literal.l_paren_tok);
    if (!literal.thread_local and literal.storage_class != .static) {
        // In the simple case a compound literal can be translated
        // simply as `@as(type, initializer)`.
        const as = try ZigTag.as.create(t.arena, .{ .lhs = ty, .rhs = initializer });
        return t.finishExpr(literal.qt, used, as);
    }

    // Otherwise static or thread local compound literals are translated as
    // a reference to a variable wrapped in a struct.

    var block_scope = try Scope.Block.init(t, scope, true);
    defer block_scope.deinit();

    const tmp = try block_scope.reserveMangledName("tmp");
    const wrapped_name = "compound_literal";

    // const tmp = struct { var compound_literal = initializer };
    const temp_decl = try ZigTag.var_decl.create(t.arena, .{
        .is_pub = false,
        .is_const = literal.qt.@"const",
        .is_extern = false,
        .is_export = false,
        .is_threadlocal = literal.thread_local,
        .linksection_string = null,
        .alignment = null,
        .name = wrapped_name,
        .type = ty,
        .init = initializer,
    });
    const wrapped = try ZigTag.wrapped_local.create(t.arena, .{ .name = tmp, .init = temp_decl });
    try block_scope.statements.append(t.gpa, wrapped);

    // break :blk tmp.compound_literal
    const static_tmp_ident = try ZigTag.identifier.create(t.arena, tmp);
    const field_access = try ZigTag.field_access.create(t.arena, .{
        .lhs = static_tmp_ident,
        .field_name = wrapped_name,
    });
    const break_node = try ZigTag.break_val.create(t.arena, .{
        .label = block_scope.label,
        .val = try t.finishExpr(literal.qt, used, field_access),
    });
    try block_scope.statements.append(t.gpa, break_node);

    return block_scope.complete();
}

fn transDefaultInit(
    t: *Translator,
    scope: *Scope,
    default_init: Node.DefaultInit,
    used: ResultUsed,
) TransError!ZigNode {
    assert(used != .unused);
    const type_node = try t.transType(scope, default_init.qt, default_init.last_tok);
    return try t.createZeroValueNode(default_init.qt, type_node, used);
}

fn transArrayInit(
    t: *Translator,
    scope: *Scope,
    array_init: Node.ContainerInit,
    used: ResultUsed,
) TransError!ZigNode {
    assert(used != .unused);
    const array_item_qt = array_init.container_qt.childType(t.comp);
    const array_item_type = try t.transType(scope, array_item_qt, array_init.l_brace_tok);
    var maybe_lhs: ?ZigNode = null;
    var val_list: std.ArrayList(ZigNode) = .empty;
    defer val_list.deinit(t.gpa);
    var i: usize = 0;
    while (i < array_init.items.len) {
        const rhs = switch (array_init.items[i].get(t.tree)) {
            .array_filler_expr => |array_filler| blk: {
                const node = try ZigTag.array_filler.create(t.arena, .{
                    .type = array_item_type,
                    .filler = try t.createZeroValueNode(array_item_qt, array_item_type, .coerced_non_bool),
                    .count = @intCast(array_filler.count),
                });
                i += 1;
                break :blk node;
            },
            else => blk: {
                defer val_list.clearRetainingCapacity();
                while (i < array_init.items.len) : (i += 1) {
                    if (array_init.items[i].get(t.tree) == .array_filler_expr) break;
                    const init_node = try t.transInitializerExpr(scope, array_init.items[i], array_item_qt);
                    try val_list.append(t.gpa, init_node);
                }
                const array_type = try ZigTag.array_type.create(t.arena, .{
                    .elem_type = array_item_type,
                    .len = val_list.items.len,
                });
                const array_init_node = try ZigTag.array_init.create(t.arena, .{
                    .cond = array_type,
                    .cases = try t.arena.dupe(ZigNode, val_list.items),
                });
                break :blk array_init_node;
            },
        };
        maybe_lhs = if (maybe_lhs) |lhs| blk: {
            const cat = try ZigTag.cat.create(t.arena, .{
                .lhs = lhs,
                .rhs = rhs,
            });
            break :blk cat;
        } else rhs;
    }
    return maybe_lhs orelse try ZigTag.container_init_dot.create(t.arena, &.{});
}

fn createBitfieldSubFieldInitValue(
    t: *Translator,
    scope: *Scope,
    sf: *const BitfieldChunkField,
    field_expr: Node.Index,
    c_field: *const Type.Record.Field,
    source_loc: TokenIndex,
) TransError!ZigNode {
    assert(sf.c_field_index != null);
    assert(sf.bit_width > 0);
    assert(c_field.bit_width.unpack().? == sf.bit_width);

    if (field_expr.get(t.tree) == .default_init_expr) {
        return if (sf.is_bool and sf.bit_width == 1) .false_literal else .zero_literal;
    }
    const field_c_type = try t.transBitfieldCType(scope, c_field.qt, source_loc);
    const val_node = try t.transExpr(scope, field_expr, .usedAs(t, c_field.qt));
    return t.createBitfieldTruncatedValue(
        c_field.qt.bitSizeof(t.comp),
        field_c_type,
        .{
            .bit_width = sf.bit_width,
            .is_bool = sf.is_bool,
            .signedness = sf.signedness,
        },
        val_node,
        .{ .type_mode = .inferred, .val_is_typed = false },
    );
}

/// Fallback initializer for pathological `> max_bitpack_bytes` indivisible packed bitfield runs:
/// zero-initializes `[L]u8` and populates non-default sub-fields via `writeBitfield`.
fn createLargeBitfieldChunkInitNode(
    t: *Translator,
    scope: *Scope,
    chunk: *const BitfieldChunkInfo,
    struct_fields: []const Type.Record.Field,
    init_items: []const Node.Index,
    source_loc: TokenIndex,
) TransError!ZigNode {
    assert(chunk.byte_len > max_bitpack_bytes);
    assert(init_items.len == struct_fields.len);

    var block_scope = try Scope.Block.init(t, scope, true);
    defer block_scope.deinit();

    const arr_type = try ZigTag.array_type.create(t.arena, .{
        .len = chunk.byte_len,
        .elem_type = .u8,
    });
    const tmp_name = try block_scope.reserveMangledName("tmp");
    try block_scope.statements.append(t.gpa, try ZigTag.var_decl.create(t.arena, .{
        .is_pub = false,
        .is_const = false,
        .is_extern = false,
        .is_export = false,
        .is_threadlocal = false,
        .alignment = null,
        .linksection_string = null,
        .name = tmp_name,
        .type = arr_type,
        .init = try t.createHelperCallNode(.zeroes, &.{arr_type}),
    }));
    const tmp_ident = try ZigTag.identifier.create(t.arena, tmp_name);
    const tmp_ptr = try ZigTag.address_of.create(t.arena, tmp_ident);

    for (chunk.sub_fields) |*sf| {
        const c_idx = sf.c_field_index orelse continue;
        assert(c_idx < init_items.len);
        const field_expr = init_items[c_idx];
        if (field_expr.get(t.tree) == .default_init_expr) continue;
        const c_field = &struct_fields[c_idx];
        const field_c_type = try t.transBitfieldCType(&block_scope.base, c_field.qt, source_loc);
        const val_node = try t.transExpr(&block_scope.base, field_expr, .coercedTo(t, c_field.qt));
        const write_call = try t.createHelperCallNode(.writeBitfield, &.{
            field_c_type,
            try t.createNumberNode(sf.rel_bit_offset),
            try t.createNumberNode(sf.bit_width),
            tmp_ptr,
            val_node,
        });
        try block_scope.statements.append(t.gpa, try ZigTag.discard.create(t.arena, .{
            .should_skip = false,
            .value = write_call,
        }));
    }

    try block_scope.statements.append(t.gpa, try ZigTag.break_val.create(t.arena, .{
        .label = block_scope.label,
        .val = tmp_ident,
    }));
    return block_scope.complete();
}

fn createByteArrayChunkInitNode(
    t: *Translator,
    scope: *Scope,
    chunk: *const BitfieldChunkInfo,
    struct_fields: []const Type.Record.Field,
    init_items: []const Node.Index,
    source_loc: TokenIndex,
) TransError!ZigNode {
    // If all sub-fields are default-initialized, emit zeroes directly (which also avoids
    // an unmutated `var tmp` compile error in `createLargeBitfieldChunkInitNode`).
    const has_non_default = for (chunk.sub_fields) |*sf| {
        const c_idx = sf.c_field_index orelse continue;
        if (init_items[c_idx].get(t.tree) != .default_init_expr) break true;
    } else false;
    if (!has_non_default) {
        const arr_type = try ZigTag.array_type.create(t.arena, .{
            .len = chunk.byte_len,
            .elem_type = .u8,
        });
        return t.createHelperCallNode(.zeroes, &.{arr_type});
    }
    if (chunk.byte_len > max_bitpack_bytes) {
        return t.createLargeBitfieldChunkInitNode(
            scope,
            chunk,
            struct_fields,
            init_items,
            source_loc,
        );
    }
    // For byte-array chunks fitting inside Zig's max integer bit width,
    // `__helpers.bitfieldBytes(L, bitpack struct(u{8*L}) { ... }{ ... })` works at both
    // comptime and runtime on little-endian and big-endian targets.
    const bp_type = try t.buildBitpackStructType(chunk.byte_len, chunk.sub_fields, .{
        .default_init_all = false,
    });
    const sub_inits = try t.arena.alloc(
        ast.Payload.ContainerInit.Initializer,
        chunk.sub_fields.len,
    );
    for (chunk.sub_fields, sub_inits) |*sf, *sub_init| {
        assert(sf.rel_bit_offset + sf.bit_width <= chunk.byte_len * 8);
        const val: ZigNode = if (sf.c_field_index) |c_idx| blk: {
            assert(c_idx < init_items.len);
            break :blk try t.createBitfieldSubFieldInitValue(
                scope,
                sf,
                init_items[c_idx],
                &struct_fields[c_idx],
                source_loc,
            );
        } else .zero_literal;
        sub_init.* = .{ .name = sf.name, .value = val };
    }
    const bp_init = try ZigTag.container_init.create(t.arena, .{
        .lhs = bp_type,
        .inits = sub_inits,
    });
    return t.createHelperCallNode(.bitfieldBytes, &.{
        try t.createNumberNode(chunk.byte_len),
        bp_init,
    });
}

fn createBitfieldChunkInitNode(
    t: *Translator,
    scope: *Scope,
    chunk: *const BitfieldChunkInfo,
    struct_fields: []const Type.Record.Field,
    init_items: []const Node.Index,
    source_loc: TokenIndex,
) TransError!ZigNode {
    assert(chunk.byte_len > 0);
    assert(chunk.sub_fields.len > 0);
    assert(init_items.len == struct_fields.len);

    return switch (chunk.storage_kind) {
        .bitpack_struct => blk: {
            const sub_inits = try t.arena.alloc(
                ast.Payload.ContainerInitDot.Initializer,
                chunk.sub_fields.len,
            );
            for (chunk.sub_fields, sub_inits) |*sf, *sub_init| {
                assert(sf.rel_bit_offset + sf.bit_width <= chunk.byte_len * 8);
                const val: ZigNode = if (sf.c_field_index) |c_idx| init_blk: {
                    assert(c_idx < init_items.len);
                    break :init_blk try t.createBitfieldSubFieldInitValue(
                        scope,
                        sf,
                        init_items[c_idx],
                        &struct_fields[c_idx],
                        source_loc,
                    );
                } else .zero_literal;
                sub_init.* = .{ .name = sf.name, .value = val };
            }
            break :blk ZigTag.container_init_dot.create(t.arena, sub_inits);
        },
        .byte_array => t.createByteArrayChunkInitNode(
            scope,
            chunk,
            struct_fields,
            init_items,
            source_loc,
        ),
    };
}

fn transBitfieldUnionInit(
    t: *Translator,
    scope: *Scope,
    union_base_qt: QualType,
    union_type: ZigNode,
    field_index: u32,
    field: *const Type.Record.Field,
    init_expr: Node.Index,
    source_loc: TokenIndex,
) TransError!ZigNode {
    assert(field.bit_width != .null);
    if (field.name_tok == 0) {
        return t.createHelperCallNode(.zeroes, &.{union_type});
    }
    const loc = t.bitfield_fields.get(.{
        .record = union_base_qt,
        .field_index = field_index,
    }).?;
    assert(loc.bit_width > 0);
    assert(loc.bit_width <= loc.chunk_byte_len * 8);

    var sub_buf: [2]BitfieldChunkField = undefined;
    const sub_fields = buildUnionBitfieldSubFields(
        0,
        .{
            .bit_width = loc.bit_width,
            .is_bool = loc.is_bool,
            .signedness = loc.signedness,
        },
        loc.chunk_byte_len,
        &sub_buf,
    );
    const chunk: BitfieldChunkInfo = .{
        .storage_field_name = loc.storage_field_name,
        .byte_offset = 0,
        .byte_len = loc.chunk_byte_len,
        .storage_kind = switch (loc.kind) {
            .bitpack_struct => .bitpack_struct,
            .byte_array => .byte_array,
        },
        .sub_fields = sub_fields,
    };
    const init_val = try t.createBitfieldChunkInitNode(
        scope,
        &chunk,
        field[0..1],
        (&init_expr)[0..1],
        source_loc,
    );
    const field_init = try t.arena.create(ast.Payload.ContainerInit.Initializer);
    field_init.* = .{ .name = loc.storage_field_name, .value = init_val };
    return ZigTag.container_init.create(t.arena, .{
        .lhs = union_type,
        .inits = field_init[0..1],
    });
}

fn transUnionInit(
    t: *Translator,
    scope: *Scope,
    union_init: Node.UnionInit,
    used: ResultUsed,
) TransError!ZigNode {
    assert(used != .unused);
    const union_type = try t.transType(scope, union_init.union_qt, union_init.l_brace_tok);
    if (t.typeWasDemotedToOpaque(union_init.union_qt)) {
        return t.fail(
            error.UnsupportedTranslation,
            union_init.l_brace_tok,
            "cannot initialize opaque union",
            .{},
        );
    }

    const init_expr = union_init.initializer orelse
        return .undefined_literal;

    if (init_expr.get(t.tree) == .default_init_expr) {
        return try t.transExpr(scope, init_expr, used);
    }

    const union_base = union_init.union_qt.base(t.comp);
    const union_fields = union_base.type.@"union".fields;
    assert(union_init.field_index < union_fields.len);
    const field = &union_fields[union_init.field_index];

    if (field.bit_width != .null) {
        return t.transBitfieldUnionInit(
            scope,
            union_base.qt,
            union_type,
            union_init.field_index,
            field,
            init_expr,
            union_init.l_brace_tok,
        );
    }

    const field_name = if (field.name_tok == 0) t.anonymous_record_field_names.get(.{
        .parent = union_base.qt,
        .field = field.qt,
    }).? else field.name.lookup(t.comp);

    const field_init = try t.arena.create(ast.Payload.ContainerInit.Initializer);
    const field_val = try t.transRecordFieldInitializerExpr(scope, init_expr, field.qt);
    field_init.* = .{ .name = field_name, .value = field_val };
    return ZigTag.container_init.create(t.arena, .{
        .lhs = union_type,
        .inits = field_init[0..1],
    });
}

fn transBitfieldStructInit(
    t: *Translator,
    scope: *Scope,
    struct_type: ZigNode,
    struct_fields: []const Type.Record.Field,
    layout_items: []const RecordLayoutItem,
    struct_init: Node.ContainerInit,
) TransError!ZigNode {
    assert(struct_init.items.len == struct_fields.len);
    const field_inits = try t.arena.alloc(
        ast.Payload.ContainerInit.Initializer,
        layout_items.len,
    );
    for (layout_items, field_inits) |*item, *init| {
        switch (item.*) {
            .regular => |reg| {
                assert(reg.c_field_index < struct_fields.len);
                const c_field = struct_fields[reg.c_field_index];
                const field_expr = struct_init.items[reg.c_field_index];
                init.* = .{
                    .name = reg.zig_field_name,
                    .value = try t.transRecordFieldInitializerExpr(scope, field_expr, c_field.qt),
                };
            },
            .padding => |pad| {
                const pad_type = try ZigTag.array_type.create(t.arena, .{
                    .len = pad.byte_len,
                    .elem_type = .u8,
                });
                init.* = .{
                    .name = pad.zig_field_name,
                    .value = try t.createHelperCallNode(.zeroes, &.{pad_type}),
                };
            },
            .bitfield_chunk => |*chunk| {
                init.* = .{
                    .name = chunk.storage_field_name,
                    .value = try t.createBitfieldChunkInitNode(
                        scope,
                        chunk,
                        struct_fields,
                        struct_init.items,
                        struct_init.l_brace_tok,
                    ),
                };
            },
        }
    }
    return ZigTag.container_init.create(t.arena, .{
        .lhs = struct_type,
        .inits = field_inits,
    });
}

fn transStructInit(
    t: *Translator,
    scope: *Scope,
    struct_init: Node.ContainerInit,
    used: ResultUsed,
) TransError!ZigNode {
    assert(used != .unused);
    const struct_type = try t.transType(scope, struct_init.container_qt, struct_init.l_brace_tok);
    if (t.typeWasDemotedToOpaque(struct_init.container_qt)) {
        return t.fail(
            error.UnsupportedTranslation,
            struct_init.l_brace_tok,
            "cannot initialize opaque struct",
            .{},
        );
    }

    const struct_base = struct_init.container_qt.base(t.comp);
    const struct_fields = struct_base.type.@"struct".fields;
    assert(struct_init.items.len == struct_fields.len);

    if (t.record_layout_items.get(struct_base.qt)) |layout_items| {
        return t.transBitfieldStructInit(
            scope,
            struct_type,
            struct_fields,
            layout_items,
            struct_init,
        );
    }

    const field_inits = try t.arena.alloc(
        ast.Payload.ContainerInit.Initializer,
        struct_init.items.len,
    );
    for (field_inits, struct_init.items, struct_fields) |*init, field_expr, field| {
        const field_name = if (field.name_tok == 0) t.anonymous_record_field_names.get(.{
            .parent = struct_base.qt,
            .field = field.qt,
        }).? else field.name.lookup(t.comp);
        const field_val = try t.transRecordFieldInitializerExpr(scope, field_expr, field.qt);
        init.* = .{ .name = field_name, .value = field_val };
    }

    return ZigTag.container_init.create(t.arena, .{
        .lhs = struct_type,
        .inits = field_inits,
    });
}

fn transVectorArrayInit(
    t: *Translator,
    scope: *Scope,
    array_init: Node.ContainerInit,
) TransError!ZigNode {
    const item_qt = array_init.container_qt.childType(t.comp);
    assert(t.fieldContainsVector(item_qt));
    const item_type = try t.transRecordFieldType(scope, item_qt, array_init.l_brace_tok);

    var val_list: std.ArrayList(ZigNode) = .empty;
    defer val_list.deinit(t.gpa);

    var maybe_lhs: ?ZigNode = null;
    var i: usize = 0;
    while (i < array_init.items.len) {
        const rhs = switch (array_init.items[i].get(t.tree)) {
            .array_filler_expr => |array_filler| blk: {
                const zero_elem = try t.createHelperCallNode(.zeroes, &.{item_type});
                const node = try ZigTag.array_filler.create(t.arena, .{
                    .type = item_type,
                    .filler = zero_elem,
                    .count = @intCast(array_filler.count),
                });
                i += 1;
                break :blk node;
            },
            else => blk: {
                defer val_list.clearRetainingCapacity();
                while (i < array_init.items.len) : (i += 1) {
                    if (array_init.items[i].get(t.tree) == .array_filler_expr) break;
                    const init_node = try t.transRecordFieldInitializerExpr(
                        scope,
                        array_init.items[i],
                        item_qt,
                    );
                    try val_list.append(t.gpa, init_node);
                }
                const array_type = try ZigTag.array_type.create(t.arena, .{
                    .elem_type = item_type,
                    .len = val_list.items.len,
                });
                break :blk try ZigTag.array_init.create(t.arena, .{
                    .cond = array_type,
                    .cases = try t.arena.dupe(ZigNode, val_list.items),
                });
            },
        };
        maybe_lhs = if (maybe_lhs) |lhs|
            try ZigTag.cat.create(t.arena, .{ .lhs = lhs, .rhs = rhs })
        else
            rhs;
    }
    return maybe_lhs orelse try ZigTag.container_init_dot.create(t.arena, &.{});
}

fn transRecordFieldInitializerExpr(
    t: *Translator,
    scope: *Scope,
    item: Node.Index,
    init_qt: QualType,
) TransError!ZigNode {
    if (t.fieldContainsVector(init_qt)) {
        switch (item.get(t.tree)) {
            .default_init_expr => {
                const field_ty = try t.transRecordFieldType(scope, init_qt, item.tok(t.tree));
                return t.createHelperCallNode(.zeroes, &.{field_ty});
            },
            .array_init_expr => |array_init| {
                if (init_qt.is(t.comp, .array)) {
                    return t.transVectorArrayInit(scope, array_init);
                }
            },
            else => {},
        }
        if (init_qt.is(t.comp, .vector)) {
            const val = try t.transExpr(scope, item, .usedAs(t, init_qt));
            return ZigTag.bit_cast.create(t.arena, val);
        }
    }
    return t.transInitializerExpr(scope, item, init_qt);
}

fn transInitializerExpr(
    t: *Translator,
    scope: *Scope,
    item: Node.Index,
    init_qt: QualType,
) TransError!ZigNode {
    switch (item.get(t.tree)) {
        .string_literal_expr => |literal| {
            const array_type = try t.transType(scope, init_qt, literal.literal_tok);
            return t.transStringLiteralInitializer(item, literal, array_type);
        },
        else => return t.transExpr(scope, item, .coercedTo(t, init_qt)),
    }
}

fn transTypeInfo(
    t: *Translator,
    scope: *Scope,
    op: ZigTag,
    typeinfo: Node.TypeInfo,
    used: ResultUsed,
) TransError!ZigNode {
    const operand = operand: {
        if (typeinfo.expr) |expr| {
            if (t.unparenNode(expr, .string_literal_expr)) |pair| {
                const literal, const index = pair;
                const str = switch (literal.kind) {
                    .ascii, .utf8 => try t.transNarrowStringLiteral(index, literal, .u8, .used_non_bool, .in_type),
                    .utf16, .utf32, .wide => try t.transStringLiteral(scope, index, literal, .used_non_bool),
                };
                const deref = try ZigTag.deref.create(t.arena, str);
                break :operand try ZigTag.typeof.create(t.arena, deref);
            }
            const operand = try t.transExpr(scope, expr, .usedAs(t, typeinfo.qt));
            break :operand try ZigTag.typeof.create(t.arena, operand);
        }

        if (op == .sizeof and t.typeWasDemotedToOpaque(typeinfo.operand_qt)) {
            return error.UnsupportedType; // Can't get sizeof on opaque type
        }

        break :operand try t.transType(scope, typeinfo.operand_qt, typeinfo.op_tok);
    };

    const payload = try t.arena.create(ast.Payload.UnOp);
    payload.* = .{
        .base = .{ .tag = op },
        .data = operand,
    };
    const info_node = ZigNode.initPayload(&payload.base);
    if (used != .used) return t.finishExpr(typeinfo.qt, used, info_node);

    const as = try ZigTag.as.create(t.arena, .{
        .lhs = .usize,
        .rhs = info_node,
    });
    return t.finishExpr(typeinfo.qt, used, as);
}

fn transStmtExpr(
    t: *Translator,
    scope: *Scope,
    stmt_expr: Node.Unary,
    used: ResultUsed,
) TransError!ZigNode {
    const compound_stmt = stmt_expr.operand.get(t.tree).compound_stmt;
    if (used == .unused) {
        return t.transCompoundStmt(scope, compound_stmt);
    }
    var block_scope = try Scope.Block.init(t, scope, true);
    defer block_scope.deinit();

    for (compound_stmt.body[0 .. compound_stmt.body.len - 1]) |stmt| {
        const result = try t.transStmt(&block_scope.base, stmt);
        switch (result.tag()) {
            .declaration, .empty_block => {},
            else => try block_scope.statements.append(t.gpa, result),
        }
    }

    const last_result = try t.transExpr(&block_scope.base, compound_stmt.body[compound_stmt.body.len - 1], used);
    switch (last_result.tag()) {
        .declaration, .empty_block => {},
        else => {
            const break_node = try ZigTag.break_val.create(t.arena, .{
                .label = block_scope.label,
                .val = last_result,
            });
            try block_scope.statements.append(t.gpa, break_node);
        },
    }
    return block_scope.complete();
}

fn transConvertvectorExpr(
    t: *Translator,
    scope: *Scope,
    convertvector: Node.Convertvector,
) TransError!ZigNode {
    var block_scope = try Scope.Block.init(t, scope, true);
    defer block_scope.deinit();

    const src_expr_node = try t.transExpr(&block_scope.base, convertvector.operand, .used_non_bool);
    const tmp = try block_scope.reserveMangledName("tmp");
    const tmp_decl = try ZigTag.var_simple.create(t.arena, .{ .name = tmp, .init = src_expr_node });
    try block_scope.statements.append(t.gpa, tmp_decl);
    const tmp_ident = try ZigTag.identifier.create(t.arena, tmp);

    const dest_type_node = try t.transType(&block_scope.base, convertvector.dest_qt, convertvector.builtin_tok);
    const dest_vec_ty = convertvector.dest_qt.get(t.comp, .vector).?;
    const src_vec_ty = convertvector.operand.qt(t.tree).get(t.comp, .vector).?;

    const src_elem_sk = src_vec_ty.elem.scalarKind(t.comp);
    const dest_elem_sk = convertvector.dest_qt.childType(t.comp).scalarKind(t.comp);

    const items = try t.arena.alloc(ZigNode, dest_vec_ty.len);
    for (items, 0..dest_vec_ty.len) |*item, i| {
        const value = try ZigTag.array_access.create(t.arena, .{
            .lhs = tmp_ident,
            .rhs = try t.createNumberNode(i),
        });

        if (src_elem_sk == .float and dest_elem_sk == .float) {
            item.* = try ZigTag.float_cast.create(t.arena, value);
        } else if (src_elem_sk == .float) {
            item.* = try ZigTag.int_from_float.create(t.arena, value);
        } else if (dest_elem_sk == .float) {
            item.* = try ZigTag.float_from_int.create(t.arena, value);
        } else {
            item.* = try t.transIntCast(value, src_vec_ty.elem, dest_vec_ty.elem);
        }
    }

    const vec_init = try ZigTag.array_init.create(t.arena, .{
        .cond = dest_type_node,
        .cases = items,
    });
    const break_node = try ZigTag.break_val.create(t.arena, .{
        .label = block_scope.label,
        .val = vec_init,
    });
    try block_scope.statements.append(t.gpa, break_node);

    return block_scope.complete();
}

fn transShufflevectorExpr(
    t: *Translator,
    scope: *Scope,
    shufflevector: Node.Shufflevector,
) TransError!ZigNode {
    if (shufflevector.indexes.len == 0) {
        return t.fail(error.UnsupportedTranslation, shufflevector.builtin_tok, "@shuffle needs at least 1 index", .{});
    }

    const a = try t.transExpr(scope, shufflevector.lhs, .used_non_bool);
    const b = try t.transExpr(scope, shufflevector.rhs, .used_non_bool);

    // First two arguments to __builtin_shufflevector must be the same type
    const vector_child_type = try t.vectorTypeInfo(a, "child");
    const vector_len = try t.vectorTypeInfo(a, "len");
    const shuffle_mask = blk: {
        const mask_len = shufflevector.indexes.len;

        const mask_type = try ZigTag.vector.create(t.arena, .{
            .lhs = try t.createNumberNode(mask_len),
            .rhs = .i32,
        });

        const init_list = try t.arena.alloc(ZigNode, mask_len);
        for (init_list, shufflevector.indexes) |*init, index| {
            const index_expr = try t.transExpr(scope, index, .coerced_non_bool);
            const converted_index = try t.createHelperCallNode(.shuffleVectorIndex, &.{ index_expr, vector_len });
            init.* = converted_index;
        }

        break :blk try ZigTag.array_init.create(t.arena, .{
            .cond = mask_type,
            .cases = init_list,
        });
    };

    return ZigTag.shuffle.create(t.arena, .{
        .element_type = vector_child_type,
        .a = a,
        .b = b,
        .mask_vector = shuffle_mask,
    });
}

// =====================
// Node creation helpers
// =====================

fn createZeroValueNode(
    t: *Translator,
    qt: QualType,
    type_node: ZigNode,
    used: ResultUsed,
) !ZigNode {
    switch (qt.base(t.comp).type) {
        .bool => return .false_literal,
        .int, .bit_int, .float => {
            if (used == .coerced) return .zero_literal;
            return t.createBinOpNode(.as, type_node, .zero_literal);
        },
        .pointer => {
            if (used == .coerced) return .null_literal;
            return t.createBinOpNode(.as, type_node, .null_literal);
        },
        else => {},
    }
    return t.createHelperCallNode(.zeroes, &.{type_node});
}

fn createIntNode(t: *Translator, int: aro.Value) !ZigNode {
    var space: aro.Interner.Tag.Int.BigIntSpace = undefined;
    var big = t.comp.interner.get(int.ref()).toBigInt(&space);
    const is_negative = !big.positive;
    big.positive = true;

    const str = big.toStringAlloc(t.arena, 10, .lower) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
    };
    const res = try ZigTag.integer_literal.create(t.arena, str);
    if (is_negative) return ZigTag.negate.create(t.arena, res);
    return res;
}

fn createNumberNode(t: *Translator, num: anytype) !ZigNode {
    const str = try std.fmt.allocPrint(t.arena, "{d}", .{num});
    return ZigTag.integer_literal.create(t.arena, str);
}

fn createCharLiteralNode(t: *Translator, narrow: bool, val: u32) TransError!ZigNode {
    return ZigTag.char_literal.create(t.arena, if (narrow)
        try std.fmt.allocPrint(t.arena, "'{f}'", .{std.zig.fmtChar(@as(u8, @intCast(val)))})
    else
        try std.fmt.allocPrint(t.arena, "'\\u{{{x}}}'", .{val}));
}

fn createBinOpNode(
    t: *Translator,
    op: ZigTag,
    lhs: ZigNode,
    rhs: ZigNode,
) !ZigNode {
    const payload = try t.arena.create(ast.Payload.BinOp);
    payload.* = .{
        .base = .{ .tag = op },
        .data = .{
            .lhs = lhs,
            .rhs = rhs,
        },
    };
    return ZigNode.initPayload(&payload.base);
}

pub fn createHelperCallNode(t: *Translator, name: helpers.Tag, args_opt: ?[]const ZigNode) !ZigNode {
    if (args_opt) |args| {
        return ZigTag.helper_call.create(t.arena, .{
            .name = name,
            .args = try t.arena.dupe(ZigNode, args),
        });
    } else {
        return ZigTag.helper_ref.create(t.arena, name);
    }
}

/// Cast a signed integer node to a usize, for use in pointer arithmetic. Negative numbers
/// will become very large positive numbers but that is ok since we only use this in
/// pointer arithmetic expressions, where wraparound will ensure we get the correct value.
/// node -> @as(usize, @bitCast(@as(isize, @intCast(node))))
fn usizeCastForWrappingPtrArithmetic(t: *Translator, node: ZigNode) TransError!ZigNode {
    const intcast_node = try ZigTag.as.create(t.arena, .{
        .lhs = .isize,
        .rhs = try ZigTag.int_cast.create(t.arena, node),
    });

    return ZigTag.as.create(t.arena, .{
        .lhs = .usize,
        .rhs = try ZigTag.bit_cast.create(t.arena, intcast_node),
    });
}

/// @typeInfo(@TypeOf(vec_node)).vector.<field>
fn vectorTypeInfo(t: *Translator, vec_node: ZigNode, field: []const u8) TransError!ZigNode {
    const typeof_call = try ZigTag.typeof.create(t.arena, vec_node);
    const typeinfo_call = try ZigTag.typeinfo.create(t.arena, typeof_call);
    const vector_type_info = try ZigTag.field_access.create(t.arena, .{ .lhs = typeinfo_call, .field_name = "vector" });
    return ZigTag.field_access.create(t.arena, .{ .lhs = vector_type_info, .field_name = field });
}

/// Returns true if the given array length qualifies as a flexible array member
/// under the current -fstrict-flex-arrays level.
fn isFlexibleArrayLen(t: *const Translator, len: anytype) bool {
    return switch (t.strict_flex_arrays) {
        .@"0" => true,
        .@"1" => switch (len) {
            .incomplete => true,
            .fixed => |n| n <= 1,
            else => false,
        },
        .@"2" => switch (len) {
            .incomplete => true,
            .fixed => |n| n == 0,
            else => false,
        },
        .@"3" => len == .incomplete,
    };
}

/// Build a getter function for a flexible array field in a C record
/// e.g. `T items[]` or `T items[0]`. The generated function returns a [*c] pointer
/// to the flexible array with the correct const and volatile qualifiers
fn createFlexibleMemberFn(
    t: *Translator,
    member_name: []const u8,
    field_name: []const u8,
) Error!ZigNode {
    // Use `_self` instead of the conventional `self` to avoid the Zig error
    // "function parameter shadows declaration of 'self'".
    // `processContainerMemberFns` merges C functions matching a struct's name
    // prefix into the struct as `pub const` aliases (e.g. `foo_self()` becomes
    // `pub const self = __root.foo_self`). A parameter also named `self` would
    // then shadow that declaration, which Zig rejects.
    const self_param_name = "_self";
    const self_param = try ZigTag.identifier.create(t.arena, self_param_name);
    const self_type = try ZigTag.typeof.create(t.arena, self_param);

    const fn_params = try t.arena.alloc(ast.Payload.Param, 1);
    fn_params[0] = .{
        .name = self_param_name,
        .type = .@"anytype",
        .is_noalias = false,
    };

    // @typeInfo(@TypeOf(self.*.<field_name>)).pointer.child
    const dereffed = try ZigTag.deref.create(t.arena, self_param);
    const field_access = try ZigTag.field_access.create(t.arena, .{ .lhs = dereffed, .field_name = field_name });
    const type_of = try ZigTag.typeof.create(t.arena, field_access);
    const type_info = try ZigTag.typeinfo.create(t.arena, type_of);
    const array_info = try ZigTag.field_access.create(t.arena, .{ .lhs = type_info, .field_name = "array" });
    const child_info = try ZigTag.field_access.create(t.arena, .{ .lhs = array_info, .field_name = "child" });

    const return_type = try t.createHelperCallNode(.FlexibleArrayType, &.{ self_type, child_info });

    // return @ptrCast(&self.*.<field_name>);
    const address_of = try ZigTag.address_of.create(t.arena, field_access);
    const aligned = try ZigTag.align_cast.create(t.arena, address_of);
    const casted = try ZigTag.ptr_cast.create(t.arena, aligned);
    const return_stmt = try ZigTag.@"return".create(t.arena, casted);
    const body = try ZigTag.block_single.create(t.arena, return_stmt);

    return ZigTag.func.create(t.arena, .{
        .is_pub = true,
        .is_extern = false,
        .is_export = false,
        .is_inline = false,
        .is_var_args = false,
        .name = member_name,
        .linksection_string = null,
        .explicit_callconv = null,
        .params = fn_params,
        .return_type = return_type,
        .body = body,
        .alignment = null,
    });
}

// =================
// Macro translation
// =================

fn transMacros(t: *Translator) !void {
    var tok_list: std.ArrayList(CToken) = .empty;
    defer tok_list.deinit(t.gpa);

    var pattern_list = try PatternList.init(t.gpa);
    defer pattern_list.deinit(t.gpa);

    for (t.pp.defines.keys(), t.pp.defines.values()) |name, macro| {
        if (macro.isBuiltin()) continue;
        if (t.global_scope.containsNow(name)) {
            continue;
        }

        tok_list.items.len = 0;
        try tok_list.ensureUnusedCapacity(t.gpa, macro.tokens.len);
        for (macro.tokens) |tok| {
            switch (tok.id) {
                .invalid => continue,
                .whitespace => continue,
                .comment => continue,
                .macro_ws => continue,
                else => {},
            }
            tok_list.appendAssumeCapacity(tok);
        }

        if (macro.is_func) {
            const ms: PatternList.MacroSlicer = .{
                .tokens = tok_list.items,
                .source = t.comp.getSource(macro.loc.id).buf,
                .params = @intCast(macro.params.len),
            };
            if (try pattern_list.match(ms)) |impl| {
                const decl = try ZigTag.pub_var_simple.create(t.arena, .{
                    .name = name,
                    .init = try t.createHelperCallNode(impl, null),
                });
                try t.addTopLevelDecl(name, decl);
                continue;
            }
        }

        if (t.checkTranslatableMacro(tok_list.items, macro.params)) |err| {
            switch (err) {
                .undefined_identifier => |ident| try t.failDeclExtra(&t.global_scope.base, macro.loc, name, "unable to translate macro: undefined identifier `{s}`", .{ident}),
                .invalid_arg_usage => |ident| try t.failDeclExtra(&t.global_scope.base, macro.loc, name, "unable to translate macro: untranslatable usage of arg `{s}`", .{ident}),
            }
            continue;
        }

        var macro_translator: MacroTranslator = .{
            .t = t,
            .tokens = tok_list.items,
            .source = t.comp.getSource(macro.loc.id).buf,
            .name = name,
            .macro = macro,
        };

        const res = if (macro.is_func)
            macro_translator.transFnMacro()
        else
            macro_translator.transMacro();
        res catch |err| switch (err) {
            error.ParseError => continue,
            error.OutOfMemory => |e| return e,
        };
    }
}

const MacroTranslateError = union(enum) {
    undefined_identifier: []const u8,
    invalid_arg_usage: []const u8,
};

fn checkTranslatableMacro(t: *Translator, tokens: []const CToken, params: []const []const u8) ?MacroTranslateError {
    var last_is_type_kw = false;
    var i: usize = 0;
    while (i < tokens.len) : (i += 1) {
        const token = tokens[i];
        switch (token.id) {
            .period, .arrow => i += 1, // skip next token since field identifiers can be unknown
            .keyword_struct, .keyword_union, .keyword_enum => if (!last_is_type_kw) {
                last_is_type_kw = true;
                continue;
            },
            .macro_param, .macro_param_no_expand => {
                if (last_is_type_kw) {
                    return .{ .invalid_arg_usage = params[token.end] };
                }
            },
            .identifier, .extended_identifier => {
                const identifier = t.pp.tokSlice(token);
                if (t.global_scope.contains(identifier)) continue;
                if (builtins.get(t.comp, identifier) != null) continue;

                return .{ .undefined_identifier = identifier };
            },
            else => {},
        }
        last_is_type_kw = false;
    }
    return null;
}

fn getContainer(t: *Translator, node: ZigNode) ?ZigNode {
    switch (node.tag()) {
        .@"union",
        .@"struct",
        .address_of,
        .bit_not,
        .not,
        .optional_type,
        .negate,
        .negate_wrap,
        .array_type,
        .c_pointer,
        .single_pointer,
        => return node,

        .identifier => {
            const ident = node.castTag(.identifier).?;
            if (t.global_scope.sym_table.get(ident.data)) |value| {
                if (value.castTag(.var_decl)) |var_decl|
                    return t.getContainer(var_decl.data.init.?);
                if (value.castTag(.var_simple) orelse value.castTag(.pub_var_simple)) |var_decl|
                    return t.getContainer(var_decl.data.init);
            }
        },

        .field_access => {
            const field_access = node.castTag(.field_access).?;

            if (t.getContainerTypeOf(field_access.data.lhs)) |ty_node| {
                if (ty_node.castTag(.@"struct") orelse ty_node.castTag(.@"union")) |container| {
                    for (container.data.fields) |field| {
                        if (mem.eql(u8, field.name, field_access.data.field_name)) {
                            return t.getContainer(field.type);
                        }
                    }
                }
            }
        },

        else => {},
    }
    return null;
}

fn getContainerTypeOf(t: *Translator, ref: ZigNode) ?ZigNode {
    if (ref.castTag(.identifier)) |ident| {
        if (t.global_scope.sym_table.get(ident.data)) |value| {
            if (value.castTag(.var_decl)) |var_decl| {
                return t.getContainer(var_decl.data.type);
            }
        }
    } else if (ref.castTag(.field_access)) |field_access| {
        if (t.getContainerTypeOf(field_access.data.lhs)) |ty_node| {
            if (ty_node.castTag(.@"struct") orelse ty_node.castTag(.@"union")) |container| {
                for (container.data.fields) |field| {
                    if (mem.eql(u8, field.name, field_access.data.field_name)) {
                        return t.getContainer(field.type);
                    }
                }
            } else return ty_node;
        }
    }
    return null;
}

pub fn getFnProto(t: *Translator, ref: ZigNode) ?*ast.Payload.Func {
    const init = if (ref.castTag(.var_decl)) |v|
        v.data.init orelse return null
    else if (ref.castTag(.var_simple) orelse ref.castTag(.pub_var_simple)) |v|
        v.data.init
    else if (ref.castTag(.identifier)) |v| ident: {
        // Idents may reference functions directly, if this is the case just
        // return that here (no need to check containers).
        if (t.global_scope.sym_table.get(v.data)) |w| {
            if (w.castTag(.func)) |fn_proto| {
                return fn_proto;
            }
        }
        break :ident ref;
    } else return null;
    if (t.getContainerTypeOf(init)) |ty_node| {
        if (ty_node.castTag(.optional_type)) |prefix| {
            if (prefix.data.castTag(.single_pointer)) |sp| {
                if (sp.data.elem_type.castTag(.func)) |fn_proto| {
                    return fn_proto;
                }
            }
        }
    }
    return null;
}

pub fn parseNumber(t: *Translator, lit_bytes: []const u8) Error!struct { ZigNode, []const u8 } {
    const arena = t.arena;

    // +3 for prefix and +2 for suffix
    var bytes = try std.ArrayList(u8).initCapacity(arena, lit_bytes.len + 3 + 2);

    const allow_msvc_suffixes = t.comp.langopts.allowFixedSizedIntSuffixes();
    const prefix = aro.Tokenizer.number_literal.Prefix.fromString(lit_bytes, allow_msvc_suffixes);
    switch (prefix) {
        .binary => bytes.appendSliceAssumeCapacity("0b"),
        .octal => bytes.appendSliceAssumeCapacity("0o"),
        .hex => bytes.appendSliceAssumeCapacity("0x"),
        .decimal => {},
    }

    const after_prefix = lit_bytes[prefix.stringLen(lit_bytes)..];
    const prefix_len = bytes.items.len;
    const after_int = for (after_prefix, 0..) |c, i| switch (c) {
        '.' => {
            break after_prefix[i..];
        },
        'e', 'E' => {
            if (prefix != .hex) break after_prefix[i..];
            bytes.appendAssumeCapacity(c);
        },
        'p', 'P' => break after_prefix[i..],
        '0' => {
            if (bytes.items.len == 0) continue; // Avoid leading zero
            bytes.appendAssumeCapacity(c);
        },
        '1'...'9', 'a'...'d', 'A'...'D', 'f', 'F' => {
            if (!prefix.digitAllowed(c)) break after_prefix[i..];
            bytes.appendAssumeCapacity(c);
        },
        '\'' => {
            if (bytes.items.len == 0) continue; // Avoid leading zero
            bytes.appendAssumeCapacity('_');
        },
        else => break after_prefix[i..],
    } else "";
    if (bytes.items.len == prefix_len) {
        bytes.appendAssumeCapacity('0');
    }

    const after_frac = frac: {
        if (after_int.len == 0 or after_int[0] != '.') break :frac after_int;
        bytes.appendAssumeCapacity('.');
        for (after_int[1..], 1..) |c, i| {
            if (c == '\'') {
                bytes.appendAssumeCapacity('_');
                continue;
            }
            if (!prefix.digitAllowed(c)) break :frac after_int[i..];
            bytes.appendAssumeCapacity(c);
        }
        break :frac "";
    };

    const suffix_str = exponent: {
        if (after_frac.len == 0) break :exponent after_frac;
        switch (after_frac[0]) {
            'e', 'E' => {},
            'p', 'P' => if (prefix != .hex) break :exponent after_frac,
            else => break :exponent after_frac,
        }
        bytes.appendAssumeCapacity(after_frac[0]);
        for (after_frac[1..], 1..) |c, i| switch (c) {
            '+', '-', '0'...'9' => {
                bytes.appendAssumeCapacity(c);
            },
            '\'' => {
                bytes.appendAssumeCapacity('_');
            },
            else => break :exponent after_frac[i..],
        };
        break :exponent "";
    };

    const is_float = after_int.len != suffix_str.len;
    if (is_float) {
        if (bytes.last() == '.') {
            bytes.appendAssumeCapacity('0');
        } else if (mem.findAny(u8, bytes.items, ".eEpP") == null) {
            bytes.appendSliceAssumeCapacity(".0");
        }
        return .{ try ZigTag.float_literal.create(arena, bytes.items), suffix_str };
    } else {
        return .{ try ZigTag.integer_literal.create(arena, bytes.items), suffix_str };
    }
}
