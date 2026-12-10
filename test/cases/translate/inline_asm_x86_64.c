#include <stdint.h>

static inline void compiler_barrier(void) {
    asm volatile ("" : : : "memory");
}

static inline uint32_t bswap32_asm(uint32_t x) {
    asm volatile ("bswap %[x]" : [x] "+r" (x));
    return x;
}

union Tsc {
    uint64_t tsc_64;
    struct {
        uint32_t lo_32;
        uint32_t hi_32;
    };
};

static inline uint64_t read_pmc(uint32_t c) {
    union Tsc tsc;
    asm volatile ("rdpmc" : "=a" (tsc.lo_32), "=d" (tsc.hi_32) : "c" (c));
    return tsc.tsc_64;
}

static inline void cldemote_asm(const volatile void *p) {
    asm volatile (".byte 0x0f, 0x1c, 0x06" : : "S" (p));
}

static inline void basic_nop(void) {
    asm volatile ("nop");
}

// translate
// target = x86_64-linux
//
// pub fn compiler_barrier() callconv(.c) void {
//     asm volatile ("" ::: .{ .memory = true });
// }
//
// pub fn bswap32_asm(arg_x: u32) callconv(.c) u32 {
//     var x = arg_x;
//     _ = &x;
//     asm volatile ("bswap %[x]"
//         : [x] "+r" (x),
//     );
//     return x;
// }
//
//     {
//         const asm_ref = &tsc.unnamed_0.lo_32;
//         var asm_out: u32 = undefined;
//         const asm_ref_1 = &tsc.unnamed_0.hi_32;
//         var asm_out_2: u32 = undefined;
//         asm volatile ("rdpmc"
//             : [op_0] "={eax}" (asm_out),
//               [op_1] "={edx}" (asm_out_2),
//             : [op_2] "{ecx}" (c),
//         );
//         asm_ref.* = asm_out;
//         asm_ref_1.* = asm_out_2;
//     }
//
// pub fn cldemote_asm(arg_p: ?*const volatile anyopaque) callconv(.c) void {
//     var p = arg_p;
//     _ = &p;
//     asm volatile (".byte 0x0f, 0x1c, 0x06"
//         :
//         : [op_0] "{rsi}" (p),
//     );
// }
//
// pub fn basic_nop() callconv(.c) void {
//     asm volatile ("nop");
// }
