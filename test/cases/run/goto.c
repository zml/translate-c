#include <stdlib.h>

static int forward_cleanup(int x) {
    int rc = 0;
    if (x < 0) {
        rc = -1;
        goto out;
    }
    rc = x * 2;
out:
    return rc + 10;
}

static int multi_stage_fallthrough(int stage) {
    int acc = 0;
    if (stage == 0)
        goto s0;
    if (stage == 1)
        goto s1;
    if (stage == 2)
        goto s2;
    return 999;

s0:
    acc += 1;
s1:
    acc += 10;
s2:
    acc += 100;
    return acc;
}

static int backward_retry_loop(int n) {
    int sum = 0;
    if (n <= 0)
        goto done;
retry:
    sum += n;
    n -= 1;
    if (n > 0)
        goto retry;
done:
    return sum;
}

static int exit_nested_loops_and_switch(int target) {
    int found = -1;
    for (int i = 0; i < 5; i++) {
        for (int j = 0; j < 5; j++) {
            switch (i * 10 + j) {
                case 23:
                    if (target == 23) {
                        found = 23;
                        goto done;
                    }
                    break;
                default:
                    if (i * 10 + j == target) {
                        found = target;
                        goto done;
                    }
                    break;
            }
        }
    }
done:
    return found;
}

static int consecutive_labels_and_unused(int mode) {
    int res = 0;
    if (mode == 1)
        goto l1;
    if (mode == 2)
        goto l2;
unused_fallthrough:
    res += 1;
l1:
l2:
    res += 10;
    return res;
}

static int both_branches_exit(int c) {
    int out = 0;
    if (c)
        return 7;
    else
        goto alt;
alt:
    out = 42;
    return out;
}

static void void_trailing_label(int *p, int flag) {
    if (flag)
        goto end;
    *p = 123;
end:
    ;
}

static int segment_local_var(int x) {
    if (x == 0)
        goto second;
    {
        int tmp = x + 5;
        if (tmp > 10)
            return tmp;
    }
second:
    int local_only = x + 100;
    return local_only;
}

static int unused_top_level_label(int x) {
    int y = x + 1;
unused_only:
    return y * 2;
}

static int do_while_zero_goto(int x) {
    int rc = 0;
    if (x < 0) {
        do {
            rc = -1;
            goto done;
        } while (0);
    }
    do {
        rc = x + 5;
        goto done;
    } while (0);
done:
    return rc;
}

static int noreturn_in_segment(int x) {
    if (x > 0)
        goto ok;
    abort();
ok:
    return x + 10;
}

static int goto_sw = 77;

static int collides_with_global_goto_sw(int x) {
    if (x == 0)
        goto out;
    goto_sw += x;
out:
    return goto_sw;
}

int main(void) {
    if (forward_cleanup(-5) != 9) abort();
    if (forward_cleanup(4) != 18) abort();

    if (multi_stage_fallthrough(0) != 111) abort();
    if (multi_stage_fallthrough(1) != 110) abort();
    if (multi_stage_fallthrough(2) != 100) abort();
    if (multi_stage_fallthrough(3) != 999) abort();

    if (backward_retry_loop(0) != 0) abort();
    if (backward_retry_loop(5) != 15) abort();

    if (exit_nested_loops_and_switch(23) != 23) abort();
    if (exit_nested_loops_and_switch(34) != 34) abort();
    if (exit_nested_loops_and_switch(99) != -1) abort();

    if (consecutive_labels_and_unused(0) != 11) abort();
    if (consecutive_labels_and_unused(1) != 10) abort();
    if (consecutive_labels_and_unused(2) != 10) abort();

    if (both_branches_exit(1) != 7) abort();
    if (both_branches_exit(0) != 42) abort();

    int v = 0;
    void_trailing_label(&v, 1);
    if (v != 0) abort();
    void_trailing_label(&v, 0);
    if (v != 123) abort();

    if (segment_local_var(0) != 100) abort();
    if (segment_local_var(8) != 13) abort();
    if (segment_local_var(2) != 102) abort();

    if (unused_top_level_label(4) != 10) abort();

    if (do_while_zero_goto(-3) != -1) abort();
    if (do_while_zero_goto(4) != 9) abort();

    if (noreturn_in_segment(5) != 15) abort();

    if (collides_with_global_goto_sw(0) != 77) abort();
    if (collides_with_global_goto_sw(3) != 80) abort();

    return 0;
}

// run
