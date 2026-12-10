#include <stdlib.h>

struct buf {
    int len;
    int items[];
};

static int buf_items(struct buf *b) {
    return b->len;
}

int main(void) {
    struct buf b;
    b.len = 42;
    if (buf_items(&b) != 42) abort();
    return 0;
}

// run
