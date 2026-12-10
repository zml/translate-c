#include <stdint.h>
#include <stdlib.h>

int main(void) {
    if (__builtin_clzs((unsigned short)0x00F0) != 8) abort();
    if (__builtin_clzl(1UL << (sizeof(unsigned long) * 8 - 1)) != 0) abort();
    if (__builtin_clzl(1UL) != (int)(sizeof(unsigned long) * 8 - 1)) abort();
    if (__builtin_clzll(1ULL << 63) != 0) abort();
    if (__builtin_clzll(1ULL) != 63) abort();

    if (__builtin_ctzs((unsigned short)0x0080) != 7) abort();
    if (__builtin_ctzl(1UL << 5) != 5) abort();
    if (__builtin_ctzll(1ULL << 40) != 40) abort();

    if (__builtin_popcountl(0x5555UL) != 8) abort();
    if (__builtin_popcountll(0xF0F0F0F0F0F0F0F0ULL) != 32) abort();
    if (__builtin_popcountg((uint16_t)0xA5A5) != 8) abort();

    if (__builtin_ffs(0) != 0) abort();
    if (__builtin_ffs(1) != 1) abort();
    if (__builtin_ffs(0x10) != 5) abort();
    if (__builtin_ffs(-1) != 1) abort();
    if (__builtin_ffsl(0L) != 0) abort();
    if (__builtin_ffsl(1L << 12) != 13) abort();
    if (__builtin_ffsll(0LL) != 0) abort();
    if (__builtin_ffsll(1LL << 40) != 41) abort();
    if (__builtin_ffsll(INT64_MIN) != 64) abort();

    int buf[4] = { 1, 2, 3, 4 };
    __builtin_prefetch(&buf[0]);
    __builtin_prefetch(&buf[1], 0);
    __builtin_prefetch(&buf[2], 1, 3);
    __builtin_prefetch(&buf[2], 1U, 3U);
    __builtin_prefetch(&buf[3], 0L, 1L);
    __builtin_prefetch(&buf[3], 0, 0);
    __builtin_prefetch((const void *)0, 0, 3);

#if defined(__x86_64__) || defined(__i386__)
    volatile uint64_t tsc = __rdtsc();
    (void)tsc;
#endif

    return 0;
}

// run
