#include <stdbool.h>
#include <stdlib.h>

static void set_flag(bool *flag, bool value) {
    *flag = value;
}

static bool get_flag(const bool *flag) {
    if (*flag) return true;
    return *flag;
}

static bool *roundtrip_flag_ptr(bool *flag) {
    return &*flag;
}

int main(void) {
    bool f = true;
    set_flag(&f, false);
    if (get_flag(&f)) abort();
    set_flag(roundtrip_flag_ptr(&f), true);
    if (!get_flag(&f)) abort();
    return 0;
}

// run
