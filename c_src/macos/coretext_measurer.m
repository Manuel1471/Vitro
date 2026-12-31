/*
 * coretext_measurer.m — macOS CoreText batched text measurer for layout sizing.
 *
 * Threading model: Thread-safe across concurrent BEAM scheduler threads; `g_ct_cache_lock`
 * (`os_unfair_lock`) guards the shared font and paragraph-style LRU caches.
 *
 * Memory ownership: Cache slots hold retained `CTFontRef` / `CTParagraphStyleRef` entries.
 * Cache lookups return a `CFRetain`ed handle that `vitro_measure_single` must `CFRelease`.
 */

#include "coretext_measurer.h"

#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <os/lock.h>
#include <math.h>
#include <stdint.h>
#include <string.h>

#define VITRO_CT_FONT_CACHE_SIZE 64
#define VITRO_CT_FONT_FAMILY_MAX 128
#define VITRO_CT_PARA_CACHE_SIZE 16

typedef struct vitro_ct_font_slot {
    bool used;
    bool is_system;
    uint8_t weight;
    uint16_t family_len;
    uint64_t family_hash;
    CGFloat size;
    uint64_t last_used;
    CTFontRef font;
    char family[VITRO_CT_FONT_FAMILY_MAX];
} vitro_ct_font_slot_t;

typedef struct vitro_ct_para_slot {
    bool used;
    CGFloat min_line_h;
    uint64_t last_used;
    CTParagraphStyleRef style;
} vitro_ct_para_slot_t;

/* Single unfair lock protecting both fixed-size LRU caches (64 fonts, 16 paragraph styles)
 * and the monotonic `g_ct_cache_clock` used for eviction ordering. */
static os_unfair_lock g_ct_cache_lock = OS_UNFAIR_LOCK_INIT;
static vitro_ct_font_slot_t g_ct_font_cache[VITRO_CT_FONT_CACHE_SIZE];
static vitro_ct_para_slot_t g_ct_para_cache[VITRO_CT_PARA_CACHE_SIZE];
static uint64_t g_ct_cache_clock = 0;

static uint64_t vitro_fnv1a_64(const char *data, size_t len) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint8_t)data[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static CGFloat vitro_ct_weight_value(uint8_t weight) {
    switch (weight) {
        case VITRO_FONT_WEIGHT_BOLD:
            return 0.4;
        case VITRO_FONT_WEIGHT_MEDIUM:
            return 0.23;
        case VITRO_FONT_WEIGHT_LIGHT:
            return -0.4;
        case VITRO_FONT_WEIGHT_SEMIBOLD:
            return 0.3;
        case VITRO_FONT_WEIGHT_REGULAR:
        default:
            return 0.0;
    }
}

static bool vitro_is_system_family(const char *family, size_t len) {
    if (family == NULL || len == 0) {
        return true;
    }
    return (len == 6 && memcmp(family, "system", 6) == 0);
}

static CTFontRef vitro_create_ct_font(
    const char *family,
    size_t family_len,
    CGFloat size,
    uint8_t weight
) {
    CTFontRef base = NULL;

    if (vitro_is_system_family(family, family_len)) {
        base = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, size, NULL);
    } else {
        CFStringRef fam_str = CFStringCreateWithBytes(
            kCFAllocatorDefault,
            (const UInt8 *)family,
            (CFIndex)family_len,
            kCFStringEncodingUTF8,
            false
        );
        if (fam_str != NULL) {
            base = CTFontCreateWithName(fam_str, size, NULL);
            CFRelease(fam_str);
        }
        if (base == NULL) {
            base = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, size, NULL);
        }
    }

    if (base == NULL || weight == VITRO_FONT_WEIGHT_REGULAR) {
        return base;
    }

    CTFontRef weighted = NULL;
    CGFloat ct_weight = vitro_ct_weight_value(weight);
    CFNumberRef weight_num = CFNumberCreate(kCFAllocatorDefault, kCFNumberCGFloatType, &ct_weight);
    if (weight_num != NULL) {
        const void *trait_keys[] = {kCTFontWeightTrait};
        const void *trait_vals[] = {weight_num};
        CFDictionaryRef traits = CFDictionaryCreate(
            kCFAllocatorDefault,
            trait_keys,
            trait_vals,
            1,
            &kCFTypeDictionaryKeyCallBacks,
            &kCFTypeDictionaryValueCallBacks
        );
        if (traits != NULL) {
            const void *attr_keys[] = {kCTFontTraitsAttribute};
            const void *attr_vals[] = {traits};
            CFDictionaryRef attrs = CFDictionaryCreate(
                kCFAllocatorDefault,
                attr_keys,
                attr_vals,
                1,
                &kCFTypeDictionaryKeyCallBacks,
                &kCFTypeDictionaryValueCallBacks
            );
            if (attrs != NULL) {
                CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes(attrs);
                if (desc != NULL) {
                    weighted = CTFontCreateCopyWithAttributes(base, size, NULL, desc);
                    CFRelease(desc);
                }
                CFRelease(attrs);
            }
            CFRelease(traits);
        }
        CFRelease(weight_num);
    }

    if (weight == VITRO_FONT_WEIGHT_BOLD || weight == VITRO_FONT_WEIGHT_SEMIBOLD) {
        CTFontRef source = (weighted != NULL) ? weighted : base;
        CTFontSymbolicTraits sym = CTFontGetSymbolicTraits(source);
        if ((sym & kCTFontTraitBold) == 0) {
            CTFontRef bold_font = CTFontCreateCopyWithSymbolicTraits(
                base,
                size,
                NULL,
                kCTFontTraitBold,
                kCTFontTraitBold
            );
            if (bold_font != NULL) {
                if (weighted != NULL) {
                    CFRelease(weighted);
                }
                weighted = bold_font;
            }
        }
    }

    if (weighted != NULL) {
        CFRelease(base);
        return weighted;
    }

    return base;
}

static CTFontRef vitro_cached_ct_font(
    const char *family,
    size_t family_len,
    CGFloat size,
    uint8_t weight
) {
    bool is_sys = vitro_is_system_family(family, family_len);
    /* Bypass the fixed-slot cache for unusually long family names rather than truncating keys. */
    if (!is_sys && family_len > VITRO_CT_FONT_FAMILY_MAX) {
        return vitro_create_ct_font(family, family_len, size, weight);
    }

    uint16_t norm_len = is_sys ? 0 : (uint16_t)family_len;
    uint64_t hash = is_sys ? 0 : vitro_fnv1a_64(family, family_len);

    os_unfair_lock_lock(&g_ct_cache_lock);
    for (size_t i = 0; i < VITRO_CT_FONT_CACHE_SIZE; i++) {
        vitro_ct_font_slot_t *slot = &g_ct_font_cache[i];
        if (slot->used &&
            slot->is_system == is_sys &&
            slot->weight == weight &&
            slot->family_len == norm_len &&
            slot->family_hash == hash &&
            slot->size == size &&
            (is_sys || norm_len == 0 || memcmp(slot->family, family, norm_len) == 0)) {
            slot->last_used = ++g_ct_cache_clock;
            CTFontRef ret = (CTFontRef)CFRetain(slot->font);
            os_unfair_lock_unlock(&g_ct_cache_lock);
            return ret;
        }
    }
    os_unfair_lock_unlock(&g_ct_cache_lock);

    /* Create the CoreText font outside g_ct_cache_lock so font-descriptor lookups never block
     * other scheduler threads; re-check the cache below in case another thread raced us. */
    CTFontRef created = vitro_create_ct_font(family, family_len, size, weight);
    if (created == NULL) {
        return NULL;
    }

    CTFontRef evicted = NULL;
    CTFontRef ret = NULL;

    os_unfair_lock_lock(&g_ct_cache_lock);
    for (size_t i = 0; i < VITRO_CT_FONT_CACHE_SIZE; i++) {
        vitro_ct_font_slot_t *slot = &g_ct_font_cache[i];
        if (slot->used &&
            slot->is_system == is_sys &&
            slot->weight == weight &&
            slot->family_len == norm_len &&
            slot->family_hash == hash &&
            slot->size == size &&
            (is_sys || norm_len == 0 || memcmp(slot->family, family, norm_len) == 0)) {
            slot->last_used = ++g_ct_cache_clock;
            ret = (CTFontRef)CFRetain(slot->font);
            os_unfair_lock_unlock(&g_ct_cache_lock);
            /* Release outside the lock so CoreFoundation teardown never stalls lock waiters. */
            CFRelease(created);
            return ret;
        }
    }

    size_t target_idx = 0;
    uint64_t min_used = UINT64_MAX;
    for (size_t i = 0; i < VITRO_CT_FONT_CACHE_SIZE; i++) {
        if (!g_ct_font_cache[i].used) {
            target_idx = i;
            break;
        }
        if (g_ct_font_cache[i].last_used < min_used) {
            min_used = g_ct_font_cache[i].last_used;
            target_idx = i;
        }
    }

    vitro_ct_font_slot_t *target = &g_ct_font_cache[target_idx];
    if (target->used) {
        evicted = target->font;
    }
    target->used = true;
    target->is_system = is_sys;
    target->weight = weight;
    target->family_len = norm_len;
    target->family_hash = hash;
    target->size = size;
    target->last_used = ++g_ct_cache_clock;
    target->font = created;
    if (!is_sys && norm_len > 0) {
        memcpy(target->family, family, norm_len);
    }
    ret = (CTFontRef)CFRetain(created);
    os_unfair_lock_unlock(&g_ct_cache_lock);

    /* Release the evicted slot's font after unlocking to minimize lock hold time. */
    if (evicted != NULL) {
        CFRelease(evicted);
    }
    return ret;
}

static CTParagraphStyleRef vitro_cached_ct_paragraph_style(CGFloat min_line_h) {
    os_unfair_lock_lock(&g_ct_cache_lock);
    for (size_t i = 0; i < VITRO_CT_PARA_CACHE_SIZE; i++) {
        vitro_ct_para_slot_t *slot = &g_ct_para_cache[i];
        if (slot->used && slot->min_line_h == min_line_h) {
            slot->last_used = ++g_ct_cache_clock;
            CTParagraphStyleRef ret = (CTParagraphStyleRef)CFRetain(slot->style);
            os_unfair_lock_unlock(&g_ct_cache_lock);
            return ret;
        }
    }
    os_unfair_lock_unlock(&g_ct_cache_lock);

    /* Construct outside the lock and re-probe after acquiring it to avoid duplicate slots. */
    CTParagraphStyleSetting para_settings[] = {
        {kCTParagraphStyleSpecifierMinimumLineHeight, sizeof(CGFloat), &min_line_h}
    };
    CTParagraphStyleRef created = CTParagraphStyleCreate(para_settings, 1);
    if (created == NULL) {
        return NULL;
    }

    CTParagraphStyleRef evicted = NULL;
    CTParagraphStyleRef ret = NULL;

    os_unfair_lock_lock(&g_ct_cache_lock);
    for (size_t i = 0; i < VITRO_CT_PARA_CACHE_SIZE; i++) {
        vitro_ct_para_slot_t *slot = &g_ct_para_cache[i];
        if (slot->used && slot->min_line_h == min_line_h) {
            slot->last_used = ++g_ct_cache_clock;
            ret = (CTParagraphStyleRef)CFRetain(slot->style);
            os_unfair_lock_unlock(&g_ct_cache_lock);
            CFRelease(created);
            return ret;
        }
    }

    size_t target_idx = 0;
    uint64_t min_used = UINT64_MAX;
    for (size_t i = 0; i < VITRO_CT_PARA_CACHE_SIZE; i++) {
        if (!g_ct_para_cache[i].used) {
            target_idx = i;
            break;
        }
        if (g_ct_para_cache[i].last_used < min_used) {
            min_used = g_ct_para_cache[i].last_used;
            target_idx = i;
        }
    }

    vitro_ct_para_slot_t *target = &g_ct_para_cache[target_idx];
    if (target->used) {
        evicted = target->style;
    }
    target->used = true;
    target->min_line_h = min_line_h;
    target->last_used = ++g_ct_cache_clock;
    target->style = created;
    ret = (CTParagraphStyleRef)CFRetain(created);
    os_unfair_lock_unlock(&g_ct_cache_lock);

    /* Release any evicted style outside g_ct_cache_lock. */
    if (evicted != NULL) {
        CFRelease(evicted);
    }
    return ret;
}

static void vitro_measure_single(const vitro_text_query_t *q, vitro_text_result_t *out) {
    double font_size = (q->font_size > 0.0 && isfinite(q->font_size)) ? q->font_size : 14.0;
    double line_height = (q->line_height > 0.0 && isfinite(q->line_height)) ? q->line_height : 1.2;

    CTFontRef font = vitro_cached_ct_font(
        q->font_family,
        q->font_family_len,
        (CGFloat)font_size,
        q->font_weight
    );
    double ascent = (font != NULL) ? (double)CTFontGetAscent(font) : (font_size * 0.8);

    if (q->text == NULL || q->text_len == 0) {
        out->width = 0.0;
        out->height = font_size * line_height;
        out->baseline = ascent;
        out->line_count = 1;
        if (font != NULL) {
            CFRelease(font);
        }
        return;
    }

    CFStringRef text_str = CFStringCreateWithBytes(
        kCFAllocatorDefault,
        (const UInt8 *)q->text,
        (CFIndex)q->text_len,
        kCFStringEncodingUTF8,
        false
    );
    if (text_str == NULL) {
        text_str = CFStringCreateWithBytes(
            kCFAllocatorDefault,
            (const UInt8 *)q->text,
            (CFIndex)q->text_len,
            kCFStringEncodingISOLatin1,
            false
        );
    }

    if (text_str == NULL || CFStringGetLength(text_str) == 0) {
        out->width = 0.0;
        out->height = font_size * line_height;
        out->baseline = ascent;
        out->line_count = 1;
        if (text_str != NULL) {
            CFRelease(text_str);
        }
        if (font != NULL) {
            CFRelease(font);
        }
        return;
    }

    CGFloat min_line_h = (CGFloat)(font_size * line_height);
    CTParagraphStyleRef para_style = vitro_cached_ct_paragraph_style(min_line_h);

    CFMutableDictionaryRef attrs = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        2,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );
    if (attrs != NULL) {
        if (font != NULL) {
            CFDictionarySetValue(attrs, kCTFontAttributeName, font);
        }
        if (para_style != NULL) {
            CFDictionarySetValue(attrs, kCTParagraphStyleAttributeName, para_style);
        }
    }

    CFAttributedStringRef attr_str = CFAttributedStringCreate(kCFAllocatorDefault, text_str, attrs);
    CTFramesetterRef framesetter = (attr_str != NULL)
        ? CTFramesetterCreateWithAttributedString(attr_str)
        : NULL;

    if (framesetter == NULL) {
        out->width = 0.0;
        out->height = font_size * line_height;
        out->baseline = ascent;
        out->line_count = 1;
    } else {
        bool unconstrained = (q->max_width < 0.0 || !isfinite(q->max_width));
        CGFloat max_w = unconstrained ? CGFLOAT_MAX : (CGFloat)q->max_width;
        if (!unconstrained && max_w <= 0.0) {
            max_w = 1.0;
        }

        CFRange fit_range = CFRangeMake(0, 0);
        CGSize suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRangeMake(0, 0),
            NULL,
            CGSizeMake(max_w, CGFLOAT_MAX),
            &fit_range
        );

        CGFloat path_w = unconstrained ? (ceil(suggested.width) + 6.0) : max_w;
        if (path_w < 1.0) {
            path_w = 1.0;
        }

        CGPathRef path = CGPathCreateWithRect(CGRectMake(0.0, 0.0, path_w, 1000000.0), NULL);
        CTFrameRef frame = (path != NULL)
            ? CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, NULL)
            : NULL;

        CFIndex line_count = 1;
        if (frame != NULL) {
            CFArrayRef lines = CTFrameGetLines(frame);
            if (lines != NULL) {
                CFIndex count = CFArrayGetCount(lines);
                if (count > 0) {
                    line_count = count;
                }
            }
        }

        /* Pad measured dimensions slightly (+6w, +2h) to match AppKit NSTextField glyph overhang
         * and prevent single-line labels from wrapping unexpectedly when placed at exact layout width. */
        double raw_w = (double)suggested.width;
        double measured_w = ceil(raw_w) + 6.0;
        if (!unconstrained && raw_w <= (double)max_w && measured_w > (double)max_w) {
            measured_w = (double)max_w;
        }
        double measured_h = ceil((double)suggested.height) + 2.0;
        if (measured_h <= 2.0) {
            measured_h = ceil((double)line_count * font_size * line_height) + 2.0;
        }

        out->width = measured_w;
        out->height = measured_h;
        out->baseline = ascent;
        out->line_count = (uint32_t)line_count;

        if (frame != NULL) {
            CFRelease(frame);
        }
        if (path != NULL) {
            CFRelease(path);
        }
    }

    if (framesetter != NULL) {
        CFRelease(framesetter);
    }
    if (attr_str != NULL) {
        CFRelease(attr_str);
    }
    if (attrs != NULL) {
        CFRelease(attrs);
    }
    if (para_style != NULL) {
        CFRelease(para_style);
    }
    CFRelease(text_str);
    if (font != NULL) {
        CFRelease(font);
    }
}

int vitro_measure_text_batch(
    const vitro_text_query_t *queries,
    size_t count,
    vitro_text_result_t *out_results
) {
    if (count == 0) {
        return 0;
    }
    if (queries == NULL || out_results == NULL) {
        return -1;
    }

    for (size_t i = 0; i < count; i++) {
        vitro_measure_single(&queries[i], &out_results[i]);
    }

    return 0;
}
