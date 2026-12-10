#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>

#define MY_ATOMIC_LOAD(ptr, order) __atomic_load_n(ptr, order)
#define MY_ATOMIC_STORE(ptr, val, order) __atomic_store_n(ptr, val, order)
#define MY_ATOMIC_CAS(ptr, exp, des, succ, fail) \
    __atomic_compare_exchange_n(ptr, exp, des, 0, succ, fail)

struct Pair {
    uint16_t a;
    uint16_t b;
};

struct UnalignedPairWrap {
    uint8_t pad;
    struct Pair p;
};

struct Pair64 {
    uint32_t lo;
    uint32_t hi;
};

struct PackedU32 {
    uint8_t tag;
    uint32_t val;
} __attribute__((packed));

struct Node {
    struct Node *next;
    int val;
};

static uint32_t load_with_runtime_order(volatile uint32_t *p, int memorder) {
    return __atomic_load_n(p, memorder);
}

static void store_with_runtime_order(volatile uint32_t *p, uint32_t val, int memorder) {
    __atomic_store_n(p, val, memorder);
}

static bool cas_with_runtime_order(uint32_t *p, uint32_t *exp, uint32_t des, bool weak, int succ, int fail) {
    return __atomic_compare_exchange_n(p, exp, des, weak, succ, fail);
}

int main(void) {
    volatile uint32_t u = 10;
    if (load_with_runtime_order(&u, __ATOMIC_RELAXED) != 10) abort();
    if (load_with_runtime_order(&u, __ATOMIC_ACQUIRE) != 10) abort();
    if (load_with_runtime_order(&u, __ATOMIC_SEQ_CST) != 10) abort();

    store_with_runtime_order(&u, 20, __ATOMIC_RELEASE);
    if (MY_ATOMIC_LOAD(&u, __ATOMIC_ACQUIRE) != 20) abort();
    MY_ATOMIC_STORE(&u, 30, __ATOMIC_RELAXED);
    if (__atomic_load_n(&u, __ATOMIC_SEQ_CST) != 30) abort();

    if (__atomic_exchange_n(&u, 40, __ATOMIC_ACQ_REL) != 30) abort();
    if (__atomic_load_n(&u, __ATOMIC_RELAXED) != 40) abort();

    /* fetch_op and op_fetch */
    uint32_t v = 100;
    if (__atomic_fetch_add(&v, 5, __ATOMIC_RELAXED) != 100 || v != 105) abort();
    if (__atomic_fetch_sub(&v, 10, __ATOMIC_ACQ_REL) != 105 || v != 95) abort();
    if (__atomic_fetch_or(&v, 0x100, __ATOMIC_RELEASE) != 95 || v != (95 | 0x100)) abort();
    if (__atomic_fetch_and(&v, 0xFF, __ATOMIC_ACQUIRE) != (95 | 0x100) || v != 95) abort();
    if (__atomic_fetch_xor(&v, 0x0F, __ATOMIC_SEQ_CST) != 95 || v != (95 ^ 0x0F)) abort();

    v = 0xF0;
    if (__atomic_fetch_nand(&v, 0x3C, __ATOMIC_SEQ_CST) != 0xF0 || v != ~(0xF0U & 0x3CU)) abort();

    v = 10;
    if (__atomic_add_fetch(&v, 7, __ATOMIC_RELAXED) != 17 || v != 17) abort();
    if (__atomic_sub_fetch(&v, 2, __ATOMIC_RELAXED) != 15 || v != 15) abort();
    if (__atomic_or_fetch(&v, 0x20, __ATOMIC_RELAXED) != 0x2F || v != 0x2F) abort();
    if (__atomic_and_fetch(&v, 0x0F, __ATOMIC_RELAXED) != 0x0F || v != 0x0F) abort();
    if (__atomic_xor_fetch(&v, 0x05, __ATOMIC_RELAXED) != 0x0A || v != 0x0A) abort();
    if (__atomic_nand_fetch(&v, 0x06, __ATOMIC_RELAXED) != ~(0x0AU & 0x06U)) abort();

    /* compare_exchange_n (strong, weak, runtime order, macro wrapper, stronger failure order) */
    uint32_t c = 50;
    uint32_t exp = 49;
    if (cas_with_runtime_order(&c, &exp, 60, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) abort();
    if (exp != 50 || c != 50) abort();
    if (!MY_ATOMIC_CAS(&c, &exp, 60, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) abort();
    if (c != 60) abort();

    uint32_t weak_exp = 60;
    while (!cas_with_runtime_order(&c, &weak_exp, 70, true, __ATOMIC_RELEASE, __ATOMIC_ACQUIRE)) {
        if (weak_exp != 60) abort();
    }
    if (c != 70) abort();

    uint32_t neg_test = 0;
    __atomic_store_n(&neg_test, -1, __ATOMIC_RELAXED);
    if (neg_test != UINT32_MAX) abort();

    /* Pointer atomics: unscaled byte offsets and tagged-pointer bitwise RMW */
    int arr[4] = { 1, 2, 3, 4 };
    int *p = &arr[0];
    if (__atomic_load_n(&p, __ATOMIC_ACQUIRE) != &arr[0]) abort();
    if (__atomic_fetch_add(&p, 2 * sizeof(int), __ATOMIC_RELAXED) != &arr[0] || p != &arr[2]) {
        abort();
    }
    if (__atomic_sub_fetch(&p, sizeof(int), __ATOMIC_RELAXED) != &arr[1] || p != &arr[1]) {
        abort();
    }
    void *vp = &arr[1];
    uintptr_t orig_addr = (uintptr_t)vp;
    void *tagged = __atomic_or_fetch(&vp, (uintptr_t)1, __ATOMIC_RELAXED);
    if ((uintptr_t)tagged != (orig_addr | (uintptr_t)1)) abort();
    void *untagged = __atomic_and_fetch(&vp, ~(uintptr_t)1, __ATOMIC_RELAXED);
    if (untagged != &arr[1] || vp != &arr[1]) abort();
    int *exp_p = &arr[1];
    if (!__atomic_compare_exchange_n(&p, &exp_p, &arr[3], false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) abort();
    if (p != &arr[3]) abort();

    /* Generic __atomic_load/store/exchange/compare_exchange on 4-byte and 8-byte structs
     * with non-overaligned local copies and void * destination arguments. */
    _Alignas(4) struct Pair pair = { 11, 22 };
    struct UnalignedPairWrap loaded_wrap = { 0, { 0, 0 } };
    void *loaded_void = &loaded_wrap.p;
    __atomic_load(&pair, loaded_void, __ATOMIC_ACQUIRE);
    if (loaded_wrap.p.a != 11 || loaded_wrap.p.b != 22) abort();

    struct UnalignedPairWrap next_wrap = { 0, { 33, 44 } };
    __atomic_store(&pair, &next_wrap.p, __ATOMIC_RELEASE);
    struct UnalignedPairWrap prev_wrap = { 0, { 0, 0 } };
    struct UnalignedPairWrap next2_wrap = { 0, { 55, 66 } };
    __atomic_exchange(&pair, &next2_wrap.p, &prev_wrap.p, __ATOMIC_ACQ_REL);
    if (prev_wrap.p.a != 33 || prev_wrap.p.b != 44) abort();

    struct UnalignedPairWrap exp_wrap = { 0, { 55, 66 } };
    struct UnalignedPairWrap des_wrap = { 0, { 77, 88 } };
    if (!__atomic_compare_exchange(&pair, &exp_wrap.p, &des_wrap.p, false, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) abort();
    __atomic_load(&pair, &loaded_wrap.p, __ATOMIC_RELAXED);
    if (loaded_wrap.p.a != 77 || loaded_wrap.p.b != 88) abort();

#if __SIZEOF_POINTER__ >= 8
    _Alignas(8) struct Pair64 pair64 = { 100, 200 };
    struct Pair64 loaded64 = { 0, 0 };
    __atomic_load(&pair64, &loaded64, __ATOMIC_ACQUIRE);
    if (loaded64.lo != 100 || loaded64.hi != 200) abort();
#endif

    /* Lock-free queries */
    if (!__atomic_always_lock_free(4, 0)) abort();
    if (!__atomic_always_lock_free(4, NULL)) abort();
    if (!__atomic_always_lock_free(sizeof(u), &u)) abort();
    if (__atomic_always_lock_free(3, 0)) abort();
    struct PackedU32 packed = { 0, 123 };
    if (__atomic_always_lock_free(4, &packed.val)) abort();
    if (__atomic_is_lock_free(4, &packed.val)) abort();
    if (!__atomic_is_lock_free(4, &u)) abort();

    /* test_and_set / clear / fences */
    unsigned char flag = 0;
    if (__atomic_test_and_set(&flag, __ATOMIC_ACQUIRE)) abort();
    if (!__atomic_test_and_set(&flag, __ATOMIC_ACQUIRE)) abort();
    __atomic_clear(&flag, __ATOMIC_RELEASE);
    if (__atomic_test_and_set(&flag, __ATOMIC_ACQUIRE)) abort();

    __atomic_signal_fence(__ATOMIC_ACQ_REL);
    __atomic_thread_fence(__ATOMIC_RELAXED);
    __atomic_thread_fence(__ATOMIC_ACQUIRE);
    __atomic_thread_fence(__ATOMIC_RELEASE);
    __atomic_thread_fence(__ATOMIC_ACQ_REL);
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    __sync_synchronize();

    /* Legacy __sync_* builtins */
    int32_t s = 1000;
    if (!__sync_bool_compare_and_swap(&s, 1000, 2000) || s != 2000) abort();
    if (__sync_bool_compare_and_swap(&s, 1000, 3000) || s != 2000) abort();
    if (__sync_val_compare_and_swap(&s, 1000, 3000) != 2000) abort();
    if (__sync_val_compare_and_swap(&s, 2000, 3000) != 2000 || s != 3000) abort();
    if (__sync_fetch_and_add(&s, 10) != 3000 || s != 3010) abort();
    if (__sync_fetch_and_sub(&s, 5) != 3010 || s != 3005) abort();
    if (__sync_add_and_fetch(&s, 5) != 3010) abort();
    if (__sync_sub_and_fetch(&s, 10) != 3000) abort();

    uint32_t sb = 0x0F;
    if (__sync_fetch_and_or(&sb, 0xF0) != 0x0F || sb != 0xFF) abort();
    if (__sync_fetch_and_and(&sb, 0x3C) != 0xFF || sb != 0x3C) abort();
    if (__sync_fetch_and_xor(&sb, 0x0F) != 0x3C || sb != 0x33) abort();
    if (__sync_fetch_and_nand(&sb, 0x0F) != 0x33 || sb != ~(0x33U & 0x0FU)) abort();
    sb = 0x10;
    if (__sync_or_and_fetch(&sb, 0x05) != 0x15) abort();
    if (__sync_and_and_fetch(&sb, 0x0F) != 0x05) abort();
    if (__sync_xor_and_fetch(&sb, 0x03) != 0x06) abort();
    if (__sync_nand_and_fetch(&sb, 0x02) != ~(0x06U & 0x02U)) abort();

#if __SIZEOF_POINTER__ >= 8
    int64_t s64 = 10000000000LL;
    if (!__sync_bool_compare_and_swap(&s64, 10000000000LL, 20000000000LL) || s64 != 20000000000LL) abort();
    if (__atomic_fetch_add(&s64, 5, __ATOMIC_SEQ_CST) != 20000000000LL || s64 != 20000000005LL) abort();
#endif

    uint32_t lock = 0;
    if (__sync_lock_test_and_set(&lock, 1) != 0 || lock != 1) abort();
    __sync_lock_release(&lock);
    if (lock != 0) abort();

    bool bool_lock = false;
    if (__sync_lock_test_and_set(&bool_lock, true) != false || !bool_lock) abort();
    __sync_lock_release(&bool_lock);
    if (bool_lock) abort();

    int *ptr_lock = NULL;
    if (__sync_lock_test_and_set(&ptr_lock, &arr[0]) != NULL || ptr_lock != &arr[0]) abort();
    __sync_lock_release(&ptr_lock);
    if (ptr_lock != NULL) abort();

    /* Atomic pointer operations with NULL (void *) */
    struct Node n1 = { NULL, 1 };
    struct Node n2 = { NULL, 2 };
    struct Node *head = &n1;
    struct Node *save = &n1;
    if (!__atomic_compare_exchange_n(&head, &save, NULL, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED)) abort();
    if (__atomic_load_n(&head, __ATOMIC_ACQUIRE) != NULL) abort();
    __atomic_store_n(&head, &n2, __ATOMIC_RELEASE);
    if (__atomic_exchange_n(&head, NULL, __ATOMIC_ACQ_REL) != &n2) abort();
    if (head != NULL) abort();

    return 0;
}

// run
