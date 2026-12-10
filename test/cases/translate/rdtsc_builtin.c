#include <stdint.h>

uint64_t read_tsc(void) {
    return __rdtsc();
}

// translate
// target = x86_64-linux
//
// pub export fn read_tsc() u64 {
//     return __builtin.rdtsc();
// }
