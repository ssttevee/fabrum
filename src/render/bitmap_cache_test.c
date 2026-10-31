#include <stdint.h>
#include <assert.h>
#include "bitmap_cache.h"
static unsigned released;
static void release(void *p) { ++released; free(p); }
int main(void) {
    BitmapCache *c = calloc(1, sizeof *c);
    uint8_t pixels[] = {1,2,3,255, 0,0,0,0};
    void *r = malloc(1);
    bitmap_cache_store(c, r, release, pixels, 1, 1, 8, 0);
    assert(bitmap_cache_matches(c, pixels, 1, 1, 8, 0));
    pixels[4] = 42; // padding is irrelevant
    assert(bitmap_cache_matches(c, pixels, 1, 1, 8, 0));
    pixels[0] = 2; // in-place edit at same address
    assert(!bitmap_cache_matches(c, pixels, 1, 1, 8, 0));
    assert(!bitmap_cache_matches(c, pixels, 1, 1, 8, 1));
    r = malloc(1);
    bitmap_cache_store(c, r, release, pixels, 1, 1, 8, 0);
    assert(released == 1);
    bitmap_cache_destroy(c);
    assert(released == 2);
    c = bitmap_cache_get();
    assert(c);
    assert(c == bitmap_cache_get());
    return 0;
}
