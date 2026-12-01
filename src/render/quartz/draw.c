#include <stdbool.h>
// Drawing for fabrum's Quartz renderer, with Core Graphics and Core Text
// alone, into any CGContext whose user space is fabrum's (top left, y down).
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreText/CoreText.h>
#include <math.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

CTLineRef quartz_renderer_text_line(const char *text, size_t text_len, CTFontRef font);
void quartz_renderer_line_metrics(CTLineRef line, CTFontRef font, double *height_out, double *baseline_out);

// Colors are sRGB, explicitly: a fabrum color means the same on every
// display, and in bitmaps and PDFs of any color space, rather than taking
// the context's device space as `CGContextSetRGBFillColor` does (which on a
// Display P3 screen shows fabrum's (0, 122, 255) as a different blue than
// AppKit's controls, whose colors are tagged).
static CGColorSpaceRef srgb(void) {
    static CGColorSpaceRef space;
    if (!space) space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    return space;
}

static void set_fill(CGContextRef context, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    const CGFloat components[] = {r / 255.0, g / 255.0, b / 255.0, a / 255.0};
    CGContextSetFillColorSpace(context, srgb());
    CGContextSetFillColor(context, components);
}

static void set_stroke(CGContextRef context, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    const CGFloat components[] = {r / 255.0, g / 255.0, b / 255.0, a / 255.0};
    CGContextSetStrokeColorSpace(context, srgb());
    CGContextSetStrokeColor(context, components);
}

void quartz_renderer_flip_canvas(CGContextRef context, CGFloat canvas_height) {
    CGContextTranslateCTM(context, 0.0, canvas_height);
    CGContextScaleCTM(context, 1.0, -1.0);
}

void quartz_renderer_save_state(CGContextRef context) {
    CGContextSaveGState(context);
}

void quartz_renderer_restore_state(CGContextRef context) {
    CGContextRestoreGState(context);
}

void quartz_renderer_clip_to_rect(CGContextRef context, CGFloat x, CGFloat y, CGFloat width, CGFloat height) {
    CGContextClipToRect(context, CGRectMake(x, y, width, height));
}

void quartz_renderer_clip_to_rects(CGContextRef context, const CGRect *rects, size_t count) {
    // Damage covers whole device pixels. A fractional clip otherwise
    // composites unchanged translucent pixels again at its edge.
    CGRect snapped[64];
    size_t used = 0;
    for (size_t i = 0; i < count; ++i) {
        if (rects[i].size.width <= 0 || rects[i].size.height <= 0) continue;
        CGRect device = CGRectIntegral(CGContextConvertRectToDeviceSpace(context, rects[i]));
        snapped[used++] = CGContextConvertRectToUserSpace(context, device);
    }
    if (used == 0) CGContextClipToRect(context, CGRectZero);
    else CGContextClipToRects(context, snapped, used);
}

void quartz_renderer_fill_rect(
    CGContextRef context,
    CGFloat x,
    CGFloat y,
    CGFloat width,
    CGFloat height,
    uint8_t r,
    uint8_t g,
    uint8_t b,
    uint8_t a
) {
    set_fill(context, r, g, b, a);
    CGContextFillRect(context, CGRectMake(x, y, width, height));
}

void quartz_renderer_fill_rounded_rect(
    CGContextRef context,
    CGFloat x,
    CGFloat y,
    CGFloat width,
    CGFloat height,
    CGFloat top_left,
    CGFloat top_right,
    CGFloat bottom_right,
    CGFloat bottom_left,
    uint8_t r,
    uint8_t g,
    uint8_t b,
    uint8_t a
) {
    set_fill(context, r, g, b, a);

    CGMutablePathRef path = CGPathCreateMutable();

    CGFloat minX = x;
    CGFloat minY = y;
    CGFloat maxX = x + width;
    CGFloat maxY = y + height;

    CGPathMoveToPoint(path, NULL, minX + top_left, minY);
    CGPathAddLineToPoint(path, NULL, maxX - top_right, minY);

    if (top_right > 0) {
        CGPathAddArc(path, NULL, maxX - top_right, minY + top_right, top_right, -M_PI_2, 0, false);
    }

    CGPathAddLineToPoint(path, NULL, maxX, maxY - bottom_right);

    if (bottom_right > 0) {
        CGPathAddArc(path, NULL, maxX - bottom_right, maxY - bottom_right, bottom_right, 0, M_PI_2, false);
    }

    CGPathAddLineToPoint(path, NULL, minX + bottom_left, maxY);

    if (bottom_left > 0) {
        CGPathAddArc(path, NULL, minX + bottom_left, maxY - bottom_left, bottom_left, M_PI_2, M_PI, false);
    }

    CGPathAddLineToPoint(path, NULL, minX, minY + top_left);

    if (top_left > 0) {
        CGPathAddArc(path, NULL, minX + top_left, minY + top_left, top_left, M_PI, M_PI + M_PI_2, false);
    }

    CGPathCloseSubpath(path);

    CGContextAddPath(context, path);
    CGContextFillPath(context);

    CGPathRelease(path);
}

void quartz_renderer_stroke_rect(
    CGContextRef context,
    CGFloat x,
    CGFloat y,
    CGFloat width,
    CGFloat height,
    CGFloat line_width,
    uint8_t r,
    uint8_t g,
    uint8_t b,
    uint8_t a
) {
    set_stroke(context, r, g, b, a);
    CGContextSetLineWidth(context, line_width);
    CGContextStrokeRect(context, CGRectMake(x, y, width, height));
}

void quartz_renderer_stroke_rounded_rect(
    CGContextRef context,
    CGFloat x,
    CGFloat y,
    CGFloat width,
    CGFloat height,
    CGFloat top_left,
    CGFloat top_right,
    CGFloat bottom_right,
    CGFloat bottom_left,
    CGFloat line_width,
    uint8_t r,
    uint8_t g,
    uint8_t b,
    uint8_t a
) {
    set_stroke(context, r, g, b, a);
    CGContextSetLineWidth(context, line_width);

    CGMutablePathRef path = CGPathCreateMutable();

    CGFloat minX = x;
    CGFloat minY = y;
    CGFloat maxX = x + width;
    CGFloat maxY = y + height;

    CGPathMoveToPoint(path, NULL, minX + top_left, minY);
    CGPathAddLineToPoint(path, NULL, maxX - top_right, minY);

    if (top_right > 0) {
        CGPathAddArc(path, NULL, maxX - top_right, minY + top_right, top_right, -M_PI_2, 0, false);
    }

    CGPathAddLineToPoint(path, NULL, maxX, maxY - bottom_right);

    if (bottom_right > 0) {
        CGPathAddArc(path, NULL, maxX - bottom_right, maxY - bottom_right, bottom_right, 0, M_PI_2, false);
    }

    CGPathAddLineToPoint(path, NULL, minX + bottom_left, maxY);

    if (bottom_left > 0) {
        CGPathAddArc(path, NULL, minX + bottom_left, maxY - bottom_left, bottom_left, M_PI_2, M_PI, false);
    }

    CGPathAddLineToPoint(path, NULL, minX, minY + top_left);

    if (top_left > 0) {
        CGPathAddArc(path, NULL, minX + top_left, minY + top_left, top_left, M_PI, M_PI + M_PI_2, false);
    }

    CGPathCloseSubpath(path);

    CGContextAddPath(context, path);
    CGContextStrokePath(context);

    CGPathRelease(path);
}

// Typeset lines of the text drawn lately, so that a line that is drawn
// again (a scroll moves the same text, a repaint of a damaged region) is
// not typeset again. A line holds the text and the font and takes its color
// from the context, so one line serves every color. The table is direct
// mapped: a line that shares a slot with another one replaces it.
#define LINE_SLOTS 1024
typedef struct {
    CTLineRef line;
    CTFontRef font;
    char *text;
    size_t len;
} LineSlot;

// One table for each thread, so that two threads that draw never share a
// line. A line with more than `LINE_MAX_LEN` bytes is not kept, which
// bounds what the tables hold for the life of the process.
#define LINE_MAX_LEN 2048
static _Thread_local LineSlot line_slots[LINE_SLOTS];

// The line for `text` in `font`, from the table when it is there. The
// caller does not own it. Null if the line cannot be made.
static CTLineRef cached_line(const char *text, size_t len, CTFontRef font) {
    if (len > LINE_MAX_LEN) return NULL;
    uint64_t h = 0xcbf29ce484222325ULL ^ (uint64_t)CFHash(font);
    for (size_t i = 0; i < len; i++) h = (h ^ (unsigned char)text[i]) * 0x100000001b3ULL;
    LineSlot *slot = &line_slots[h % LINE_SLOTS];
    if (slot->line && slot->len == len && memcmp(slot->text, text, len) == 0 && CFEqual(slot->font, font)) {
        return slot->line;
    }
    CTLineRef line = quartz_renderer_text_line(text, len, font);
    if (!line) return NULL;
    char *copy = malloc(len ? len : 1);
    if (!copy) {
        CFRelease(line);
        return NULL;
    }
    memcpy(copy, text, len);
    if (slot->line) {
        CFRelease(slot->line);
        CFRelease(slot->font);
        free(slot->text);
    }
    slot->line = line;
    slot->font = (CTFontRef)CFRetain(font);
    slot->text = copy;
    slot->len = len;
    return line;
}

// Draws one line of text with its top left at (x, y), as AppKit draws a
// string at a point in a flipped view: the baseline one ascent down.
void quartz_renderer_draw_text(
    CGContextRef context,
    const char *text,
    size_t text_len,
    CGFloat x,
    CGFloat y,
    CTFontRef font,
    uint8_t r,
    uint8_t g,
    uint8_t b,
    uint8_t a
) {
    CTLineRef line = cached_line(text, text_len, font);
    bool owned = false;
    if (!line) {
        // too long to keep, or no room: draw it and let it go
        line = quartz_renderer_text_line(text, text_len, font);
        owned = true;
    }
    if (!line) return;
    double height, baseline;
    quartz_renderer_line_metrics(line, font, &height, &baseline);

    CGContextSaveGState(context);
    set_fill(context, r, g, b, a);
    // y runs down, so glyphs are flipped back up
    CGContextSetTextMatrix(context, CGAffineTransformMakeScale(1, -1));
    CGContextSetTextPosition(context, x, y + baseline);
    CTLineDraw(line, context);
    CGContextRestoreGState(context);
    if (owned) CFRelease(line);
}

void quartz_renderer_draw_path(
    CGContextRef context,
    CGPathRef path,
    CGFloat x,
    CGFloat y,
    CGFloat scale_x,
    CGFloat scale_y,
    uint8_t fill_r,
    uint8_t fill_g,
    uint8_t fill_b,
    uint8_t fill_a,
    uint8_t stroke_r,
    uint8_t stroke_g,
    uint8_t stroke_b,
    uint8_t stroke_a,
    CGFloat stroke_width
) {
    CGContextSaveGState(context);

    CGContextTranslateCTM(context, x, y);
    CGContextScaleCTM(context, scale_x, scale_y);

    CGContextAddPath(context, path);

    if (fill_a > 0) {
        set_fill(context, fill_r, fill_g, fill_b, fill_a);
        if (stroke_a > 0 && stroke_width > 0) {
            set_stroke(context, stroke_r, stroke_g, stroke_b, stroke_a);
            CGContextSetLineWidth(context, stroke_width);
            CGContextDrawPath(context, kCGPathFillStroke);
        } else {
            CGContextFillPath(context);
        }
    } else if (stroke_a > 0 && stroke_width > 0) {
        set_stroke(context, stroke_r, stroke_g, stroke_b, stroke_a);
        CGContextSetLineWidth(context, stroke_width);
        CGContextStrokePath(context);
    }

    CGContextRestoreGState(context);
}

CGMutablePathRef quartz_renderer_create_path(void) {
    return CGPathCreateMutable();
}

void quartz_renderer_path_move_to(CGMutablePathRef path, CGFloat x, CGFloat y) {
    CGPathMoveToPoint(path, NULL, x, y);
}

void quartz_renderer_path_line_to(CGMutablePathRef path, CGFloat x, CGFloat y) {
    CGPathAddLineToPoint(path, NULL, x, y);
}

void quartz_renderer_path_curve_to(
    CGMutablePathRef path,
    CGFloat x1,
    CGFloat y1,
    CGFloat x2,
    CGFloat y2,
    CGFloat x,
    CGFloat y
) {
    CGPathAddCurveToPoint(path, NULL, x1, y1, x2, y2, x, y);
}

void quartz_renderer_path_quadratic_to(
    CGMutablePathRef path,
    CGFloat x1,
    CGFloat y1,
    CGFloat x,
    CGFloat y
) {
    CGPathAddQuadCurveToPoint(path, NULL, x1, y1, x, y);
}

void quartz_renderer_path_close(CGMutablePathRef path) {
    CGPathCloseSubpath(path);
}

void quartz_renderer_path_release(CGMutablePathRef path) {
    CGPathRelease(path);
}

void quartz_renderer_draw_image(
    CGContextRef context,
    CGImageRef image,
    CGFloat x,
    CGFloat y,
    CGFloat width,
    CGFloat height
) {
    CGRect rect = CGRectMake(x, y, width, height);
    CGContextDrawImage(context, rect, image);
}

// Shared decoded bitmaps use sRGB bytes, with rows ordered top to bottom.
// Copy into the provider: PDF contexts can retain the image after drawing.
#include "../bitmap_cache.h"
static void cached_bitmap_release(void *p) { CGImageRelease(p); }

bool quartz_renderer_draw_bitmap(CGContextRef context, const uint8_t *data,
    uint32_t width, uint32_t height, uint32_t stride, uint8_t format,
    double bx, double by, double bw, double bh, double x, double y, double w, double h,
    bool smooth, bool snap)
{
    BitmapCache *cache = bitmap_cache_get();
    bool hit = bitmap_cache_matches(cache, data, width, height, stride, format);

    CGImageRef image;
    if (hit) image = CGImageRetain(cache->resource);
    else {
    if ((uint64_t)width * height > LONG_MAX / 4) return false;
    uint64_t length = (uint64_t)width * height * 4;
    CFMutableDataRef bytes = CFDataCreateMutable(NULL, (CFIndex)length);
    if (!bytes) return false;
    CFDataSetLength(bytes, (CFIndex)length);
    uint8_t *out = CFDataGetMutableBytePtr(bytes);
    for (uint32_t row = 0; row < height; ++row) {
        const uint8_t *from = data + (size_t)row * stride;
        for (uint32_t col = 0; col < width; ++col) {
            uint8_t *p = out + ((size_t)row * width + col) * 4;
            if (format == 2) {
                p[0] = p[1] = p[2] = from[col]; p[3] = 255;
            } else {
                const uint8_t *s = from + (size_t)col * 4;
                p[0] = s[format == 0 ? 0 : 2]; p[1] = s[1];
                p[2] = s[format == 0 ? 2 : 0]; p[3] = s[3];
            }
        }
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(bytes);
    CFRelease(bytes);
    if (!provider) return false;
    image = CGImageCreate(width, height, 8, 32, (size_t)width * 4,
        srgb(), kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big,
        provider, NULL, smooth, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    if (!image) return false;
    bitmap_cache_store(cache, CGImageRetain(image), cached_bitmap_release, data, width, height, stride, format);
    if (!cache || cache->resource != image) CGImageRelease(image);
    }
    CGContextSaveGState(context);
    CGContextClipToRect(context, CGRectMake(bx, by, bw, bh));
    if (snap) {
        CGPoint device = CGContextConvertPointToDeviceSpace(context, CGPointMake(x, y));
        device.x = round(device.x); device.y = round(device.y);
        CGPoint point = CGContextConvertPointToUserSpace(context, device);
        x = point.x; y = point.y;
    }
    CGContextSetInterpolationQuality(context, smooth ? kCGInterpolationLow : kCGInterpolationNone);
    // Counteract the host's y-down transform for image scanline ordering.
    CGContextTranslateCTM(context, x, y + h);
    CGContextScaleCTM(context, 1, -1);
    CGContextDrawImage(context, CGRectMake(0, 0, w, h), image);
    CGContextRestoreGState(context);
    CGImageRelease(image);
    return true;
}

CGImageRef quartz_renderer_cgimage_retain(CGImageRef image) {
    return CGImageRetain(image);
}

void cgimage_release(CGImageRef image) {
    CGImageRelease(image);
}

CGFloat cgimage_get_width(CGImageRef image) {
    return (CGFloat)CGImageGetWidth(image);
}

CGFloat cgimage_get_height(CGImageRef image) {
    return (CGFloat)CGImageGetHeight(image);
}

// Retain the current clip's extent on an axis the scissor does not clip.
void quartz_renderer_clip_axes(CGContextRef context, CGFloat x, CGFloat y, CGFloat w, CGFloat h, bool horizontal, bool vertical) {
    CGRect bounds = CGContextGetClipBoundingBox(context);
    CGContextClipToRect(context, CGRectMake(horizontal ? x : bounds.origin.x,
        vertical ? y : bounds.origin.y, horizontal ? w : bounds.size.width,
        vertical ? h : bounds.size.height));
}
