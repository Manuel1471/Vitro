#include "gtk4_driver.h"
#include "../vitro_driver.h"
#include "../vitro_protocol.h"

#include <cairo.h>
#include <gdk/gdk.h>
#include <glib.h>
#include <gtk/gtk.h>
#include <math.h>
#include <pango/pangocairo.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef enum vitro_image_fit {
    VITRO_IMAGE_FIT_CONTAIN = 0,
    VITRO_IMAGE_FIT_COVER = 1,
    VITRO_IMAGE_FIT_FILL = 2,
    VITRO_IMAGE_FIT_NONE = 3
} vitro_image_fit_t;

typedef struct vitro_gtk_node {
    uint32_t node_id;
    vitro_primitive_t primitive;
    GtkWidget *widget;
    GtkWidget *container_widget;
    GtkCssProvider *css_provider;
    bool css_attached;
    char css_class[32];

    bool visible;
    bool has_shown;
    bool suppress_resize;
    bool suppress_change;
    bool suppress_scroll;

    /* Visual/CSS state */
    bool has_bg_color;
    vitro_rgba_t bg_color;
    bool has_bg_gradient;
    double gradient_angle;
    vitro_rgba_t gradient_stops[8];
    size_t gradient_stop_count;
    char *vibrancy;
    bool has_border_color;
    vitro_rgba_t border_color;
    double border_width;
    double border_radius;
    bool has_focus_ring_color;
    vitro_rgba_t focus_ring_color;
    bool has_shadow_opacity;
    double shadow_opacity;
    bool has_shadow_radius;
    double shadow_radius;
    bool has_shadow_offset_y;
    double shadow_offset_y;
    double animate_ms;
    bool has_text_color;
    vitro_rgba_t text_color;

    /* Font state */
    char *font_family;
    double font_size;
    uint8_t font_weight;
    bool tabular_nums;
    bool has_letter_spacing;
    double letter_spacing;
    bool text_ellipsis;

    /* TextInput state */
    bool is_secure;
    bool is_disabled;
    int max_length;
    bool has_explicit_title;

    /* Image / Symbol state */
    GtkWidget *picture_widget;
    GtkWidget *image_widget;
    bool using_symbol;
    bool has_symbol_color;
    vitro_rgba_t symbol_color;
    vitro_image_fit_t fit_mode;

    /* ScrollView state */
    double content_width;
    double content_height;
    bool allow_horizontal;
    bool allow_vertical;
    bool show_scrollbars;

    /* Canvas state */
    uint8_t *commands_data;
    size_t commands_len;
    bool antialias;

    /* Window resize tracking */
    int last_win_w;
    int last_win_h;

    /* Back-pointer */
    vitro_gtk4_driver_t *driver;
} vitro_gtk_node_t;

struct vitro_gtk4_driver {
    vitro_event_cb callback;
    void *userdata;
    GHashTable *nodes;
    GPtrArray *windows_to_show;
};

/* --- Helpers --- */

static void emit_event(vitro_gtk4_driver_t *driver, const vitro_event_t *ev) {
    if (driver != NULL && driver->callback != NULL && ev != NULL) {
        driver->callback(ev, driver->userdata);
    }
}

static bool key_equals(const vitro_prop_t *prop, const char *lit) {
    size_t len = strlen(lit);
    return (prop->key_len == len && prop->key != NULL && memcmp(prop->key, lit, len) == 0);
}

static char *dup_string_from_val(const vitro_val_t *val) {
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
        char *s = dup_string_from_val(val);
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

static int css_font_weight_num(uint8_t w) {
    switch (w) {
        case VITRO_FONT_WEIGHT_BOLD:
            return 700;
        case VITRO_FONT_WEIGHT_SEMIBOLD:
            return 600;
        case VITRO_FONT_WEIGHT_MEDIUM:
            return 500;
        case VITRO_FONT_WEIGHT_LIGHT:
            return 300;
        case VITRO_FONT_WEIGHT_REGULAR:
        default:
            return 400;
    }
}

static uint8_t modifiers_from_gdk(GdkModifierType state) {
    uint8_t mods = 0;
    if (state & GDK_SHIFT_MASK) {
        mods |= VITRO_MOD_SHIFT;
    }
    if (state & GDK_CONTROL_MASK) {
        mods |= VITRO_MOD_CTRL;
    }
    if (state & GDK_ALT_MASK) {
        mods |= VITRO_MOD_ALT;
    }
    if (state & GDK_SUPER_MASK) {
        mods |= VITRO_MOD_SUPER;
    }
    return mods;
}

static uint8_t button_from_gtk(guint button) {
    switch (button) {
        case 1:
            return VITRO_BUTTON_PRIMARY;
        case 3:
            return VITRO_BUTTON_SECONDARY;
        case 2:
            return VITRO_BUTTON_MIDDLE;
        default:
            return VITRO_BUTTON_NONE;
    }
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

static const char *map_sf_symbol_to_icon_name(const char *symbol) {
    if (symbol == NULL) {
        return NULL;
    }
    static const struct {
        const char *sf;
        const char *xdg;
    } k_symbol_map[] = {
        {"magnifyingglass", "system-search-symbolic"},
        {"plus.circle.fill", "list-add-symbolic"},
        {"plus.circle", "list-add-symbolic"},
        {"plus", "list-add-symbolic"},
        {"cpu", "computer-symbolic"},
        {"checkmark.circle.fill", "emblem-ok-symbolic"},
        {"checkmark.circle", "emblem-ok-symbolic"},
        {"checkmark", "emblem-ok-symbolic"},
        {"trash", "user-trash-symbolic"},
        {"trash.fill", "user-trash-symbolic"},
        {"gearshape", "emblem-system-symbolic"},
        {"gearshape.fill", "emblem-system-symbolic"},
        {"waveform.path.ecg", "utilities-system-monitor-symbolic"},
        {"tablecells", "view-grid-symbolic"},
        {"slider.horizontal.3", "preferences-other-symbolic"},
        {"bolt.shield.fill", "security-high-symbolic"},
        {"ladybug", "applications-debugging-symbolic"},
        {"ladybug.fill", "applications-debugging-symbolic"},
        {"xmark", "window-close-symbolic"},
        {"xmark.circle.fill", "window-close-symbolic"},
        {"chevron.right", "go-next-symbolic"},
        {"chevron.left", "go-previous-symbolic"},
        {"chevron.down", "go-down-symbolic"},
        {"chevron.up", "go-up-symbolic"},
        {"arrow.clockwise", "view-refresh-symbolic"},
        {"folder", "folder-symbolic"},
        {"folder.fill", "folder-symbolic"},
        {"doc.text", "text-x-generic-symbolic"},
        {"info.circle", "dialog-information-symbolic"},
        {"exclamationmark.triangle.fill", "dialog-warning-symbolic"},
    };
    for (size_t i = 0; i < sizeof(k_symbol_map) / sizeof(k_symbol_map[0]); i++) {
        if (strcmp(symbol, k_symbol_map[i].sf) == 0) {
            return k_symbol_map[i].xdg;
        }
    }
    return symbol;
}

static void update_label_pango_attrs(vitro_gtk_node_t *node) {
    if (node == NULL || node->primitive != VITRO_PRIM_TEXT || node->widget == NULL) {
        return;
    }
    if (!node->tabular_nums && !node->has_letter_spacing) {
        gtk_label_set_attributes(GTK_LABEL(node->widget), NULL);
        return;
    }
    PangoAttrList *attrs = pango_attr_list_new();
    if (node->tabular_nums) {
        pango_attr_list_insert(attrs, pango_attr_font_features_new("tnum=1"));
    }
    if (node->has_letter_spacing) {
        int spacing = (int)llround(node->letter_spacing * PANGO_SCALE);
        pango_attr_list_insert(attrs, pango_attr_letter_spacing_new(spacing));
    }
    gtk_label_set_attributes(GTK_LABEL(node->widget), attrs);
    pango_attr_list_unref(attrs);
}

static void update_node_css(vitro_gtk_node_t *node) {
    if (node == NULL || node->widget == NULL) {
        return;
    }

    GString *css = g_string_new(NULL);
    g_string_append_printf(css, ".%s {\n", node->css_class);

    bool has_vibrancy =
        (node->vibrancy != NULL && node->vibrancy[0] != '\0' &&
         strcmp(node->vibrancy, "none") != 0);

    if (node->has_bg_gradient && node->primitive != VITRO_PRIM_CANVAS &&
        node->gradient_stop_count >= 2) {
        g_string_append_printf(
            css, "  background-image: linear-gradient(%.2fdeg", node->gradient_angle
        );
        for (size_t i = 0; i < node->gradient_stop_count; i++) {
            vitro_rgba_t s = node->gradient_stops[i];
            g_string_append_printf(
                css, ", rgba(%u, %u, %u, %.4f)", s.r, s.g, s.b, s.a / 255.0
            );
        }
        g_string_append(css, ");\n");
    }

    if (has_vibrancy && node->primitive != VITRO_PRIM_CANVAS) {
        if (node->has_bg_color) {
            double alpha = node->bg_color.a / 255.0;
            if (alpha > 0.86) {
                alpha = 0.86;
            }
            g_string_append_printf(
                css,
                "  background-color: rgba(%u, %u, %u, %.4f);\n",
                node->bg_color.r,
                node->bg_color.g,
                node->bg_color.b,
                alpha
            );
        } else if (strcmp(node->vibrancy, "hud") == 0 ||
                   strcmp(node->vibrancy, "popover") == 0) {
            g_string_append(css, "  background-color: rgba(30, 32, 38, 0.84);\n");
        } else {
            g_string_append(css, "  background-color: rgba(244, 245, 248, 0.88);\n");
        }
    } else if (node->has_bg_color && node->primitive != VITRO_PRIM_CANVAS) {
        g_string_append_printf(
            css,
            "  background-color: rgba(%u, %u, %u, %.4f);\n",
            node->bg_color.r,
            node->bg_color.g,
            node->bg_color.b,
            node->bg_color.a / 255.0
        );
    }

    if (node->border_width > 0.0) {
        vitro_rgba_t bc = node->has_border_color ? node->border_color : (vitro_rgba_t){0, 0, 0, 255};
        g_string_append_printf(
            css,
            "  border: %.2fpx solid rgba(%u, %u, %u, %.4f);\n",
            node->border_width,
            bc.r,
            bc.g,
            bc.b,
            bc.a / 255.0
        );
    }

    if (node->border_radius > 0.0) {
        g_string_append_printf(css, "  border-radius: %.2fpx;\n", node->border_radius);
    }

    if (node->has_shadow_opacity || node->has_shadow_radius || node->has_shadow_offset_y) {
        double sop = node->has_shadow_opacity ? node->shadow_opacity : 0.12;
        double sr = node->has_shadow_radius ? node->shadow_radius : 6.0;
        double soy = node->has_shadow_offset_y ? node->shadow_offset_y : 2.0;
        if (sop > 0.0) {
            g_string_append_printf(
                css,
                "  box-shadow: 0px %.2fpx %.2fpx rgba(0, 0, 0, %.4f);\n",
                soy,
                sr,
                sop
            );
        }
    }

    if (node->animate_ms > 0.0) {
        g_string_append_printf(
            css,
            "  transition: background-color %.0fms ease-in-out, opacity %.0fms ease-in-out;\n",
            node->animate_ms,
            node->animate_ms
        );
    }

    if (node->has_text_color) {
        g_string_append_printf(
            css,
            "  color: rgba(%u, %u, %u, %.4f);\n",
            node->text_color.r,
            node->text_color.g,
            node->text_color.b,
            node->text_color.a / 255.0
        );
    } else if (node->primitive == VITRO_PRIM_IMAGE && node->has_symbol_color) {
        g_string_append_printf(
            css,
            "  color: rgba(%u, %u, %u, %.4f);\n",
            node->symbol_color.r,
            node->symbol_color.g,
            node->symbol_color.b,
            node->symbol_color.a / 255.0
        );
    }

    if (node->primitive == VITRO_PRIM_TEXT || node->primitive == VITRO_PRIM_TEXT_INPUT) {
        if (node->font_family != NULL && node->font_family[0] != '\0' &&
            strcmp(node->font_family, "system") != 0) {
            g_string_append_printf(css, "  font-family: \"%s\", sans-serif;\n", node->font_family);
        }
        if (node->font_size > 0.0) {
            g_string_append_printf(css, "  font-size: %.2fpx;\n", node->font_size);
        }
        g_string_append_printf(css, "  font-weight: %d;\n", css_font_weight_num(node->font_weight));
#if GTK_CHECK_VERSION(4, 6, 0)
        if (node->tabular_nums) {
            g_string_append(css, "  font-variant-numeric: tabular-nums;\n");
        }
        if (node->has_letter_spacing) {
            g_string_append_printf(css, "  letter-spacing: %.2fpx;\n", node->letter_spacing);
        }
#endif
    }

    g_string_append(css, "}\n");

    if (node->primitive == VITRO_PRIM_IMAGE && node->has_symbol_color) {
        g_string_append_printf(
            css,
            ".%s image {\n  color: rgba(%u, %u, %u, %.4f);\n}\n",
            node->css_class,
            node->symbol_color.r,
            node->symbol_color.g,
            node->symbol_color.b,
            node->symbol_color.a / 255.0
        );
    }

    if (node->has_focus_ring_color) {
        g_string_append_printf(
            css,
            ".%s:focus, .%s:focus-within {\n"
            "  outline-color: rgba(%u, %u, %u, %.4f);\n"
            "  outline-style: solid;\n"
            "  outline-width: 2px;\n"
            "  outline-offset: 1px;\n"
            "  border-color: rgba(%u, %u, %u, %.4f);\n"
            "}\n",
            node->css_class,
            node->css_class,
            node->focus_ring_color.r,
            node->focus_ring_color.g,
            node->focus_ring_color.b,
            node->focus_ring_color.a / 255.0,
            node->focus_ring_color.r,
            node->focus_ring_color.g,
            node->focus_ring_color.b,
            node->focus_ring_color.a / 255.0
        );
    }

    if (node->css_provider == NULL) {
        node->css_provider = gtk_css_provider_new();
    }

#if GTK_CHECK_VERSION(4, 12, 0)
    gtk_css_provider_load_from_string(node->css_provider, css->str);
#else
    gtk_css_provider_load_from_data(node->css_provider, css->str, (gssize)css->len);
#endif

    if (!node->css_attached) {
        GdkDisplay *display = gtk_widget_get_display(node->widget);
        if (display != NULL) {
            gtk_style_context_add_provider_for_display(
                display,
                GTK_STYLE_PROVIDER(node->css_provider),
                GTK_STYLE_PROVIDER_PRIORITY_APPLICATION
            );
            node->css_attached = true;
        }
    }

    g_string_free(css, TRUE);
}

/* --- Event Callbacks --- */

static void on_gesture_pressed(
    GtkGestureClick *gesture,
    int n_press,
    double x,
    double y,
    gpointer user_data
) {
    (void)n_press;
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    if (node == NULL || node->driver == NULL) {
        return;
    }

    guint btn = gtk_gesture_single_get_current_button(GTK_GESTURE_SINGLE(gesture));
    GdkModifierType mods = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(gesture));

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_POINTER_DOWN;
    ev.node_id = node->node_id;
    ev.as.pointer.x = (float)x;
    ev.as.pointer.y = (float)y;
    ev.as.pointer.button = button_from_gtk(btn);
    ev.as.pointer.modifiers = modifiers_from_gdk(mods);
    emit_event(node->driver, &ev);
}

static void on_gesture_released(
    GtkGestureClick *gesture,
    int n_press,
    double x,
    double y,
    gpointer user_data
) {
    (void)n_press;
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    if (node == NULL || node->driver == NULL) {
        return;
    }

    guint btn = gtk_gesture_single_get_current_button(GTK_GESTURE_SINGLE(gesture));
    GdkModifierType mods = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(gesture));

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_POINTER_UP;
    ev.node_id = node->node_id;
    ev.as.pointer.x = (float)x;
    ev.as.pointer.y = (float)y;
    ev.as.pointer.button = button_from_gtk(btn);
    ev.as.pointer.modifiers = modifiers_from_gdk(mods);
    emit_event(node->driver, &ev);
}

static void on_motion(
    GtkEventControllerMotion *controller,
    double x,
    double y,
    gpointer user_data
) {
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    if (node == NULL || node->driver == NULL) {
        return;
    }

    GdkModifierType mods = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(controller));
    uint8_t button = VITRO_BUTTON_NONE;
    if (mods & GDK_BUTTON1_MASK) button = VITRO_BUTTON_PRIMARY;
    else if (mods & GDK_BUTTON3_MASK) button = VITRO_BUTTON_SECONDARY;
    else if (mods & GDK_BUTTON2_MASK) button = VITRO_BUTTON_MIDDLE;

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_POINTER_MOVE;
    ev.node_id = node->node_id;
    ev.as.pointer.x = (float)x;
    ev.as.pointer.y = (float)y;
    ev.as.pointer.button = button;
    ev.as.pointer.modifiers = modifiers_from_gdk(mods);
    emit_event(node->driver, &ev);
}

static void dispatch_key_event(
    vitro_gtk_node_t *node,
    vitro_event_type_t type,
    guint keyval,
    guint keycode,
    GdkModifierType state
) {
    if (node == NULL || node->driver == NULL) {
        return;
    }

    char utf8[8];
    int utf8_len = 0;
    gunichar ch = gdk_keyval_to_unicode(keyval);
    if (ch != 0 && g_unichar_isprint(ch)) {
        utf8_len = g_unichar_to_utf8(ch, utf8);
    }

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.node_id = node->node_id;
    ev.as.key.key_code = (uint32_t)keycode;
    ev.as.key.modifiers = modifiers_from_gdk(state);
    ev.as.key.text = (utf8_len > 0) ? utf8 : "";
    ev.as.key.text_len = (uint16_t)utf8_len;
    emit_event(node->driver, &ev);
}

static gboolean on_key_pressed(
    GtkEventControllerKey *controller,
    guint keyval,
    guint keycode,
    GdkModifierType state,
    gpointer user_data
) {
    (void)controller;
    dispatch_key_event((vitro_gtk_node_t *)user_data, VITRO_EVENT_KEY_DOWN, keyval, keycode, state);
    return FALSE;
}

static void on_key_released(
    GtkEventControllerKey *controller,
    guint keyval,
    guint keycode,
    GdkModifierType state,
    gpointer user_data
) {
    (void)controller;
    dispatch_key_event((vitro_gtk_node_t *)user_data, VITRO_EVENT_KEY_UP, keyval, keycode, state);
}

static void on_entry_changed(GtkEditable *editable, gpointer user_data) {
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    if (node == NULL || node->driver == NULL || node->suppress_change) {
        return;
    }

    const char *text = gtk_editable_get_text(editable);
    if (text == NULL) {
        text = "";
    }

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_TEXT_CHANGED;
    ev.node_id = node->node_id;
    ev.as.text_changed.text = text;
    ev.as.text_changed.text_len = (uint32_t)strlen(text);
    emit_event(node->driver, &ev);
}

static void on_focus_enter(GtkEventControllerFocus *controller, gpointer user_data) {
    (void)controller;
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    if (node == NULL || node->driver == NULL) {
        return;
    }

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_FOCUS_CHANGED;
    ev.node_id = node->node_id;
    ev.as.focus_changed.focused = true;
    emit_event(node->driver, &ev);
}

static void on_focus_leave(GtkEventControllerFocus *controller, gpointer user_data) {
    (void)controller;
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    if (node == NULL || node->driver == NULL) {
        return;
    }

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_FOCUS_CHANGED;
    ev.node_id = node->node_id;
    ev.as.focus_changed.focused = false;
    emit_event(node->driver, &ev);
}

static void on_scroll_adjustment_changed(GtkAdjustment *adj, gpointer user_data) {
    (void)adj;
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    if (node == NULL || node->driver == NULL || node->suppress_scroll) {
        return;
    }

    GtkScrolledWindow *sw = GTK_SCROLLED_WINDOW(node->widget);
    GtkAdjustment *hadj = gtk_scrolled_window_get_hadjustment(sw);
    GtkAdjustment *vadj = gtk_scrolled_window_get_vadjustment(sw);

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_SCROLL;
    ev.node_id = node->node_id;
    ev.as.scroll.scroll_x = (hadj != NULL) ? (float)gtk_adjustment_get_value(hadj) : 0.0f;
    ev.as.scroll.scroll_y = (vadj != NULL) ? (float)gtk_adjustment_get_value(vadj) : 0.0f;
    emit_event(node->driver, &ev);
}

static void on_window_surface_layout(
    GdkSurface *surface,
    int width,
    int height,
    gpointer user_data
) {
    (void)surface;
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    if (node == NULL || node->driver == NULL || node->suppress_resize) {
        return;
    }

    int w = gtk_widget_get_width(node->widget);
    int h = gtk_widget_get_height(node->widget);
    if (w <= 0) w = width;
    if (h <= 0) h = height;

    if (w == node->last_win_w && h == node->last_win_h) {
        return;
    }
    node->last_win_w = w;
    node->last_win_h = h;

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_WINDOW_RESIZE;
    ev.node_id = node->node_id;
    ev.as.window_resize.width = (float)w;
    ev.as.window_resize.height = (float)h;
    emit_event(node->driver, &ev);
}

static void on_window_realize(GtkWidget *widget, gpointer user_data) {
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    GtkNative *native = gtk_widget_get_native(widget);
    if (native != NULL) {
        GdkSurface *surface = gtk_native_get_surface(native);
        if (surface != NULL) {
            g_signal_connect(surface, "layout", G_CALLBACK(on_window_surface_layout), node);
        }
    }
}

static gboolean on_window_close_request(GtkWindow *win, gpointer user_data) {
    (void)win;
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    if (node != NULL && node->driver != NULL) {
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = VITRO_EVENT_WINDOW_CLOSE;
        ev.node_id = node->node_id;
        emit_event(node->driver, &ev);
    }
    return FALSE;
}

static void on_canvas_draw(
    GtkDrawingArea *area,
    cairo_t *cr,
    int width,
    int height,
    gpointer user_data
) {
    (void)area;
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)user_data;
    if (node == NULL) {
        return;
    }

    cairo_save(cr);
    cairo_set_antialias(cr, node->antialias ? CAIRO_ANTIALIAS_DEFAULT : CAIRO_ANTIALIAS_NONE);

    if (node->has_bg_color) {
        cairo_set_source_rgba(
            cr,
            node->bg_color.r / 255.0,
            node->bg_color.g / 255.0,
            node->bg_color.b / 255.0,
            node->bg_color.a / 255.0
        );
        cairo_rectangle(cr, 0.0, 0.0, (double)width, (double)height);
        cairo_fill(cr);
    }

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
                float x = read_f32_be(bytes + pos);
                float y = read_f32_be(bytes + pos + 4);
                float w = read_f32_be(bytes + pos + 8);
                float h = read_f32_be(bytes + pos + 12);
                if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h)) {
                    cairo_set_source_rgba(
                        cr,
                        bytes[pos + 16] / 255.0,
                        bytes[pos + 17] / 255.0,
                        bytes[pos + 18] / 255.0,
                        bytes[pos + 19] / 255.0
                    );
                    cairo_rectangle(cr, x, y, w, h);
                    cairo_fill(cr);
                }
                pos += 20;
            } else if (cmd == 0x02 && len - pos >= 24) {
                float x = read_f32_be(bytes + pos);
                float y = read_f32_be(bytes + pos + 4);
                float w = read_f32_be(bytes + pos + 8);
                float h = read_f32_be(bytes + pos + 12);
                float radius = read_f32_be(bytes + pos + 16);
                if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) && isfinite(radius)) {
                    double rx = (w < 0.0f) ? (double)x + (double)w : (double)x;
                    double ry = (h < 0.0f) ? (double)y + (double)h : (double)y;
                    double rw = fabs((double)w);
                    double rh = fabs((double)h);
                    double max_r = fmin(rw, rh) * 0.5;
                    double rad = fmax(0.0, fmin((double)radius, max_r));
                    cairo_set_source_rgba(
                        cr,
                        bytes[pos + 20] / 255.0,
                        bytes[pos + 21] / 255.0,
                        bytes[pos + 22] / 255.0,
                        bytes[pos + 23] / 255.0
                    );
                    if (rad > 0.0) {
                        cairo_new_sub_path(cr);
                        cairo_arc(cr, rx + rw - rad, ry + rad, rad, -G_PI_2, 0.0);
                        cairo_arc(cr, rx + rw - rad, ry + rh - rad, rad, 0.0, G_PI_2);
                        cairo_arc(cr, rx + rad, ry + rh - rad, rad, G_PI_2, G_PI);
                        cairo_arc(cr, rx + rad, ry + rad, rad, G_PI, 3.0 * G_PI_2);
                        cairo_close_path(cr);
                    } else {
                        cairo_rectangle(cr, rx, ry, rw, rh);
                    }
                    cairo_fill(cr);
                }
                pos += 24;
            } else if (cmd == 0x03 && len - pos >= 24) {
                float x = read_f32_be(bytes + pos);
                float y = read_f32_be(bytes + pos + 4);
                float w = read_f32_be(bytes + pos + 8);
                float h = read_f32_be(bytes + pos + 12);
                float lw = read_f32_be(bytes + pos + 16);
                if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) && isfinite(lw)) {
                    cairo_set_source_rgba(
                        cr,
                        bytes[pos + 20] / 255.0,
                        bytes[pos + 21] / 255.0,
                        bytes[pos + 22] / 255.0,
                        bytes[pos + 23] / 255.0
                    );
                    cairo_set_line_width(cr, fmax(0.0, (double)lw));
                    cairo_rectangle(cr, x, y, w, h);
                    cairo_stroke(cr);
                }
                pos += 24;
            } else if (cmd == 0x04 && len - pos >= 16) {
                float cx = read_f32_be(bytes + pos);
                float cy = read_f32_be(bytes + pos + 4);
                float r = read_f32_be(bytes + pos + 8);
                if (isfinite(cx) && isfinite(cy) && isfinite(r) && r >= 0.0f) {
                    cairo_set_source_rgba(
                        cr,
                        bytes[pos + 12] / 255.0,
                        bytes[pos + 13] / 255.0,
                        bytes[pos + 14] / 255.0,
                        bytes[pos + 15] / 255.0
                    );
                    cairo_new_sub_path(cr);
                    cairo_arc(cr, cx, cy, r, 0.0, 2.0 * G_PI);
                    cairo_close_path(cr);
                    cairo_fill(cr);
                }
                pos += 16;
            } else if (cmd == 0x05 && len - pos >= 24) {
                float x1 = read_f32_be(bytes + pos);
                float y1 = read_f32_be(bytes + pos + 4);
                float x2 = read_f32_be(bytes + pos + 8);
                float y2 = read_f32_be(bytes + pos + 12);
                float lw = read_f32_be(bytes + pos + 16);
                if (isfinite(x1) && isfinite(y1) && isfinite(x2) && isfinite(y2) && isfinite(lw)) {
                    cairo_set_source_rgba(
                        cr,
                        bytes[pos + 20] / 255.0,
                        bytes[pos + 21] / 255.0,
                        bytes[pos + 22] / 255.0,
                        bytes[pos + 23] / 255.0
                    );
                    cairo_set_line_width(cr, fmax(0.0, (double)lw));
                    cairo_move_to(cr, x1, y1);
                    cairo_line_to(cr, x2, y2);
                    cairo_stroke(cr);
                }
                pos += 24;
            } else if (cmd == 0x06 && len - pos >= 4) {
                uint8_t r = bytes[pos];
                uint8_t g = bytes[pos + 1];
                uint8_t b = bytes[pos + 2];
                uint8_t a = bytes[pos + 3];
                if (a < 255) {
                    cairo_save(cr);
                    cairo_set_operator(cr, CAIRO_OPERATOR_CLEAR);
                    cairo_rectangle(cr, 0.0, 0.0, (double)width, (double)height);
                    cairo_fill(cr);
                    cairo_restore(cr);
                }
                if (a > 0) {
                    cairo_set_source_rgba(cr, r / 255.0, g / 255.0, b / 255.0, a / 255.0);
                    cairo_rectangle(cr, 0.0, 0.0, (double)width, (double)height);
                    cairo_fill(cr);
                }
                pos += 4;
            } else {
                break;
            }
        }
    }

    cairo_restore(cr);
}

static void attach_pointer_and_key_controllers(vitro_gtk_node_t *node, GtkWidget *target) {
    GtkGesture *click = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click), 0);
    g_signal_connect(click, "pressed", G_CALLBACK(on_gesture_pressed), node);
    g_signal_connect(click, "released", G_CALLBACK(on_gesture_released), node);
    gtk_widget_add_controller(target, GTK_EVENT_CONTROLLER(click));

    GtkEventController *motion = gtk_event_controller_motion_new();
    g_signal_connect(motion, "motion", G_CALLBACK(on_motion), node);
    gtk_widget_add_controller(target, motion);

    GtkEventController *key = gtk_event_controller_key_new();
    g_signal_connect(key, "key-pressed", G_CALLBACK(on_key_pressed), node);
    g_signal_connect(key, "key-released", G_CALLBACK(on_key_released), node);
    gtk_widget_add_controller(target, key);
}

static void free_node(gpointer data) {
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)data;
    if (node == NULL) {
        return;
    }
    if (node->css_attached && node->css_provider != NULL && node->widget != NULL) {
        GdkDisplay *display = gtk_widget_get_display(node->widget);
        if (display != NULL) {
            gtk_style_context_remove_provider_for_display(
                display,
                GTK_STYLE_PROVIDER(node->css_provider)
            );
        }
    }
    if (node->css_provider != NULL) {
        g_object_unref(node->css_provider);
    }
    free(node->vibrancy);
    free(node->font_family);
    free(node->commands_data);
    free(node);
}

/* --- Operation Handlers --- */

static void handle_create_node(
    vitro_gtk4_driver_t *driver,
    uint32_t node_id,
    vitro_primitive_t prim
) {
    if (node_id == 0) {
        return;
    }

    vitro_gtk_node_t *node = (vitro_gtk_node_t *)calloc(1, sizeof(vitro_gtk_node_t));
    if (node == NULL) {
        return;
    }

    node->node_id = node_id;
    node->primitive = prim;
    node->visible = true;
    node->font_size = 14.0;
    node->font_weight = VITRO_FONT_WEIGHT_REGULAR;
    node->max_length = -1;
    node->fit_mode = VITRO_IMAGE_FIT_CONTAIN;
    node->allow_vertical = true;
    node->show_scrollbars = true;
    node->antialias = true;
    node->driver = driver;
    snprintf(node->css_class, sizeof(node->css_class), "vitro-node-%u", node_id);

    switch (prim) {
        case VITRO_PRIM_WINDOW: {
            GtkWidget *win = gtk_window_new();
            gtk_window_set_default_size(GTK_WINDOW(win), 800, 600);
            gtk_window_set_resizable(GTK_WINDOW(win), TRUE);

            const char *app_name = g_get_application_name();
            if (app_name != NULL && app_name[0] != '\0' &&
                strcmp(app_name, "vitro_linux_host") != 0) {
                gtk_window_set_title(GTK_WINDOW(win), app_name);
            }

            GtkWidget *root = gtk_fixed_new();
            gtk_window_set_child(GTK_WINDOW(win), root);

            g_signal_connect(win, "realize", G_CALLBACK(on_window_realize), node);
            g_signal_connect(win, "close-request", G_CALLBACK(on_window_close_request), node);
            attach_pointer_and_key_controllers(node, root);

            node->widget = win;
            node->container_widget = root;
            node->has_bg_color = true;
            node->bg_color = (vitro_rgba_t){255, 255, 255, 255};
            break;
        }
        case VITRO_PRIM_VIEW: {
            GtkWidget *fixed = gtk_fixed_new();
            attach_pointer_and_key_controllers(node, fixed);
            node->widget = fixed;
            node->container_widget = fixed;
            break;
        }
        case VITRO_PRIM_TEXT: {
            GtkWidget *label = gtk_label_new("");
            gtk_label_set_wrap(GTK_LABEL(label), TRUE);
            gtk_label_set_wrap_mode(GTK_LABEL(label), PANGO_WRAP_WORD_CHAR);
            gtk_label_set_xalign(GTK_LABEL(label), 0.0f);
            gtk_label_set_yalign(GTK_LABEL(label), 0.0f);
            attach_pointer_and_key_controllers(node, label);
            node->widget = label;
            break;
        }
        case VITRO_PRIM_TEXT_INPUT: {
            GtkWidget *entry = gtk_entry_new();
            g_signal_connect(entry, "changed", G_CALLBACK(on_entry_changed), node);

            GtkEventController *focus = gtk_event_controller_focus_new();
            g_signal_connect(focus, "enter", G_CALLBACK(on_focus_enter), node);
            g_signal_connect(focus, "leave", G_CALLBACK(on_focus_leave), node);
            gtk_widget_add_controller(entry, focus);

            attach_pointer_and_key_controllers(node, entry);
            node->widget = entry;
            break;
        }
        case VITRO_PRIM_IMAGE: {
            GtkWidget *stack = gtk_stack_new();
            GtkWidget *pic = gtk_picture_new();
            gtk_picture_set_can_shrink(GTK_PICTURE(pic), TRUE);
            gtk_widget_set_hexpand(pic, TRUE);
            gtk_widget_set_vexpand(pic, TRUE);

            GtkWidget *img = gtk_image_new();
            gtk_widget_set_hexpand(img, TRUE);
            gtk_widget_set_vexpand(img, TRUE);

            gtk_stack_add_child(GTK_STACK(stack), pic);
            gtk_stack_add_child(GTK_STACK(stack), img);
            gtk_stack_set_visible_child(GTK_STACK(stack), pic);

            attach_pointer_and_key_controllers(node, stack);
            node->widget = stack;
            node->picture_widget = pic;
            node->image_widget = img;
            break;
        }
        case VITRO_PRIM_SCROLL_VIEW: {
            GtkWidget *sw = gtk_scrolled_window_new();
            GtkWidget *doc = gtk_fixed_new();
            gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(sw), doc);
            gtk_scrolled_window_set_policy(
                GTK_SCROLLED_WINDOW(sw),
                GTK_POLICY_NEVER,
                GTK_POLICY_AUTOMATIC
            );

            GtkAdjustment *hadj = gtk_scrolled_window_get_hadjustment(GTK_SCROLLED_WINDOW(sw));
            GtkAdjustment *vadj = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(sw));
            if (hadj != NULL) {
                g_signal_connect(hadj, "value-changed", G_CALLBACK(on_scroll_adjustment_changed), node);
            }
            if (vadj != NULL) {
                g_signal_connect(vadj, "value-changed", G_CALLBACK(on_scroll_adjustment_changed), node);
            }

            attach_pointer_and_key_controllers(node, sw);
            node->widget = sw;
            node->container_widget = doc;
            break;
        }
        case VITRO_PRIM_CANVAS: {
            GtkWidget *da = gtk_drawing_area_new();
            gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(da), on_canvas_draw, node, NULL);
            attach_pointer_and_key_controllers(node, da);
            node->widget = da;
            break;
        }
    }

    if (node->widget != NULL) {
        gtk_widget_add_css_class(node->widget, node->css_class);
        if (node->primitive == VITRO_PRIM_WINDOW) {
            update_node_css(node);
        }
    }

    g_hash_table_insert(driver->nodes, GUINT_TO_POINTER(node_id), node);
}

static void update_scrolled_window_policy(vitro_gtk_node_t *node) {
    GtkScrolledWindow *sw = GTK_SCROLLED_WINDOW(node->widget);
    GtkPolicyType h = (node->show_scrollbars && node->allow_horizontal)
                          ? GTK_POLICY_AUTOMATIC
                          : GTK_POLICY_NEVER;
    GtkPolicyType v = (node->show_scrollbars && node->allow_vertical)
                          ? GTK_POLICY_AUTOMATIC
                          : GTK_POLICY_NEVER;
    gtk_scrolled_window_set_policy(sw, h, v);
}

static void apply_common_gtk_prop(vitro_gtk_node_t *node, const vitro_prop_t *p, bool *css_dirty) {
    if (key_equals(p, "animate_ms")) {
        double ms = number_from_val(&p->value, 0.0);
        node->animate_ms = (ms >= 0.0) ? ms : 0.0;
        *css_dirty = true;
    } else if (key_equals(p, "opacity")) {
        double op = number_from_val(&p->value, 1.0);
        if (op < 0.0) op = 0.0;
        if (op > 1.0) op = 1.0;
        gtk_widget_set_opacity(node->widget, op);
    } else if (key_equals(p, "visible")) {
        bool vis = bool_from_val(&p->value, true);
        node->visible = vis;
        gtk_widget_set_visible(node->widget, vis ? TRUE : FALSE);
    } else if (key_equals(p, "clip")) {
        bool clip = bool_from_val(&p->value, false);
        gtk_widget_set_overflow(node->widget, clip ? GTK_OVERFLOW_HIDDEN : GTK_OVERFLOW_VISIBLE);
    } else if (key_equals(p, "background_color")) {
        if (p->value.type == VITRO_VAL_RGBA) {
            node->has_bg_color = true;
            node->bg_color = p->value.as.rgba_val;
        } else {
            node->has_bg_color = false;
        }
        *css_dirty = true;
        if (node->primitive == VITRO_PRIM_CANVAS) {
            gtk_widget_queue_draw(node->widget);
        }
    } else if (key_equals(p, "vibrancy")) {
        free(node->vibrancy);
        node->vibrancy = dup_string_from_val(&p->value);
        *css_dirty = true;
    } else if (key_equals(p, "background_gradient")) {
        char *spec = dup_string_from_val(&p->value);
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
        *css_dirty = true;
    } else if (key_equals(p, "border_color")) {
        if (p->value.type == VITRO_VAL_RGBA) {
            node->has_border_color = true;
            node->border_color = p->value.as.rgba_val;
        } else {
            node->has_border_color = false;
        }
        *css_dirty = true;
    } else if (key_equals(p, "border_width")) {
        double bw = number_from_val(&p->value, 0.0);
        node->border_width = (bw >= 0.0) ? bw : 0.0;
        *css_dirty = true;
    } else if (key_equals(p, "border_radius")) {
        double br = number_from_val(&p->value, 0.0);
        node->border_radius = (br >= 0.0) ? br : 0.0;
        *css_dirty = true;
    } else if (key_equals(p, "focus_ring_color")) {
        if (p->value.type == VITRO_VAL_RGBA) {
            node->has_focus_ring_color = true;
            node->focus_ring_color = p->value.as.rgba_val;
        } else {
            node->has_focus_ring_color = false;
        }
        *css_dirty = true;
    } else if (key_equals(p, "shadow_opacity")) {
        if (p->value.type == VITRO_VAL_NIL) {
            node->has_shadow_opacity = false;
        } else {
            double sop = number_from_val(&p->value, 0.0);
            if (sop < 0.0) sop = 0.0;
            if (sop > 1.0) sop = 1.0;
            node->has_shadow_opacity = true;
            node->shadow_opacity = sop;
        }
        *css_dirty = true;
    } else if (key_equals(p, "shadow_radius")) {
        if (p->value.type == VITRO_VAL_NIL) {
            node->has_shadow_radius = false;
        } else {
            double sr = number_from_val(&p->value, 6.0);
            node->has_shadow_radius = true;
            node->shadow_radius = (sr >= 0.0) ? sr : 0.0;
        }
        *css_dirty = true;
    } else if (key_equals(p, "shadow_offset_y")) {
        if (p->value.type == VITRO_VAL_NIL) {
            node->has_shadow_offset_y = false;
        } else {
            node->has_shadow_offset_y = true;
            node->shadow_offset_y = number_from_val(&p->value, 2.0);
        }
        *css_dirty = true;
    } else if (key_equals(p, "a11y_label")) {
        char *lbl = dup_string_from_val(&p->value);
        gtk_accessible_update_property(
            GTK_ACCESSIBLE(node->widget),
            GTK_ACCESSIBLE_PROPERTY_LABEL,
            lbl ? lbl : "",
            -1
        );
        free(lbl);
    } else if (key_equals(p, "a11y_role")) {
        char *role = dup_string_from_val(&p->value);
        gtk_accessible_update_property(
            GTK_ACCESSIBLE(node->widget),
            GTK_ACCESSIBLE_PROPERTY_ROLE_DESCRIPTION,
            role ? role : "",
            -1
        );
        free(role);
    } else if (key_equals(p, "tooltip")) {
        char *tip = dup_string_from_val(&p->value);
        gtk_widget_set_tooltip_text(
            node->widget,
            (tip != NULL && tip[0] != '\0') ? tip : NULL
        );
        free(tip);
    }
}

static void handle_update_props(
    vitro_gtk4_driver_t *driver,
    uint32_t node_id,
    const vitro_prop_t *props,
    uint16_t count
) {
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)g_hash_table_lookup(
        driver->nodes, GUINT_TO_POINTER(node_id)
    );
    if (node == NULL || props == NULL) {
        return;
    }

    bool css_dirty = false;
    bool pango_dirty = false;
    bool scroll_dirty = false;

    for (uint16_t i = 0; i < count; i++) {
        const vitro_prop_t *p = &props[i];

        if (node->primitive == VITRO_PRIM_WINDOW) {
            if (key_equals(p, "title")) {
                char *t = dup_string_from_val(&p->value);
                if (t != NULL) {
                    node->has_explicit_title = true;
                    gtk_window_set_title(GTK_WINDOW(node->widget), t);
                    free(t);
                }
            } else if (key_equals(p, "app_name")) {
                char *name = dup_string_from_val(&p->value);
                if (name != NULL && name[0] != '\0') {
                    g_set_application_name(name);
                    if (!node->has_explicit_title) {
                        gtk_window_set_title(GTK_WINDOW(node->widget), name);
                    }
                }
                free(name);
            } else if (key_equals(p, "app_icon")) {
                char *icon = dup_string_from_val(&p->value);
                if (icon != NULL && icon[0] != '\0') {
                    const char *resolved = icon;
                    char *sf_buf = NULL;
                    if (strncmp(icon, "sf:", 3) == 0) {
                        const char *rest = icon + 3;
                        const char *colon = strchr(rest, ':');
                        size_t sym_len = (colon != NULL) ? (size_t)(colon - rest) : strlen(rest);
                        sf_buf = (char *)malloc(sym_len + 1);
                        if (sf_buf != NULL) {
                            memcpy(sf_buf, rest, sym_len);
                            sf_buf[sym_len] = '\0';
                            resolved = map_sf_symbol_to_icon_name(sf_buf);
                        }
                    }
                    gtk_window_set_icon_name(GTK_WINDOW(node->widget), resolved);
                    free(sf_buf);
                }
                free(icon);
            } else if (key_equals(p, "resizable")) {
                gtk_window_set_resizable(GTK_WINDOW(node->widget), bool_from_val(&p->value, true));
            } else if (key_equals(p, "visible")) {
                bool vis = bool_from_val(&p->value, true);
                node->visible = vis;
                if (vis) {
                    g_ptr_array_add(driver->windows_to_show, node);
                } else {
                    gtk_widget_set_visible(node->widget, FALSE);
                }
            } else {
                apply_common_gtk_prop(node, p, &css_dirty);
            }
            continue;
        }

        apply_common_gtk_prop(node, p, &css_dirty);

        switch (node->primitive) {
            case VITRO_PRIM_TEXT: {
                if (key_equals(p, "content")) {
                    char *s = dup_string_from_val(&p->value);
                    gtk_label_set_text(GTK_LABEL(node->widget), s ? s : "");
                    free(s);
                } else if (key_equals(p, "font_family")) {
                    free(node->font_family);
                    node->font_family = dup_string_from_val(&p->value);
                    css_dirty = true;
                } else if (key_equals(p, "font_size")) {
                    node->font_size = number_from_val(&p->value, 14.0);
                    css_dirty = true;
                } else if (key_equals(p, "font_weight")) {
                    node->font_weight = parse_font_weight(&p->value);
                    css_dirty = true;
                } else if (key_equals(p, "tabular_nums")) {
                    node->tabular_nums = bool_from_val(&p->value, false);
                    css_dirty = true;
                    pango_dirty = true;
                } else if (key_equals(p, "letter_spacing")) {
                    if (p->value.type == VITRO_VAL_NIL) {
                        node->has_letter_spacing = false;
                        node->letter_spacing = 0.0;
                    } else {
                        node->has_letter_spacing = true;
                        node->letter_spacing = number_from_val(&p->value, 0.0);
                    }
                    css_dirty = true;
                    pango_dirty = true;
                } else if (key_equals(p, "text_overflow")) {
                    char *ov = dup_string_from_val(&p->value);
                    if (ov != NULL && strcmp(ov, "ellipsis") == 0) {
                        node->text_ellipsis = true;
                        gtk_label_set_ellipsize(GTK_LABEL(node->widget), PANGO_ELLIPSIZE_END);
                    } else {
                        node->text_ellipsis = false;
                        gtk_label_set_ellipsize(GTK_LABEL(node->widget), PANGO_ELLIPSIZE_NONE);
                    }
                    free(ov);
                } else if (key_equals(p, "color")) {
                    if (p->value.type == VITRO_VAL_RGBA) {
                        node->has_text_color = true;
                        node->text_color = p->value.as.rgba_val;
                    } else {
                        node->has_text_color = false;
                    }
                    css_dirty = true;
                } else if (key_equals(p, "align")) {
                    char *a = dup_string_from_val(&p->value);
                    if (a != NULL) {
                        if (strcmp(a, "center") == 0) {
                            gtk_label_set_xalign(GTK_LABEL(node->widget), 0.5f);
                            gtk_label_set_justify(GTK_LABEL(node->widget), GTK_JUSTIFY_CENTER);
                        } else if (strcmp(a, "right") == 0) {
                            gtk_label_set_xalign(GTK_LABEL(node->widget), 1.0f);
                            gtk_label_set_justify(GTK_LABEL(node->widget), GTK_JUSTIFY_RIGHT);
                        } else {
                            gtk_label_set_xalign(GTK_LABEL(node->widget), 0.0f);
                            gtk_label_set_justify(GTK_LABEL(node->widget), GTK_JUSTIFY_LEFT);
                        }
                        free(a);
                    }
                } else if (key_equals(p, "max_lines")) {
                    if (p->value.type == VITRO_VAL_INT64 && p->value.as.int64_val > 0) {
                        gtk_label_set_lines(GTK_LABEL(node->widget), (int)p->value.as.int64_val);
                    } else {
                        gtk_label_set_lines(GTK_LABEL(node->widget), -1);
                    }
                } else if (key_equals(p, "selectable")) {
                    gtk_label_set_selectable(
                        GTK_LABEL(node->widget), bool_from_val(&p->value, false) ? TRUE : FALSE
                    );
                }
                break;
            }
            case VITRO_PRIM_TEXT_INPUT: {
                if (key_equals(p, "value")) {
                    char *v = dup_string_from_val(&p->value);
                    const char *next = v ? v : "";
                    const char *cur = gtk_editable_get_text(GTK_EDITABLE(node->widget));
                    if (cur == NULL || strcmp(cur, next) != 0) {
                        node->suppress_change = true;
                        gtk_editable_set_text(GTK_EDITABLE(node->widget), next);
                        node->suppress_change = false;
                    }
                    free(v);
                } else if (key_equals(p, "placeholder")) {
                    char *ph = dup_string_from_val(&p->value);
                    gtk_entry_set_placeholder_text(GTK_ENTRY(node->widget), ph ? ph : "");
                    free(ph);
                } else if (key_equals(p, "font_family")) {
                    free(node->font_family);
                    node->font_family = dup_string_from_val(&p->value);
                    css_dirty = true;
                } else if (key_equals(p, "font_size")) {
                    node->font_size = number_from_val(&p->value, 14.0);
                    css_dirty = true;
                } else if (key_equals(p, "tabular_nums")) {
                    node->tabular_nums = bool_from_val(&p->value, false);
                    css_dirty = true;
                } else if (key_equals(p, "letter_spacing")) {
                    if (p->value.type == VITRO_VAL_NIL) {
                        node->has_letter_spacing = false;
                        node->letter_spacing = 0.0;
                    } else {
                        node->has_letter_spacing = true;
                        node->letter_spacing = number_from_val(&p->value, 0.0);
                    }
                    css_dirty = true;
                } else if (key_equals(p, "color")) {
                    if (p->value.type == VITRO_VAL_RGBA) {
                        node->has_text_color = true;
                        node->text_color = p->value.as.rgba_val;
                    } else {
                        node->has_text_color = false;
                    }
                    css_dirty = true;
                } else if (key_equals(p, "secure")) {
                    node->is_secure = bool_from_val(&p->value, false);
                    gtk_entry_set_visibility(GTK_ENTRY(node->widget), node->is_secure ? FALSE : TRUE);
                } else if (key_equals(p, "disabled")) {
                    node->is_disabled = bool_from_val(&p->value, false);
                    gtk_widget_set_sensitive(node->widget, node->is_disabled ? FALSE : TRUE);
                } else if (key_equals(p, "max_length")) {
                    if (p->value.type == VITRO_VAL_INT64 && p->value.as.int64_val >= 0) {
                        node->max_length = (int)p->value.as.int64_val;
                        gtk_entry_set_max_length(GTK_ENTRY(node->widget), node->max_length);
                    } else {
                        node->max_length = -1;
                        gtk_entry_set_max_length(GTK_ENTRY(node->widget), 0);
                    }
                }
                break;
            }
            case VITRO_PRIM_IMAGE: {
                if (key_equals(p, "source")) {
                    char *src = dup_string_from_val(&p->value);
                    GtkPicture *pic = GTK_PICTURE(node->picture_widget);
                    if (src == NULL || src[0] == '\0') {
                        gtk_picture_set_paintable(pic, NULL);
                    } else if (strncmp(src, "file://", 7) == 0) {
                        gchar *path = g_filename_from_uri(src, NULL, NULL);
                        if (path != NULL) {
                            gtk_picture_set_filename(pic, path);
                            g_free(path);
                        } else {
                            gtk_picture_set_filename(pic, src + 7);
                        }
                    } else {
                        gtk_picture_set_filename(pic, src);
                    }
                    if (src != NULL && src[0] != '\0') {
                        node->using_symbol = false;
                        gtk_stack_set_visible_child(GTK_STACK(node->widget), node->picture_widget);
                    }
                    free(src);
                } else if (key_equals(p, "symbol")) {
                    char *sym = dup_string_from_val(&p->value);
                    if (sym != NULL && sym[0] != '\0') {
                        const char *icon_name = map_sf_symbol_to_icon_name(sym);
                        gtk_image_set_from_icon_name(GTK_IMAGE(node->image_widget), icon_name);
                        node->using_symbol = true;
                        gtk_stack_set_visible_child(GTK_STACK(node->widget), node->image_widget);
                    } else {
                        gtk_image_clear(GTK_IMAGE(node->image_widget));
                        node->using_symbol = false;
                        gtk_stack_set_visible_child(GTK_STACK(node->widget), node->picture_widget);
                    }
                    free(sym);
                } else if (key_equals(p, "symbol_color")) {
                    if (p->value.type == VITRO_VAL_RGBA) {
                        node->has_symbol_color = true;
                        node->symbol_color = p->value.as.rgba_val;
                    } else {
                        node->has_symbol_color = false;
                    }
                    css_dirty = true;
                } else if (key_equals(p, "fit")) {
                    char *f = dup_string_from_val(&p->value);
                    if (f != NULL) {
#if GTK_CHECK_VERSION(4, 8, 0)
                        if (strcmp(f, "cover") == 0) {
                            gtk_picture_set_content_fit(GTK_PICTURE(node->picture_widget), GTK_CONTENT_FIT_COVER);
                        } else if (strcmp(f, "fill") == 0) {
                            gtk_picture_set_content_fit(GTK_PICTURE(node->picture_widget), GTK_CONTENT_FIT_FILL);
                        } else if (strcmp(f, "none") == 0) {
                            gtk_picture_set_content_fit(GTK_PICTURE(node->picture_widget), GTK_CONTENT_FIT_SCALE_DOWN);
                        } else {
                            gtk_picture_set_content_fit(GTK_PICTURE(node->picture_widget), GTK_CONTENT_FIT_CONTAIN);
                        }
#else
                        if (strcmp(f, "fill") == 0) {
                            gtk_picture_set_keep_aspect_ratio(GTK_PICTURE(node->picture_widget), FALSE);
                        } else {
                            gtk_picture_set_keep_aspect_ratio(GTK_PICTURE(node->picture_widget), TRUE);
                        }
#endif
                        free(f);
                    }
                }
                break;
            }
            case VITRO_PRIM_SCROLL_VIEW: {
                if (key_equals(p, "show_scrollbars")) {
                    node->show_scrollbars = bool_from_val(&p->value, true);
                    update_scrolled_window_policy(node);
                } else if (key_equals(p, "direction")) {
                    char *d = dup_string_from_val(&p->value);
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
                        update_scrolled_window_policy(node);
                        free(d);
                    }
                } else if (key_equals(p, "content_width")) {
                    node->content_width = number_from_val(&p->value, 0.0);
                    gtk_widget_set_size_request(
                        node->container_widget,
                        (int)ceil(node->content_width),
                        (int)ceil(node->content_height)
                    );
                } else if (key_equals(p, "content_height")) {
                    node->content_height = number_from_val(&p->value, 0.0);
                    gtk_widget_set_size_request(
                        node->container_widget,
                        (int)ceil(node->content_width),
                        (int)ceil(node->content_height)
                    );
                } else if (key_equals(p, "scroll_x") || key_equals(p, "scroll_y")) {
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
                    gtk_widget_queue_draw(node->widget);
                } else if (key_equals(p, "antialias")) {
                    node->antialias = bool_from_val(&p->value, true);
                    gtk_widget_queue_draw(node->widget);
                }
                break;
            }
            default:
                break;
        }
    }

    if (pango_dirty) {
        update_label_pango_attrs(node);
    }

    if (css_dirty) {
        update_node_css(node);
    }

    if (scroll_dirty && node->primitive == VITRO_PRIM_SCROLL_VIEW) {
        GtkScrolledWindow *sw = GTK_SCROLLED_WINDOW(node->widget);
        GtkAdjustment *hadj = gtk_scrolled_window_get_hadjustment(sw);
        GtkAdjustment *vadj = gtk_scrolled_window_get_vadjustment(sw);
        node->suppress_scroll = true;
        for (uint16_t i = 0; i < count; i++) {
            const vitro_prop_t *p = &props[i];
            if (key_equals(p, "scroll_x") && hadj != NULL) {
                gtk_adjustment_set_value(hadj, number_from_val(&p->value, 0.0));
            } else if (key_equals(p, "scroll_y") && vadj != NULL) {
                gtk_adjustment_set_value(vadj, number_from_val(&p->value, 0.0));
            }
        }
        node->suppress_scroll = false;
    }
}

static void handle_set_frame(
    vitro_gtk4_driver_t *driver,
    uint32_t node_id,
    float x,
    float y,
    float w,
    float h
) {
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)g_hash_table_lookup(
        driver->nodes, GUINT_TO_POINTER(node_id)
    );
    if (node == NULL || node->widget == NULL) {
        return;
    }

    int iw = (w > 0.0f && isfinite(w)) ? (int)lroundf(w) : 0;
    int ih = (h > 0.0f && isfinite(h)) ? (int)lroundf(h) : 0;

    if (node->primitive == VITRO_PRIM_WINDOW) {
        if (iw > 0 && ih > 0 && (iw != node->last_win_w || ih != node->last_win_h)) {
            node->suppress_resize = true;
            gtk_window_set_default_size(GTK_WINDOW(node->widget), iw, ih);
            node->last_win_w = iw;
            node->last_win_h = ih;
            node->suppress_resize = false;
        }
        if (node->visible && !node->has_shown) {
            g_ptr_array_add(driver->windows_to_show, node);
        }
        return;
    }

    double dx = isfinite(x) ? (double)x : 0.0;
    double dy = isfinite(y) ? (double)y : 0.0;

    gtk_widget_set_size_request(node->widget, iw, ih);
    if (node->primitive == VITRO_PRIM_IMAGE && node->image_widget != NULL) {
        int icon_px = (iw > 0 && ih > 0) ? (iw < ih ? iw : ih) : 16;
        gtk_image_set_pixel_size(GTK_IMAGE(node->image_widget), icon_px);
    }
    GtkWidget *parent = gtk_widget_get_parent(node->widget);
    if (parent != NULL && GTK_IS_FIXED(parent)) {
        gtk_fixed_move(GTK_FIXED(parent), node->widget, dx, dy);
    }
}

static void handle_insert_child(
    vitro_gtk4_driver_t *driver,
    uint32_t parent_id,
    uint32_t child_id,
    uint32_t index
) {
    (void)index;
    vitro_gtk_node_t *parent = (vitro_gtk_node_t *)g_hash_table_lookup(
        driver->nodes, GUINT_TO_POINTER(parent_id)
    );
    vitro_gtk_node_t *child = (vitro_gtk_node_t *)g_hash_table_lookup(
        driver->nodes, GUINT_TO_POINTER(child_id)
    );
    if (parent == NULL || child == NULL || parent->container_widget == NULL ||
        child->widget == NULL) {
        return;
    }

    GtkWidget *old_parent = gtk_widget_get_parent(child->widget);
    if (old_parent != NULL && GTK_IS_FIXED(old_parent)) {
        g_object_ref(child->widget);
        gtk_fixed_remove(GTK_FIXED(old_parent), child->widget);
        gtk_fixed_put(GTK_FIXED(parent->container_widget), child->widget, 0.0, 0.0);
        g_object_unref(child->widget);
    } else {
        gtk_fixed_put(GTK_FIXED(parent->container_widget), child->widget, 0.0, 0.0);
    }
}

static void handle_remove_node(
    vitro_gtk4_driver_t *driver,
    uint32_t parent_id,
    uint32_t child_id
) {
    vitro_gtk_node_t *parent = (vitro_gtk_node_t *)g_hash_table_lookup(
        driver->nodes, GUINT_TO_POINTER(parent_id)
    );
    vitro_gtk_node_t *child = (vitro_gtk_node_t *)g_hash_table_lookup(
        driver->nodes, GUINT_TO_POINTER(child_id)
    );
    if (child == NULL || child->widget == NULL) {
        return;
    }

    GtkWidget *cur_parent = gtk_widget_get_parent(child->widget);
    if (cur_parent != NULL && GTK_IS_FIXED(cur_parent) &&
        (parent == NULL || cur_parent == parent->container_widget)) {
        gtk_fixed_remove(GTK_FIXED(cur_parent), child->widget);
    }
}

static void handle_destroy_node(vitro_gtk4_driver_t *driver, uint32_t node_id) {
    vitro_gtk_node_t *node = (vitro_gtk_node_t *)g_hash_table_lookup(
        driver->nodes, GUINT_TO_POINTER(node_id)
    );
    if (node == NULL) {
        return;
    }

    g_ptr_array_remove(driver->windows_to_show, node);

    if (node->primitive == VITRO_PRIM_WINDOW && node->widget != NULL) {
        gtk_window_destroy(GTK_WINDOW(node->widget));
        node->widget = NULL;
        node->container_widget = NULL;
    } else if (node->widget != NULL) {
        GtkWidget *parent = gtk_widget_get_parent(node->widget);
        if (parent != NULL && GTK_IS_FIXED(parent)) {
            gtk_fixed_remove(GTK_FIXED(parent), node->widget);
        }
        node->widget = NULL;
        node->container_widget = NULL;
    }

    g_hash_table_remove(driver->nodes, GUINT_TO_POINTER(node_id));
}

static void handle_commit_batch(vitro_gtk4_driver_t *driver) {
    for (guint i = 0; i < driver->windows_to_show->len; i++) {
        vitro_gtk_node_t *node = (vitro_gtk_node_t *)g_ptr_array_index(driver->windows_to_show, i);
        if (node != NULL && node->widget != NULL && node->visible) {
            node->has_shown = true;
            gtk_window_present(GTK_WINDOW(node->widget));
        }
    }
    g_ptr_array_set_size(driver->windows_to_show, 0);
}

static int gtk4_op_cb(const vitro_op_t *op, void *userdata) {
    vitro_gtk4_driver_t *driver = (vitro_gtk4_driver_t *)userdata;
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

vitro_gtk4_driver_t *vitro_gtk4_driver_new(vitro_event_cb callback, void *userdata) {
    vitro_gtk4_driver_t *driver = (vitro_gtk4_driver_t *)calloc(1, sizeof(vitro_gtk4_driver_t));
    if (driver == NULL) {
        return NULL;
    }
    driver->callback = callback;
    driver->userdata = userdata;
    driver->nodes = g_hash_table_new_full(g_direct_hash, g_direct_equal, NULL, free_node);
    driver->windows_to_show = g_ptr_array_new();
    return driver;
}

void vitro_gtk4_driver_free(vitro_gtk4_driver_t *driver) {
    if (driver == NULL) {
        return;
    }
    if (driver->windows_to_show != NULL) {
        g_ptr_array_free(driver->windows_to_show, TRUE);
    }
    if (driver->nodes != NULL) {
        g_hash_table_destroy(driver->nodes);
    }
    free(driver);
}

int vitro_gtk4_apply_batch(
    vitro_gtk4_driver_t *driver,
    const uint8_t *buf,
    size_t len
) {
    if (driver == NULL) {
        return VITRO_ERR_NULL_ARG;
    }
    return vitro_protocol_decode_batch(buf, len, gtk4_op_cb, driver);
}
