#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include "../vitro_driver.h"

#include <math.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

static int vitro_gdi_weight(uint8_t weight) {
    switch (weight) {
        case VITRO_FONT_WEIGHT_BOLD:
            return FW_BOLD;
        case VITRO_FONT_WEIGHT_MEDIUM:
            return FW_MEDIUM;
        case VITRO_FONT_WEIGHT_LIGHT:
            return FW_LIGHT;
        case VITRO_FONT_WEIGHT_SEMIBOLD:
            return FW_SEMIBOLD;
        case VITRO_FONT_WEIGHT_REGULAR:
        default:
            return FW_NORMAL;
    }
}

static bool vitro_is_system_family(const char *family, size_t len) {
    if (family == NULL || len == 0) {
        return true;
    }
    return (len == 6 && memcmp(family, "system", 6) == 0);
}

static wchar_t *vitro_utf8_to_wide(const char *src, size_t len, int *out_len) {
    if (src == NULL || len == 0) {
        wchar_t *empty = (wchar_t *)calloc(1, sizeof(wchar_t));
        if (out_len != NULL) {
            *out_len = 0;
        }
        return empty;
    }

    int needed = MultiByteToWideChar(CP_UTF8, 0, src, (int)len, NULL, 0);
    if (needed <= 0) {
        wchar_t *empty = (wchar_t *)calloc(1, sizeof(wchar_t));
        if (out_len != NULL) {
            *out_len = 0;
        }
        return empty;
    }

    wchar_t *wide = (wchar_t *)malloc((size_t)(needed + 1) * sizeof(wchar_t));
    if (wide == NULL) {
        return NULL;
    }
    MultiByteToWideChar(CP_UTF8, 0, src, (int)len, wide, needed);
    wide[needed] = L'\0';
    if (out_len != NULL) {
        *out_len = needed;
    }
    return wide;
}

static void vitro_measure_single(
    HDC hdc,
    const vitro_text_query_t *q,
    vitro_text_result_t *out
) {
    double font_size = (q->font_size > 0.0 && isfinite(q->font_size)) ? q->font_size : 14.0;
    double line_height = (q->line_height > 0.0 && isfinite(q->line_height)) ? q->line_height : 1.2;

    wchar_t face_buf[LF_FACESIZE];
    if (vitro_is_system_family(q->font_family, q->font_family_len)) {
        wcsncpy(face_buf, L"Segoe UI", LF_FACESIZE - 1);
        face_buf[LF_FACESIZE - 1] = L'\0';
    } else {
        int flen = 0;
        wchar_t *wfam = vitro_utf8_to_wide(q->font_family, q->font_family_len, &flen);
        if (wfam != NULL && flen > 0) {
            wcsncpy(face_buf, wfam, LF_FACESIZE - 1);
            face_buf[LF_FACESIZE - 1] = L'\0';
        } else {
            wcsncpy(face_buf, L"Segoe UI", LF_FACESIZE - 1);
            face_buf[LF_FACESIZE - 1] = L'\0';
        }
        free(wfam);
    }

    int px_height = -(int)llround(font_size);
    if (px_height == 0) {
        px_height = -14;
    }

    HFONT font = CreateFontW(
        px_height,
        0,
        0,
        0,
        vitro_gdi_weight(q->font_weight),
        FALSE,
        FALSE,
        FALSE,
        DEFAULT_CHARSET,
        OUT_TT_PRECIS,
        CLIP_DEFAULT_PRECIS,
        CLEARTYPE_QUALITY,
        DEFAULT_PITCH | FF_DONTCARE,
        face_buf
    );

    HFONT old_font = (font != NULL) ? (HFONT)SelectObject(hdc, font) : NULL;

    TEXTMETRICW tm;
    memset(&tm, 0, sizeof(tm));
    double ascent = font_size * 0.8;
    double single_line_h = font_size * line_height;
    if (GetTextMetricsW(hdc, &tm)) {
        if (tm.tmAscent > 0) {
            ascent = (double)tm.tmAscent;
        }
        if (tm.tmHeight > 0) {
            single_line_h = (double)tm.tmHeight;
        }
    }

    if (q->text == NULL || q->text_len == 0) {
        out->width = 0.0;
        out->height = font_size * line_height;
        out->baseline = ascent;
        out->line_count = 1;
        if (old_font != NULL) SelectObject(hdc, old_font);
        if (font != NULL) DeleteObject(font);
        return;
    }

    int wlen = 0;
    wchar_t *wtext = vitro_utf8_to_wide(q->text, q->text_len, &wlen);
    if (wtext == NULL || wlen == 0) {
        free(wtext);
        out->width = 0.0;
        out->height = font_size * line_height;
        out->baseline = ascent;
        out->line_count = 1;
        if (old_font != NULL) SelectObject(hdc, old_font);
        if (font != NULL) DeleteObject(font);
        return;
    }

    bool unconstrained = (q->max_width < 0.0 || !isfinite(q->max_width));
    RECT rc;
    rc.left = 0;
    rc.top = 0;
    rc.right = unconstrained ? 0 : (LONG)ceil((q->max_width > 0.0) ? q->max_width : 1.0);
    rc.bottom = 0;

    UINT flags = DT_CALCRECT | DT_NOPREFIX;
    if (!unconstrained) {
        flags |= DT_WORDBREAK | DT_EDITCONTROL;
    }

    int measured_px_h = DrawTextW(hdc, wtext, wlen, &rc, flags);
    double measured_w = (rc.right > rc.left) ? (double)(rc.right - rc.left) : 0.0;
    double raw_h = (measured_px_h > 0) ? (double)measured_px_h : single_line_h;

    uint32_t line_count = 1;
    if (single_line_h > 0.0) {
        double ratio = raw_h / single_line_h;
        long rounded = lround(ratio);
        if (rounded > 1) {
            line_count = (uint32_t)rounded;
        }
    }

    double min_h = (double)line_count * font_size * line_height;
    double final_h = (raw_h > min_h) ? raw_h : min_h;

    out->width = measured_w;
    out->height = final_h;
    out->baseline = ascent;
    out->line_count = line_count;

    free(wtext);
    if (old_font != NULL) SelectObject(hdc, old_font);
    if (font != NULL) DeleteObject(font);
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

    HDC screen_dc = GetDC(NULL);
    HDC mem_dc = CreateCompatibleDC(screen_dc);
    if (mem_dc == NULL) {
        if (screen_dc != NULL) ReleaseDC(NULL, screen_dc);
        return -1;
    }

    for (size_t i = 0; i < count; i++) {
        vitro_measure_single(mem_dc, &queries[i], &out_results[i]);
    }

    DeleteDC(mem_dc);
    if (screen_dc != NULL) {
        ReleaseDC(NULL, screen_dc);
    }
    return 0;
}
