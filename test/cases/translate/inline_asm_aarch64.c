#include <stdint.h>

static inline void mb(void) {
    asm volatile ("dmb osh" : : : "memory");
}

static inline uint64_t read_cntvct(void) {
    uint64_t tsc;
    asm volatile ("mrs %0, cntvct_el0" : "=r" (tsc));
    return tsc;
}

static inline uint8_t read8_relaxed(const volatile void *addr) {
    uint8_t val;
    asm volatile ("ldrb %w[val], [%x[addr]]" : [val] "=r" (val) : [addr] "r" (addr));
    return val;
}

static inline uint32_t add_flags(uint32_t a, uint32_t b) {
    uint32_t out;
    asm volatile ("adds %w0, %w1, %w2" : "=r" (out) : "r" (a), "r" (b) : "cc");
    return out;
}

// translate
// target = aarch64-linux
//
// pub fn mb() callconv(.c) void {
//     asm volatile ("dmb osh" ::: .{ .memory = true });
// }
//
// pub fn read_cntvct() callconv(.c) u64 {
//     var tsc: u64 = undefined;
//     _ = &tsc;
//     asm volatile ("mrs %[op_0], cntvct_el0"
//         : [op_0] "=r" (tsc),
//     );
//     return tsc;
// }
//
// pub fn read8_relaxed(arg_addr: ?*const volatile anyopaque) callconv(.c) u8 {
//     var addr = arg_addr;
//     _ = &addr;
//     var val: u8 = undefined;
//     _ = &val;
//     asm volatile ("ldrb %[val:w], [%[addr:x]]"
//         : [val] "=r" (val),
//         : [addr] "r" (addr),
//     );
//     return val;
// }
//
// pub fn add_flags(arg_a: u32, arg_b: u32) callconv(.c) u32 {
//     var a = arg_a;
//     _ = &a;
//     var b = arg_b;
//     _ = &b;
//     var out: u32 = undefined;
//     _ = &out;
//     asm volatile ("adds %[op_0:w], %[op_1:w], %[op_2:w]"
//         : [op_0] "=r" (out),
//         : [op_1] "r" (a),
//           [op_2] "r" (b),
//         : .{ .nzcv = true });
//     return out;
// }
