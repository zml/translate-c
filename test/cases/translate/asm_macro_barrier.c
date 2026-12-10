#define IMPLICIT_VOLATILE_BARRIER() __asm__("" ::: "memory")
#define CC_CLOBBER_BARRIER() __asm__ __volatile__("" ::: "memory", "cc")
#define INVALID_ASM_ESCAPE() __asm__ __volatile__("\0" ::: "memory")
#define INVALID_ASM_CLOBBER_DIGIT() __asm__ __volatile__("" ::: "0")
#define INVALID_ASM_CLOBBER_DASH() __asm__ __volatile__("" ::: "foo-bar")
#define MISSING_SEMI_DO_WHILE() do { __asm__ __volatile__("" ::: "memory") } while (0)

// translate
// target = aarch64-linux
//
// pub inline fn IMPLICIT_VOLATILE_BARRIER() void {
//     asm volatile ("" ::: .{ .memory = true });
// }
//
// pub inline fn CC_CLOBBER_BARRIER() void {
//     asm volatile ("" ::: .{
//             .memory = true,
//             .nzcv = true,
//         });
// }
//
// pub const INVALID_ASM_ESCAPE = @compileError("unable to translate C expr: unexpected token '__asm__'");
//
// pub const INVALID_ASM_CLOBBER_DIGIT = @compileError("unable to translate C expr: unexpected token '__asm__'");
//
// pub const INVALID_ASM_CLOBBER_DASH = @compileError("unable to translate C expr: unexpected token '__asm__'");
//
// pub const MISSING_SEMI_DO_WHILE = @compileError("unable to translate C expr: unexpected token 'do'");
