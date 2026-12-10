#include <stdint.h>
#include <stdlib.h>

#define COMPILER_BARRIER() do { asm volatile ("" : : : "memory"); } while (0)

struct Pair {
    uint32_t lo;
    uint32_t hi;
};

static uint32_t copy_via_asm(uint32_t x) {
    uint32_t out = 0;
#if defined(__aarch64__)
    asm volatile ("mov %w0, %w1" : "=r" (out) : "r" (x) : "memory");
#elif defined(__x86_64__) || defined(__i386__)
    asm volatile ("mov %1, %0" : "=r" (out) : "r" (x) : "memory");
#elif defined(__riscv)
    asm volatile ("mv %0, %1" : "=r" (out) : "r" (x) : "memory");
#elif defined(__powerpc64__)
    asm volatile ("mr %0, %1" : "=r" (out) : "r" (x) : "memory");
#else
    COMPILER_BARRIER();
    out = x;
#endif
    return out;
}

static void write_struct_field_via_asm(struct Pair *p, uint32_t v) {
#if defined(__aarch64__)
    asm volatile ("mov %w[dst], %w[src]" : [dst] "=r" (p->lo) : [src] "r" (v));
#elif defined(__x86_64__) || defined(__i386__)
    asm volatile ("mov %[src], %[dst]" : [dst] "=r" (p->lo) : [src] "r" (v));
#else
    COMPILER_BARRIER();
    p->lo = v;
#endif
}

static uint32_t add_readwrite_and_tied(uint32_t a, uint32_t b) {
    uint32_t acc = a;
#if defined(__aarch64__)
    asm volatile ("adds %w0, %w0, %w1" : "+r" (acc) : "r" (b) : "cc");
    uint32_t res = 0;
    asm volatile ("add %w0, %w1, %2" : "=&r" (res) : "0" (acc), "i" (7));
    return res;
#elif defined(__x86_64__) || defined(__i386__)
    asm volatile ("add %1, %0" : "+r" (acc) : "r" (b) : "cc");
    uint32_t res = 0;
    asm volatile ("add %2, %0" : "=r" (res) : "0" (acc), "n" (7) : "cc");
    return res;
#else
    COMPILER_BARRIER();
    return acc + b + 7;
#endif
}

static void write_side_effect_outputs(uint32_t *buf, uint32_t v0, uint32_t v1) {
    uint32_t *p = buf;
    int idx = 1;
#if defined(__aarch64__)
    asm volatile ("mov %w0, %w1" : "=r" (*p++) : "r" (v0));
    asm volatile ("add %w0, %w0, %w1" : "+r" (buf[idx++]) : "r" (v1));
#elif defined(__x86_64__) || defined(__i386__)
    asm volatile ("mov %1, %0" : "=r" (*p++) : "r" (v0));
    asm volatile ("add %1, %0" : "+r" (buf[idx++]) : "r" (v1) : "cc");
#else
    *p++ = v0;
    buf[idx++] += v1;
#endif
    if (p != buf + 1 || idx != 2) abort();
}

int main(void) {
    COMPILER_BARRIER();
#if defined(__aarch64__) || defined(__x86_64__) || defined(__i386__)
    asm volatile ("nop");
#endif
    if (copy_via_asm(0x12345678U) != 0x12345678U) abort();

    struct Pair p = { 0, 99 };
    write_struct_field_via_asm(&p, 0xCAFEBABEU);
    if (p.lo != 0xCAFEBABEU || p.hi != 99) abort();

    if (add_readwrite_and_tied(10, 25) != 42) abort();

    uint32_t buf[3] = { 0, 100, 999 };
    write_side_effect_outputs(buf, 55, 23);
    if (buf[0] != 55 || buf[1] != 123 || buf[2] != 999) abort();
    return 0;
}

// run
