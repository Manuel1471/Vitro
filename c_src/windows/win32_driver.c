#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include "win32_driver.h"
#include "../vitro_driver.h"
#include "../vitro_protocol.h"

#include <commctrl.h>
#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>
#include <windowsx.h>

#ifndef WM_DPICHANGED
#define WM_DPICHANGED 0x02E0
#endif

#ifndef WM_MOUSEHWHEEL
#define WM_MOUSEHWHEEL 0x020E
#endif

#ifndef EM_SETCUEBANNER
#define EM_SETCUEBANNER 0x1501
#endif

#ifndef VITRO_DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
#define VITRO_DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 ((HANDLE)(intptr_t)-4)
#endif

typedef enum vitro_image_fit {
    VITRO_IMAGE_FIT_CONTAIN = 0,
    VITRO_IMAGE_FIT_COVER = 1,
    VITRO_IMAGE_FIT_FILL = 2,
    VITRO_IMAGE_FIT_NONE = 3
} vitro_image_fit_t;

typedef struct vitro_win32_node vitro_win32_node_t;

struct vitro_win32_node {
    uint32_t node_id;
    vitro_primitive_t primitive;
    HWND hwnd;
    HWND parent_hwnd;
    WNDPROC orig_edit_proc;

    bool visible;
    bool has_shown;
    bool suppress_resize;
    bool suppress_change;
    bool suppress_scroll;

    /* Logical frame (DIPs) */
    float frame_x;
    float frame_y;
    float frame_w;
    float frame_h;

    /* Colors, gradients & borders */
    bool has_bg_color;
    vitro_rgba_t bg_color;
    bool has_bg_gradient;
    double gradient_angle;
    vitro_rgba_t gradient_stops[8];
    size_t gradient_stop_count;
    bool has_vibrancy;
    bool is_dark_vibrancy;
    bool has_border_color;
    vitro_rgba_t border_color;
    double border_width;
    double border_radius;
    bool has_focus_ring_color;
    vitro_rgba_t focus_ring_color;
    bool is_focused;
    bool has_text_color;
    vitro_rgba_t text_color;
    double animate_ms;

    /* Font */
    wchar_t *font_family;
    double font_size;
    uint8_t font_weight;
    bool tabular_nums;
    bool has_letter_spacing;
    double letter_spacing;
    HFONT hfont;

    /* Text / TextInput */
    wchar_t *text_content;
    int text_align; /* DT_LEFT / DT_CENTER / DT_RIGHT */
    bool text_ellipsis;
    int max_lines;
    bool is_secure;
    bool is_disabled;
    bool is_multiline;
    int max_length;
    wchar_t *placeholder_text;
    wchar_t *a11y_label;
    bool has_explicit_title;
    HICON hicon;

    /* Image / Symbol */
    HBITMAP hbitmap;
    int bmp_w;
    int bmp_h;
    vitro_image_fit_t fit_mode;
    wchar_t *symbol_glyph;
    wchar_t *symbol_fallback_glyph;
    bool has_symbol_color;
    vitro_rgba_t symbol_color;

    /* ScrollView */
    double content_width;
    double content_height;
    double scroll_x;
    double scroll_y;
    bool allow_horizontal;
    bool allow_vertical;
    bool show_scrollbars;

    /* Canvas */
    uint8_t *commands_data;
    size_t commands_len;
    bool antialias;

    vitro_win32_driver_t *driver;
    vitro_win32_node_t *next;
};

struct vitro_win32_driver {
    HINSTANCE hinstance;
    vitro_event_cb callback;
    void *userdata;
    vitro_win32_node_t *nodes_head;
    bool classes_registered;
};

typedef BOOL(WINAPI *pfn_SetProcessDpiAwarenessContext)(HANDLE);
typedef UINT(WINAPI *pfn_GetDpiForWindow)(HWND);

void vitro_win32_enable_dpi_awareness(void) {
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32 != NULL) {
        pfn_SetProcessDpiAwarenessContext set_ctx =
            (pfn_SetProcessDpiAwarenessContext)(void *)GetProcAddress(
                user32, "SetProcessDpiAwarenessContext"
            );
        if (set_ctx != NULL) {
            if (set_ctx(VITRO_DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)) {
                return;
            }
        }
    }
    SetProcessDPIAware();
}

static UINT get_hwnd_dpi(HWND hwnd) {
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32 != NULL && hwnd != NULL) {
        pfn_GetDpiForWindow get_dpi =
            (pfn_GetDpiForWindow)(void *)GetProcAddress(user32, "GetDpiForWindow");
        if (get_dpi != NULL) {
            UINT dpi = get_dpi(hwnd);
            if (dpi > 0) {
                return dpi;
            }
        }
    }
    HDC hdc = GetDC(hwnd);
    UINT dpi = 96;
    if (hdc != NULL) {
        int px = GetDeviceCaps(hdc, LOGPIXELSX);
        if (px > 0) {
            dpi = (UINT)px;
        }
        ReleaseDC(hwnd, hdc);
    }
    return dpi;
}

static int dip_to_px(float dip, UINT dpi) {
    if (!isfinite(dip)) {
        return 0;
    }
    return (int)lroundf(dip * ((float)dpi / 96.0f));
}

static float px_to_dip(int px, UINT dpi) {
    if (dpi == 0) {
        return (float)px;
    }
    return ((float)px * 96.0f) / (float)dpi;
}

/* --- Helpers --- */

static void emit_event(vitro_win32_driver_t *driver, const vitro_event_t *ev) {
    if (driver != NULL && driver->callback != NULL && ev != NULL) {
        driver->callback(ev, driver->userdata);
    }
}

static bool key_equals(const vitro_prop_t *prop, const char *lit) {
    size_t len = strlen(lit);
    return (prop->key_len == len && prop->key != NULL && memcmp(prop->key, lit, len) == 0);
}

static char *dup_utf8_from_val(const vitro_val_t *val) {
    const char *src = NULL;
    size_t len = 0;

    if (val->type == VITRO_VAL_BINARY) {
        src = (const char *)val->as.binary_val.data;
        len = val->as.binary_val.len;
    } else if (val->type == VITRO_VAL_ATOM) {
        src = val->as.atom_val.data;
        len = val->as.atom_val.len;
    } else {
        return NULL;
    }

    char *out = (char *)malloc(len + 1);
    if (out == NULL) {
        return NULL;
    }
    if (len > 0 && src != NULL) {
        memcpy(out, src, len);
    }
    out[len] = '\0';
    return out;
}

static wchar_t *utf8_to_wide(const char *src, size_t len) {
    if (src == NULL || len == 0) {
        return (wchar_t *)calloc(1, sizeof(wchar_t));
    }
    int needed = MultiByteToWideChar(CP_UTF8, 0, src, (int)len, NULL, 0);
    if (needed <= 0) {
        return (wchar_t *)calloc(1, sizeof(wchar_t));
    }
    wchar_t *w = (wchar_t *)malloc((size_t)(needed + 1) * sizeof(wchar_t));
    if (w == NULL) {
        return NULL;
    }
    MultiByteToWideChar(CP_UTF8, 0, src, (int)len, w, needed);
    w[needed] = L'\0';
    return w;
}

static wchar_t *dup_wide_from_val(const vitro_val_t *val) {
    char *utf8 = dup_utf8_from_val(val);
    if (utf8 == NULL) {
        return NULL;
    }
    wchar_t *w = utf8_to_wide(utf8, strlen(utf8));
    free(utf8);
    return w;
}

static bool bool_from_val(const vitro_val_t *val, bool default_val) {
    if (val->type == VITRO_VAL_BOOL) {
        return val->as.bool_val;
    }
    return default_val;
}

static double number_from_val(const vitro_val_t *val, double default_val) {
    if (val->type == VITRO_VAL_FLOAT64) {
        return isfinite(val->as.float64_val) ? val->as.float64_val : default_val;
    }
    if (val->type == VITRO_VAL_INT64) {
        return (double)val->as.int64_val;
    }
    return default_val;
}

static uint8_t parse_font_weight(const vitro_val_t *val) {
    if (val->type == VITRO_VAL_ATOM || val->type == VITRO_VAL_BINARY) {
        char *s = dup_utf8_from_val(val);
        uint8_t w = VITRO_FONT_WEIGHT_REGULAR;
        if (s != NULL) {
            if (strcmp(s, "bold") == 0) w = VITRO_FONT_WEIGHT_BOLD;
            else if (strcmp(s, "semibold") == 0) w = VITRO_FONT_WEIGHT_SEMIBOLD;
            else if (strcmp(s, "medium") == 0) w = VITRO_FONT_WEIGHT_MEDIUM;
            else if (strcmp(s, "light") == 0) w = VITRO_FONT_WEIGHT_LIGHT;
            free(s);
        }
        return w;
    }
    if (val->type == VITRO_VAL_INT64) {
        int64_t w = val->as.int64_val;
        if (w >= 700) return VITRO_FONT_WEIGHT_BOLD;
        if (w >= 600) return VITRO_FONT_WEIGHT_SEMIBOLD;
        if (w >= 500) return VITRO_FONT_WEIGHT_MEDIUM;
        if (w <= 300) return VITRO_FONT_WEIGHT_LIGHT;
    }
    return VITRO_FONT_WEIGHT_REGULAR;
}

static int gdi_weight(uint8_t w) {
    switch (w) {
        case VITRO_FONT_WEIGHT_BOLD:
            return FW_BOLD;
        case VITRO_FONT_WEIGHT_SEMIBOLD:
            return FW_SEMIBOLD;
        case VITRO_FONT_WEIGHT_MEDIUM:
            return FW_MEDIUM;
        case VITRO_FONT_WEIGHT_LIGHT:
            return FW_LIGHT;
        case VITRO_FONT_WEIGHT_REGULAR:
        default:
            return FW_NORMAL;
    }
}

static uint8_t current_modifiers(void) {
    uint8_t mods = 0;
    if (GetKeyState(VK_SHIFT) & 0x8000) mods |= VITRO_MOD_SHIFT;
    if (GetKeyState(VK_CONTROL) & 0x8000) mods |= VITRO_MOD_CTRL;
    if (GetKeyState(VK_MENU) & 0x8000) mods |= VITRO_MOD_ALT;
    if ((GetKeyState(VK_LWIN) & 0x8000) || (GetKeyState(VK_RWIN) & 0x8000)) {
        mods |= VITRO_MOD_SUPER;
    }
    return mods;
}

static COLORREF colorref_from_rgba(vitro_rgba_t c) {
    return RGB(c.r, c.g, c.b);
}

static uint32_t read_u32_be(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static float read_f32_be(const uint8_t *p) {
    uint32_t bits = read_u32_be(p);
    float val = 0.0f;
    memcpy(&val, &bits, sizeof(val));
    return val;
}

static bool parse_hex_rgba(const char *str, size_t len, vitro_rgba_t *out) {
    if (str == NULL || out == NULL) {
        return false;
    }
    while (len > 0 && (*str == ' ' || *str == '\t' || *str == '\n' || *str == '\r')) {
        str++;
        len--;
    }
    while (len > 0 &&
           (str[len - 1] == ' ' || str[len - 1] == '\t' || str[len - 1] == '\n' ||
            str[len - 1] == '\r')) {
        len--;
    }
    if (len == 0 || str[0] != '#') {
        return false;
    }
    str++;
    len--;
    if (len != 6 && len != 8) {
        return false;
    }
    uint32_t val = 0;
    for (size_t i = 0; i < len; i++) {
        char c = str[i];
        uint32_t nib = 0;
        if (c >= '0' && c <= '9') nib = (uint32_t)(c - '0');
        else if (c >= 'a' && c <= 'f') nib = (uint32_t)(c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') nib = (uint32_t)(c - 'A' + 10);
        else return false;
        val = (val << 4) | nib;
    }
    if (len == 8) {
        out->r = (uint8_t)((val >> 24) & 0xFFU);
        out->g = (uint8_t)((val >> 16) & 0xFFU);
        out->b = (uint8_t)((val >> 8) & 0xFFU);
        out->a = (uint8_t)(val & 0xFFU);
    } else {
        out->r = (uint8_t)((val >> 16) & 0xFFU);
        out->g = (uint8_t)((val >> 8) & 0xFFU);
        out->b = (uint8_t)(val & 0xFFU);
        out->a = 255U;
    }
    return true;
}

static bool parse_linear_gradient(
    const char *spec,
    double *out_angle,
    vitro_rgba_t *out_stops,
    size_t max_stops,
    size_t *out_count
) {
    if (spec == NULL || strncmp(spec, "linear:", 7) != 0) {
        return false;
    }
    const char *rest = spec + 7;
    const char *colon = strchr(rest, ':');
    if (colon == NULL || colon == rest) {
        return false;
    }
    char angle_buf[64];
    size_t angle_len = (size_t)(colon - rest);
    if (angle_len >= sizeof(angle_buf)) {
        return false;
    }
    memcpy(angle_buf, rest, angle_len);
    angle_buf[angle_len] = '\0';

    char *end_ptr = NULL;
    double angle = strtod(angle_buf, &end_ptr);
    if (end_ptr == angle_buf || !isfinite(angle)) {
        return false;
    }
    while (*end_ptr == ' ' || *end_ptr == '\t') {
        end_ptr++;
    }
    if (*end_ptr != '\0') {
        return false;
    }

    const char *p = colon + 1;
    size_t count = 0;
    while (*p != '\0' && count < max_stops) {
        const char *comma = strchr(p, ',');
        size_t seg_len = (comma != NULL) ? (size_t)(comma - p) : strlen(p);
        if (!parse_hex_rgba(p, seg_len, &out_stops[count])) {
            return false;
        }
        count++;
        if (comma == NULL) {
            break;
        }
        p = comma + 1;
    }
    if (count < 2) {
        return false;
    }

    *out_angle = angle;
    *out_count = count;
    return true;
}

static wchar_t *dup_wide_literal(const wchar_t *s) {
    if (s == NULL) {
        return NULL;
    }
    size_t len = wcslen(s);
    wchar_t *out = (wchar_t *)malloc((len + 1) * sizeof(wchar_t));
    if (out != NULL) {
        memcpy(out, s, (len + 1) * sizeof(wchar_t));
    }
    return out;
}

static void resolve_sf_symbol_glyph(
    const char *symbol,
    wchar_t **out_fluent_glyph,
    wchar_t **out_unicode_fallback
) {
    free(*out_fluent_glyph);
    free(*out_unicode_fallback);
    *out_fluent_glyph = NULL;
    *out_unicode_fallback = NULL;
    if (symbol == NULL || symbol[0] == '\0') {
        return;
    }

    static const struct {
        const char *sf;
        const wchar_t *fluent;
        const wchar_t *unicode;
    } k_map[] = {
        {"magnifyingglass", L"\xE721", L"\x2315"},
        {"plus.circle.fill", L"\xE710", L"+"},
        {"plus.circle", L"\xE710", L"+"},
        {"plus", L"\xE710", L"+"},
        {"cpu", L"\xE950", L"\x25A3"},
        {"checkmark.circle.fill", L"\xE73E", L"\x2713"},
        {"checkmark.circle", L"\xE73E", L"\x2713"},
        {"checkmark", L"\xE73E", L"\x2713"},
        {"trash", L"\xE74D", L"\x2715"},
        {"trash.fill", L"\xE74D", L"\x2715"},
        {"gearshape", L"\xE713", L"\x2699"},
        {"gearshape.fill", L"\xE713", L"\x2699"},
        {"waveform.path.ecg", L"\xE9D9", L"\x223F"},
        {"tablecells", L"\xE80A", L"\x25A6"},
        {"slider.horizontal.3", L"\xE71C", L"\x2261"},
        {"bolt.shield.fill", L"\xE945", L"\x26A1"},
        {"ladybug", L"\xEBE8", L"\x25C8"},
        {"ladybug.fill", L"\xEBE8", L"\x25C8"},
        {"xmark", L"\xE711", L"\x2715"},
        {"xmark.circle.fill", L"\xE711", L"\x2715"},
        {"chevron.right", L"\xE76C", L"\x203A"},
        {"chevron.left", L"\xE76B", L"\x2039"},
        {"chevron.down", L"\xE70D", L"\x25BE"},
        {"chevron.up", L"\xE70E", L"\x25B4"},
        {"arrow.clockwise", L"\xE72C", L"\x21BB"},
        {"folder", L"\xE8B7", L"\x25A1"},
        {"folder.fill", L"\xE8B7", L"\x25A1"},
        {"doc.text", L"\xE8A5", L"\x2263"},
        {"info.circle", L"\xE946", L"i"},
        {"exclamationmark.triangle.fill", L"\xE7BA", L"!"},
    };

    for (size_t i = 0; i < sizeof(k_map) / sizeof(k_map[0]); i++) {
        if (strcmp(symbol, k_map[i].sf) == 0) {
            *out_fluent_glyph = dup_wide_literal(k_map[i].fluent);
            *out_unicode_fallback = dup_wide_literal(k_map[i].unicode);
            return;
        }
    }
    *out_fluent_glyph = utf8_to_wide(symbol, strlen(symbol));
    *out_unicode_fallback = utf8_to_wide(symbol, strlen(symbol));
}

static int CALLBACK enum_font_exists_cb(
    const LOGFONTW *lf,
    const TEXTMETRICW *tm,
    DWORD type,
    LPARAM lparam
) {
    (void)lf;
    (void)tm;
    (void)type;
    bool *found = (bool *)lparam;
    *found = true;
    return 0;
}

static const wchar_t *pick_win32_symbol_font(HDC hdc, bool *is_icon_font) {
    static const wchar_t *candidates[] = {
        L"Segoe Fluent Icons",
        L"Segoe MDL2 Assets"
    };
    for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
        LOGFONTW lf;
        memset(&lf, 0, sizeof(lf));
        lf.lfCharSet = DEFAULT_CHARSET;
        size_t flen = wcslen(candidates[i]);
        if (flen >= LF_FACESIZE) {
            flen = LF_FACESIZE - 1;
        }
        memcpy(lf.lfFaceName, candidates[i], flen * sizeof(wchar_t));
        lf.lfFaceName[flen] = L'\0';
        bool found = false;
        EnumFontFamiliesExW(hdc, &lf, enum_font_exists_cb, (LPARAM)&found, 0);
        if (found) {
            *is_icon_font = true;
            return candidates[i];
        }
    }
    *is_icon_font = false;
    return L"Segoe UI Symbol";
}

static wchar_t *normalize_lf_to_crlf(const wchar_t *src) {
    if (src == NULL) {
        return dup_wide_literal(L"");
    }
    size_t len = wcslen(src);
    size_t extra = 0;
    for (size_t i = 0; i < len; i++) {
        if (src[i] == L'\n' && (i == 0 || src[i - 1] != L'\r')) {
            extra++;
        }
    }
    wchar_t *out = (wchar_t *)malloc((len + extra + 1) * sizeof(wchar_t));
    if (out == NULL) {
        return NULL;
    }
    size_t j = 0;
    for (size_t i = 0; i < len; i++) {
        if (src[i] == L'\n' && (i == 0 || src[i - 1] != L'\r')) {
            out[j++] = L'\r';
        }
        out[j++] = src[i];
    }
    out[j] = L'\0';
    return out;
}

static void strip_crlf_in_place(wchar_t *buf) {
    if (buf == NULL) {
        return;
    }
    size_t r = 0;
    size_t w = 0;
    while (buf[r] != L'\0') {
        if (buf[r] == L'\r' && buf[r + 1] == L'\n') {
            r++;
            continue;
        }
        buf[w++] = buf[r++];
    }
    buf[w] = L'\0';
}

static vitro_win32_node_t *find_node(vitro_win32_driver_t *driver, uint32_t node_id) {
    for (vitro_win32_node_t *n = driver->nodes_head; n != NULL; n = n->next) {
        if (n->node_id == node_id) {
            return n;
        }
    }
    return NULL;
}

static void rebuild_node_font(vitro_win32_node_t *node) {
    if (node->hfont != NULL) {
        DeleteObject(node->hfont);
        node->hfont = NULL;
    }
    UINT dpi = get_hwnd_dpi(node->hwnd);
    int px = -dip_to_px((float)node->font_size, dpi);
    if (px == 0) {
        px = -14;
    }

    const wchar_t *face = L"Segoe UI";
    DWORD pitch_and_family = DEFAULT_PITCH | FF_DONTCARE;
    if (node->font_family != NULL && node->font_family[0] != L'\0' &&
        wcscmp(node->font_family, L"system") != 0) {
        face = node->font_family;
    } else if (node->tabular_nums) {
        face = L"Consolas";
        pitch_and_family = FIXED_PITCH | FF_MODERN;
    }

    node->hfont = CreateFontW(
        px,
        0,
        0,
        0,
        gdi_weight(node->font_weight),
        FALSE,
        FALSE,
        FALSE,
        DEFAULT_CHARSET,
        OUT_TT_PRECIS,
        CLIP_DEFAULT_PRECIS,
        CLEARTYPE_QUALITY,
        pitch_and_family,
        face
    );

    if (node->primitive == VITRO_PRIM_TEXT_INPUT && node->hwnd != NULL && node->hfont != NULL) {
        SendMessageW(node->hwnd, WM_SETFONT, (WPARAM)node->hfont, TRUE);
    }
}

/* --- Event Dispatch Helpers --- */

static void dispatch_pointer_msg(
    vitro_win32_node_t *node,
    vitro_event_type_t type,
    uint8_t button,
    LPARAM lparam
) {
    if (node == NULL || node->driver == NULL) {
        return;
    }
    UINT dpi = get_hwnd_dpi(node->hwnd);
    int px = GET_X_LPARAM(lparam);
    int py = GET_Y_LPARAM(lparam);

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.node_id = node->node_id;
    ev.as.pointer.x = px_to_dip(px, dpi);
    ev.as.pointer.y = px_to_dip(py, dpi);
    ev.as.pointer.button = button;
    ev.as.pointer.modifiers = current_modifiers();
    emit_event(node->driver, &ev);
}

static void dispatch_key_msg(
    vitro_win32_node_t *node,
    vitro_event_type_t type,
    WPARAM wparam
) {
    if (node == NULL || node->driver == NULL) {
        return;
    }

    BYTE kb_state[256];
    memset(kb_state, 0, sizeof(kb_state));
    (void)GetKeyboardState(kb_state);

    wchar_t wbuf[4];
    char utf8[16];
    int utf8_len = 0;
    int wlen = ToUnicode((UINT)wparam, 0, kb_state, wbuf, 4, 0);
    if (wlen > 0) {
        utf8_len = WideCharToMultiByte(CP_UTF8, 0, wbuf, wlen, utf8, sizeof(utf8), NULL, NULL);
        if (utf8_len < 0) {
            utf8_len = 0;
        }
    }

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.node_id = node->node_id;
    ev.as.key.key_code = (uint32_t)wparam;
    ev.as.key.modifiers = current_modifiers();
    ev.as.key.text = (utf8_len > 0) ? utf8 : "";
    ev.as.key.text_len = (uint16_t)utf8_len;
    emit_event(node->driver, &ev);
}

static void paint_linear_gradient(
    HDC hdc,
    const RECT *rc,
    double angle_deg,
    const vitro_rgba_t *stops,
    size_t count,
    vitro_rgba_t fallback_bg
) {
    int width = rc->right - rc->left;
    int height = rc->bottom - rc->top;
    if (width <= 0 || height <= 0 || stops == NULL || count < 2) {
        return;
    }

    int gw = (width > 128) ? 128 : width;
    int gh = (height > 128) ? 128 : height;
    uint32_t *pixels = (uint32_t *)malloc((size_t)gw * (size_t)gh * sizeof(uint32_t));
    if (pixels == NULL) {
        return;
    }

    double rad = angle_deg * (3.14159265358979323846 / 180.0);
    double s = sin(rad);
    double c = cos(rad);
    double m = fmax(fabs(s), fabs(c));
    if (m < 1e-6) {
        m = 1.0;
    }
    double dx = 0.5 * s / m;
    double dy = -0.5 * c / m;
    double sx = 2.0 * dx;
    double sy = 2.0 * dy;
    double denom = sx * sx + sy * sy;
    if (denom < 1e-6) {
        denom = 1.0;
    }

    for (int y = 0; y < gh; y++) {
        double v = (gh > 1) ? ((double)y / (double)(gh - 1)) : 0.5;
        double py = v - 0.5;
        for (int x = 0; x < gw; x++) {
            double u = (gw > 1) ? ((double)x / (double)(gw - 1)) : 0.5;
            double px = u - 0.5;
            double t = 0.5 + (px * sx + py * sy) / denom;
            if (t < 0.0) t = 0.0;
            if (t > 1.0) t = 1.0;

            double scaled = t * (double)(count - 1);
            size_t idx = (size_t)scaled;
            if (idx >= count - 1) {
                idx = count - 2;
            }
            double frac = scaled - (double)idx;
            vitro_rgba_t a = stops[idx];
            vitro_rgba_t b = stops[idx + 1];
            double rr = (double)a.r + ((double)b.r - (double)a.r) * frac;
            double gg = (double)a.g + ((double)b.g - (double)a.g) * frac;
            double bb = (double)a.b + ((double)b.b - (double)a.b) * frac;
            double aa = ((double)a.a + ((double)b.a - (double)a.a) * frac) / 255.0;

            uint8_t out_r = (uint8_t)lround(rr * aa + (double)fallback_bg.r * (1.0 - aa));
            uint8_t out_g = (uint8_t)lround(gg * aa + (double)fallback_bg.g * (1.0 - aa));
            uint8_t out_b = (uint8_t)lround(bb * aa + (double)fallback_bg.b * (1.0 - aa));
            pixels[(size_t)y * (size_t)gw + (size_t)x] =
                ((uint32_t)out_r << 16) | ((uint32_t)out_g << 8) | (uint32_t)out_b;
        }
    }

    BITMAPINFO bmi;
    memset(&bmi, 0, sizeof(bmi));
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = gw;
    bmi.bmiHeader.biHeight = -gh;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    SetStretchBltMode(hdc, COLORONCOLOR);
    StretchDIBits(
        hdc,
        rc->left,
        rc->top,
        width,
        height,
        0,
        0,
        gw,
        gh,
        pixels,
        &bmi,
        DIB_RGB_COLORS,
        SRCCOPY
    );
    free(pixels);
}

static void paint_background_and_border(vitro_win32_node_t *node, HDC hdc, RECT *rc) {
    UINT dpi = get_hwnd_dpi(node->hwnd);
    vitro_rgba_t effective_bg = node->has_bg_color
        ? node->bg_color
        : (node->has_vibrancy
            ? (node->is_dark_vibrancy
                ? (vitro_rgba_t){30, 32, 38, 255}
                : (vitro_rgba_t){244, 245, 248, 255})
            : (vitro_rgba_t){255, 255, 255, 255});

    if (node->has_bg_color || node->has_vibrancy || node->primitive == VITRO_PRIM_WINDOW) {
        HBRUSH brush = CreateSolidBrush(colorref_from_rgba(effective_bg));
        FillRect(hdc, rc, brush);
        DeleteObject(brush);
    }

    if (node->has_bg_gradient && node->gradient_stop_count >= 2) {
        int radius = dip_to_px((float)node->border_radius, dpi);
        HRGN clip_rgn = NULL;
        if (radius > 0) {
            clip_rgn = CreateRoundRectRgn(
                rc->left, rc->top, rc->right + 1, rc->bottom + 1, radius * 2, radius * 2
            );
            if (clip_rgn != NULL) {
                SelectClipRgn(hdc, clip_rgn);
            }
        }
        paint_linear_gradient(
            hdc,
            rc,
            node->gradient_angle,
            node->gradient_stops,
            node->gradient_stop_count,
            effective_bg
        );
        if (clip_rgn != NULL) {
            SelectClipRgn(hdc, NULL);
            DeleteObject(clip_rgn);
        }
    }

    bool draw_focus = (node->is_focused && node->has_focus_ring_color);
    if (node->border_width > 0.0 || draw_focus) {
        double eff_bw = node->border_width;
        if (draw_focus && eff_bw < 2.0) {
            eff_bw = 2.0;
        }
        int bw = dip_to_px((float)eff_bw, dpi);
        if (bw < 1) bw = 1;
        int radius = dip_to_px((float)node->border_radius, dpi);
        COLORREF bc = draw_focus
            ? colorref_from_rgba(node->focus_ring_color)
            : (node->has_border_color ? colorref_from_rgba(node->border_color) : RGB(0, 0, 0));
        HPEN pen = CreatePen(PS_SOLID, bw, bc);
        HPEN old_pen = (HPEN)SelectObject(hdc, pen);
        HBRUSH old_brush = (HBRUSH)SelectObject(hdc, GetStockObject(NULL_BRUSH));
        if (radius > 0) {
            RoundRect(hdc, rc->left, rc->top, rc->right, rc->bottom, radius * 2, radius * 2);
        } else {
            Rectangle(hdc, rc->left, rc->top, rc->right, rc->bottom);
        }
        SelectObject(hdc, old_brush);
        SelectObject(hdc, old_pen);
        DeleteObject(pen);
    }
}

static void paint_canvas(vitro_win32_node_t *node, HDC hdc, RECT *rc) {
    UINT dpi = get_hwnd_dpi(node->hwnd);
    float scale = (float)dpi / 96.0f;

    int width = rc->right - rc->left;
    int height = rc->bottom - rc->top;
    if (width <= 0 || height <= 0) {
        return;
    }

    HDC mem_dc = CreateCompatibleDC(hdc);
    HBITMAP mem_bmp = CreateCompatibleBitmap(hdc, width, height);
    HBITMAP old_bmp = (HBITMAP)SelectObject(mem_dc, mem_bmp);

    vitro_rgba_t base_bg = node->has_bg_color ? node->bg_color : (vitro_rgba_t){255, 255, 255, 255};
    HBRUSH white_bg = CreateSolidBrush(colorref_from_rgba(base_bg));
    FillRect(mem_dc, rc, white_bg);
    DeleteObject(white_bg);

    if (node->commands_data != NULL && node->commands_len > 0) {
        const uint8_t *bytes = node->commands_data;
        size_t len = node->commands_len;
        /* Compact Big-Endian 2D canvas command stream:
         * 0x01 fill_rect:         x(f32) y(f32) w(f32) h(f32) r g b a (20 bytes)
         * 0x02 fill_rounded_rect: x(f32) y(f32) w(f32) h(f32) radius(f32) r g b a (24 bytes)
         * 0x03 stroke_rect:       x(f32) y(f32) w(f32) h(f32) line_w(f32) r g b a (24 bytes)
         * 0x04 fill_circle:       cx(f32) cy(f32) radius(f32) r g b a (16 bytes)
         * 0x05 stroke_line:       x1(f32) y1(f32) x2(f32) y2(f32) line_w(f32) r g b a (24 bytes)
         * 0x06 clear:             r g b a (4 bytes)
         */
        size_t pos = 0;

        while (pos < len) {
            uint8_t cmd = bytes[pos++];
            if (cmd == 0x01 && len - pos >= 20) {
                float x = read_f32_be(bytes + pos) * scale;
                float y = read_f32_be(bytes + pos + 4) * scale;
                float w = read_f32_be(bytes + pos + 8) * scale;
                float h = read_f32_be(bytes + pos + 12) * scale;
                if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h)) {
                    float rx0 = (w < 0.0f) ? (x + w) : x;
                    float ry0 = (h < 0.0f) ? (y + h) : y;
                    float rw = fabsf(w);
                    float rh = fabsf(h);
                    RECT r = {
                        (LONG)lroundf(rx0),
                        (LONG)lroundf(ry0),
                        (LONG)lroundf(rx0 + rw),
                        (LONG)lroundf(ry0 + rh)
                    };
                    HBRUSH b = CreateSolidBrush(
                        RGB(bytes[pos + 16], bytes[pos + 17], bytes[pos + 18])
                    );
                    FillRect(mem_dc, &r, b);
                    DeleteObject(b);
                }
                pos += 20;
            } else if (cmd == 0x02 && len - pos >= 24) {
                float x = read_f32_be(bytes + pos) * scale;
                float y = read_f32_be(bytes + pos + 4) * scale;
                float w = read_f32_be(bytes + pos + 8) * scale;
                float h = read_f32_be(bytes + pos + 12) * scale;
                float radius = read_f32_be(bytes + pos + 16) * scale;
                if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) && isfinite(radius)) {
                    float rx0 = (w < 0.0f) ? (x + w) : x;
                    float ry0 = (h < 0.0f) ? (y + h) : y;
                    float rw = fabsf(w);
                    float rh = fabsf(h);
                    float max_r = fminf(rw, rh) * 0.5f;
                    float rad = fmaxf(0.0f, fminf(radius, max_r));
                    int ell = (int)lroundf(rad * 2.0f);
                    COLORREF c = RGB(bytes[pos + 20], bytes[pos + 21], bytes[pos + 22]);
                    HBRUSH br = CreateSolidBrush(c);
                    HPEN pn = CreatePen(PS_NULL, 0, c);
                    HBRUSH ob = (HBRUSH)SelectObject(mem_dc, br);
                    HPEN op = (HPEN)SelectObject(mem_dc, pn);
                    RoundRect(
                        mem_dc,
                        (int)lroundf(rx0),
                        (int)lroundf(ry0),
                        (int)lroundf(rx0 + rw),
                        (int)lroundf(ry0 + rh),
                        ell,
                        ell
                    );
                    SelectObject(mem_dc, op);
                    SelectObject(mem_dc, ob);
                    DeleteObject(pn);
                    DeleteObject(br);
                }
                pos += 24;
            } else if (cmd == 0x03 && len - pos >= 24) {
                float x = read_f32_be(bytes + pos) * scale;
                float y = read_f32_be(bytes + pos + 4) * scale;
                float w = read_f32_be(bytes + pos + 8) * scale;
                float h = read_f32_be(bytes + pos + 12) * scale;
                float lw = read_f32_be(bytes + pos + 16) * scale;
                if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) && isfinite(lw)) {
                    int ilw = (lw >= 1.0f) ? (int)lroundf(lw) : 1;
                    COLORREF c = RGB(bytes[pos + 20], bytes[pos + 21], bytes[pos + 22]);
                    if (ilw <= 1) {
                        RECT r = {
                            (LONG)lroundf(x),
                            (LONG)lroundf(y),
                            (LONG)lroundf(x + w),
                            (LONG)lroundf(y + h)
                        };
                        HBRUSH br = CreateSolidBrush(c);
                        FrameRect(mem_dc, &r, br);
                        DeleteObject(br);
                    } else {
                        HPEN pen = CreatePen(PS_SOLID, ilw, c);
                        HPEN op = (HPEN)SelectObject(mem_dc, pen);
                        HBRUSH ob = (HBRUSH)SelectObject(mem_dc, GetStockObject(NULL_BRUSH));
                        Rectangle(
                            mem_dc,
                            (int)lroundf(x),
                            (int)lroundf(y),
                            (int)lroundf(x + w),
                            (int)lroundf(y + h)
                        );
                        SelectObject(mem_dc, ob);
                        SelectObject(mem_dc, op);
                        DeleteObject(pen);
                    }
                }
                pos += 24;
            } else if (cmd == 0x04 && len - pos >= 16) {
                float cx = read_f32_be(bytes + pos) * scale;
                float cy = read_f32_be(bytes + pos + 4) * scale;
                float r = read_f32_be(bytes + pos + 8) * scale;
                if (isfinite(cx) && isfinite(cy) && isfinite(r) && r >= 0.0f) {
                    COLORREF c = RGB(bytes[pos + 12], bytes[pos + 13], bytes[pos + 14]);
                    HBRUSH br = CreateSolidBrush(c);
                    HPEN pn = CreatePen(PS_SOLID, 1, c);
                    HBRUSH ob = (HBRUSH)SelectObject(mem_dc, br);
                    HPEN op = (HPEN)SelectObject(mem_dc, pn);
                    Ellipse(
                        mem_dc,
                        (int)lroundf(cx - r),
                        (int)lroundf(cy - r),
                        (int)lroundf(cx + r),
                        (int)lroundf(cy + r)
                    );
                    SelectObject(mem_dc, op);
                    SelectObject(mem_dc, ob);
                    DeleteObject(pn);
                    DeleteObject(br);
                }
                pos += 16;
            } else if (cmd == 0x05 && len - pos >= 24) {
                float x1 = read_f32_be(bytes + pos) * scale;
                float y1 = read_f32_be(bytes + pos + 4) * scale;
                float x2 = read_f32_be(bytes + pos + 8) * scale;
                float y2 = read_f32_be(bytes + pos + 12) * scale;
                float lw = read_f32_be(bytes + pos + 16) * scale;
                if (isfinite(x1) && isfinite(y1) && isfinite(x2) && isfinite(y2) && isfinite(lw)) {
                    int ilw = (lw >= 1.0f) ? (int)lroundf(lw) : 1;
                    HPEN pen = CreatePen(
                        PS_SOLID, ilw, RGB(bytes[pos + 20], bytes[pos + 21], bytes[pos + 22])
                    );
                    HPEN op = (HPEN)SelectObject(mem_dc, pen);
                    MoveToEx(mem_dc, (int)lroundf(x1), (int)lroundf(y1), NULL);
                    LineTo(mem_dc, (int)lroundf(x2), (int)lroundf(y2));
                    SelectObject(mem_dc, op);
                    DeleteObject(pen);
                }
                pos += 24;
            } else if (cmd == 0x06 && len - pos >= 4) {
                uint8_t r = bytes[pos];
                uint8_t g = bytes[pos + 1];
                uint8_t b = bytes[pos + 2];
                uint8_t a = bytes[pos + 3];
                uint8_t cr = (uint8_t)(((int)r * a + (int)base_bg.r * (255 - a)) / 255);
                uint8_t cg = (uint8_t)(((int)g * a + (int)base_bg.g * (255 - a)) / 255);
                uint8_t cb = (uint8_t)(((int)b * a + (int)base_bg.b * (255 - a)) / 255);
                RECT full_rc = {0, 0, width, height};
                HBRUSH clr_br = CreateSolidBrush(RGB(cr, cg, cb));
                FillRect(mem_dc, &full_rc, clr_br);
                DeleteObject(clr_br);
                pos += 4;
            } else {
                break;
            }
        }
    }

    BitBlt(hdc, 0, 0, width, height, mem_dc, 0, 0, SRCCOPY);
    SelectObject(mem_dc, old_bmp);
    DeleteObject(mem_bmp);
    DeleteDC(mem_dc);
}

static void paint_image(vitro_win32_node_t *node, HDC hdc, RECT *rc) {
    paint_background_and_border(node, hdc, rc);
    int view_w = rc->right - rc->left;
    int view_h = rc->bottom - rc->top;
    if (view_w <= 0 || view_h <= 0) {
        return;
    }

    if (node->hbitmap == NULL || node->bmp_w <= 0 || node->bmp_h <= 0) {
        if (node->symbol_glyph != NULL && node->symbol_glyph[0] != L'\0') {
            bool is_icon_font = false;
            const wchar_t *sym_face = pick_win32_symbol_font(hdc, &is_icon_font);
            const wchar_t *glyph = is_icon_font
                ? node->symbol_glyph
                : (node->symbol_fallback_glyph ? node->symbol_fallback_glyph : node->symbol_glyph);
            int icon_px = (view_w < view_h ? view_w : view_h);
            int font_h = -(int)(icon_px * 0.72);
            if (font_h == 0) font_h = -14;
            HFONT sym_font = CreateFontW(
                font_h, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                DEFAULT_CHARSET, OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS,
                CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE, sym_face
            );
            HFONT old_font = sym_font ? (HFONT)SelectObject(hdc, sym_font) : NULL;
            SetBkMode(hdc, TRANSPARENT);
            SetTextColor(
                hdc,
                node->has_symbol_color
                    ? colorref_from_rgba(node->symbol_color)
                    : (node->has_text_color ? colorref_from_rgba(node->text_color) : RGB(0, 0, 0))
            );
            RECT draw_rc = *rc;
            DrawTextW(hdc, glyph, -1, &draw_rc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
            if (old_font != NULL) {
                SelectObject(hdc, old_font);
            }
            if (sym_font != NULL) {
                DeleteObject(sym_font);
            }
        }
        return;
    }

    int dst_x = 0, dst_y = 0, dst_w = view_w, dst_h = view_h;
    if (node->fit_mode == VITRO_IMAGE_FIT_CONTAIN) {
        double sx = (double)view_w / (double)node->bmp_w;
        double sy = (double)view_h / (double)node->bmp_h;
        double s = (sx < sy) ? sx : sy;
        dst_w = (int)llround((double)node->bmp_w * s);
        dst_h = (int)llround((double)node->bmp_h * s);
        dst_x = (view_w - dst_w) / 2;
        dst_y = (view_h - dst_h) / 2;
    } else if (node->fit_mode == VITRO_IMAGE_FIT_COVER) {
        double sx = (double)view_w / (double)node->bmp_w;
        double sy = (double)view_h / (double)node->bmp_h;
        double s = (sx > sy) ? sx : sy;
        dst_w = (int)llround((double)node->bmp_w * s);
        dst_h = (int)llround((double)node->bmp_h * s);
        dst_x = (view_w - dst_w) / 2;
        dst_y = (view_h - dst_h) / 2;
    } else if (node->fit_mode == VITRO_IMAGE_FIT_NONE) {
        dst_w = node->bmp_w;
        dst_h = node->bmp_h;
        dst_x = (view_w - dst_w) / 2;
        dst_y = (view_h - dst_h) / 2;
    }

    HDC mem_dc = CreateCompatibleDC(hdc);
    HBITMAP old = (HBITMAP)SelectObject(mem_dc, node->hbitmap);
    SetStretchBltMode(hdc, HALFTONE);
    StretchBlt(hdc, dst_x, dst_y, dst_w, dst_h, mem_dc, 0, 0, node->bmp_w, node->bmp_h, SRCCOPY);
    SelectObject(mem_dc, old);
    DeleteDC(mem_dc);
}

static void update_scroll_bars(vitro_win32_node_t *node) {
    if (node == NULL || node->primitive != VITRO_PRIM_SCROLL_VIEW || node->hwnd == NULL) {
        return;
    }
    UINT dpi = get_hwnd_dpi(node->hwnd);
    RECT rc;
    GetClientRect(node->hwnd, &rc);
    int page_w = rc.right - rc.left;
    int page_h = rc.bottom - rc.top;

    SCROLLINFO si;
    memset(&si, 0, sizeof(si));
    si.cbSize = sizeof(si);
    si.fMask = SIF_RANGE | SIF_PAGE | SIF_POS;
    si.nMin = 0;

    if (node->show_scrollbars && node->allow_vertical) {
        int max_h = dip_to_px((float)node->content_height, dpi);
        si.nMax = (max_h > 0) ? max_h : page_h;
        si.nPage = (page_h > 0) ? (UINT)page_h : 1;
        si.nPos = dip_to_px((float)node->scroll_y, dpi);
        SetScrollInfo(node->hwnd, SB_VERT, &si, TRUE);
        ShowScrollBar(node->hwnd, SB_VERT, TRUE);
    } else {
        ShowScrollBar(node->hwnd, SB_VERT, FALSE);
    }

    if (node->show_scrollbars && node->allow_horizontal) {
        int max_w = dip_to_px((float)node->content_width, dpi);
        si.nMax = (max_w > 0) ? max_w : page_w;
        si.nPage = (page_w > 0) ? (UINT)page_w : 1;
        si.nPos = dip_to_px((float)node->scroll_x, dpi);
        SetScrollInfo(node->hwnd, SB_HORZ, &si, TRUE);
        ShowScrollBar(node->hwnd, SB_HORZ, TRUE);
    } else {
        ShowScrollBar(node->hwnd, SB_HORZ, FALSE);
    }
}

static void handle_scroll_bar_msg(vitro_win32_node_t *node, int bar, UINT code) {
    SCROLLINFO si;
    memset(&si, 0, sizeof(si));
    si.cbSize = sizeof(si);
    si.fMask = SIF_ALL;
    if (!GetScrollInfo(node->hwnd, bar, &si)) {
        return;
    }

    int old_pos = si.nPos;
    switch (code) {
        case SB_LINEUP:
            si.nPos -= 24;
            break;
        case SB_LINEDOWN:
            si.nPos += 24;
            break;
        case SB_PAGEUP:
            si.nPos -= (int)si.nPage;
            break;
        case SB_PAGEDOWN:
            si.nPos += (int)si.nPage;
            break;
        case SB_THUMBTRACK:
        case SB_THUMBPOSITION:
            si.nPos = si.nTrackPos;
            break;
        default:
            break;
    }

    si.fMask = SIF_POS;
    SetScrollInfo(node->hwnd, bar, &si, TRUE);
    GetScrollInfo(node->hwnd, bar, &si);

    if (si.nPos != old_pos) {
        UINT dpi = get_hwnd_dpi(node->hwnd);
        int dx = (bar == SB_HORZ) ? (old_pos - si.nPos) : 0;
        int dy = (bar == SB_VERT) ? (old_pos - si.nPos) : 0;
        ScrollWindowEx(node->hwnd, dx, dy, NULL, NULL, NULL, NULL, SW_SCROLLCHILDREN | SW_INVALIDATE);

        if (bar == SB_HORZ) {
            node->scroll_x = px_to_dip(si.nPos, dpi);
        } else {
            node->scroll_y = px_to_dip(si.nPos, dpi);
        }

        if (!node->suppress_scroll) {
            vitro_event_t ev;
            memset(&ev, 0, sizeof(ev));
            ev.type = VITRO_EVENT_SCROLL;
            ev.node_id = node->node_id;
            ev.as.scroll.scroll_x = (float)node->scroll_x;
            ev.as.scroll.scroll_y = (float)node->scroll_y;
            emit_event(node->driver, &ev);
        }
    }
}

/* --- Window Procedures --- */

static LRESULT CALLBACK edit_subclass_proc(
    HWND hwnd,
    UINT msg,
    WPARAM wparam,
    LPARAM lparam
) {
    vitro_win32_node_t *node = (vitro_win32_node_t *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (node == NULL || node->orig_edit_proc == NULL) {
        return DefWindowProcW(hwnd, msg, wparam, lparam);
    }
    switch (msg) {
        case WM_KEYDOWN:
            dispatch_key_msg(node, VITRO_EVENT_KEY_DOWN, wparam);
            break;
        case WM_KEYUP:
            dispatch_key_msg(node, VITRO_EVENT_KEY_UP, wparam);
            break;
        case WM_NCPAINT: {
            LRESULT res = CallWindowProcW(node->orig_edit_proc, hwnd, msg, wparam, lparam);
            if (node->is_focused && node->has_focus_ring_color) {
                HDC hdc = GetWindowDC(hwnd);
                if (hdc != NULL) {
                    RECT wrc;
                    GetWindowRect(hwnd, &wrc);
                    OffsetRect(&wrc, -wrc.left, -wrc.top);
                    HBRUSH br = CreateSolidBrush(colorref_from_rgba(node->focus_ring_color));
                    FrameRect(hdc, &wrc, br);
                    InflateRect(&wrc, -1, -1);
                    FrameRect(hdc, &wrc, br);
                    DeleteObject(br);
                    ReleaseDC(hwnd, hdc);
                }
            }
            return res;
        }
        default:
            break;
    }
    return CallWindowProcW(node->orig_edit_proc, hwnd, msg, wparam, lparam);
}

static LRESULT CALLBACK vitro_node_wnd_proc(
    HWND hwnd,
    UINT msg,
    WPARAM wparam,
    LPARAM lparam
) {
    vitro_win32_node_t *node = (vitro_win32_node_t *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (node == NULL) {
        return DefWindowProcW(hwnd, msg, wparam, lparam);
    }

    switch (msg) {
        case WM_LBUTTONDOWN:
            dispatch_pointer_msg(node, VITRO_EVENT_POINTER_DOWN, VITRO_BUTTON_PRIMARY, lparam);
            return 0;
        case WM_LBUTTONUP:
            dispatch_pointer_msg(node, VITRO_EVENT_POINTER_UP, VITRO_BUTTON_PRIMARY, lparam);
            return 0;
        case WM_RBUTTONDOWN:
            dispatch_pointer_msg(node, VITRO_EVENT_POINTER_DOWN, VITRO_BUTTON_SECONDARY, lparam);
            return 0;
        case WM_RBUTTONUP:
            dispatch_pointer_msg(node, VITRO_EVENT_POINTER_UP, VITRO_BUTTON_SECONDARY, lparam);
            return 0;
        case WM_MBUTTONDOWN:
            dispatch_pointer_msg(node, VITRO_EVENT_POINTER_DOWN, VITRO_BUTTON_MIDDLE, lparam);
            return 0;
        case WM_MBUTTONUP:
            dispatch_pointer_msg(node, VITRO_EVENT_POINTER_UP, VITRO_BUTTON_MIDDLE, lparam);
            return 0;
        case WM_MOUSEMOVE: {
            uint8_t btn = VITRO_BUTTON_NONE;
            if (wparam & MK_LBUTTON) btn = VITRO_BUTTON_PRIMARY;
            else if (wparam & MK_RBUTTON) btn = VITRO_BUTTON_SECONDARY;
            else if (wparam & MK_MBUTTON) btn = VITRO_BUTTON_MIDDLE;
            dispatch_pointer_msg(node, VITRO_EVENT_POINTER_MOVE, btn, lparam);
            return 0;
        }
        case WM_SETFOCUS:
            node->is_focused = true;
            if (node->has_focus_ring_color) {
                InvalidateRect(hwnd, NULL, TRUE);
            }
            return 0;
        case WM_KILLFOCUS:
            node->is_focused = false;
            if (node->has_focus_ring_color) {
                InvalidateRect(hwnd, NULL, TRUE);
            }
            return 0;
        case WM_KEYDOWN:
            dispatch_key_msg(node, VITRO_EVENT_KEY_DOWN, wparam);
            return 0;
        case WM_KEYUP:
            dispatch_key_msg(node, VITRO_EVENT_KEY_UP, wparam);
            return 0;
        case WM_COMMAND: {
            HWND child_hwnd = (HWND)lparam;
            if (child_hwnd != NULL) {
                vitro_win32_node_t *child =
                    (vitro_win32_node_t *)GetWindowLongPtrW(child_hwnd, GWLP_USERDATA);
                if (child != NULL && child->primitive == VITRO_PRIM_TEXT_INPUT) {
                    WORD code = HIWORD(wparam);
                    if (code == EN_CHANGE && !child->suppress_change) {
                        int len = GetWindowTextLengthW(child_hwnd);
                        wchar_t *wbuf = (wchar_t *)malloc((size_t)(len + 1) * sizeof(wchar_t));
                        if (wbuf != NULL) {
                            GetWindowTextW(child_hwnd, wbuf, len + 1);
                            if (child->is_multiline) {
                                strip_crlf_in_place(wbuf);
                            }
                            int utf8_len = WideCharToMultiByte(
                                CP_UTF8, 0, wbuf, -1, NULL, 0, NULL, NULL
                            );
                            char *utf8 = (utf8_len > 0) ? (char *)malloc((size_t)utf8_len) : NULL;
                            if (utf8 != NULL) {
                                WideCharToMultiByte(
                                    CP_UTF8, 0, wbuf, -1, utf8, utf8_len, NULL, NULL
                                );
                                vitro_event_t ev;
                                memset(&ev, 0, sizeof(ev));
                                ev.type = VITRO_EVENT_TEXT_CHANGED;
                                ev.node_id = child->node_id;
                                ev.as.text_changed.text = utf8;
                                ev.as.text_changed.text_len =
                                    (utf8_len > 0) ? (uint32_t)(utf8_len - 1) : 0;
                                emit_event(child->driver, &ev);
                                free(utf8);
                            }
                            free(wbuf);
                        }
                    } else if (code == EN_SETFOCUS || code == EN_KILLFOCUS) {
                        child->is_focused = (code == EN_SETFOCUS);
                        if (child->has_focus_ring_color) {
                            RedrawWindow(
                                child_hwnd,
                                NULL,
                                NULL,
                                RDW_FRAME | RDW_INVALIDATE | RDW_UPDATENOW
                            );
                        }
                        vitro_event_t ev;
                        memset(&ev, 0, sizeof(ev));
                        ev.type = VITRO_EVENT_FOCUS_CHANGED;
                        ev.node_id = child->node_id;
                        ev.as.focus_changed.focused = child->is_focused;
                        emit_event(child->driver, &ev);
                    }
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        }
        case WM_VSCROLL:
            if (node->primitive == VITRO_PRIM_SCROLL_VIEW) {
                handle_scroll_bar_msg(node, SB_VERT, LOWORD(wparam));
                return 0;
            }
            break;
        case WM_HSCROLL:
            if (node->primitive == VITRO_PRIM_SCROLL_VIEW) {
                handle_scroll_bar_msg(node, SB_HORZ, LOWORD(wparam));
                return 0;
            }
            break;
        case WM_MOUSEWHEEL:
            if (node->primitive == VITRO_PRIM_SCROLL_VIEW && node->allow_vertical) {
                int delta = GET_WHEEL_DELTA_WPARAM(wparam);
                handle_scroll_bar_msg(node, SB_VERT, (delta > 0) ? SB_LINEUP : SB_LINEDOWN);
                return 0;
            }
            break;
        case WM_MOUSEHWHEEL:
            if (node->primitive == VITRO_PRIM_SCROLL_VIEW && node->allow_horizontal) {
                int delta = GET_WHEEL_DELTA_WPARAM(wparam);
                handle_scroll_bar_msg(node, SB_HORZ, (delta > 0) ? SB_LINEDOWN : SB_LINEUP);
                return 0;
            }
            break;
        case WM_SIZE: {
            if (node->primitive == VITRO_PRIM_WINDOW && !node->suppress_resize) {
                UINT dpi = get_hwnd_dpi(hwnd);
                int w = LOWORD(lparam);
                int h = HIWORD(lparam);
                vitro_event_t ev;
                memset(&ev, 0, sizeof(ev));
                ev.type = VITRO_EVENT_WINDOW_RESIZE;
                ev.node_id = node->node_id;
                ev.as.window_resize.width = px_to_dip(w, dpi);
                ev.as.window_resize.height = px_to_dip(h, dpi);
                emit_event(node->driver, &ev);
            } else if (node->primitive == VITRO_PRIM_SCROLL_VIEW) {
                update_scroll_bars(node);
            }
            return 0;
        }
        case WM_DPICHANGED: {
            if (node->primitive == VITRO_PRIM_WINDOW) {
                RECT *suggested = (RECT *)lparam;
                if (suggested != NULL) {
                    node->suppress_resize = true;
                    SetWindowPos(
                        hwnd,
                        NULL,
                        suggested->left,
                        suggested->top,
                        suggested->right - suggested->left,
                        suggested->bottom - suggested->top,
                        SWP_NOZORDER | SWP_NOACTIVATE
                    );
                    node->suppress_resize = false;
                }
                InvalidateRect(hwnd, NULL, TRUE);
                return 0;
            }
            break;
        }
        case WM_CLOSE: {
            if (node->primitive == VITRO_PRIM_WINDOW) {
                vitro_event_t ev;
                memset(&ev, 0, sizeof(ev));
                ev.type = VITRO_EVENT_WINDOW_CLOSE;
                ev.node_id = node->node_id;
                emit_event(node->driver, &ev);
                return 0;
            }
            break;
        }
        case WM_PAINT: {
            PAINTSTRUCT ps;
            HDC hdc = BeginPaint(hwnd, &ps);
            RECT rc;
            GetClientRect(hwnd, &rc);

            if (node->primitive == VITRO_PRIM_CANVAS) {
                paint_canvas(node, hdc, &rc);
            } else if (node->primitive == VITRO_PRIM_IMAGE) {
                paint_image(node, hdc, &rc);
            } else if (node->primitive == VITRO_PRIM_TEXT) {
                paint_background_and_border(node, hdc, &rc);
                if (node->text_content != NULL && node->text_content[0] != L'\0') {
                    if (node->hfont == NULL) {
                        rebuild_node_font(node);
                    }
                    HFONT old_font =
                        (node->hfont != NULL) ? (HFONT)SelectObject(hdc, node->hfont) : NULL;
                    SetBkMode(hdc, TRANSPARENT);
                    SetTextColor(
                        hdc,
                        node->has_text_color ? colorref_from_rgba(node->text_color) : RGB(0, 0, 0)
                    );
                    UINT dpi = get_hwnd_dpi(hwnd);
                    int extra = node->has_letter_spacing
                        ? dip_to_px((float)node->letter_spacing, dpi)
                        : 0;
                    if (extra != 0) {
                        SetTextCharacterExtra(hdc, extra);
                    }
                    UINT flags = (UINT)node->text_align | DT_NOPREFIX;
                    if (node->text_ellipsis) {
                        flags |= DT_END_ELLIPSIS;
                        if (node->max_lines == 1 || node->max_lines <= 0) {
                            flags |= DT_SINGLELINE;
                        } else {
                            flags |= DT_WORDBREAK | DT_WORD_ELLIPSIS;
                        }
                    } else {
                        flags |= DT_WORDBREAK;
                    }
                    DrawTextW(hdc, node->text_content, -1, &rc, flags);
                    if (extra != 0) {
                        SetTextCharacterExtra(hdc, 0);
                    }
                    if (old_font != NULL) {
                        SelectObject(hdc, old_font);
                    }
                }
            } else {
                paint_background_and_border(node, hdc, &rc);
            }

            EndPaint(hwnd, &ps);
            return 0;
        }
        default:
            break;
    }

    return DefWindowProcW(hwnd, msg, wparam, lparam);
}

static void ensure_window_classes(vitro_win32_driver_t *driver) {
    if (driver->classes_registered) {
        return;
    }
    INITCOMMONCONTROLSEX icc;
    icc.dwSize = sizeof(icc);
    icc.dwICC = ICC_STANDARD_CLASSES;
    InitCommonControlsEx(&icc);

    WNDCLASSEXW wc;
    memset(&wc, 0, sizeof(wc));
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = vitro_node_wnd_proc;
    wc.hInstance = driver->hinstance;
    wc.hCursor = LoadCursorW(NULL, IDC_ARROW);
    wc.hbrBackground = NULL;
    wc.lpszClassName = L"VitroNodeWindow";
    RegisterClassExW(&wc);

    driver->classes_registered = true;
}

/* --- Operation Handlers --- */

static void handle_create_node(
    vitro_win32_driver_t *driver,
    uint32_t node_id,
    vitro_primitive_t prim
) {
    if (node_id == 0) {
        return;
    }
    ensure_window_classes(driver);

    vitro_win32_node_t *node = (vitro_win32_node_t *)calloc(1, sizeof(vitro_win32_node_t));
    if (node == NULL) {
        return;
    }
    node->node_id = node_id;
    node->primitive = prim;
    node->visible = true;
    node->font_size = 14.0;
    node->font_weight = VITRO_FONT_WEIGHT_REGULAR;
    node->text_align = DT_LEFT;
    node->max_length = -1;
    node->fit_mode = VITRO_IMAGE_FIT_CONTAIN;
    node->allow_vertical = true;
    node->show_scrollbars = true;
    node->antialias = true;
    node->driver = driver;

    switch (prim) {
        case VITRO_PRIM_WINDOW: {
            node->has_bg_color = true;
            node->bg_color = (vitro_rgba_t){255, 255, 255, 255};
            node->frame_w = 800.0f;
            node->frame_h = 600.0f;

            wchar_t default_title[256];
            DWORD title_len = GetEnvironmentVariableW(
                L"VITRO_APP_NAME",
                default_title,
                (DWORD)(sizeof(default_title) / sizeof(default_title[0]))
            );
            const wchar_t *win_title =
                (title_len > 0U && title_len < 256U) ? default_title : L"Vitro";

            node->hwnd = CreateWindowExW(
                0,
                L"VitroNodeWindow",
                win_title,
                WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                CW_USEDEFAULT,
                CW_USEDEFAULT,
                800,
                600,
                NULL,
                NULL,
                driver->hinstance,
                NULL
            );
            if (node->hwnd != NULL) {
                wchar_t icon_path[MAX_PATH];
                DWORD icon_len = GetEnvironmentVariableW(
                    L"VITRO_APP_ICON", icon_path, (DWORD)MAX_PATH
                );
                if (icon_len > 0U && icon_len < (DWORD)MAX_PATH) {
                    HICON hicon = (HICON)LoadImageW(
                        NULL, icon_path, IMAGE_ICON, 0, 0, LR_LOADFROMFILE | LR_DEFAULTSIZE
                    );
                    if (hicon != NULL) {
                        node->hicon = hicon;
                        SendMessageW(node->hwnd, WM_SETICON, ICON_BIG, (LPARAM)hicon);
                        SendMessageW(node->hwnd, WM_SETICON, ICON_SMALL, (LPARAM)hicon);
                    }
                }
            }
            break;
        }
        case VITRO_PRIM_VIEW:
        case VITRO_PRIM_TEXT:
        case VITRO_PRIM_IMAGE:
        case VITRO_PRIM_CANVAS: {
            node->hwnd = CreateWindowExW(
                0,
                L"VitroNodeWindow",
                L"",
                WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN,
                0,
                0,
                0,
                0,
                HWND_MESSAGE,
                NULL,
                driver->hinstance,
                NULL
            );
            break;
        }
        case VITRO_PRIM_SCROLL_VIEW: {
            node->hwnd = CreateWindowExW(
                0,
                L"VitroNodeWindow",
                L"",
                WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_VSCROLL | WS_HSCROLL,
                0,
                0,
                0,
                0,
                HWND_MESSAGE,
                NULL,
                driver->hinstance,
                NULL
            );
            break;
        }
        case VITRO_PRIM_TEXT_INPUT: {
            node->hwnd = CreateWindowExW(
                WS_EX_CLIENTEDGE,
                L"EDIT",
                L"",
                WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL,
                0,
                0,
                0,
                0,
                HWND_MESSAGE,
                NULL,
                driver->hinstance,
                NULL
            );
            if (node->hwnd != NULL) {
                node->orig_edit_proc = (WNDPROC)SetWindowLongPtrW(
                    node->hwnd, GWLP_WNDPROC, (LONG_PTR)edit_subclass_proc
                );
            }
            break;
        }
    }

    if (node->hwnd != NULL) {
        SetWindowLongPtrW(node->hwnd, GWLP_USERDATA, (LONG_PTR)node);
        rebuild_node_font(node);
    }

    node->next = driver->nodes_head;
    driver->nodes_head = node;
}

static LRESULT CALLBACK edit_subclass_proc(
    HWND hwnd,
    UINT msg,
    WPARAM wparam,
    LPARAM lparam
);

static void rebuild_win32_edit_control(vitro_win32_node_t *node, bool multiline) {
    if (node == NULL || node->primitive != VITRO_PRIM_TEXT_INPUT || node->driver == NULL) {
        return;
    }
    if (node->is_multiline == multiline && node->hwnd != NULL) {
        return;
    }

    wchar_t *saved_text = NULL;
    if (node->hwnd != NULL) {
        int cur_len = GetWindowTextLengthW(node->hwnd);
        saved_text = (wchar_t *)malloc((size_t)(cur_len + 1) * sizeof(wchar_t));
        if (saved_text != NULL) {
            GetWindowTextW(node->hwnd, saved_text, cur_len + 1);
            if (node->is_multiline) {
                strip_crlf_in_place(saved_text);
            }
        }
        if (node->orig_edit_proc != NULL) {
            SetWindowLongPtrW(node->hwnd, GWLP_WNDPROC, (LONG_PTR)node->orig_edit_proc);
            node->orig_edit_proc = NULL;
        }
        SetWindowLongPtrW(node->hwnd, GWLP_USERDATA, 0);
        DestroyWindow(node->hwnd);
        node->hwnd = NULL;
    }

    node->is_multiline = multiline;

    HWND host_parent = (node->parent_hwnd != NULL) ? node->parent_hwnd : HWND_MESSAGE;
    UINT dpi = get_hwnd_dpi(host_parent);
    int px_x = dip_to_px(node->frame_x, dpi);
    int px_y = dip_to_px(node->frame_y, dpi);
    int px_w = dip_to_px(node->frame_w, dpi);
    int px_h = dip_to_px(node->frame_h, dpi);

    DWORD style = WS_CHILD | (node->visible ? WS_VISIBLE : 0);
    if (multiline) {
        style |= ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN | WS_VSCROLL;
    } else {
        style |= ES_AUTOHSCROLL;
    }

    wchar_t *init_text = multiline
        ? normalize_lf_to_crlf(saved_text ? saved_text : L"")
        : dup_wide_literal(saved_text ? saved_text : L"");

    node->hwnd = CreateWindowExW(
        WS_EX_CLIENTEDGE,
        L"EDIT",
        init_text ? init_text : L"",
        style,
        px_x,
        px_y,
        px_w,
        px_h,
        host_parent,
        NULL,
        node->driver->hinstance,
        NULL
    );

    free(init_text);
    free(saved_text);

    if (node->hwnd != NULL) {
        SetWindowLongPtrW(node->hwnd, GWLP_USERDATA, (LONG_PTR)node);
        node->orig_edit_proc = (WNDPROC)SetWindowLongPtrW(
            node->hwnd, GWLP_WNDPROC, (LONG_PTR)edit_subclass_proc
        );
        if (node->hfont != NULL) {
            SendMessageW(node->hwnd, WM_SETFONT, (WPARAM)node->hfont, TRUE);
        }
        if (node->is_disabled) {
            EnableWindow(node->hwnd, FALSE);
        }
        if (!node->is_multiline && node->is_secure) {
            SendMessageW(node->hwnd, EM_SETPASSWORDCHAR, L'*', 0);
        }
        if (node->max_length >= 0) {
            SendMessageW(node->hwnd, EM_SETLIMITTEXT, (WPARAM)node->max_length, 0);
        }
        if (!node->is_multiline && node->placeholder_text != NULL) {
            SendMessageW(node->hwnd, EM_SETCUEBANNER, FALSE, (LPARAM)node->placeholder_text);
        }
    }
}

static void apply_common_win32_prop(
    vitro_win32_node_t *node,
    const vitro_prop_t *p,
    bool *paint_dirty
) {
    if (key_equals(p, "animate_ms")) {
        double ms = number_from_val(&p->value, 0.0);
        node->animate_ms = (ms >= 0.0) ? ms : 0.0;
    } else if (key_equals(p, "visible") && node->hwnd != NULL) {
        node->visible = bool_from_val(&p->value, true);
        ShowWindow(node->hwnd, node->visible ? SW_SHOW : SW_HIDE);
    } else if (key_equals(p, "background_color")) {
        if (p->value.type == VITRO_VAL_RGBA) {
            node->has_bg_color = true;
            node->bg_color = p->value.as.rgba_val;
        } else {
            node->has_bg_color = false;
        }
        *paint_dirty = true;
    } else if (key_equals(p, "background_gradient")) {
        char *spec = dup_utf8_from_val(&p->value);
        if (spec != NULL &&
            parse_linear_gradient(
                spec,
                &node->gradient_angle,
                node->gradient_stops,
                sizeof(node->gradient_stops) / sizeof(node->gradient_stops[0]),
                &node->gradient_stop_count
            )) {
            node->has_bg_gradient = true;
        } else {
            node->has_bg_gradient = false;
            node->gradient_stop_count = 0;
        }
        free(spec);
        *paint_dirty = true;
    } else if (key_equals(p, "vibrancy")) {
        char *vib = dup_utf8_from_val(&p->value);
        if (vib != NULL && vib[0] != '\0' && strcmp(vib, "none") != 0) {
            node->has_vibrancy = true;
            node->is_dark_vibrancy =
                (strcmp(vib, "hud") == 0 || strcmp(vib, "popover") == 0);
        } else {
            node->has_vibrancy = false;
            node->is_dark_vibrancy = false;
        }
        free(vib);
        *paint_dirty = true;
    } else if (key_equals(p, "border_color")) {
        if (p->value.type == VITRO_VAL_RGBA) {
            node->has_border_color = true;
            node->border_color = p->value.as.rgba_val;
        } else {
            node->has_border_color = false;
        }
        *paint_dirty = true;
    } else if (key_equals(p, "border_width")) {
        double bw = number_from_val(&p->value, 0.0);
        node->border_width = (bw >= 0.0) ? bw : 0.0;
        *paint_dirty = true;
    } else if (key_equals(p, "border_radius")) {
        double br = number_from_val(&p->value, 0.0);
        node->border_radius = (br >= 0.0) ? br : 0.0;
        *paint_dirty = true;
    } else if (key_equals(p, "focus_ring_color")) {
        if (p->value.type == VITRO_VAL_RGBA) {
            node->has_focus_ring_color = true;
            node->focus_ring_color = p->value.as.rgba_val;
        } else {
            node->has_focus_ring_color = false;
        }
        *paint_dirty = true;
    } else if (key_equals(p, "a11y_label")) {
        free(node->a11y_label);
        node->a11y_label = dup_wide_from_val(&p->value);
        if (node->hwnd != NULL && node->primitive != VITRO_PRIM_TEXT_INPUT &&
            !(node->primitive == VITRO_PRIM_WINDOW && node->has_explicit_title)) {
            SetWindowTextW(node->hwnd, node->a11y_label ? node->a11y_label : L"");
        }
    }
}

static void handle_update_props(
    vitro_win32_driver_t *driver,
    uint32_t node_id,
    const vitro_prop_t *props,
    uint16_t count
) {
    vitro_win32_node_t *node = find_node(driver, node_id);
    if (node == NULL || props == NULL) {
        return;
    }

    bool font_dirty = false;
    bool paint_dirty = false;
    bool scroll_dirty = false;

    if (node->primitive == VITRO_PRIM_TEXT_INPUT) {
        for (uint16_t i = 0; i < count; i++) {
            if (key_equals(&props[i], "multiline")) {
                bool ml = bool_from_val(&props[i].value, false);
                rebuild_win32_edit_control(node, ml);
            }
        }
    }

    for (uint16_t i = 0; i < count; i++) {
        const vitro_prop_t *p = &props[i];

        if (node->primitive == VITRO_PRIM_WINDOW && node->hwnd != NULL) {
            if (key_equals(p, "title")) {
                wchar_t *t = dup_wide_from_val(&p->value);
                if (t != NULL) {
                    node->has_explicit_title = true;
                    SetWindowTextW(node->hwnd, t);
                    free(t);
                }
            } else if (key_equals(p, "app_name")) {
                wchar_t *name = dup_wide_from_val(&p->value);
                if (name != NULL && name[0] != L'\0' && !node->has_explicit_title) {
                    SetWindowTextW(node->hwnd, name);
                }
                free(name);
            } else if (key_equals(p, "app_icon")) {
                wchar_t *icon = dup_wide_from_val(&p->value);
                if (icon != NULL && icon[0] != L'\0') {
                    HICON hicon = (HICON)LoadImageW(
                        NULL, icon, IMAGE_ICON, 0, 0, LR_LOADFROMFILE | LR_DEFAULTSIZE
                    );
                    if (hicon != NULL) {
                        if (node->hicon != NULL) {
                            DestroyIcon(node->hicon);
                        }
                        node->hicon = hicon;
                        SendMessageW(node->hwnd, WM_SETICON, ICON_BIG, (LPARAM)hicon);
                        SendMessageW(node->hwnd, WM_SETICON, ICON_SMALL, (LPARAM)hicon);
                    }
                }
                free(icon);
            } else if (key_equals(p, "resizable")) {
                LONG_PTR style = GetWindowLongPtrW(node->hwnd, GWL_STYLE);
                if (bool_from_val(&p->value, true)) {
                    style |= (WS_THICKFRAME | WS_MAXIMIZEBOX);
                } else {
                    style &= ~(WS_THICKFRAME | WS_MAXIMIZEBOX);
                }
                SetWindowLongPtrW(node->hwnd, GWL_STYLE, style);
            } else if (key_equals(p, "visible")) {
                node->visible = bool_from_val(&p->value, true);
                ShowWindow(node->hwnd, node->visible ? SW_SHOW : SW_HIDE);
                if (node->visible) {
                    node->has_shown = true;
                }
            } else {
                apply_common_win32_prop(node, p, &paint_dirty);
            }
            continue;
        }

        apply_common_win32_prop(node, p, &paint_dirty);

        switch (node->primitive) {
            case VITRO_PRIM_TEXT: {
                if (key_equals(p, "content")) {
                    free(node->text_content);
                    node->text_content = dup_wide_from_val(&p->value);
                    paint_dirty = true;
                } else if (key_equals(p, "font_family")) {
                    free(node->font_family);
                    node->font_family = dup_wide_from_val(&p->value);
                    font_dirty = true;
                } else if (key_equals(p, "font_size")) {
                    node->font_size = number_from_val(&p->value, 14.0);
                    font_dirty = true;
                } else if (key_equals(p, "font_weight")) {
                    node->font_weight = parse_font_weight(&p->value);
                    font_dirty = true;
                } else if (key_equals(p, "tabular_nums")) {
                    node->tabular_nums = bool_from_val(&p->value, false);
                    font_dirty = true;
                } else if (key_equals(p, "letter_spacing")) {
                    if (p->value.type == VITRO_VAL_NIL) {
                        node->has_letter_spacing = false;
                        node->letter_spacing = 0.0;
                    } else {
                        node->has_letter_spacing = true;
                        node->letter_spacing = number_from_val(&p->value, 0.0);
                    }
                    paint_dirty = true;
                } else if (key_equals(p, "text_overflow")) {
                    char *ov = dup_utf8_from_val(&p->value);
                    node->text_ellipsis = (ov != NULL && strcmp(ov, "ellipsis") == 0);
                    free(ov);
                    paint_dirty = true;
                } else if (key_equals(p, "max_lines")) {
                    if (p->value.type == VITRO_VAL_INT64 && p->value.as.int64_val > 0) {
                        node->max_lines = (int)p->value.as.int64_val;
                    } else {
                        node->max_lines = 0;
                    }
                    paint_dirty = true;
                } else if (key_equals(p, "color")) {
                    if (p->value.type == VITRO_VAL_RGBA) {
                        node->has_text_color = true;
                        node->text_color = p->value.as.rgba_val;
                    } else {
                        node->has_text_color = false;
                    }
                    paint_dirty = true;
                } else if (key_equals(p, "align")) {
                    char *a = dup_utf8_from_val(&p->value);
                    if (a != NULL) {
                        if (strcmp(a, "center") == 0) node->text_align = DT_CENTER;
                        else if (strcmp(a, "right") == 0) node->text_align = DT_RIGHT;
                        else node->text_align = DT_LEFT;
                        free(a);
                    }
                    paint_dirty = true;
                }
                break;
            }
            case VITRO_PRIM_TEXT_INPUT: {
                if (key_equals(p, "multiline")) {
                    /* Handled in pre-pass before value/placeholder/secure. */
                } else if (key_equals(p, "value") && node->hwnd != NULL) {
                    wchar_t *v = dup_wide_from_val(&p->value);
                    wchar_t *target = node->is_multiline
                        ? normalize_lf_to_crlf(v ? v : L"")
                        : dup_wide_literal(v ? v : L"");
                    free(v);
                    if (target != NULL) {
                        int cur_len = GetWindowTextLengthW(node->hwnd);
                        wchar_t *cur = (wchar_t *)malloc((size_t)(cur_len + 1) * sizeof(wchar_t));
                        bool same = false;
                        if (cur != NULL) {
                            GetWindowTextW(node->hwnd, cur, cur_len + 1);
                            same = (wcscmp(cur, target) == 0);
                            free(cur);
                        }
                        if (!same) {
                            node->suppress_change = true;
                            SetWindowTextW(node->hwnd, target);
                            node->suppress_change = false;
                        }
                        free(target);
                    }
                } else if (key_equals(p, "placeholder") && node->hwnd != NULL) {
                    free(node->placeholder_text);
                    node->placeholder_text = dup_wide_from_val(&p->value);
                    if (!node->is_multiline) {
                        SendMessageW(
                            node->hwnd,
                            EM_SETCUEBANNER,
                            FALSE,
                            (LPARAM)(node->placeholder_text ? node->placeholder_text : L"")
                        );
                    }
                } else if (key_equals(p, "font_family")) {
                    free(node->font_family);
                    node->font_family = dup_wide_from_val(&p->value);
                    font_dirty = true;
                } else if (key_equals(p, "font_size")) {
                    node->font_size = number_from_val(&p->value, 14.0);
                    font_dirty = true;
                } else if (key_equals(p, "tabular_nums")) {
                    node->tabular_nums = bool_from_val(&p->value, false);
                    font_dirty = true;
                } else if (key_equals(p, "secure") && node->hwnd != NULL) {
                    node->is_secure = bool_from_val(&p->value, false);
                    if (!node->is_multiline) {
                        SendMessageW(node->hwnd, EM_SETPASSWORDCHAR, node->is_secure ? L'*' : 0, 0);
                        InvalidateRect(node->hwnd, NULL, TRUE);
                    }
                } else if (key_equals(p, "disabled") && node->hwnd != NULL) {
                    node->is_disabled = bool_from_val(&p->value, false);
                    EnableWindow(node->hwnd, node->is_disabled ? FALSE : TRUE);
                } else if (key_equals(p, "max_length") && node->hwnd != NULL) {
                    if (p->value.type == VITRO_VAL_INT64 && p->value.as.int64_val >= 0) {
                        node->max_length = (int)p->value.as.int64_val;
                        SendMessageW(node->hwnd, EM_SETLIMITTEXT, (WPARAM)node->max_length, 0);
                    } else {
                        node->max_length = -1;
                        SendMessageW(node->hwnd, EM_SETLIMITTEXT, 0, 0);
                    }
                }
                break;
            }
            case VITRO_PRIM_IMAGE: {
                if (key_equals(p, "source")) {
                    if (node->hbitmap != NULL) {
                        DeleteObject(node->hbitmap);
                        node->hbitmap = NULL;
                        node->bmp_w = 0;
                        node->bmp_h = 0;
                    }
                    wchar_t *src = dup_wide_from_val(&p->value);
                    if (src != NULL && src[0] != L'\0') {
                        const wchar_t *path = src;
                        if (wcsncmp(src, L"file://", 7) == 0) {
                            path = src + 7;
                        }
                        node->hbitmap = (HBITMAP)LoadImageW(
                            NULL, path, IMAGE_BITMAP, 0, 0, LR_LOADFROMFILE | LR_CREATEDIBSECTION
                        );
                        if (node->hbitmap != NULL) {
                            BITMAP bm;
                            if (GetObjectW(node->hbitmap, sizeof(bm), &bm) > 0) {
                                node->bmp_w = bm.bmWidth;
                                node->bmp_h = bm.bmHeight;
                            }
                        }
                    }
                    free(src);
                    paint_dirty = true;
                } else if (key_equals(p, "symbol")) {
                    char *sym = dup_utf8_from_val(&p->value);
                    resolve_sf_symbol_glyph(sym, &node->symbol_glyph, &node->symbol_fallback_glyph);
                    free(sym);
                    paint_dirty = true;
                } else if (key_equals(p, "symbol_color")) {
                    if (p->value.type == VITRO_VAL_RGBA) {
                        node->has_symbol_color = true;
                        node->symbol_color = p->value.as.rgba_val;
                    } else {
                        node->has_symbol_color = false;
                    }
                    paint_dirty = true;
                } else if (key_equals(p, "fit")) {
                    char *f = dup_utf8_from_val(&p->value);
                    if (f != NULL) {
                        if (strcmp(f, "cover") == 0) node->fit_mode = VITRO_IMAGE_FIT_COVER;
                        else if (strcmp(f, "fill") == 0) node->fit_mode = VITRO_IMAGE_FIT_FILL;
                        else if (strcmp(f, "none") == 0) node->fit_mode = VITRO_IMAGE_FIT_NONE;
                        else node->fit_mode = VITRO_IMAGE_FIT_CONTAIN;
                        free(f);
                    }
                    paint_dirty = true;
                }
                break;
            }
            case VITRO_PRIM_SCROLL_VIEW: {
                if (key_equals(p, "show_scrollbars")) {
                    node->show_scrollbars = bool_from_val(&p->value, true);
                    scroll_dirty = true;
                } else if (key_equals(p, "direction")) {
                    char *d = dup_utf8_from_val(&p->value);
                    if (d != NULL) {
                        if (strcmp(d, "horizontal") == 0) {
                            node->allow_horizontal = true;
                            node->allow_vertical = false;
                        } else if (strcmp(d, "both") == 0) {
                            node->allow_horizontal = true;
                            node->allow_vertical = true;
                        } else {
                            node->allow_horizontal = false;
                            node->allow_vertical = true;
                        }
                        free(d);
                    }
                    scroll_dirty = true;
                } else if (key_equals(p, "content_width")) {
                    node->content_width = number_from_val(&p->value, 0.0);
                    scroll_dirty = true;
                } else if (key_equals(p, "content_height")) {
                    node->content_height = number_from_val(&p->value, 0.0);
                    scroll_dirty = true;
                } else if (key_equals(p, "scroll_x")) {
                    node->scroll_x = number_from_val(&p->value, 0.0);
                    scroll_dirty = true;
                } else if (key_equals(p, "scroll_y")) {
                    node->scroll_y = number_from_val(&p->value, 0.0);
                    scroll_dirty = true;
                }
                break;
            }
            case VITRO_PRIM_CANVAS: {
                if (key_equals(p, "commands")) {
                    free(node->commands_data);
                    node->commands_data = NULL;
                    node->commands_len = 0;
                    if (p->value.type == VITRO_VAL_BINARY && p->value.as.binary_val.data != NULL &&
                        p->value.as.binary_val.len > 0) {
                        node->commands_data = (uint8_t *)malloc(p->value.as.binary_val.len);
                        if (node->commands_data != NULL) {
                            memcpy(
                                node->commands_data,
                                p->value.as.binary_val.data,
                                p->value.as.binary_val.len
                            );
                            node->commands_len = p->value.as.binary_val.len;
                        }
                    }
                    paint_dirty = true;
                } else if (key_equals(p, "antialias")) {
                    node->antialias = bool_from_val(&p->value, true);
                    paint_dirty = true;
                }
                break;
            }
            default:
                break;
        }
    }

    if (font_dirty) {
        rebuild_node_font(node);
        paint_dirty = true;
    }

    if (scroll_dirty) {
        update_scroll_bars(node);
    }

    if (paint_dirty && node->hwnd != NULL) {
        InvalidateRect(node->hwnd, NULL, TRUE);
    }
}

static void handle_set_frame(
    vitro_win32_driver_t *driver,
    uint32_t node_id,
    float x,
    float y,
    float w,
    float h
) {
    vitro_win32_node_t *node = find_node(driver, node_id);
    if (node == NULL || node->hwnd == NULL) {
        return;
    }

    node->frame_x = isfinite(x) ? x : 0.0f;
    node->frame_y = isfinite(y) ? y : 0.0f;
    node->frame_w = (w > 0.0f && isfinite(w)) ? w : 0.0f;
    node->frame_h = (h > 0.0f && isfinite(h)) ? h : 0.0f;

    UINT dpi = get_hwnd_dpi(node->hwnd);
    int px_w = dip_to_px(node->frame_w, dpi);
    int px_h = dip_to_px(node->frame_h, dpi);

    if (node->primitive == VITRO_PRIM_WINDOW) {
        RECT win_rc = {0, 0, px_w, px_h};
        DWORD style = (DWORD)GetWindowLongPtrW(node->hwnd, GWL_STYLE);
        AdjustWindowRectEx(&win_rc, style, FALSE, 0);
        node->suppress_resize = true;
        SetWindowPos(
            node->hwnd,
            NULL,
            0,
            0,
            win_rc.right - win_rc.left,
            win_rc.bottom - win_rc.top,
            SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE
        );
        node->suppress_resize = false;
        return;
    }

    int px_x = dip_to_px(node->frame_x, dpi);
    int px_y = dip_to_px(node->frame_y, dpi);
    MoveWindow(node->hwnd, px_x, px_y, px_w, px_h, TRUE);
}

static void handle_insert_child(
    vitro_win32_driver_t *driver,
    uint32_t parent_id,
    uint32_t child_id,
    uint32_t index
) {
    (void)index;
    vitro_win32_node_t *parent = find_node(driver, parent_id);
    vitro_win32_node_t *child = find_node(driver, child_id);
    if (parent == NULL || child == NULL || parent->hwnd == NULL || child->hwnd == NULL) {
        return;
    }

    SetParent(child->hwnd, parent->hwnd);
    child->parent_hwnd = parent->hwnd;
}

static void handle_remove_node(
    vitro_win32_driver_t *driver,
    uint32_t parent_id,
    uint32_t child_id
) {
    vitro_win32_node_t *parent = find_node(driver, parent_id);
    vitro_win32_node_t *child = find_node(driver, child_id);
    if (child == NULL || child->hwnd == NULL) {
        return;
    }
    if (parent == NULL || child->parent_hwnd == parent->hwnd) {
        SetParent(child->hwnd, HWND_MESSAGE);
        child->parent_hwnd = NULL;
    }
}

static void handle_destroy_node(vitro_win32_driver_t *driver, uint32_t node_id) {
    vitro_win32_node_t **cur = &driver->nodes_head;
    while (*cur != NULL) {
        if ((*cur)->node_id == node_id) {
            vitro_win32_node_t *victim = *cur;
            *cur = victim->next;

            if (victim->hwnd != NULL) {
                if (victim->orig_edit_proc != NULL) {
                    SetWindowLongPtrW(
                        victim->hwnd, GWLP_WNDPROC, (LONG_PTR)victim->orig_edit_proc
                    );
                }
                SetWindowLongPtrW(victim->hwnd, GWLP_USERDATA, 0);
                DestroyWindow(victim->hwnd);
                victim->hwnd = NULL;
            }
            if (victim->hfont != NULL) {
                DeleteObject(victim->hfont);
            }
            if (victim->hbitmap != NULL) {
                DeleteObject(victim->hbitmap);
            }
            if (victim->hicon != NULL) {
                DestroyIcon(victim->hicon);
            }
            free(victim->font_family);
            free(victim->text_content);
            free(victim->placeholder_text);
            free(victim->a11y_label);
            free(victim->symbol_glyph);
            free(victim->symbol_fallback_glyph);
            free(victim->commands_data);
            free(victim);
            return;
        }
        cur = &(*cur)->next;
    }
}

static void handle_commit_batch(vitro_win32_driver_t *driver) {
    for (vitro_win32_node_t *n = driver->nodes_head; n != NULL; n = n->next) {
        if (n->primitive == VITRO_PRIM_WINDOW && n->hwnd != NULL && n->visible && !n->has_shown) {
            n->has_shown = true;
            ShowWindow(n->hwnd, SW_SHOW);
            UpdateWindow(n->hwnd);
        }
    }
}

static int win32_op_cb(const vitro_op_t *op, void *userdata) {
    vitro_win32_driver_t *driver = (vitro_win32_driver_t *)userdata;
    switch (op->type) {
        case VITRO_OP_CREATE_NODE:
            handle_create_node(driver, op->as.create_node.node_id, op->as.create_node.primitive);
            break;
        case VITRO_OP_UPDATE_PROPS:
            handle_update_props(
                driver,
                op->as.update_props.node_id,
                op->as.update_props.props,
                op->as.update_props.prop_count
            );
            break;
        case VITRO_OP_SET_FRAME:
            handle_set_frame(
                driver,
                op->as.set_frame.node_id,
                op->as.set_frame.x,
                op->as.set_frame.y,
                op->as.set_frame.w,
                op->as.set_frame.h
            );
            break;
        case VITRO_OP_INSERT_CHILD:
            handle_insert_child(
                driver,
                op->as.insert_child.parent_id,
                op->as.insert_child.child_id,
                op->as.insert_child.index
            );
            break;
        case VITRO_OP_REMOVE_NODE:
            handle_remove_node(
                driver, op->as.remove_node.parent_id, op->as.remove_node.child_id
            );
            break;
        case VITRO_OP_DESTROY_NODE:
            handle_destroy_node(driver, op->as.destroy_node.node_id);
            break;
        case VITRO_OP_COMMIT_BATCH:
            handle_commit_batch(driver);
            break;
    }
    return 0;
}

/* --- Public API --- */

vitro_win32_driver_t *vitro_win32_driver_new(
    HINSTANCE hinstance,
    vitro_event_cb callback,
    void *userdata
) {
    vitro_win32_driver_t *driver = (vitro_win32_driver_t *)calloc(1, sizeof(vitro_win32_driver_t));
    if (driver == NULL) {
        return NULL;
    }
    driver->hinstance = (hinstance != NULL) ? hinstance : GetModuleHandleW(NULL);
    driver->callback = callback;
    driver->userdata = userdata;
    return driver;
}

void vitro_win32_driver_free(vitro_win32_driver_t *driver) {
    if (driver == NULL) {
        return;
    }
    while (driver->nodes_head != NULL) {
        handle_destroy_node(driver, driver->nodes_head->node_id);
    }
    free(driver);
}

int vitro_win32_apply_batch(
    vitro_win32_driver_t *driver,
    const uint8_t *buf,
    size_t len
) {
    if (driver == NULL) {
        return VITRO_ERR_NULL_ARG;
    }
    return vitro_protocol_decode_batch(buf, len, win32_op_cb, driver);
}
