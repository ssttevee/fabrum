#include <stdbool.h>
// Drawing for fabrum's Cairo renderer: rectangles, borders and clips into
// any cairo_t whose user space is fabrum's (top left, y down, in points),
// and text through Pango, which GTK's own labels are set with, so drawn
// and native text measure and render alike.
#include <cairo.h>
#include <pango/pangocairo.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

// The default font family, which the GTK platform sets from the toolkit's
// `gtk-font-name` so drawn text matches the controls; "Sans" otherwise.
static char default_family[128] = "Sans";

void fabrum_cairo_set_default_family(const char *family, size_t len) {
    if (len >= sizeof default_family) len = sizeof default_family - 1;
    memcpy(default_family, family, len);
    default_family[len] = 0;
}

static void set_source(cairo_t *cr, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    cairo_set_source_rgba(cr, r / 255.0, g / 255.0, b / 255.0, a / 255.0);
}

void fabrum_cairo_save(cairo_t *cr) {
    cairo_save(cr);
}

void fabrum_cairo_restore(cairo_t *cr) {
    cairo_restore(cr);
}

void fabrum_cairo_clip(cairo_t *cr, double x, double y, double w, double h) {
    cairo_rectangle(cr, x, y, w, h);
    cairo_clip(cr);
}

// Clips to the union of `count` rectangles, given as x, y, w, h each.
void fabrum_cairo_clip_rects(cairo_t *cr, const double *rects, size_t count) {
    double sx, sy, dx, dy;
    cairo_surface_get_device_scale(cairo_get_target(cr), &sx, &sy);
    cairo_surface_get_device_offset(cairo_get_target(cr), &dx, &dy);
    cairo_new_path(cr);
    for (size_t i = 0; i < count; i++) {
        const double *r = rects + i * 4;
        if (r[2] <= 0 || r[3] <= 0) continue;
        double xs[] = {r[0], r[0] + r[2], r[0] + r[2], r[0]};
        double ys[] = {r[1], r[1], r[1] + r[3], r[1] + r[3]};
        double left = INFINITY, top = INFINITY, right = -INFINITY, bottom = -INFINITY;
        for (int p = 0; p < 4; ++p) {
            cairo_user_to_device(cr, &xs[p], &ys[p]);
            left = fmin(left, xs[p] * sx + dx); right = fmax(right, xs[p] * sx + dx);
            top = fmin(top, ys[p] * sy + dy); bottom = fmax(bottom, ys[p] * sy + dy);
        }
        left = (floor(left) - dx) / sx; right = (ceil(right) - dx) / sx;
        top = (floor(top) - dy) / sy; bottom = (ceil(bottom) - dy) / sy;
        double dxs[] = {left, right, right, left};
        double dys[] = {top, top, bottom, bottom};
        for (int p = 0; p < 4; ++p) {
            cairo_device_to_user(cr, &dxs[p], &dys[p]);
            if (p == 0) cairo_move_to(cr, dxs[p], dys[p]);
            else cairo_line_to(cr, dxs[p], dys[p]);
        }
        cairo_close_path(cr);
    }
    cairo_clip(cr);
}

// A path around a rectangle with each corner rounded by its own radius.
static void rounded_path(cairo_t *cr, double x, double y, double w, double h, double tl, double tr, double br, double bl) {
    const double pi = 3.14159265358979323846;
    cairo_new_path(cr);
    cairo_arc(cr, x + w - tr, y + tr, tr, -pi / 2, 0);
    cairo_arc(cr, x + w - br, y + h - br, br, 0, pi / 2);
    cairo_arc(cr, x + bl, y + h - bl, bl, pi / 2, pi);
    cairo_arc(cr, x + tl, y + tl, tl, pi, 3 * pi / 2);
    cairo_close_path(cr);
}

void fabrum_cairo_fill_rect(cairo_t *cr, double x, double y, double w, double h, double tl, double tr, double br, double bl,
                            uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    set_source(cr, r, g, b, a);
    if (tl == 0 && tr == 0 && br == 0 && bl == 0) {
        cairo_rectangle(cr, x, y, w, h);
    } else {
        rounded_path(cr, x, y, w, h, tl, tr, br, bl);
    }
    cairo_fill(cr);
}

// Strokes a rectangle inset by half the line width, so the stroke lies
// inside the box, as fabrum draws borders.
void fabrum_cairo_stroke_rect(cairo_t *cr, double x, double y, double w, double h, double tl, double tr, double br, double bl,
                              double line_width, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    set_source(cr, r, g, b, a);
    cairo_set_line_width(cr, line_width);
    const double half = line_width / 2;
    const double ix = x + half, iy = y + half, iw = w - line_width, ih = h - line_width;
    if (tl == 0 && tr == 0 && br == 0 && bl == 0) {
        cairo_rectangle(cr, ix, iy, iw, ih);
    } else {
        rounded_path(cr, ix, iy, iw, ih, tl > half ? tl - half : 0, tr > half ? tr - half : 0, br > half ? br - half : 0, bl > half ? bl - half : 0);
    }
    cairo_stroke(cr);
}

// Text

// One Pango context for measuring, shared with drawing's font options so
// the two agree.
static PangoContext *measure_context(void) {
    static PangoContext *context;
    if (!context) {
        context = pango_font_map_create_context(pango_cairo_font_map_get_default());
        cairo_font_options_t *options = cairo_font_options_create();
        cairo_font_options_set_hint_metrics(options, CAIRO_HINT_METRICS_OFF);
        pango_cairo_context_set_font_options(context, options);
        cairo_font_options_destroy(options);
    }
    return context;
}

static PangoFontDescription *description(const char *family, size_t family_len, double size, int weight, bool italic) {
    PangoFontDescription *desc = pango_font_description_new();
    if (family_len > 0) {
        char name[128];
        if (family_len >= sizeof name) family_len = sizeof name - 1;
        memcpy(name, family, family_len);
        name[family_len] = 0;
        pango_font_description_set_family(desc, name);
    } else {
        pango_font_description_set_family(desc, default_family);
    }
    // points are pixels at 96 dpi, which is what fabrum's units are
    pango_font_description_set_absolute_size(desc, size * PANGO_SCALE);
    pango_font_description_set_weight(desc, (PangoWeight)weight);
    pango_font_description_set_style(desc, italic ? PANGO_STYLE_ITALIC : PANGO_STYLE_NORMAL);
    return desc;
}

static PangoLayout *layout_for(PangoContext *context, const char *text, size_t len, const char *family, size_t family_len, double size, int weight, bool italic, double letter_spacing) {
    PangoLayout *layout = pango_layout_new(context);
    PangoFontDescription *desc = description(family, family_len, size, weight, italic);
    pango_layout_set_font_description(layout, desc);
    pango_font_description_free(desc);
    pango_layout_set_text(layout, text, (int)len);
    if (letter_spacing != 0) {
        PangoAttrList *attrs = pango_attr_list_new();
        pango_attr_list_insert(attrs, pango_attr_letter_spacing_new((int)(letter_spacing * PANGO_SCALE)));
        pango_layout_set_attributes(layout, attrs);
        pango_attr_list_unref(attrs);
    }
    return layout;
}

// The size of one line of `text`: its logical width and the line's height
// (ascent plus descent of the font, as GtkLabel lays out a line).
void fabrum_cairo_measure(const char *text, size_t len, const char *family, size_t family_len, double size, int weight, bool italic, double letter_spacing, double *w, double *h) {
    PangoLayout *layout = layout_for(measure_context(), text, len, family, family_len, size, weight, italic, letter_spacing);
    PangoRectangle logical;
    pango_layout_get_extents(layout, NULL, &logical);
    *w = (double)logical.width / PANGO_SCALE;
    *h = (double)logical.height / PANGO_SCALE;
    g_object_unref(layout);
}

// The distance from the top of a line in this font to its baseline.
double fabrum_cairo_ascent(const char *family, size_t family_len, double size, int weight, bool italic) {
    PangoLayout *layout = layout_for(measure_context(), "x", 1, family, family_len, size, weight, italic, 0);
    double ascent = (double)pango_layout_get_baseline(layout) / PANGO_SCALE;
    g_object_unref(layout);
    return ascent;
}

// Layouts of the lines drawn lately, so that a line that is drawn again
// (a scroll moves the same text, a repaint of a damaged region) does not
// shape its glyphs again. A layout holds the text, the font and the letter
// spacing, never the color, so one layout serves every color. The table is
// direct mapped: a line that shares a slot with another one replaces it.
#define LAYOUT_SLOTS 1024
typedef struct {
    uint64_t hash;
    PangoLayout *layout;
    char *text;
    size_t len;
    char family[128];
    size_t family_len;
    double size;
    double letter_spacing;
    int weight;
    bool italic;
} LayoutSlot;

// One table for each thread, so that two threads that draw never share a
// layout. A line with more than `LAYOUT_MAX_LEN` bytes is not kept, which
// bounds what the tables hold for the life of the process.
#define LAYOUT_MAX_LEN 2048
static _Thread_local LayoutSlot layout_slots[LAYOUT_SLOTS];

static uint64_t hash_bytes(uint64_t h, const void *data, size_t len) {
    const unsigned char *p = data;
    for (size_t i = 0; i < len; i++) h = (h ^ p[i]) * 0x100000001b3ULL;
    return h;
}

// The layout for the line, from the table when it is there. The caller
// does not own it.
static PangoLayout *cached_layout(const char *text, size_t len, const char *family, size_t family_len, double size, int weight, bool italic, double letter_spacing) {
    if (len > LAYOUT_MAX_LEN) return NULL;
    if (family_len >= sizeof layout_slots[0].family) family_len = sizeof layout_slots[0].family - 1;
    uint64_t h = 0xcbf29ce484222325ULL;
    h = hash_bytes(h, text, len);
    h = hash_bytes(h, family, family_len);
    h = hash_bytes(h, &size, sizeof size);
    h = hash_bytes(h, &letter_spacing, sizeof letter_spacing);
    h = hash_bytes(h, &weight, sizeof weight);
    h = hash_bytes(h, &italic, sizeof italic);
    LayoutSlot *slot = &layout_slots[h % LAYOUT_SLOTS];
    if (slot->layout && slot->hash == h && slot->len == len && slot->family_len == family_len && slot->size == size &&
        slot->letter_spacing == letter_spacing && slot->weight == weight && slot->italic == italic &&
        memcmp(slot->text, text, len) == 0 && memcmp(slot->family, family, family_len) == 0) {
        return slot->layout;
    }
    char *copy = malloc(len ? len : 1);
    if (!copy) return NULL;
    memcpy(copy, text, len);
    PangoLayout *layout = layout_for(measure_context(), copy, len, family, family_len, size, weight, italic, letter_spacing);
    if (slot->layout) {
        g_object_unref(slot->layout);
        free(slot->text);
    }
    slot->hash = h;
    slot->layout = layout;
    slot->text = copy;
    slot->len = len;
    memcpy(slot->family, family, family_len);
    slot->family_len = family_len;
    slot->size = size;
    slot->letter_spacing = letter_spacing;
    slot->weight = weight;
    slot->italic = italic;
    return layout;
}

// Draws one line of `text` with its top left at (x, y).
void fabrum_cairo_draw_text(cairo_t *cr, const char *text, size_t len, const char *family, size_t family_len, double size, int weight, bool italic, double letter_spacing,
                            double x, double y, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    PangoLayout *layout = cached_layout(text, len, family, family_len, size, weight, italic, letter_spacing);
    bool owned = false;
    if (!layout) {
        layout = layout_for(measure_context(), text, len, family, family_len, size, weight, italic, letter_spacing);
        owned = true;
    }
    set_source(cr, r, g, b, a);
    cairo_move_to(cr, x, y);
    pango_cairo_show_layout(cr, layout);
    if (owned) g_object_unref(layout);
}

// Bitmaps, for tests and snapshots: an ARGB32 image surface and a context
// over it, and the PNG it is saved as.

void *fabrum_cairo_image_create(int width, int height, void **context_out) {
    cairo_surface_t *surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, width, height);
    *context_out = cairo_create(surface);
    return surface;
}

const unsigned char *fabrum_cairo_image_data(void *surface, int *stride_out) {
    cairo_surface_flush((cairo_surface_t *)surface);
    *stride_out = cairo_image_surface_get_stride((cairo_surface_t *)surface);
    return cairo_image_surface_get_data((cairo_surface_t *)surface);
}

bool fabrum_cairo_image_write_png(void *surface, const char *path) {
    return cairo_surface_write_to_png((cairo_surface_t *)surface, path) == CAIRO_STATUS_SUCCESS;
}

void fabrum_cairo_image_destroy(void *surface, void *context) {
    cairo_destroy((cairo_t *)context);
    cairo_surface_destroy((cairo_surface_t *)surface);
}

#include "../bitmap_cache.h"
static void cached_bitmap_release(void *p) { cairo_surface_destroy(p); }

bool fabrum_cairo_draw_bitmap(cairo_t *cr, const uint8_t *data,
    uint32_t width, uint32_t height, uint32_t stride, uint8_t format,
    double bx, double by, double bw, double bh, double x, double y, double w, double h,
    bool smooth, bool snap)
{
    BitmapCache *cache = bitmap_cache_get();
    bool hit = bitmap_cache_matches(cache, data, width, height, stride, format);

    cairo_surface_t *image = hit ? cairo_surface_reference(cache->resource) : cairo_image_surface_create(CAIRO_FORMAT_ARGB32, width, height);
    if (cairo_surface_status(image) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(image);
        return false;
    }
    if (!hit) {
    uint8_t *out = cairo_image_surface_get_data(image);
    int out_stride = cairo_image_surface_get_stride(image);
    for (uint32_t row = 0; row < height; ++row) {
        uint32_t *to = (uint32_t *)(out + (size_t)row * out_stride);
        const uint8_t *from = data + (size_t)row * stride;
        for (uint32_t col = 0; col < width; ++col) {
            if (format == 2) {
                uint32_t g = from[col];
                to[col] = 0xff000000u | g << 16 | g << 8 | g;
            } else {
                const uint8_t *p = from + (size_t)col * 4;
                to[col] = (uint32_t)p[3] << 24 | (uint32_t)p[format == 0 ? 0 : 2] << 16 |
                    (uint32_t)p[1] << 8 | p[format == 0 ? 2 : 0];
            }
        }
    }
    cairo_surface_mark_dirty(image);
    bitmap_cache_store(cache, cairo_surface_reference(image), cached_bitmap_release, data, width, height, stride, format);
    if (!cache || cache->resource != image) cairo_surface_destroy(image);
    }
    cairo_save(cr);
    fabrum_cairo_clip(cr, bx, by, bw, bh);
    if (snap) {
        double sx, sy, dx, dy;
        cairo_surface_get_device_scale(cairo_get_target(cr), &sx, &sy);
        cairo_surface_get_device_offset(cairo_get_target(cr), &dx, &dy);
        cairo_user_to_device(cr, &x, &y);
        x = (round(x * sx + dx) - dx) / sx;
        y = (round(y * sy + dy) - dy) / sy;
        cairo_device_to_user(cr, &x, &y);
    }
    cairo_translate(cr, x, y);
    cairo_scale(cr, w / width, h / height);
    cairo_set_source_surface(cr, image, 0, 0);
    cairo_pattern_t *pattern = cairo_get_source(cr);
    cairo_pattern_set_extend(pattern, CAIRO_EXTEND_PAD);
    cairo_pattern_set_filter(pattern, smooth ? CAIRO_FILTER_BILINEAR : CAIRO_FILTER_NEAREST);
    cairo_rectangle(cr, 0, 0, width, height);
    cairo_fill(cr);
    cairo_restore(cr);
    cairo_surface_destroy(image);
    return cairo_status(cr) == CAIRO_STATUS_SUCCESS;
}

void fabrum_cairo_clip_axes(cairo_t *cr, double x, double y, double w, double h, bool horizontal, bool vertical) {
    double x0, y0, x1, y1;
    cairo_clip_extents(cr, &x0, &y0, &x1, &y1);
    fabrum_cairo_clip(cr, horizontal ? x : x0, vertical ? y : y0,
        horizontal ? w : x1 - x0, vertical ? h : y1 - y0);
}
