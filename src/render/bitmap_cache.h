// One owned bitmap per rendering thread, at most 8 MiB of source pixels
// plus the backend's converted resource. Compare bytes rather than borrowed
// addresses: revisions, address reuse and caller destruction are all safe.
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#define BITMAP_CACHE_LIMIT (8u * 1024u * 1024u)
typedef struct {
    void *resource;
    void (*release)(void *);
    unsigned char *bytes;
    size_t length;
    uint32_t width, height;
    uint8_t format;
} BitmapCache;
static pthread_key_t bitmap_key;
static pthread_once_t bitmap_once = PTHREAD_ONCE_INIT;
static void bitmap_cache_destroy(void *ptr) {
    BitmapCache *c = ptr;
    if (!c) return;
    if (c->resource) c->release(c->resource);
    free(c->bytes);
    free(c);
}
static int bitmap_key_valid;
static void bitmap_cache_init(void) {
    bitmap_key_valid = pthread_key_create(&bitmap_key, bitmap_cache_destroy) == 0;
}
static BitmapCache *bitmap_cache_get(void) {
    pthread_once(&bitmap_once, bitmap_cache_init);
    if (!bitmap_key_valid) return NULL;
    BitmapCache *c = pthread_getspecific(bitmap_key);
    if (!c) {
        c = calloc(1, sizeof *c);
        if (c && pthread_setspecific(bitmap_key, c)) { free(c); return NULL; }
    }
    return c;
}
static int bitmap_cache_matches(BitmapCache *c, const uint8_t *data,
    uint32_t width, uint32_t height, uint32_t stride, uint8_t format) {
    if (!c || !c->resource || c->width != width || c->height != height || c->format != format) return 0;
    size_t row = (size_t)width * (format == 2 ? 1 : 4);
    for (uint32_t y = 0; y < height; y++)
        if (memcmp(c->bytes + y * row, data + (size_t)y * stride, row)) return 0;
    return 1;
}
static void bitmap_cache_store(BitmapCache *c, void *resource, void (*release)(void *),
    const uint8_t *data, uint32_t width, uint32_t height, uint32_t stride, uint8_t format) {
    size_t row = (size_t)width * (format == 2 ? 1 : 4);
    if (!c || height > BITMAP_CACHE_LIMIT / row || (uint64_t)width * height * 4 > BITMAP_CACHE_LIMIT) return;
    unsigned char *bytes = malloc(row * height);
    if (!bytes) return;
    for (uint32_t y = 0; y < height; y++) memcpy(bytes + y * row, data + (size_t)y * stride, row);
    if (c->resource) c->release(c->resource);
    free(c->bytes);
    *c = (BitmapCache){resource, release, bytes, row * height, width, height, format};
}
