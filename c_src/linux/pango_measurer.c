#include "../vitro_driver.h"

#include <cairo.h>
#include <math.h>
#include <pango/pangocairo.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

static PangoWeight vitro_pango_weight(uint8_t weight) {
    switch (weight) {
        case VITRO_FONT_WEIGHT_BOLD:
            return PANGO_WEIGHT_BOLD;
        case VITRO_FONT_WEIGHT_MEDIUM:
            return PANGO_WEIGHT_MEDIUM;
        case VITRO_FONT_WEIGHT_LIGHT:
            return PANGO_WEIGHT_LIGHT;
        case VITRO_FONT_WEIGHT_SEMIBOLD:
            return PANGO_WEIGHT_SEMIBOLD;
        case VITRO_FONT_WEIGHT_REGULAR:
        default:
            return PANGO_WEIGHT_NORMAL;
    }
}

static bool vitro_is_system_family(const char *family, size_t len) {
    if (family == NULL || len == 0) {
        return true;
    }
    return (len == 6 && memcmp(family, "system", 6) == 0);
}

static void vitro_measure_single(
    PangoContext *ctx,
    const vitro_text_query_t *q,
    vitro_text_result_t *out
) {
    double font_size = (q->font_size > 0.0 && isfinite(q->font_size)) ? q->font_size : 14.0;
    double line_height = (q->line_height > 0.0 && isfinite(q->line_height)) ? q->line_height : 1.2;

    PangoFontDescription *desc = pango_font_description_new();
    if (vitro_is_system_family(q->font_family, q->font_family_len)) {
        pango_font_description_set_family(desc, "Sans");
    } else {
        char stack_fam[128];
        char *fam_buf = stack_fam;
        if (q->font_family_len >= sizeof(stack_fam)) {
            fam_buf = (char *)malloc(q->font_family_len + 1);
        }
        if (fam_buf != NULL) {
            memcpy(fam_buf, q->font_family, q->font_family_len);
            fam_buf[q->font_family_len] = '\0';
            pango_font_description_set_family(desc, fam_buf);
            if (fam_buf != stack_fam) {
                free(fam_buf);
            }
        } else {
            pango_font_description_set_family(desc, "Sans");
        }
    }

    pango_font_description_set_absolute_size(desc, font_size * PANGO_SCALE);
    pango_font_description_set_weight(desc, vitro_pango_weight(q->font_weight));

    double default_ascent = font_size * 0.8;
    PangoFontMetrics *metrics = pango_context_get_metrics(ctx, desc, NULL);
    if (metrics != NULL) {
        double ascent = (double)pango_font_metrics_get_ascent(metrics) / (double)PANGO_SCALE;
        if (ascent > 0.0) {
            default_ascent = ascent;
        }
        pango_font_metrics_unref(metrics);
    }

    if (q->text == NULL || q->text_len == 0) {
        out->width = 0.0;
        out->height = font_size * line_height;
        out->baseline = default_ascent;
        out->line_count = 1;
        pango_font_description_free(desc);
        return;
    }

    PangoLayout *layout = pango_layout_new(ctx);
    pango_layout_set_font_description(layout, desc);
    pango_layout_set_text(layout, q->text, (int)q->text_len);

    if (q->max_width >= 0.0 && isfinite(q->max_width)) {
        double max_w = (q->max_width > 0.0) ? q->max_width : 1.0;
        pango_layout_set_width(layout, (int)llround(max_w * (double)PANGO_SCALE));
        pango_layout_set_wrap(layout, PANGO_WRAP_WORD_CHAR);
    } else {
        pango_layout_set_width(layout, -1);
    }

#if PANGO_VERSION_CHECK(1, 44, 0)
    pango_layout_set_line_spacing(layout, (float)(line_height / 1.2));
#endif

    PangoRectangle logical;
    pango_layout_get_extents(layout, NULL, &logical);

    int raw_lines = pango_layout_get_line_count(layout);
    uint32_t line_count = (raw_lines > 0) ? (uint32_t)raw_lines : 1U;

    double measured_w = (double)logical.width / (double)PANGO_SCALE;
    double measured_h = (double)logical.height / (double)PANGO_SCALE;
    double min_h = (double)line_count * font_size * line_height;
    if (measured_h < min_h) {
        measured_h = min_h;
    }

    double baseline = (double)pango_layout_get_baseline(layout) / (double)PANGO_SCALE;
    if (baseline <= 0.0) {
        baseline = default_ascent;
    }

    out->width = (measured_w >= 0.0) ? measured_w : 0.0;
    out->height = measured_h;
    out->baseline = baseline;
    out->line_count = line_count;

    g_object_unref(layout);
    pango_font_description_free(desc);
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

    PangoFontMap *font_map = pango_cairo_font_map_get_default();
    if (font_map == NULL) {
        return -1;
    }

    PangoContext *ctx = pango_font_map_create_context(font_map);
    if (ctx == NULL) {
        return -1;
    }

    for (size_t i = 0; i < count; i++) {
        vitro_measure_single(ctx, &queries[i], &out_results[i]);
    }

    g_object_unref(ctx);
    return 0;
}
