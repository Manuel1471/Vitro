/*
 * appkit_driver.m — macOS AppKit retained-mode UI driver translating Vitro protocol batches into
 * NSWindow/NSView mutations and emitting native OS events.
 *
 * Threading model: Main-thread only; all methods and node-table mutations must run on the AppKit
 * main queue.
 *
 * Memory ownership: Compiled under ARC (`-fobjc-arc`). `_nodes` owns `VitroNodeEntry` instances
 * and their Cocoa views/windows; custom views hold `weak` back-references to `VitroAppKitDriver`.
 */

#import "appkit_driver.h"
#include "../vitro_protocol.h"

#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <math.h>
#include <string.h>

/* Resolve QuartzCore symbols dynamically so host binaries don't require `-framework QuartzCore`. */
static void *vitro_quartzcore_handle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen(
            "/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
            RTLD_LAZY | RTLD_GLOBAL
        );
    });
    return handle;
}

static Class _Nullable vitro_qc_class(NSString *name) {
    (void)vitro_quartzcore_handle();
    return NSClassFromString(name);
}

static CAMediaTimingFunction * _Nullable vitro_ease_in_out_timing(void) {
    Class tfCls = vitro_qc_class(@"CAMediaTimingFunction");
    if (tfCls == Nil) {
        return nil;
    }
    NSString *name = @"easeInEaseOut";
    void *h = vitro_quartzcore_handle();
    if (h != NULL) {
        NSString * __unsafe_unretained *sym =
            (NSString * __unsafe_unretained *)dlsym(h, "kCAMediaTimingFunctionEaseInEaseOut");
        if (sym != NULL && *sym != nil) {
            name = *sym;
        }
    }
    return [tfCls functionWithName:name];
}

typedef NS_ENUM(NSInteger, VitroImageFitMode) {
    VitroImageFitContain = 0,
    VitroImageFitCover = 1,
    VitroImageFitFill = 2,
    VitroImageFitNone = 3
};

@interface VitroAppKitDriver ()
- (void)emitEvent:(const vitro_event_t *)event;
@end

static uint8_t vitro_modifiers_from_flags(NSEventModifierFlags flags) {
    uint8_t mods = 0;
    if (flags & NSEventModifierFlagShift) {
        mods |= VITRO_MOD_SHIFT;
    }
    if (flags & NSEventModifierFlagControl) {
        mods |= VITRO_MOD_CTRL;
    }
    if (flags & NSEventModifierFlagOption) {
        mods |= VITRO_MOD_ALT;
    }
    if (flags & NSEventModifierFlagCommand) {
        mods |= VITRO_MOD_SUPER;
    }
    return mods;
}

static uint8_t vitro_button_from_event(NSEvent *event, uint8_t fallback) {
    switch (event.type) {
        case NSEventTypeLeftMouseDown:
        case NSEventTypeLeftMouseUp:
        case NSEventTypeLeftMouseDragged:
            return VITRO_BUTTON_PRIMARY;
        case NSEventTypeRightMouseDown:
        case NSEventTypeRightMouseUp:
        case NSEventTypeRightMouseDragged:
            return VITRO_BUTTON_SECONDARY;
        case NSEventTypeOtherMouseDown:
        case NSEventTypeOtherMouseUp:
        case NSEventTypeOtherMouseDragged:
            return VITRO_BUTTON_MIDDLE;
        default:
            return fallback;
    }
}

static NSString * _Nullable vitro_string_from_val(const vitro_val_t *val) {
    if (val->type == VITRO_VAL_BINARY) {
        if (val->as.binary_val.len == 0 || val->as.binary_val.data == NULL) {
            return @"";
        }
        NSString *s = [[NSString alloc] initWithBytes:val->as.binary_val.data
                                               length:val->as.binary_val.len
                                             encoding:NSUTF8StringEncoding];
        return s ? s : @"";
    }
    if (val->type == VITRO_VAL_ATOM) {
        if (val->as.atom_val.len == 0 || val->as.atom_val.data == NULL) {
            return @"";
        }
        NSString *s = [[NSString alloc] initWithBytes:val->as.atom_val.data
                                               length:val->as.atom_val.len
                                             encoding:NSUTF8StringEncoding];
        return s ? s : @"";
    }
    return nil;
}

static BOOL vitro_bool_from_val(const vitro_val_t *val, BOOL defaultVal) {
    if (val->type == VITRO_VAL_BOOL) {
        return val->as.bool_val ? YES : NO;
    }
    if (val->type == VITRO_VAL_NIL) {
        return defaultVal;
    }
    return defaultVal;
}

static double vitro_number_from_val(const vitro_val_t *val, double defaultVal) {
    if (val->type == VITRO_VAL_FLOAT64) {
        return isfinite(val->as.float64_val) ? val->as.float64_val : defaultVal;
    }
    if (val->type == VITRO_VAL_INT64) {
        return (double)val->as.int64_val;
    }
    return defaultVal;
}

static NSColor * _Nullable vitro_color_from_val(const vitro_val_t *val) {
    if (val->type == VITRO_VAL_RGBA) {
        return [NSColor colorWithSRGBRed:(CGFloat)val->as.rgba_val.r / 255.0
                                   green:(CGFloat)val->as.rgba_val.g / 255.0
                                    blue:(CGFloat)val->as.rgba_val.b / 255.0
                                   alpha:(CGFloat)val->as.rgba_val.a / 255.0];
    }
    return nil;
}

static BOOL vitro_key_equals(const vitro_prop_t *prop, const char *lit) {
    size_t len = strlen(lit);
    return (prop->key_len == len && prop->key != NULL && memcmp(prop->key, lit, len) == 0);
}

static NSFontWeight vitro_ns_font_weight(const vitro_val_t *val) {
    if (val->type == VITRO_VAL_ATOM || val->type == VITRO_VAL_BINARY) {
        NSString *s = vitro_string_from_val(val);
        if ([s isEqualToString:@"bold"]) return NSFontWeightBold;
        if ([s isEqualToString:@"semibold"]) return NSFontWeightSemibold;
        if ([s isEqualToString:@"medium"]) return NSFontWeightMedium;
        if ([s isEqualToString:@"light"]) return NSFontWeightLight;
        return NSFontWeightRegular;
    }
    if (val->type == VITRO_VAL_INT64) {
        int64_t w = val->as.int64_val;
        if (w >= 700) return NSFontWeightBold;
        if (w >= 600) return NSFontWeightSemibold;
        if (w >= 500) return NSFontWeightMedium;
        if (w <= 300) return NSFontWeightLight;
        return NSFontWeightRegular;
    }
    return NSFontWeightRegular;
}

static NSFont *vitro_make_ns_font(
    NSString * _Nullable family,
    CGFloat size,
    NSFontWeight weight,
    BOOL tabularNums
) {
    static NSMutableDictionary<NSString *, NSFont *> *fontCache = nil;
    if (fontCache == nil) {
        fontCache = [[NSMutableDictionary alloc] initWithCapacity:64];
    }

    CGFloat sz = (size > 0.0 && isfinite(size)) ? size : 14.0;
    NSString *normFamily = (family != nil && family.length > 0) ? family : @"system";
    NSString *cacheKey = [NSString stringWithFormat:@"%@|%.4f|%.4f|%d",
                          normFamily, (double)sz, (double)weight, tabularNums ? 1 : 0];
    NSFont *cached = fontCache[cacheKey];
    if (cached != nil) {
        return cached;
    }

    NSFont *result = nil;
    if (tabularNums) {
        result = [NSFont monospacedDigitSystemFontOfSize:sz weight:weight];
    } else if (family != nil && family.length > 0 && ![family isEqualToString:@"system"]) {
        NSFont *named = [NSFont fontWithName:family size:sz];
        if (named != nil) {
            if (weight >= NSFontWeightSemibold) {
                NSFont *bold = [[NSFontManager sharedFontManager] convertFont:named
                                                                 toHaveTrait:NSBoldFontMask];
                if (bold != nil) {
                    result = bold;
                }
            }
            if (result == nil) {
                result = named;
            }
        }
    }
    if (result == nil) {
        result = [NSFont systemFontOfSize:sz weight:weight];
    }

    if (result != nil) {
        if (fontCache.count >= 256) {
            [fontCache removeAllObjects];
        }
        fontCache[cacheKey] = result;
    }
    return result;
}

static BOOL vitro_parse_hex_rgba(NSString *hex, CGFloat *r, CGFloat *g, CGFloat *b, CGFloat *a) {
    NSString *trimmed =
        [hex stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed hasPrefix:@"#"]) {
        return NO;
    }
    NSString *digits = [trimmed substringFromIndex:1];
    if (digits.length != 8 && digits.length != 6) {
        return NO;
    }
    unsigned long long val = 0;
    NSScanner *scanner = [NSScanner scannerWithString:digits];
    if (![scanner scanHexLongLong:&val] || !scanner.atEnd) {
        return NO;
    }
    if (digits.length == 8) {
        *r = (CGFloat)((val >> 24) & 0xFF) / 255.0;
        *g = (CGFloat)((val >> 16) & 0xFF) / 255.0;
        *b = (CGFloat)((val >> 8) & 0xFF) / 255.0;
        *a = (CGFloat)(val & 0xFF) / 255.0;
    } else {
        *r = (CGFloat)((val >> 16) & 0xFF) / 255.0;
        *g = (CGFloat)((val >> 8) & 0xFF) / 255.0;
        *b = (CGFloat)(val & 0xFF) / 255.0;
        *a = 1.0;
    }
    return YES;
}

static BOOL vitro_parse_linear_gradient(
    NSString * _Nullable spec,
    CGPoint *outStart,
    CGPoint *outEnd,
    NSArray * __autoreleasing _Nullable * _Nonnull outCGColors
) {
    if (spec == nil || ![spec hasPrefix:@"linear:"]) {
        return NO;
    }
    NSString *rest = [spec substringFromIndex:7];
    NSRange colon = [rest rangeOfString:@":"];
    if (colon.location == NSNotFound) {
        return NO;
    }
    NSString *angleStr = [[rest substringToIndex:colon.location]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *stopsStr = [rest substringFromIndex:colon.location + 1];
    if (angleStr.length == 0 || stopsStr.length == 0) {
        return NO;
    }
    char *endPtr = NULL;
    double angleDeg = strtod(angleStr.UTF8String, &endPtr);
    if (endPtr == angleStr.UTF8String || *endPtr != '\0' || !isfinite(angleDeg)) {
        return NO;
    }

    NSArray<NSString *> *parts = [stopsStr componentsSeparatedByString:@","];
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:parts.count];
    for (NSString *part in parts) {
        CGFloat r = 0.0, g = 0.0, b = 0.0, a = 1.0;
        if (!vitro_parse_hex_rgba(part, &r, &g, &b, &a)) {
            return NO;
        }
        NSColor *col = [NSColor colorWithSRGBRed:r green:g blue:b alpha:a];
        [colors addObject:(__bridge id)col.CGColor];
    }
    if (colors.count < 2) {
        return NO;
    }

    double rad = angleDeg * M_PI / 180.0;
    double s = sin(rad);
    double c = cos(rad);
    double m = fmax(fabs(s), fabs(c));
    if (m < 1e-6) {
        m = 1.0;
    }
    CGFloat dx = (CGFloat)(0.5 * s / m);
    CGFloat dy = (CGFloat)(-0.5 * c / m);
    *outStart = CGPointMake(0.5 - dx, 0.5 - dy);
    *outEnd = CGPointMake(0.5 + dx, 0.5 + dy);
    *outCGColors = colors;
    return YES;
}

static void vitro_dispatch_pointer(
    VitroAppKitDriver *driver,
    uint32_t nodeId,
    vitro_event_type_t type,
    NSView *view,
    NSEvent *event,
    uint8_t button
) {
    if (driver == nil || nodeId == 0) {
        return;
    }
    NSPoint local = [view convertPoint:event.locationInWindow fromView:nil];
    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.node_id = nodeId;
    ev.as.pointer.x = (float)local.x;
    ev.as.pointer.y = (float)local.y;
    ev.as.pointer.button = button;
    ev.as.pointer.modifiers = vitro_modifiers_from_flags(event.modifierFlags);
    [driver emitEvent:&ev];
}

static void vitro_dispatch_key(
    VitroAppKitDriver *driver,
    uint32_t nodeId,
    vitro_event_type_t type,
    NSEvent *event
) {
    if (driver == nil || nodeId == 0) {
        return;
    }
    NSString *chars = event.characters;
    NSData *utf8 = chars ? [chars dataUsingEncoding:NSUTF8StringEncoding] : nil;
    uint16_t len = (utf8 != nil && utf8.length <= UINT16_MAX) ? (uint16_t)utf8.length : 0;

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.node_id = nodeId;
    ev.as.key.key_code = (uint32_t)event.keyCode;
    ev.as.key.modifiers = vitro_modifiers_from_flags(event.modifierFlags);
    ev.as.key.text = (len > 0) ? (const char *)utf8.bytes : "";
    ev.as.key.text_len = len;
    [driver emitEvent:&ev];
}

/* --- Custom Views --- */

@interface VitroFlippedView : NSView <NSDraggingDestination, NSAccessibilityButton>
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak) VitroAppKitDriver *driver;
@property (nonatomic, strong, nullable) NSColor *bgColor;
@property (nonatomic, strong, nullable) NSColor *borderColor;
@property (nonatomic, assign) CGFloat borderWidth;
@property (nonatomic, assign) CGFloat cornerRadius;
@property (nonatomic, assign) float shadowOpacity;
@property (nonatomic, assign) CGFloat shadowRadius;
@property (nonatomic, assign) CGFloat shadowOffsetY;
@property (nonatomic, assign) BOOL hasExplicitShadowOpacity;
@property (nonatomic, assign) BOOL hasExplicitShadowRadius;
@property (nonatomic, assign) BOOL hasExplicitShadowOffsetY;
@property (nonatomic, assign) CGFloat baseOpacity;
@property (nonatomic, assign) double animateMs;
@property (nonatomic, strong, nullable) NSVisualEffectView *vibrancyView;
@property (nonatomic, strong, nullable) CAGradientLayer *gradientLayer;
@property (nonatomic, assign) BOOL isHovered;
@property (nonatomic, assign) BOOL isPressed;
@property (nonatomic, strong, nullable) NSTrackingArea *hoverTrackingArea;
@property (nonatomic, assign) BOOL vitroA11yInteractive;
@property (nonatomic, copy, nullable) NSString *vitroA11yLabel;
@property (nonatomic, copy, nullable) NSAccessibilityRole vitroA11yRole;
@property (nonatomic, copy, nullable) NSArray<NSString *> *contextMenuItems;
@property (nonatomic, assign) BOOL acceptFileDrop;
- (void)applyVibrancyStyle:(NSString * _Nullable)style;
- (void)applyBackgroundGradient:(NSString * _Nullable)spec;
@end

@implementation VitroFlippedView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        self.wantsLayer = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
        _baseOpacity = 1.0;
        _shadowRadius = 6.0;
        _shadowOffsetY = 2.0;
    }
    return self;
}

/* Top-left origin matches the Elixir layout engine's coordinate system. */
- (BOOL)isFlipped {
    return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return YES;
}

- (BOOL)isAccessibilityElement {
    return self.vitroA11yInteractive;
}

- (NSAccessibilityRole)accessibilityRole {
    return self.vitroA11yRole ?: NSAccessibilityGroupRole;
}

- (nullable NSString *)accessibilityLabel {
    return self.vitroA11yLabel ?: [super accessibilityLabel];
}

- (nullable NSString *)accessibilityTitle {
    return self.vitroA11yLabel ?: [super accessibilityTitle];
}

- (BOOL)isAccessibilityEnabled {
    return YES;
}

/* Treat interactive Views as leaf accessibility buttons so VoiceOver/AX clients route AXPress
 * through Vitro's existing pointer-down/up event handlers without a separate a11y event type. */
- (nullable NSArray *)accessibilityChildren {
    return self.vitroA11yInteractive ? @[] : [super accessibilityChildren];
}

- (BOOL)accessibilityPerformPress {
    if (self.driver == nil || self.nodeId == 0) {
        return NO;
    }
    NSRect b = self.bounds;
    float cx = (float)(b.size.width * 0.5);
    float cy = (float)(b.size.height * 0.5);

    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_POINTER_DOWN;
    ev.node_id = self.nodeId;
    ev.as.pointer.x = cx;
    ev.as.pointer.y = cy;
    ev.as.pointer.button = VITRO_BUTTON_PRIMARY;
    ev.as.pointer.modifiers = 0;
    [self.driver emitEvent:&ev];

    ev.type = VITRO_EVENT_POINTER_UP;
    [self.driver emitEvent:&ev];

    return YES;
}

- (BOOL)wantsUpdateLayer {
    return YES;
}

- (BOOL)isInteractiveControl {
    if (![self isMemberOfClass:[VitroFlippedView class]]) {
        return NO;
    }
    NSRect b = self.bounds;
    return (self.bgColor != nil &&
            self.cornerRadius > 0.0 &&
            b.size.height >= 16.0 &&
            b.size.height <= 56.0 &&
            b.size.width >= 16.0);
}

- (void)applyVibrancyStyle:(NSString * _Nullable)style {
    if (style == nil || style.length == 0 || [style isEqualToString:@"none"]) {
        if (self.vibrancyView != nil) {
            [self.vibrancyView removeFromSuperview];
            self.vibrancyView = nil;
        }
        return;
    }

    NSVisualEffectMaterial material = NSVisualEffectMaterialSidebar;
    if ([style isEqualToString:@"sidebar"]) {
        material = NSVisualEffectMaterialSidebar;
    } else if ([style isEqualToString:@"header"]) {
        material = NSVisualEffectMaterialHeaderView;
    } else if ([style isEqualToString:@"hud"]) {
        material = NSVisualEffectMaterialHUDWindow;
    } else if ([style isEqualToString:@"popover"]) {
        material = NSVisualEffectMaterialPopover;
    } else if ([style isEqualToString:@"under_window"]) {
        material = NSVisualEffectMaterialUnderWindowBackground;
    } else {
        return;
    }

    if (self.vibrancyView == nil) {
        NSVisualEffectView *vev = [[NSVisualEffectView alloc] initWithFrame:self.bounds];
        vev.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        vev.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        vev.state = NSVisualEffectStateFollowsWindowActiveState;
        vev.wantsLayer = YES;
        vev.accessibilityElement = NO;
        self.vibrancyView = vev;
        if (self.subviews.count > 0) {
            [self addSubview:vev positioned:NSWindowBelow relativeTo:self.subviews.firstObject];
        } else {
            [self addSubview:vev];
        }
    }

    self.vibrancyView.material = material;
    self.vibrancyView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    self.vibrancyView.frame = self.bounds;
    if (self.vibrancyView.layer != nil) {
        self.vibrancyView.layer.cornerRadius = self.cornerRadius;
        self.vibrancyView.layer.masksToBounds = (self.cornerRadius > 0.0);
    }
}

- (void)applyBackgroundGradient:(NSString * _Nullable)spec {
    CGPoint startPt = CGPointZero;
    CGPoint endPt = CGPointZero;
    NSArray *cgColors = nil;
    if (!vitro_parse_linear_gradient(spec, &startPt, &endPt, &cgColors)) {
        if (self.gradientLayer != nil) {
            [self.gradientLayer removeFromSuperlayer];
            self.gradientLayer = nil;
        }
        return;
    }

    if (self.layer == nil) {
        self.wantsLayer = YES;
    }
    if (self.gradientLayer == nil) {
        Class gradCls = vitro_qc_class(@"CAGradientLayer");
        if (gradCls == Nil) {
            return;
        }
        CAGradientLayer *grad = [gradCls layer];
        grad.frame = self.bounds;
        self.gradientLayer = grad;
        [self.layer insertSublayer:grad atIndex:0];
    }

    Class txnCls = vitro_qc_class(@"CATransaction");
    [txnCls begin];
    [txnCls setDisableActions:YES];
    self.gradientLayer.colors = cgColors;
    self.gradientLayer.startPoint = startPt;
    self.gradientLayer.endPoint = endPt;
    self.gradientLayer.frame = self.bounds;
    self.gradientLayer.cornerRadius = self.cornerRadius;
    self.gradientLayer.masksToBounds = (self.cornerRadius > 0.0 || self.layer.masksToBounds);
    [txnCls commit];
}

- (void)layout {
    [super layout];
    if (self.vibrancyView != nil) {
        self.vibrancyView.frame = self.bounds;
        if (self.vibrancyView.layer != nil) {
            self.vibrancyView.layer.cornerRadius = self.cornerRadius;
            self.vibrancyView.layer.masksToBounds = (self.cornerRadius > 0.0);
        }
    }
    if (self.gradientLayer != nil) {
        Class txnCls = vitro_qc_class(@"CATransaction");
        [txnCls begin];
        [txnCls setDisableActions:YES];
        self.gradientLayer.frame = self.bounds;
        self.gradientLayer.cornerRadius = self.cornerRadius;
        self.gradientLayer.masksToBounds = (self.cornerRadius > 0.0 || self.layer.masksToBounds);
        [txnCls commit];
    }
}

- (void)updateLayer {
    CALayer *layer = self.layer;
    if (layer == nil) {
        return;
    }
    layer.backgroundColor = self.bgColor ? self.bgColor.CGColor : nil;
    layer.borderColor = self.borderColor ? self.borderColor.CGColor : nil;
    layer.borderWidth = self.borderWidth;
    layer.cornerRadius = self.cornerRadius;

    if (self.vibrancyView != nil && self.vibrancyView.layer != nil) {
        self.vibrancyView.layer.cornerRadius = self.cornerRadius;
        self.vibrancyView.layer.masksToBounds = (self.cornerRadius > 0.0);
    }
    if (self.gradientLayer != nil) {
        Class txnCls = vitro_qc_class(@"CATransaction");
        [txnCls begin];
        [txnCls setDisableActions:YES];
        self.gradientLayer.frame = self.bounds;
        self.gradientLayer.cornerRadius = self.cornerRadius;
        self.gradientLayer.masksToBounds = (self.cornerRadius > 0.0 || layer.masksToBounds);
        [txnCls commit];
    }

    BOOL wantsDefaultShadow =
        !self.hasExplicitShadowOpacity &&
        [self isMemberOfClass:[VitroFlippedView class]] &&
        self.cornerRadius >= 8.0 &&
        self.borderWidth > 0.0 &&
        self.bgColor != nil &&
        self.bgColor.alphaComponent > 0.0;

    float effectiveOpacity = 0.0f;
    if (self.hasExplicitShadowOpacity) {
        effectiveOpacity = self.shadowOpacity;
    } else if (wantsDefaultShadow || self.hasExplicitShadowRadius || self.hasExplicitShadowOffsetY) {
        effectiveOpacity = 0.10f;
    }

    if (effectiveOpacity > 0.0f) {
        layer.shadowColor = [NSColor blackColor].CGColor;
        layer.shadowOpacity = effectiveOpacity;
        layer.shadowRadius = self.hasExplicitShadowRadius ? self.shadowRadius : 6.0;
        CGFloat oy = self.hasExplicitShadowOffsetY ? self.shadowOffsetY : 2.0;
        layer.shadowOffset = CGSizeMake(0.0, -oy);
    } else {
        layer.shadowOpacity = 0.0f;
    }
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.hoverTrackingArea != nil) {
        [self removeTrackingArea:self.hoverTrackingArea];
        self.hoverTrackingArea = nil;
    }
    if (![self isMemberOfClass:[VitroFlippedView class]]) {
        return;
    }
    NSTrackingAreaOptions opts = NSTrackingMouseEnteredAndExited |
                                 NSTrackingActiveInKeyWindow |
                                 NSTrackingInVisibleRect;
    self.hoverTrackingArea = [[NSTrackingArea alloc] initWithRect:self.bounds
                                                          options:opts
                                                            owner:self
                                                         userInfo:nil];
    [self addTrackingArea:self.hoverTrackingArea];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    if (self.window != nil) {
        [self.window invalidateCursorRectsForView:self];
    }
}

- (void)resetCursorRects {
    [super resetCursorRects];
    if ([self isInteractiveControl]) {
        [self addCursorRect:self.bounds cursor:[NSCursor pointingHandCursor]];
    }
}

- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    if ([self isInteractiveControl]) {
        self.isHovered = YES;
        [[NSCursor pointingHandCursor] set];
    }
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    if (self.isHovered) {
        self.isHovered = NO;
        if ([self isInteractiveControl]) {
            [[NSCursor arrowCursor] set];
        }
    }
    if (self.isPressed) {
        self.isPressed = NO;
        self.alphaValue = self.baseOpacity;
    }
}

- (void)mouseDown:(NSEvent *)event {
    if ([self isInteractiveControl]) {
        self.isPressed = YES;
        self.alphaValue = self.baseOpacity * 0.85;
    }
    vitro_dispatch_pointer(
        self.driver, self.nodeId, VITRO_EVENT_POINTER_DOWN, self, event, VITRO_BUTTON_PRIMARY);
}

- (void)mouseUp:(NSEvent *)event {
    if (self.isPressed) {
        self.isPressed = NO;
        self.alphaValue = self.baseOpacity;
    }
    vitro_dispatch_pointer(
        self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, event, VITRO_BUTTON_PRIMARY);
}

- (void)rightMouseDown:(NSEvent *)event {
    vitro_dispatch_pointer(
        self.driver, self.nodeId, VITRO_EVENT_POINTER_DOWN, self, event, VITRO_BUTTON_SECONDARY);
    [super rightMouseDown:event];
}

- (nullable NSMenu *)menuForEvent:(NSEvent *)event {
    if (self.contextMenuItems == nil || self.contextMenuItems.count == 0) {
        return [super menuForEvent:event];
    }
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    menu.autoenablesItems = NO;
    for (NSString *title in self.contextMenuItems) {
        if ([title isEqualToString:@"-"] || [title isEqualToString:@"---"]) {
            [menu addItem:[NSMenuItem separatorItem]];
            continue;
        }
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title
                                                      action:@selector(vitroContextMenuItemSelected:)
                                               keyEquivalent:@""];
        item.target = self;
        item.representedObject = title;
        item.enabled = YES;
        [menu addItem:item];
    }
    return menu;
}

- (void)vitroContextMenuItemSelected:(NSMenuItem *)sender {
    if (self.driver == nil || self.nodeId == 0) {
        return;
    }
    NSString *title = [sender.representedObject isKindOfClass:[NSString class]]
        ? (NSString *)sender.representedObject
        : sender.title;
    if (title == nil || title.length == 0) {
        return;
    }
    NSString *payload = [@"\x1F" "vitro_ctx:" stringByAppendingString:title];
    NSData *utf8 = [payload dataUsingEncoding:NSUTF8StringEncoding];
    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_TEXT_CHANGED;
    ev.node_id = self.nodeId;
    ev.as.text_changed.text = (utf8 != nil && utf8.length > 0) ? (const char *)utf8.bytes : "";
    ev.as.text_changed.text_len = (utf8 != nil) ? (uint32_t)utf8.length : 0;
    [self.driver emitEvent:&ev];
}

- (void)rightMouseUp:(NSEvent *)event {
    vitro_dispatch_pointer(
        self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, event, VITRO_BUTTON_SECONDARY);
}

- (void)otherMouseDown:(NSEvent *)event {
    vitro_dispatch_pointer(
        self.driver, self.nodeId, VITRO_EVENT_POINTER_DOWN, self, event, VITRO_BUTTON_MIDDLE);
}

- (void)otherMouseUp:(NSEvent *)event {
    vitro_dispatch_pointer(
        self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, event, VITRO_BUTTON_MIDDLE);
}

- (void)mouseMoved:(NSEvent *)event {
    vitro_dispatch_pointer(
        self.driver, self.nodeId, VITRO_EVENT_POINTER_MOVE, self, event, VITRO_BUTTON_NONE);
}

- (void)mouseDragged:(NSEvent *)event {
    vitro_dispatch_pointer(
        self.driver,
        self.nodeId,
        VITRO_EVENT_POINTER_MOVE,
        self,
        event,
        vitro_button_from_event(event, VITRO_BUTTON_PRIMARY)
    );
}

- (void)keyDown:(NSEvent *)event {
    vitro_dispatch_key(self.driver, self.nodeId, VITRO_EVENT_KEY_DOWN, event);
    [super keyDown:event];
}

- (void)keyUp:(NSEvent *)event {
    vitro_dispatch_key(self.driver, self.nodeId, VITRO_EVENT_KEY_UP, event);
    [super keyUp:event];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (!self.acceptFileDrop) {
        return NSDragOperationNone;
    }
    NSPasteboard *pb = [sender draggingPasteboard];
    NSDictionary *opts = @{NSPasteboardURLReadingFileURLsOnlyKey: @YES};
    if ([pb canReadObjectForClasses:@[[NSURL class]] options:opts]) {
        return NSDragOperationCopy;
    }
    return NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    if (!self.acceptFileDrop) {
        return NO;
    }
    NSPasteboard *pb = [sender draggingPasteboard];
    NSDictionary *opts = @{NSPasteboardURLReadingFileURLsOnlyKey: @YES};
    NSArray<NSURL *> *urls = [pb readObjectsForClasses:@[[NSURL class]] options:opts];
    if (urls == nil || urls.count == 0) {
        return NO;
    }
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL *url in urls) {
        if (url.path != nil && url.path.length > 0) {
            [paths addObject:url.path];
        }
    }
    if (paths.count == 0) {
        return NO;
    }
    if (self.driver != nil && self.nodeId != 0) {
        NSString *joined = [paths componentsJoinedByString:@"\n"];
        NSString *payload = [@"\x1F" "vitro_drop:" stringByAppendingString:joined];
        NSData *utf8 = [payload dataUsingEncoding:NSUTF8StringEncoding];
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = VITRO_EVENT_TEXT_CHANGED;
        ev.node_id = self.nodeId;
        ev.as.text_changed.text = (utf8 != nil && utf8.length > 0) ? (const char *)utf8.bytes : "";
        ev.as.text_changed.text_len = (utf8 != nil) ? (uint32_t)utf8.length : 0;
        [self.driver emitEvent:&ev];
    }
    return YES;
}

@end

/* --- Text --- */

@interface VitroTextField : NSTextField
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak) VitroAppKitDriver *driver;
@property (nonatomic, copy) NSString *rawText;
@property (nonatomic, assign) BOOL tabularNums;
@property (nonatomic, assign) BOOL hasLetterSpacing;
@property (nonatomic, assign) double letterSpacing;
@property (nonatomic, copy, nullable) NSString *textOverflow;
- (void)applyTextContentAndAttributes;
@end

@implementation VitroTextField

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _rawText = @"";
    }
    return self;
}

- (void)applyTextContentAndAttributes {
    NSString *text = self.rawText ?: @"";
    if (self.hasLetterSpacing) {
        NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
        ps.alignment = self.alignment;
        ps.lineBreakMode = self.lineBreakMode;
        NSDictionary *attrs = @{
            NSFontAttributeName: self.font ?: [NSFont systemFontOfSize:14.0],
            NSForegroundColorAttributeName: self.textColor ?: [NSColor blackColor],
            NSKernAttributeName: @(self.letterSpacing),
            NSParagraphStyleAttributeName: ps
        };
        self.attributedStringValue = [[NSAttributedString alloc] initWithString:text
                                                                     attributes:attrs];
    } else {
        self.stringValue = text;
    }
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    vitro_dispatch_pointer(
        self.driver, self.nodeId, VITRO_EVENT_POINTER_DOWN, self, event, VITRO_BUTTON_PRIMARY);
    if (self.selectable) {
        [super mouseDown:event];
    }
}

- (void)mouseUp:(NSEvent *)event {
    vitro_dispatch_pointer(
        self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, event, VITRO_BUTTON_PRIMARY);
    if (self.selectable) {
        [super mouseUp:event];
    }
}

@end

/* --- TextInput --- */

@interface VitroTextInputView : VitroFlippedView <NSTextFieldDelegate, NSTextViewDelegate>
@property (nonatomic, strong, nullable) NSTextField *field;
@property (nonatomic, strong, nullable) NSScrollView *scrollView;
@property (nonatomic, strong, nullable) NSTextView *textView;
@property (nonatomic, strong, nullable) NSTextField *placeholderLabel;
@property (nonatomic, assign) BOOL isMultiline;
@property (nonatomic, assign) BOOL isSecure;
@property (nonatomic, assign) BOOL isDisabled;
@property (nonatomic, assign) BOOL suppressChange;
@property (nonatomic, assign) NSInteger maxLength;
@property (nonatomic, copy) NSString *currentValue;
@property (nonatomic, copy) NSString *placeholderText;
@property (nonatomic, strong, nullable) NSColor *placeholderColor;
@property (nonatomic, strong) NSFont *inputFont;
@property (nonatomic, strong) NSColor *inputColor;
@property (nonatomic, strong, nullable) NSColor *focusRingColor;
@property (nonatomic, assign) BOOL isFocused;
@property (nonatomic, assign) BOOL tabularNums;
@end

@implementation VitroTextInputView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _currentValue = @"";
        _placeholderText = @"";
        _inputFont = [NSFont systemFontOfSize:14.0];
        _inputColor = [NSColor blackColor];
        _maxLength = -1;
        [self rebuildControlWithMultiline:NO secure:NO];
    }
    return self;
}

- (void)dealloc {
    _field.delegate = nil;
    _textView.delegate = nil;
}

- (void)updateLayer {
    [super updateLayer];
    if (self.isFocused && self.focusRingColor != nil && self.layer != nil) {
        self.layer.borderColor = self.focusRingColor.CGColor;
        self.layer.borderWidth = MAX(self.borderWidth, 2.0);
    }
}

- (void)rebuildControlWithMultiline:(BOOL)multiline secure:(BOOL)secure {
    if (self.field != nil) {
        self.field.delegate = nil;
        [self.field removeFromSuperview];
        self.field = nil;
    }
    if (self.textView != nil) {
        self.textView.delegate = nil;
        self.textView = nil;
    }
    if (self.scrollView != nil) {
        [self.scrollView removeFromSuperview];
        self.scrollView = nil;
    }
    if (self.placeholderLabel != nil) {
        [self.placeholderLabel removeFromSuperview];
        self.placeholderLabel = nil;
    }

    self.isMultiline = multiline;
    self.isSecure = secure;

    if (multiline) {
        NSTextField *ph = [[NSTextField alloc] initWithFrame:self.bounds];
        ph.editable = NO;
        ph.selectable = NO;
        ph.bezeled = NO;
        ph.bordered = NO;
        ph.drawsBackground = NO;
        ph.focusRingType = NSFocusRingTypeNone;
        ph.lineBreakMode = NSLineBreakByWordWrapping;
        ph.usesSingleLineMode = NO;
        ph.maximumNumberOfLines = 0;
        self.placeholderLabel = ph;
        [self addSubview:ph];

        NSScrollView *sv = [[NSScrollView alloc] initWithFrame:self.bounds];
        sv.drawsBackground = NO;
        sv.borderType = NSNoBorder;
        sv.hasVerticalScroller = YES;
        sv.hasHorizontalScroller = NO;
        sv.autohidesScrollers = YES;

        NSTextView *tv = [[NSTextView alloc] initWithFrame:self.bounds];
        tv.delegate = self;
        tv.editable = !self.isDisabled;
        tv.selectable = YES;
        tv.drawsBackground = NO;
        tv.richText = NO;
        tv.importsGraphics = NO;
        tv.allowsUndo = YES;
        tv.automaticQuoteSubstitutionEnabled = NO;
        tv.automaticDashSubstitutionEnabled = NO;
        tv.automaticTextReplacementEnabled = NO;
        tv.font = self.inputFont ?: [NSFont systemFontOfSize:14.0];
        tv.textColor = self.inputColor ?: [NSColor blackColor];
        tv.insertionPointColor = self.inputColor ?: [NSColor blackColor];
        tv.textContainerInset = NSMakeSize(6.0, 6.0);
        tv.minSize = NSMakeSize(0.0, 0.0);
        tv.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
        tv.verticallyResizable = YES;
        tv.horizontallyResizable = NO;
        tv.autoresizingMask = NSViewWidthSizable;
        tv.textContainer.containerSize = NSMakeSize(MAX(0.0, self.bounds.size.width), CGFLOAT_MAX);
        tv.textContainer.widthTracksTextView = YES;
        tv.string = self.currentValue ?: @"";

        sv.documentView = tv;
        self.scrollView = sv;
        self.textView = tv;
        [self addSubview:sv];
        [self applyPlaceholder];
    } else {
        NSTextField *newField = secure
            ? [[NSSecureTextField alloc] initWithFrame:self.bounds]
            : [[NSTextField alloc] initWithFrame:self.bounds];

        newField.delegate = self;
        newField.editable = YES;
        newField.selectable = YES;
        newField.bezeled = NO;
        newField.bordered = NO;
        newField.drawsBackground = NO;
        newField.focusRingType = NSFocusRingTypeNone;
        newField.lineBreakMode = NSLineBreakByTruncatingTail;
        if ([newField.cell respondsToSelector:@selector(setUsesSingleLineMode:)]) {
            [(NSTextFieldCell *)newField.cell setUsesSingleLineMode:YES];
        }
        newField.font = self.inputFont;
        newField.textColor = self.inputColor;
        newField.enabled = !self.isDisabled;
        newField.stringValue = self.currentValue ?: @"";

        self.field = newField;
        [self addSubview:newField];
        [self applyPlaceholder];
    }

    [self setNeedsLayout:YES];
}

- (void)updateMultilinePlaceholderVisibility {
    if (self.placeholderLabel == nil) {
        return;
    }
    BOOL empty = (self.currentValue == nil || self.currentValue.length == 0);
    self.placeholderLabel.hidden = (!empty || self.placeholderText.length == 0);
}

- (void)applyPlaceholder {
    NSFont *font = self.inputFont ?: [NSFont systemFontOfSize:14.0];
    if (self.field != nil) {
        if (self.placeholderColor != nil && self.placeholderText.length > 0) {
            NSDictionary *attrs = @{
                NSForegroundColorAttributeName: self.placeholderColor,
                NSFontAttributeName: font
            };
            self.field.placeholderAttributedString =
                [[NSAttributedString alloc] initWithString:self.placeholderText attributes:attrs];
        } else {
            self.field.placeholderString = self.placeholderText ?: @"";
        }
    }
    if (self.placeholderLabel != nil) {
        self.placeholderLabel.font = font;
        self.placeholderLabel.textColor = self.placeholderColor ?: [NSColor placeholderTextColor];
        self.placeholderLabel.stringValue = self.placeholderText ?: @"";
        [self updateMultilinePlaceholderVisibility];
    }
}

- (void)layout {
    [super layout];
    if (self.isMultiline) {
        CGFloat padX = 4.0;
        CGFloat padY = 4.0;
        CGFloat w = MAX(0.0, self.bounds.size.width - padX * 2.0);
        CGFloat h = MAX(0.0, self.bounds.size.height - padY * 2.0);
        self.scrollView.frame = NSMakeRect(padX, padY, w, h);

        CGFloat contentW = self.scrollView.contentSize.width;
        if (contentW <= 0.0) {
            contentW = w;
        }
        CGFloat tvH = MAX(h, self.textView.frame.size.height);
        self.textView.minSize = NSMakeSize(0.0, h);
        self.textView.frame = NSMakeRect(0.0, 0.0, contentW, tvH);
        self.textView.textContainer.containerSize = NSMakeSize(contentW, CGFLOAT_MAX);

        if (self.placeholderLabel != nil) {
            CGFloat linePad = self.textView.textContainer ? self.textView.textContainer.lineFragmentPadding : 5.0;
            CGFloat insetX = padX + self.textView.textContainerInset.width + linePad - 2.0;
            CGFloat insetY = padY + self.textView.textContainerInset.height;
            self.placeholderLabel.frame = NSMakeRect(
                insetX,
                insetY,
                MAX(0.0, self.bounds.size.width - insetX - padX),
                MAX(0.0, self.bounds.size.height - insetY - padY)
            );
        }
    } else {
        CGFloat padX = 10.0;
        CGFloat textH = ceil(self.inputFont.pointSize * 1.45);
        CGFloat y = MAX(2.0, (self.bounds.size.height - textH) * 0.5);
        self.field.frame = NSMakeRect(
            padX,
            y,
            MAX(0.0, self.bounds.size.width - padX * 2.0),
            MIN(textH, self.bounds.size.height)
        );
    }
}

- (void)mouseDown:(NSEvent *)event {
    [super mouseDown:event];
    if (!self.isDisabled && self.window != nil) {
        NSView *target = self.isMultiline ? (NSView *)self.textView : (NSView *)self.field;
        if (target != nil) {
            [self.window makeFirstResponder:target];
        }
    }
}

- (void)setToolTip:(NSString *)toolTip {
    [super setToolTip:toolTip];
    self.field.toolTip = toolTip;
    self.textView.toolTip = toolTip;
}

- (void)setControlledValue:(NSString *)value {
    NSString *next = value ?: @"";
    self.currentValue = next;
    if (self.isMultiline) {
        if (self.textView != nil && !self.textView.hasMarkedText &&
            ![self.textView.string isEqualToString:next]) {
            self.suppressChange = YES;
            self.textView.string = next;
            self.suppressChange = NO;
        }
        [self updateMultilinePlaceholderVisibility];
    } else if (self.field != nil && ![self.field.stringValue isEqualToString:next]) {
        self.suppressChange = YES;
        self.field.stringValue = next;
        self.suppressChange = NO;
    }
}

- (void)handleTextDidChangeWithString:(NSString *)raw {
    if (self.suppressChange || self.driver == nil || self.nodeId == 0) {
        return;
    }

    NSString *str = raw ?: @"";
    if (self.maxLength > 0 && (NSInteger)str.length > self.maxLength &&
        !(self.isMultiline && self.textView.hasMarkedText)) {
        str = [str substringToIndex:(NSUInteger)self.maxLength];
        self.suppressChange = YES;
        if (self.isMultiline) {
            self.textView.string = str;
        } else {
            self.field.stringValue = str;
        }
        self.suppressChange = NO;
    }
    self.currentValue = str;
    [self updateMultilinePlaceholderVisibility];

    NSData *utf8 = [str dataUsingEncoding:NSUTF8StringEncoding];
    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_TEXT_CHANGED;
    ev.node_id = self.nodeId;
    ev.as.text_changed.text = (utf8 != nil && utf8.length > 0) ? (const char *)utf8.bytes : "";
    ev.as.text_changed.text_len = (utf8 != nil) ? (uint32_t)utf8.length : 0;
    [self.driver emitEvent:&ev];
}

- (void)emitFocusChanged:(BOOL)focused {
    self.isFocused = focused;
    [self setNeedsDisplay:YES];
    if (self.driver == nil || self.nodeId == 0) {
        return;
    }
    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_FOCUS_CHANGED;
    ev.node_id = self.nodeId;
    ev.as.focus_changed.focused = focused;
    [self.driver emitEvent:&ev];
}

- (void)controlTextDidChange:(NSNotification *)obj {
    (void)obj;
    [self handleTextDidChangeWithString:self.field.stringValue];
}

- (void)controlTextDidBeginEditing:(NSNotification *)obj {
    (void)obj;
    [self emitFocusChanged:YES];
}

- (void)controlTextDidEndEditing:(NSNotification *)obj {
    (void)obj;
    [self emitFocusChanged:NO];
}

- (void)textDidChange:(NSNotification *)notification {
    (void)notification;
    [self handleTextDidChangeWithString:self.textView.string];
}

- (void)textDidBeginEditing:(NSNotification *)notification {
    (void)notification;
    [self emitFocusChanged:YES];
}

- (void)textDidEndEditing:(NSNotification *)notification {
    (void)notification;
    [self emitFocusChanged:NO];
}

@end

/* --- Image --- */

@interface VitroImageView : VitroFlippedView
@property (nonatomic, strong) NSImageView *imageView;
@property (nonatomic, assign) VitroImageFitMode fitMode;
- (void)setImageFromSource:(NSString * _Nullable)source;
- (void)setSymbolName:(NSString * _Nullable)symbol;
@end

@implementation VitroImageView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        self.layer.masksToBounds = YES;
        _fitMode = VitroImageFitContain;
        _imageView = [[NSImageView alloc] initWithFrame:self.bounds];
        _imageView.imageScaling = NSImageScaleProportionallyUpOrDown;
        _imageView.imageAlignment = NSImageAlignCenter;
        [self addSubview:_imageView];
    }
    return self;
}

- (void)setImageFromSource:(NSString * _Nullable)source {
    if (source == nil || source.length == 0) {
        self.imageView.image = nil;
        return;
    }

    NSImage *img = nil;
    if ([source hasPrefix:@"file://"]) {
        NSURL *url = [NSURL URLWithString:source];
        if (url != nil) {
            img = [[NSImage alloc] initWithContentsOfURL:url];
        }
    } else {
        img = [[NSImage alloc] initWithContentsOfFile:source];
    }
    self.imageView.image = img;
    [self setNeedsLayout:YES];
}

- (void)setSymbolName:(NSString * _Nullable)symbol {
    if (symbol == nil || symbol.length == 0) {
        self.imageView.image = nil;
        [self setNeedsLayout:YES];
        return;
    }
    if (@available(macOS 11.0, *)) {
        NSImage *img = [NSImage imageWithSystemSymbolName:symbol
                                 accessibilityDescription:symbol];
        self.imageView.image = img;
        [self setNeedsLayout:YES];
    }
}

- (void)setFitMode:(VitroImageFitMode)fitMode {
    _fitMode = fitMode;
    switch (fitMode) {
        case VitroImageFitContain:
            self.imageView.imageScaling = NSImageScaleProportionallyUpOrDown;
            break;
        case VitroImageFitCover:
            self.imageView.imageScaling = NSImageScaleProportionallyUpOrDown;
            break;
        case VitroImageFitFill:
            self.imageView.imageScaling = NSImageScaleAxesIndependently;
            break;
        case VitroImageFitNone:
            self.imageView.imageScaling = NSImageScaleNone;
            break;
    }
    [self setNeedsLayout:YES];
}

- (void)layout {
    [super layout];
    NSRect bounds = self.bounds;
    if (self.fitMode == VitroImageFitCover && self.imageView.image != nil) {
        NSSize imgSz = self.imageView.image.size;
        if (imgSz.width > 0.0 && imgSz.height > 0.0 && bounds.size.width > 0.0 &&
            bounds.size.height > 0.0) {
            CGFloat scaleX = bounds.size.width / imgSz.width;
            CGFloat scaleY = bounds.size.height / imgSz.height;
            CGFloat scale = MAX(scaleX, scaleY);
            CGFloat w = imgSz.width * scale;
            CGFloat h = imgSz.height * scale;
            CGFloat x = (bounds.size.width - w) * 0.5;
            CGFloat y = (bounds.size.height - h) * 0.5;
            self.imageView.frame = NSMakeRect(x, y, w, h);
            return;
        }
    }
    self.imageView.frame = bounds;
}

@end

/* --- ScrollView --- */

@interface VitroScrollView : NSScrollView
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak) VitroAppKitDriver *driver;
@property (nonatomic, strong) VitroFlippedView *flippedDocumentView;
@property (nonatomic, assign) CGFloat contentWidth;
@property (nonatomic, assign) CGFloat contentHeight;
@property (nonatomic, assign) BOOL suppressScrollEvent;
@property (nonatomic, assign) BOOL allowHorizontal;
@property (nonatomic, assign) BOOL allowVertical;
@property (nonatomic, assign) BOOL showScrollbars;
@end

@implementation VitroScrollView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        self.wantsLayer = YES;
        self.drawsBackground = NO;
        _allowVertical = YES;
        _allowHorizontal = NO;
        _showScrollbars = YES;
        self.hasVerticalScroller = YES;
        self.hasHorizontalScroller = NO;

        _flippedDocumentView = [[VitroFlippedView alloc] initWithFrame:frameRect];
        self.documentView = _flippedDocumentView;

        self.contentView.postsBoundsChangedNotifications = YES;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(clipViewBoundsChanged:)
                                                     name:NSViewBoundsDidChangeNotification
                                                   object:self.contentView];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)updateScrollerVisibility {
    self.hasVerticalScroller = self.showScrollbars && self.allowVertical;
    self.hasHorizontalScroller = self.showScrollbars && self.allowHorizontal;
}

- (void)updateDocumentSize {
    CGFloat w = MAX(self.bounds.size.width, self.contentWidth);
    CGFloat h = MAX(self.bounds.size.height, self.contentHeight);
    self.flippedDocumentView.frame = NSMakeRect(0.0, 0.0, w, h);
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self updateDocumentSize];
}

- (void)clipViewBoundsChanged:(NSNotification *)note {
    (void)note;
    if (self.suppressScrollEvent || self.driver == nil || self.nodeId == 0) {
        return;
    }
    NSPoint origin = self.contentView.bounds.origin;
    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_SCROLL;
    ev.node_id = self.nodeId;
    ev.as.scroll.scroll_x = (float)origin.x;
    ev.as.scroll.scroll_y = (float)origin.y;
    [self.driver emitEvent:&ev];
}

@end

/* --- Canvas --- */

@interface VitroCanvasView : VitroFlippedView
@property (nonatomic, copy, nullable) NSData *commandsData;
@property (nonatomic, assign) BOOL antialias;
@end

@implementation VitroCanvasView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _antialias = YES;
    }
    return self;
}

- (BOOL)wantsUpdateLayer {
    return NO;
}

static uint32_t vitro_read_u32_be(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static float vitro_read_f32_be(const uint8_t *p) {
    uint32_t bits = vitro_read_u32_be(p);
    float val = 0.0f;
    memcpy(&val, &bits, sizeof(val));
    return val;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (ctx == NULL) {
        return;
    }

    CGContextSaveGState(ctx);
    CGContextSetShouldAntialias(ctx, self.antialias ? true : false);

    if (self.bgColor != nil) {
        CGContextSetFillColorWithColor(ctx, self.bgColor.CGColor);
        CGContextFillRect(ctx, self.bounds);
    }

    if (self.commandsData != nil && self.commandsData.length > 0) {
        const uint8_t *bytes = (const uint8_t *)self.commandsData.bytes;
        size_t len = self.commandsData.length;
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
                float x = vitro_read_f32_be(bytes + pos);
                float y = vitro_read_f32_be(bytes + pos + 4);
                float w = vitro_read_f32_be(bytes + pos + 8);
                float h = vitro_read_f32_be(bytes + pos + 12);
                if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h)) {
                    CGContextSetRGBFillColor(
                        ctx,
                        bytes[pos + 16] / 255.0,
                        bytes[pos + 17] / 255.0,
                        bytes[pos + 18] / 255.0,
                        bytes[pos + 19] / 255.0
                    );
                    CGContextFillRect(ctx, CGRectMake(x, y, w, h));
                }
                pos += 20;
            } else if (cmd == 0x02 && len - pos >= 24) {
                float x = vitro_read_f32_be(bytes + pos);
                float y = vitro_read_f32_be(bytes + pos + 4);
                float w = vitro_read_f32_be(bytes + pos + 8);
                float h = vitro_read_f32_be(bytes + pos + 12);
                float radius = vitro_read_f32_be(bytes + pos + 16);
                if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) && isfinite(radius)) {
                    CGRect rct = CGRectStandardize(CGRectMake(x, y, w, h));
                    CGFloat maxR = fmin(rct.size.width, rct.size.height) * 0.5;
                    CGFloat rad = fmax(0.0, fmin((CGFloat)radius, maxR));
                    CGContextSetRGBFillColor(
                        ctx,
                        bytes[pos + 20] / 255.0,
                        bytes[pos + 21] / 255.0,
                        bytes[pos + 22] / 255.0,
                        bytes[pos + 23] / 255.0
                    );
                    CGPathRef path = CGPathCreateWithRoundedRect(rct, rad, rad, NULL);
                    if (path != NULL) {
                        CGContextAddPath(ctx, path);
                        CGContextFillPath(ctx);
                        CGPathRelease(path);
                    }
                }
                pos += 24;
            } else if (cmd == 0x03 && len - pos >= 24) {
                float x = vitro_read_f32_be(bytes + pos);
                float y = vitro_read_f32_be(bytes + pos + 4);
                float w = vitro_read_f32_be(bytes + pos + 8);
                float h = vitro_read_f32_be(bytes + pos + 12);
                float lw = vitro_read_f32_be(bytes + pos + 16);
                if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) && isfinite(lw)) {
                    CGContextSetRGBStrokeColor(
                        ctx,
                        bytes[pos + 20] / 255.0,
                        bytes[pos + 21] / 255.0,
                        bytes[pos + 22] / 255.0,
                        bytes[pos + 23] / 255.0
                    );
                    CGContextSetLineWidth(ctx, fmax(0.0f, lw));
                    CGContextStrokeRect(ctx, CGRectMake(x, y, w, h));
                }
                pos += 24;
            } else if (cmd == 0x04 && len - pos >= 16) {
                float cx = vitro_read_f32_be(bytes + pos);
                float cy = vitro_read_f32_be(bytes + pos + 4);
                float r = vitro_read_f32_be(bytes + pos + 8);
                if (isfinite(cx) && isfinite(cy) && isfinite(r) && r >= 0.0f) {
                    CGContextSetRGBFillColor(
                        ctx,
                        bytes[pos + 12] / 255.0,
                        bytes[pos + 13] / 255.0,
                        bytes[pos + 14] / 255.0,
                        bytes[pos + 15] / 255.0
                    );
                    CGContextFillEllipseInRect(ctx, CGRectMake(cx - r, cy - r, r * 2.0, r * 2.0));
                }
                pos += 16;
            } else if (cmd == 0x05 && len - pos >= 24) {
                float x1 = vitro_read_f32_be(bytes + pos);
                float y1 = vitro_read_f32_be(bytes + pos + 4);
                float x2 = vitro_read_f32_be(bytes + pos + 8);
                float y2 = vitro_read_f32_be(bytes + pos + 12);
                float lw = vitro_read_f32_be(bytes + pos + 16);
                if (isfinite(x1) && isfinite(y1) && isfinite(x2) && isfinite(y2) && isfinite(lw)) {
                    CGContextSetRGBStrokeColor(
                        ctx,
                        bytes[pos + 20] / 255.0,
                        bytes[pos + 21] / 255.0,
                        bytes[pos + 22] / 255.0,
                        bytes[pos + 23] / 255.0
                    );
                    CGContextSetLineWidth(ctx, fmax(0.0f, lw));
                    CGContextBeginPath(ctx);
                    CGContextMoveToPoint(ctx, x1, y1);
                    CGContextAddLineToPoint(ctx, x2, y2);
                    CGContextStrokePath(ctx);
                }
                pos += 24;
            } else if (cmd == 0x06 && len - pos >= 4) {
                uint8_t r = bytes[pos];
                uint8_t g = bytes[pos + 1];
                uint8_t b = bytes[pos + 2];
                uint8_t a = bytes[pos + 3];
                if (a < 255) {
                    CGContextClearRect(ctx, self.bounds);
                }
                if (a > 0) {
                    CGContextSetRGBFillColor(ctx, r / 255.0, g / 255.0, b / 255.0, a / 255.0);
                    CGContextFillRect(ctx, self.bounds);
                }
                pos += 4;
            } else {
                break;
            }
        }
    }

    CGContextRestoreGState(ctx);
}

@end

/* --- Window Delegate --- */

@interface VitroWindowDelegate : NSObject <NSWindowDelegate>
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak) VitroAppKitDriver *driver;
@property (nonatomic, assign) BOOL suppressResize;
@end

@implementation VitroWindowDelegate

- (void)windowDidResize:(NSNotification *)notification {
    if (self.suppressResize || self.driver == nil || self.nodeId == 0) {
        return;
    }
    NSWindow *win = notification.object;
    if (![win isKindOfClass:[NSWindow class]]) {
        return;
    }
    NSSize sz = win.contentView ? win.contentView.bounds.size : win.frame.size;
    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_WINDOW_RESIZE;
    ev.node_id = self.nodeId;
    ev.as.window_resize.width = (float)sz.width;
    ev.as.window_resize.height = (float)sz.height;
    [self.driver emitEvent:&ev];
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    (void)sender;
    if (self.driver != nil && self.nodeId != 0) {
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = VITRO_EVENT_WINDOW_CLOSE;
        ev.node_id = self.nodeId;
        [self.driver emitEvent:&ev];
    }
    return YES;
}

@end

/* --- Node Entry --- */

@interface VitroNodeEntry : NSObject
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, assign) vitro_primitive_t primitive;
@property (nonatomic, strong, nullable) NSWindow *window;
@property (nonatomic, strong, nullable) VitroWindowDelegate *windowDelegate;
@property (nonatomic, strong, nullable) NSView *view;
@property (nonatomic, strong, nullable) NSView *containerView;
@property (nonatomic, assign) uint32_t parentId;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *childIds;
@property (nonatomic, assign) CGFloat absX;
@property (nonatomic, assign) CGFloat absY;
@property (nonatomic, assign) CGFloat absW;
@property (nonatomic, assign) CGFloat absH;
@property (nonatomic, assign) BOOL visible;
@property (nonatomic, assign) BOOL hasShown;
@property (nonatomic, copy, nullable) NSString *fontFamily;
@property (nonatomic, assign) CGFloat fontSize;
@property (nonatomic, assign) NSFontWeight fontWeight;
@property (nonatomic, assign) BOOL tabularNums;
@end

@implementation VitroNodeEntry
@end

/* --- VitroAppKitDriver --- */

@implementation VitroAppKitDriver {
    vitro_event_cb _callback;
    void *_userdata;
    NSMutableDictionary<NSNumber *, id> *_nodes;
    NSMutableArray<VitroNodeEntry *> *_windowsToShow;
}

- (instancetype)initWithEventCallback:(vitro_event_cb)callback
                             userdata:(nullable void *)userdata {
    self = [super init];
    if (self != nil) {
        _callback = callback;
        _userdata = userdata;
        _nodes = [NSMutableDictionary dictionary];
        _windowsToShow = [NSMutableArray array];
    }
    return self;
}

- (void)emitEvent:(const vitro_event_t *)event {
    if (_callback != NULL && event != NULL) {
        _callback(event, _userdata);
    }
}

- (void)handleCreateNode:(uint32_t)nodeId primitive:(vitro_primitive_t)prim {
    if (nodeId == 0) {
        return;
    }

    VitroNodeEntry *entry = [[VitroNodeEntry alloc] init];
    entry.nodeId = nodeId;
    entry.primitive = prim;
    entry.parentId = 0;
    entry.childIds = [NSMutableArray array];
    entry.visible = YES;
    entry.fontSize = 14.0;
    entry.fontWeight = NSFontWeightRegular;

    switch (prim) {
        case VITRO_PRIM_WINDOW: {
            NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                      NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
            NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 600)
                                                        styleMask:style
                                                          backing:NSBackingStoreBuffered
                                                            defer:NO];
            win.releasedWhenClosed = NO;
            win.acceptsMouseMovedEvents = YES;
            win.titlebarAppearsTransparent = NO;
            win.backgroundColor = [NSColor whiteColor];
            win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];

            VitroFlippedView *root = [[VitroFlippedView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
            root.nodeId = nodeId;
            root.driver = self;
            root.bgColor = [NSColor whiteColor];
            root.vitroA11yInteractive = NO;
            root.vitroA11yRole = NSAccessibilityGroupRole;
            win.contentView = root;

            VitroWindowDelegate *del = [[VitroWindowDelegate alloc] init];
            del.nodeId = nodeId;
            del.driver = self;
            win.delegate = del;

            entry.window = win;
            entry.windowDelegate = del;
            entry.view = root;
            entry.containerView = root;
            break;
        }
        case VITRO_PRIM_VIEW: {
            VitroFlippedView *v = [[VitroFlippedView alloc] initWithFrame:NSZeroRect];
            v.nodeId = nodeId;
            v.driver = self;
            entry.view = v;
            entry.containerView = v;
            break;
        }
        case VITRO_PRIM_TEXT: {
            VitroTextField *tf = [[VitroTextField alloc] initWithFrame:NSZeroRect];
            tf.nodeId = nodeId;
            tf.driver = self;
            tf.editable = NO;
            tf.selectable = NO;
            tf.bordered = NO;
            tf.bezeled = NO;
            tf.drawsBackground = NO;
            tf.wantsLayer = YES;
            tf.lineBreakMode = NSLineBreakByWordWrapping;
            tf.usesSingleLineMode = NO;
            tf.maximumNumberOfLines = 0;
            tf.cell.wraps = YES;
            tf.cell.scrollable = NO;
            tf.preferredMaxLayoutWidth = 0.0;
            tf.font = [NSFont systemFontOfSize:14.0];
            tf.textColor = [NSColor blackColor];
            tf.stringValue = @"";
            entry.view = tf;
            break;
        }
        case VITRO_PRIM_TEXT_INPUT: {
            VitroTextInputView *ti = [[VitroTextInputView alloc] initWithFrame:NSZeroRect];
            ti.nodeId = nodeId;
            ti.driver = self;
            entry.view = ti;
            break;
        }
        case VITRO_PRIM_IMAGE: {
            VitroImageView *iv = [[VitroImageView alloc] initWithFrame:NSZeroRect];
            iv.nodeId = nodeId;
            iv.driver = self;
            entry.view = iv;
            break;
        }
        case VITRO_PRIM_SCROLL_VIEW: {
            VitroScrollView *sv = [[VitroScrollView alloc] initWithFrame:NSZeroRect];
            sv.nodeId = nodeId;
            sv.driver = self;
            sv.flippedDocumentView.nodeId = nodeId;
            sv.flippedDocumentView.driver = self;
            entry.view = sv;
            entry.containerView = sv.flippedDocumentView;
            break;
        }
        case VITRO_PRIM_CANVAS: {
            VitroCanvasView *cv = [[VitroCanvasView alloc] initWithFrame:NSZeroRect];
            cv.nodeId = nodeId;
            cv.driver = self;
            entry.view = cv;
            break;
        }
    }

    _nodes[@(nodeId)] = entry;
}

- (void)applyCommonLayerProp:(const vitro_prop_t *)prop toView:(NSView *)view {
    if (view == nil) {
        return;
    }
    if (view.layer == nil) {
        view.wantsLayer = YES;
    }
    if (vitro_key_equals(prop, "animate_ms")) {
        double ms = vitro_number_from_val(&prop->value, 0.0);
        if (ms < 0.0) ms = 0.0;
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            ((VitroFlippedView *)view).animateMs = ms;
        }
    } else if (vitro_key_equals(prop, "opacity")) {
        double op = vitro_number_from_val(&prop->value, 1.0);
        if (op < 0.0) op = 0.0;
        if (op > 1.0) op = 1.0;
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            VitroFlippedView *fv = (VitroFlippedView *)view;
            CGFloat targetOp = fv.isPressed ? ((CGFloat)op * 0.85) : (CGFloat)op;
            if (fv.animateMs > 0.0) {
                float oldOp = (float)view.alphaValue;
                fv.baseOpacity = (CGFloat)op;
                Class txnCls = vitro_qc_class(@"CATransaction");
                Class animCls = vitro_qc_class(@"CABasicAnimation");
                [txnCls begin];
                [txnCls setAnimationDuration:(fv.animateMs / 1000.0)];
                CAMediaTimingFunction *tf = vitro_ease_in_out_timing();
                if (tf != nil) {
                    [txnCls setAnimationTimingFunction:tf];
                }
                view.alphaValue = targetOp;
                if (view.layer != nil && animCls != Nil) {
                    CABasicAnimation *anim = [animCls animationWithKeyPath:@"opacity"];
                    anim.fromValue = @(oldOp);
                    anim.toValue = @((float)targetOp);
                    anim.duration = fv.animateMs / 1000.0;
                    [view.layer addAnimation:anim forKey:@"vitroOpacity"];
                }
                [txnCls commit];
            } else {
                fv.baseOpacity = (CGFloat)op;
                view.alphaValue = targetOp;
            }
        } else {
            view.alphaValue = (CGFloat)op;
        }
    } else if (vitro_key_equals(prop, "visible")) {
        view.hidden = !vitro_bool_from_val(&prop->value, YES);
    } else if (vitro_key_equals(prop, "clip")) {
        view.layer.masksToBounds = vitro_bool_from_val(&prop->value, NO);
    } else if (vitro_key_equals(prop, "background_color")) {
        NSColor *c = vitro_color_from_val(&prop->value);
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            VitroFlippedView *fv = (VitroFlippedView *)view;
            if (fv.animateMs > 0.0 && view.layer != nil) {
                CGColorRef oldCG = fv.bgColor
                    ? fv.bgColor.CGColor
                    : (view.layer.backgroundColor
                        ? view.layer.backgroundColor
                        : [NSColor clearColor].CGColor);
                CGColorRef newCG = c ? c.CGColor : [NSColor clearColor].CGColor;
                fv.bgColor = c;
                Class txnCls = vitro_qc_class(@"CATransaction");
                Class animCls = vitro_qc_class(@"CABasicAnimation");
                [txnCls begin];
                [txnCls setAnimationDuration:(fv.animateMs / 1000.0)];
                CAMediaTimingFunction *tf = vitro_ease_in_out_timing();
                if (tf != nil) {
                    [txnCls setAnimationTimingFunction:tf];
                }
                view.layer.backgroundColor = newCG;
                if (animCls != Nil) {
                    CABasicAnimation *anim = [animCls animationWithKeyPath:@"backgroundColor"];
                    anim.fromValue = (__bridge id)oldCG;
                    anim.toValue = (__bridge id)newCG;
                    anim.duration = fv.animateMs / 1000.0;
                    [view.layer addAnimation:anim forKey:@"vitroBackgroundColor"];
                }
                [txnCls commit];
            } else {
                fv.bgColor = c;
                [view setNeedsDisplay:YES];
            }
            if (view.window != nil) {
                [view.window invalidateCursorRectsForView:view];
            }
        } else {
            view.layer.backgroundColor = c ? c.CGColor : nil;
        }
    } else if (vitro_key_equals(prop, "vibrancy")) {
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            [(VitroFlippedView *)view applyVibrancyStyle:vitro_string_from_val(&prop->value)];
        }
    } else if (vitro_key_equals(prop, "background_gradient")) {
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            [(VitroFlippedView *)view applyBackgroundGradient:vitro_string_from_val(&prop->value)];
        }
    } else if (vitro_key_equals(prop, "border_color")) {
        NSColor *c = vitro_color_from_val(&prop->value);
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            ((VitroFlippedView *)view).borderColor = c;
            [view setNeedsDisplay:YES];
        } else {
            view.layer.borderColor = c ? c.CGColor : nil;
        }
    } else if (vitro_key_equals(prop, "border_width")) {
        double bw = vitro_number_from_val(&prop->value, 0.0);
        if (bw < 0.0) bw = 0.0;
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            ((VitroFlippedView *)view).borderWidth = (CGFloat)bw;
            [view setNeedsDisplay:YES];
        } else {
            view.layer.borderWidth = (CGFloat)bw;
        }
    } else if (vitro_key_equals(prop, "border_radius")) {
        double br = vitro_number_from_val(&prop->value, 0.0);
        if (br < 0.0) br = 0.0;
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            ((VitroFlippedView *)view).cornerRadius = (CGFloat)br;
            [view setNeedsDisplay:YES];
            if (view.window != nil) {
                [view.window invalidateCursorRectsForView:view];
            }
        } else {
            view.layer.cornerRadius = (CGFloat)br;
        }
    } else if (vitro_key_equals(prop, "shadow_opacity")) {
        double sop = vitro_number_from_val(&prop->value, 0.0);
        if (sop < 0.0) sop = 0.0;
        if (sop > 1.0) sop = 1.0;
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            VitroFlippedView *fv = (VitroFlippedView *)view;
            fv.shadowOpacity = (float)sop;
            fv.hasExplicitShadowOpacity = YES;
            [view setNeedsDisplay:YES];
        } else {
            view.layer.shadowColor = [NSColor blackColor].CGColor;
            view.layer.shadowOpacity = (float)sop;
        }
    } else if (vitro_key_equals(prop, "shadow_radius")) {
        double sr = vitro_number_from_val(&prop->value, 6.0);
        if (sr < 0.0) sr = 0.0;
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            VitroFlippedView *fv = (VitroFlippedView *)view;
            fv.shadowRadius = (CGFloat)sr;
            fv.hasExplicitShadowRadius = YES;
            [view setNeedsDisplay:YES];
        } else {
            view.layer.shadowRadius = (CGFloat)sr;
        }
    } else if (vitro_key_equals(prop, "shadow_offset_y")) {
        double soy = vitro_number_from_val(&prop->value, 2.0);
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            VitroFlippedView *fv = (VitroFlippedView *)view;
            fv.shadowOffsetY = (CGFloat)soy;
            fv.hasExplicitShadowOffsetY = YES;
            [view setNeedsDisplay:YES];
        } else {
            view.layer.shadowOffset = CGSizeMake(0.0, -(CGFloat)soy);
        }
    } else if (vitro_key_equals(prop, "a11y_label")) {
        NSString *label = vitro_string_from_val(&prop->value);
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            ((VitroFlippedView *)view).vitroA11yLabel = label;
        }
        view.accessibilityLabel = label;
    } else if (vitro_key_equals(prop, "a11y_role")) {
        NSString *roleStr = vitro_string_from_val(&prop->value);
        NSAccessibilityRole role = NSAccessibilityGroupRole;
        BOOL isLeafElement = NO;
        if ([roleStr isEqualToString:@"button"]) {
            role = NSAccessibilityButtonRole;
            isLeafElement = YES;
        } else if ([roleStr isEqualToString:@"heading"] || [roleStr isEqualToString:@"text"]) {
            role = NSAccessibilityStaticTextRole;
            isLeafElement = YES;
        } else if ([roleStr isEqualToString:@"textbox"]) {
            role = NSAccessibilityTextFieldRole;
            isLeafElement = YES;
        } else if ([roleStr isEqualToString:@"checkbox"]) {
            role = NSAccessibilityCheckBoxRole;
            isLeafElement = YES;
        } else if ([roleStr isEqualToString:@"list"]) {
            role = NSAccessibilityListRole;
        } else if ([roleStr isEqualToString:@"dialog"]) {
            role = NSAccessibilitySheetRole;
        } else if ([roleStr isEqualToString:@"image"]) {
            role = NSAccessibilityImageRole;
            isLeafElement = YES;
        } else if ([roleStr isEqualToString:@"scroll_area"]) {
            role = NSAccessibilityScrollAreaRole;
        }
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            VitroFlippedView *fv = (VitroFlippedView *)view;
            fv.vitroA11yRole = role;
            fv.vitroA11yInteractive = (role == NSAccessibilityButtonRole || role == NSAccessibilityCheckBoxRole);
        } else {
            view.accessibilityRole = role;
            view.accessibilityElement = isLeafElement;
        }
    } else if (vitro_key_equals(prop, "tooltip")) {
        NSString *tip = vitro_string_from_val(&prop->value);
        view.toolTip = (tip != nil && tip.length > 0) ? tip : nil;
    } else if (vitro_key_equals(prop, "context_menu")) {
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            NSString *spec = vitro_string_from_val(&prop->value);
            VitroFlippedView *fv = (VitroFlippedView *)view;
            if (spec != nil && spec.length > 0) {
                NSArray<NSString *> *parts = [spec componentsSeparatedByString:@"|"];
                NSMutableArray<NSString *> *items = [NSMutableArray arrayWithCapacity:parts.count];
                for (NSString *part in parts) {
                    if (part.length > 0) {
                        [items addObject:part];
                    }
                }
                fv.contextMenuItems = (items.count > 0) ? [items copy] : nil;
            } else {
                fv.contextMenuItems = nil;
            }
        }
    } else if (vitro_key_equals(prop, "accept_file_drop")) {
        if ([view isKindOfClass:[VitroFlippedView class]]) {
            BOOL accept = vitro_bool_from_val(&prop->value, NO);
            VitroFlippedView *fv = (VitroFlippedView *)view;
            fv.acceptFileDrop = accept;
            if (accept) {
                [fv registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
            } else {
                [fv unregisterDraggedTypes];
            }
        }
    }
}

- (void)handleUpdateProps:(uint32_t)nodeId
                    props:(const vitro_prop_t *)props
                    count:(uint16_t)count {
    VitroNodeEntry *entry = _nodes[@(nodeId)];
    if (entry == nil || props == NULL) {
        return;
    }

    BOOL fontDirty = NO;
    BOOL textDirty = NO;
    BOOL alignDirty = NO;
    BOOL scrollDirty = NO;

    /* Apply animate_ms (and multiline for text inputs) first so unordered prop maps behave
     * deterministically in the same batch. */
    for (uint16_t i = 0; i < count; i++) {
        if (vitro_key_equals(&props[i], "animate_ms")) {
            [self applyCommonLayerProp:&props[i] toView:entry.view];
        } else if (entry.primitive == VITRO_PRIM_TEXT_INPUT &&
                   vitro_key_equals(&props[i], "multiline")) {
            VitroTextInputView *ti = (VitroTextInputView *)entry.view;
            BOOL ml = vitro_bool_from_val(&props[i].value, NO);
            if (ml != ti.isMultiline) {
                [ti rebuildControlWithMultiline:ml secure:ti.isSecure];
            }
        }
    }

    for (uint16_t i = 0; i < count; i++) {
        const vitro_prop_t *p = &props[i];
        if (vitro_key_equals(p, "animate_ms")) {
            continue;
        }
        if (entry.primitive == VITRO_PRIM_TEXT_INPUT && vitro_key_equals(p, "multiline")) {
            continue;
        }

        if (entry.primitive == VITRO_PRIM_WINDOW && entry.window != nil) {
            if (vitro_key_equals(p, "title")) {
                NSString *t = vitro_string_from_val(&p->value);
                if (t != nil) {
                    entry.window.title = t;
                }
            } else if (vitro_key_equals(p, "resizable")) {
                BOOL res = vitro_bool_from_val(&p->value, YES);
                if (res) {
                    entry.window.styleMask |= NSWindowStyleMaskResizable;
                } else {
                    entry.window.styleMask &= ~NSWindowStyleMaskResizable;
                }
            } else if (vitro_key_equals(p, "visible")) {
                BOOL vis = vitro_bool_from_val(&p->value, YES);
                entry.visible = vis;
                if (vis) {
                    [_windowsToShow addObject:entry];
                } else {
                    [entry.window orderOut:nil];
                }
            } else if (vitro_key_equals(p, "background_color")) {
                NSColor *c = vitro_color_from_val(&p->value);
                NSColor *fill = c ?: [NSColor whiteColor];
                double lum = 1.0;
                if (p->value.type == VITRO_VAL_RGBA) {
                    double r = (double)p->value.as.rgba_val.r / 255.0;
                    double g = (double)p->value.as.rgba_val.g / 255.0;
                    double b = (double)p->value.as.rgba_val.b / 255.0;
                    lum = 0.299 * r + 0.587 * g + 0.114 * b;
                }
                NSAppearanceName appName = (lum < 0.45)
                    ? NSAppearanceNameDarkAqua
                    : NSAppearanceNameAqua;
                entry.window.appearance = [NSAppearance appearanceNamed:appName];
                entry.window.backgroundColor = fill;
                if ([entry.view isKindOfClass:[VitroFlippedView class]]) {
                    ((VitroFlippedView *)entry.view).bgColor = fill;
                    [entry.view setNeedsDisplay:YES];
                }
            } else if (vitro_key_equals(p, "vibrancy")) {
                NSString *vib = vitro_string_from_val(&p->value);
                [self applyCommonLayerProp:p toView:entry.view];
                if (vib != nil && vib.length > 0 && ![vib isEqualToString:@"none"]) {
                    entry.window.opaque = NO;
                    entry.window.backgroundColor = [NSColor clearColor];
                    if ([entry.view isKindOfClass:[VitroFlippedView class]]) {
                        ((VitroFlippedView *)entry.view).bgColor = nil;
                        [entry.view setNeedsDisplay:YES];
                    }
                }
            } else if (vitro_key_equals(p, "background_gradient")) {
                [self applyCommonLayerProp:p toView:entry.view];
            } else if (vitro_key_equals(p, "app_name")) {
                vitro_apply_app_name(vitro_string_from_val(&p->value));
            } else if (vitro_key_equals(p, "app_icon")) {
                vitro_apply_app_icon(vitro_string_from_val(&p->value));
            }
            continue;
        }

        [self applyCommonLayerProp:p toView:entry.view];

        switch (entry.primitive) {
            case VITRO_PRIM_TEXT: {
                VitroTextField *tf = (VitroTextField *)entry.view;
                if (vitro_key_equals(p, "content")) {
                    tf.rawText = vitro_string_from_val(&p->value) ?: @"";
                    textDirty = YES;
                } else if (vitro_key_equals(p, "font_family")) {
                    entry.fontFamily = vitro_string_from_val(&p->value);
                    fontDirty = YES;
                } else if (vitro_key_equals(p, "font_size")) {
                    entry.fontSize = (CGFloat)vitro_number_from_val(&p->value, 14.0);
                    fontDirty = YES;
                } else if (vitro_key_equals(p, "font_weight")) {
                    entry.fontWeight = vitro_ns_font_weight(&p->value);
                    fontDirty = YES;
                } else if (vitro_key_equals(p, "tabular_nums")) {
                    BOOL tab = vitro_bool_from_val(&p->value, NO);
                    entry.tabularNums = tab;
                    tf.tabularNums = tab;
                    fontDirty = YES;
                } else if (vitro_key_equals(p, "letter_spacing")) {
                    if (p->value.type == VITRO_VAL_NIL) {
                        tf.hasLetterSpacing = NO;
                        tf.letterSpacing = 0.0;
                    } else {
                        tf.hasLetterSpacing = YES;
                        tf.letterSpacing = vitro_number_from_val(&p->value, 0.0);
                    }
                    textDirty = YES;
                } else if (vitro_key_equals(p, "text_overflow")) {
                    NSString *ov = vitro_string_from_val(&p->value);
                    tf.textOverflow = ov;
                    if ([ov isEqualToString:@"ellipsis"]) {
                        tf.lineBreakMode = NSLineBreakByTruncatingTail;
                        if ([tf.cell isKindOfClass:[NSTextFieldCell class]]) {
                            ((NSTextFieldCell *)tf.cell).truncatesLastVisibleLine = YES;
                        }
                    } else if ([ov isEqualToString:@"clip"]) {
                        tf.lineBreakMode = NSLineBreakByClipping;
                        if ([tf.cell isKindOfClass:[NSTextFieldCell class]]) {
                            ((NSTextFieldCell *)tf.cell).truncatesLastVisibleLine = NO;
                        }
                    } else {
                        tf.lineBreakMode = NSLineBreakByWordWrapping;
                        if ([tf.cell isKindOfClass:[NSTextFieldCell class]]) {
                            ((NSTextFieldCell *)tf.cell).truncatesLastVisibleLine = NO;
                        }
                    }
                    textDirty = YES;
                } else if (vitro_key_equals(p, "color")) {
                    NSColor *c = vitro_color_from_val(&p->value);
                    tf.textColor = c ?: [NSColor blackColor];
                    textDirty = YES;
                } else if (vitro_key_equals(p, "align")) {
                    NSString *a = vitro_string_from_val(&p->value);
                    if ([a isEqualToString:@"center"]) {
                        tf.alignment = NSTextAlignmentCenter;
                    } else if ([a isEqualToString:@"right"]) {
                        tf.alignment = NSTextAlignmentRight;
                    } else {
                        tf.alignment = NSTextAlignmentLeft;
                    }
                    textDirty = YES;
                    alignDirty = YES;
                } else if (vitro_key_equals(p, "max_lines")) {
                    NSInteger maxLines = 0;
                    if (p->value.type == VITRO_VAL_INT64 && p->value.as.int64_val > 0) {
                        maxLines = (NSInteger)p->value.as.int64_val;
                    }
                    tf.maximumNumberOfLines = maxLines;
                    if (maxLines == 1) {
                        tf.usesSingleLineMode = YES;
                        tf.cell.wraps = NO;
                        if (![tf.textOverflow isEqualToString:@"clip"]) {
                            tf.cell.lineBreakMode = NSLineBreakByTruncatingTail;
                        }
                    } else {
                        tf.usesSingleLineMode = NO;
                        tf.cell.wraps = YES;
                    }
                    textDirty = YES;
                } else if (vitro_key_equals(p, "selectable")) {
                    tf.selectable = vitro_bool_from_val(&p->value, NO);
                }
                break;
            }
            case VITRO_PRIM_TEXT_INPUT: {
                VitroTextInputView *ti = (VitroTextInputView *)entry.view;
                if (vitro_key_equals(p, "value")) {
                    [ti setControlledValue:vitro_string_from_val(&p->value)];
                } else if (vitro_key_equals(p, "placeholder")) {
                    ti.placeholderText = vitro_string_from_val(&p->value) ?: @"";
                    [ti applyPlaceholder];
                } else if (vitro_key_equals(p, "placeholder_color")) {
                    ti.placeholderColor = vitro_color_from_val(&p->value);
                    [ti applyPlaceholder];
                } else if (vitro_key_equals(p, "font_family")) {
                    entry.fontFamily = vitro_string_from_val(&p->value);
                    fontDirty = YES;
                } else if (vitro_key_equals(p, "font_size")) {
                    entry.fontSize = (CGFloat)vitro_number_from_val(&p->value, 14.0);
                    fontDirty = YES;
                } else if (vitro_key_equals(p, "font_weight")) {
                    entry.fontWeight = vitro_ns_font_weight(&p->value);
                    fontDirty = YES;
                } else if (vitro_key_equals(p, "tabular_nums")) {
                    BOOL tab = vitro_bool_from_val(&p->value, NO);
                    entry.tabularNums = tab;
                    ti.tabularNums = tab;
                    fontDirty = YES;
                } else if (vitro_key_equals(p, "focus_ring_color")) {
                    ti.focusRingColor = vitro_color_from_val(&p->value);
                    [ti setNeedsDisplay:YES];
                } else if (vitro_key_equals(p, "color")) {
                    ti.inputColor = vitro_color_from_val(&p->value) ?: [NSColor blackColor];
                    ti.field.textColor = ti.inputColor;
                    ti.textView.textColor = ti.inputColor;
                    ti.textView.insertionPointColor = ti.inputColor;
                } else if (vitro_key_equals(p, "multiline")) {
                    BOOL ml = vitro_bool_from_val(&p->value, NO);
                    if (ml != ti.isMultiline) {
                        [ti rebuildControlWithMultiline:ml secure:ti.isSecure];
                    }
                } else if (vitro_key_equals(p, "secure")) {
                    BOOL sec = vitro_bool_from_val(&p->value, NO);
                    if (sec != ti.isSecure) {
                        [ti rebuildControlWithMultiline:ti.isMultiline secure:sec];
                    }
                } else if (vitro_key_equals(p, "disabled")) {
                    ti.isDisabled = vitro_bool_from_val(&p->value, NO);
                    ti.field.enabled = !ti.isDisabled;
                    ti.textView.editable = !ti.isDisabled;
                } else if (vitro_key_equals(p, "max_length")) {
                    if (p->value.type == VITRO_VAL_INT64 && p->value.as.int64_val >= 0) {
                        ti.maxLength = (NSInteger)p->value.as.int64_val;
                    } else {
                        ti.maxLength = -1;
                    }
                } else if (vitro_key_equals(p, "background_color")) {
                    ti.field.drawsBackground = NO;
                    ti.textView.drawsBackground = NO;
                    ti.scrollView.drawsBackground = NO;
                }
                break;
            }
            case VITRO_PRIM_IMAGE: {
                VitroImageView *iv = (VitroImageView *)entry.view;
                if (vitro_key_equals(p, "source")) {
                    [iv setImageFromSource:vitro_string_from_val(&p->value)];
                } else if (vitro_key_equals(p, "symbol")) {
                    [iv setSymbolName:vitro_string_from_val(&p->value)];
                } else if (vitro_key_equals(p, "symbol_color")) {
                    NSColor *c = vitro_color_from_val(&p->value);
                    if (@available(macOS 10.14, *)) {
                        iv.imageView.contentTintColor = c;
                    }
                } else if (vitro_key_equals(p, "fit")) {
                    NSString *f = vitro_string_from_val(&p->value);
                    if ([f isEqualToString:@"cover"]) {
                        iv.fitMode = VitroImageFitCover;
                    } else if ([f isEqualToString:@"fill"]) {
                        iv.fitMode = VitroImageFitFill;
                    } else if ([f isEqualToString:@"none"]) {
                        iv.fitMode = VitroImageFitNone;
                    } else {
                        iv.fitMode = VitroImageFitContain;
                    }
                }
                break;
            }
            case VITRO_PRIM_SCROLL_VIEW: {
                VitroScrollView *sv = (VitroScrollView *)entry.view;
                if (vitro_key_equals(p, "show_scrollbars")) {
                    sv.showScrollbars = vitro_bool_from_val(&p->value, YES);
                    [sv updateScrollerVisibility];
                } else if (vitro_key_equals(p, "direction")) {
                    NSString *d = vitro_string_from_val(&p->value);
                    if ([d isEqualToString:@"horizontal"]) {
                        sv.allowHorizontal = YES;
                        sv.allowVertical = NO;
                    } else if ([d isEqualToString:@"both"]) {
                        sv.allowHorizontal = YES;
                        sv.allowVertical = YES;
                    } else {
                        sv.allowHorizontal = NO;
                        sv.allowVertical = YES;
                    }
                    [sv updateScrollerVisibility];
                } else if (vitro_key_equals(p, "content_width")) {
                    sv.contentWidth = (CGFloat)vitro_number_from_val(&p->value, 0.0);
                    [sv updateDocumentSize];
                } else if (vitro_key_equals(p, "content_height")) {
                    sv.contentHeight = (CGFloat)vitro_number_from_val(&p->value, 0.0);
                    [sv updateDocumentSize];
                } else if (vitro_key_equals(p, "scroll_x") || vitro_key_equals(p, "scroll_y")) {
                    scrollDirty = YES;
                }
                break;
            }
            case VITRO_PRIM_CANVAS: {
                VitroCanvasView *cv = (VitroCanvasView *)entry.view;
                if (vitro_key_equals(p, "commands")) {
                    if (p->value.type == VITRO_VAL_BINARY && p->value.as.binary_val.data != NULL &&
                        p->value.as.binary_val.len > 0) {
                        cv.commandsData = [NSData dataWithBytes:p->value.as.binary_val.data
                                                         length:p->value.as.binary_val.len];
                    } else {
                        cv.commandsData = nil;
                    }
                    [cv setNeedsDisplay:YES];
                } else if (vitro_key_equals(p, "antialias")) {
                    cv.antialias = vitro_bool_from_val(&p->value, YES);
                    [cv setNeedsDisplay:YES];
                }
                break;
            }
            default:
                break;
        }
    }

    if (fontDirty) {
        NSFont *font = vitro_make_ns_font(
            entry.fontFamily, entry.fontSize, entry.fontWeight, entry.tabularNums);
        if (entry.primitive == VITRO_PRIM_TEXT) {
            ((VitroTextField *)entry.view).font = font;
        } else if (entry.primitive == VITRO_PRIM_TEXT_INPUT) {
            VitroTextInputView *ti = (VitroTextInputView *)entry.view;
            ti.inputFont = font;
            ti.field.font = font;
            ti.textView.font = font;
            [ti applyPlaceholder];
            [ti setNeedsLayout:YES];
        }
    }

    if ((textDirty || fontDirty) && entry.primitive == VITRO_PRIM_TEXT) {
        [(VitroTextField *)entry.view applyTextContentAndAttributes];
    }

    if ((alignDirty || fontDirty) && entry.primitive == VITRO_PRIM_TEXT &&
        (entry.absW > 0.0 || entry.absH > 0.0)) {
        [self syncFrameForEntry:entry];
    }

    if (scrollDirty && entry.primitive == VITRO_PRIM_SCROLL_VIEW) {
        VitroScrollView *sv = (VitroScrollView *)entry.view;
        NSPoint target = sv.contentView.bounds.origin;
        for (uint16_t i = 0; i < count; i++) {
            const vitro_prop_t *p = &props[i];
            if (vitro_key_equals(p, "scroll_x")) {
                target.x = (CGFloat)vitro_number_from_val(&p->value, target.x);
            } else if (vitro_key_equals(p, "scroll_y")) {
                target.y = (CGFloat)vitro_number_from_val(&p->value, target.y);
            }
        }
        sv.suppressScrollEvent = YES;
        [sv.contentView scrollToPoint:target];
        [sv reflectScrolledClipView:sv.contentView];
        sv.suppressScrollEvent = NO;
    }
}

- (void)syncFrameForEntry:(VitroNodeEntry *)entry {
    if (entry == nil || entry.view == nil || entry.primitive == VITRO_PRIM_WINDOW) {
        return;
    }

    /* Elixir emits window-absolute coordinates, whereas NSView.frame is relative to its superview
     * (except direct window children, whose superview origin is already (0, 0)). */
    CGFloat localX = entry.absX;
    CGFloat localY = entry.absY;
    if (entry.parentId != 0) {
        VitroNodeEntry *parent = _nodes[@(entry.parentId)];
        if (parent != nil && parent.primitive != VITRO_PRIM_WINDOW) {
            localX -= parent.absX;
            localY -= parent.absY;
        }
    }

    CGFloat localW = (entry.absW > 0.0 && isfinite(entry.absW)) ? entry.absW : 0.0;
    CGFloat localH = (entry.absH > 0.0 && isfinite(entry.absH)) ? entry.absH : 0.0;
    if (entry.primitive == VITRO_PRIM_TEXT) {
        /* Add NSTextField framing slack (plus extra width for wider tabular digits) and shift
         * centered/right-aligned origins so visual text stays aligned with CoreText bounds. */
        VitroTextField *tf = (VitroTextField *)entry.view;
        if (localW > 0.0) {
            CGFloat extraW = 4.0 + (tf.tabularNums ? 10.0 : 0.0);
            if (tf.alignment == NSTextAlignmentCenter) {
                localX -= extraW * 0.5;
            } else if (tf.alignment == NSTextAlignmentRight) {
                localX -= extraW;
            }
            localW += extraW;
        }
        if (localH > 0.0) {
            if (tf.alignment == NSTextAlignmentCenter) {
                localY -= 1.0;
            }
            localH += 2.0;
        }
    }

    entry.view.frame = NSMakeRect(localX, localY, localW, localH);
}

- (void)handleSetFrame:(uint32_t)nodeId x:(float)x y:(float)y w:(float)w h:(float)h {
    VitroNodeEntry *entry = _nodes[@(nodeId)];
    if (entry == nil) {
        return;
    }
    CGFloat cw = (w > 0.0f && isfinite(w)) ? (CGFloat)w : 0.0;
    CGFloat ch = (h > 0.0f && isfinite(h)) ? (CGFloat)h : 0.0;

    if (entry.primitive == VITRO_PRIM_WINDOW && entry.window != nil) {
        entry.absX = 0.0;
        entry.absY = 0.0;
        entry.absW = cw;
        entry.absH = ch;
        NSSize cur = entry.window.contentView ? entry.window.contentView.bounds.size : NSZeroSize;
        if (fabs(cur.width - cw) > 0.5 || fabs(cur.height - ch) > 0.5) {
            entry.windowDelegate.suppressResize = YES;
            [entry.window setContentSize:NSMakeSize(cw, ch)];
            entry.windowDelegate.suppressResize = NO;
        }
        if (entry.visible && !entry.hasShown) {
            [_windowsToShow addObject:entry];
        }
        return;
    }

    CGFloat cx = isfinite(x) ? (CGFloat)x : 0.0;
    CGFloat cy = isfinite(y) ? (CGFloat)y : 0.0;
    BOOL posChanged = (entry.absX != cx || entry.absY != cy);

    entry.absX = cx;
    entry.absY = cy;
    entry.absW = cw;
    entry.absH = ch;

    [self syncFrameForEntry:entry];

    /* Moving a node shifts its absX/absY, so children must recompute parent-relative frames. */
    if (posChanged && entry.childIds.count > 0) {
        for (NSNumber *cid in entry.childIds) {
            VitroNodeEntry *child = _nodes[cid];
            if (child != nil) {
                [self syncFrameForEntry:child];
            }
        }
    }
}

- (void)handleInsertChild:(uint32_t)parentId child:(uint32_t)childId index:(uint32_t)index {
    VitroNodeEntry *parent = _nodes[@(parentId)];
    VitroNodeEntry *child = _nodes[@(childId)];
    if (parent == nil || child == nil || parent.containerView == nil || child.view == nil) {
        return;
    }

    if (child.parentId != 0 && child.parentId != parentId) {
        VitroNodeEntry *oldParent = _nodes[@(child.parentId)];
        if (oldParent != nil) {
            [oldParent.childIds removeObject:@(childId)];
        }
    }
    [parent.childIds removeObject:@(childId)];
    if (index >= parent.childIds.count) {
        [parent.childIds addObject:@(childId)];
    } else {
        [parent.childIds insertObject:@(childId) atIndex:index];
    }
    child.parentId = parentId;

    if (child.view.superview != nil) {
        [child.view removeFromSuperview];
    }

    NSView *container = parent.containerView;
    NSArray<NSView *> *subs = container.subviews;
    NSUInteger offset = 0;
    if ([container isKindOfClass:[VitroFlippedView class]]) {
        VitroFlippedView *fv = (VitroFlippedView *)container;
        if (fv.vibrancyView != nil && fv.vibrancyView.superview == container) {
            offset = 1;
        }
    }
    NSUInteger targetIdx = (NSUInteger)index + offset;
    if (targetIdx >= subs.count) {
        [container addSubview:child.view];
    } else if (targetIdx == 0) {
        [container addSubview:child.view positioned:NSWindowBelow relativeTo:subs.firstObject];
    } else {
        [container addSubview:child.view positioned:NSWindowAbove relativeTo:subs[targetIdx - 1]];
    }

    [self syncFrameForEntry:child];
}

- (void)handleRemoveNode:(uint32_t)parentId child:(uint32_t)childId {
    VitroNodeEntry *parent = _nodes[@(parentId)];
    VitroNodeEntry *child = _nodes[@(childId)];
    if (parent != nil) {
        [parent.childIds removeObject:@(childId)];
    }
    if (child == nil) {
        return;
    }
    if (parent == nil || child.parentId == parentId) {
        child.parentId = 0;
    }
    if (child.view == nil) {
        return;
    }
    if (parent == nil || child.view.superview == parent.containerView) {
        [child.view removeFromSuperview];
    }
}

- (void)handleDestroyNode:(uint32_t)nodeId {
    VitroNodeEntry *entry = _nodes[@(nodeId)];
    if (entry == nil) {
        return;
    }
    [_windowsToShow removeObject:entry];

    if (entry.parentId != 0) {
        VitroNodeEntry *parent = _nodes[@(entry.parentId)];
        if (parent != nil) {
            [parent.childIds removeObject:@(nodeId)];
        }
        entry.parentId = 0;
    }
    for (NSNumber *cid in entry.childIds) {
        VitroNodeEntry *child = _nodes[cid];
        if (child != nil && child.parentId == nodeId) {
            child.parentId = 0;
        }
    }
    [entry.childIds removeAllObjects];

    if (entry.window != nil) {
        entry.window.delegate = nil;
        entry.windowDelegate.driver = nil;
        [entry.window close];
        entry.window = nil;
        entry.windowDelegate = nil;
    }
    if (entry.view != nil) {
        [entry.view removeFromSuperview];
        entry.view = nil;
    }
    entry.containerView = nil;
    [_nodes removeObjectForKey:@(nodeId)];
}

- (void)handleCommitBatch {
    /* Defer showing new windows until commit so initial children, props, and frames are ready. */
    if (_windowsToShow.count > 0) {
        for (VitroNodeEntry *entry in _windowsToShow) {
            if (entry.window != nil && entry.visible) {
                if (!entry.hasShown) {
                    [entry.window center];
                    entry.hasShown = YES;
                }
                [entry.window makeKeyAndOrderFront:nil];
                [NSApp activate];
            }
        }
        [_windowsToShow removeAllObjects];
    }
}

static int vitro_driver_op_cb(const vitro_op_t *op, void *userdata) {
    VitroAppKitDriver *driver = (__bridge VitroAppKitDriver *)userdata;
    switch (op->type) {
        case VITRO_OP_CREATE_NODE:
            [driver handleCreateNode:op->as.create_node.node_id
                           primitive:op->as.create_node.primitive];
            break;
        case VITRO_OP_UPDATE_PROPS:
            [driver handleUpdateProps:op->as.update_props.node_id
                                props:op->as.update_props.props
                                count:op->as.update_props.prop_count];
            break;
        case VITRO_OP_SET_FRAME:
            [driver handleSetFrame:op->as.set_frame.node_id
                                 x:op->as.set_frame.x
                                 y:op->as.set_frame.y
                                 w:op->as.set_frame.w
                                 h:op->as.set_frame.h];
            break;
        case VITRO_OP_INSERT_CHILD:
            [driver handleInsertChild:op->as.insert_child.parent_id
                                child:op->as.insert_child.child_id
                                index:op->as.insert_child.index];
            break;
        case VITRO_OP_REMOVE_NODE:
            [driver handleRemoveNode:op->as.remove_node.parent_id
                               child:op->as.remove_node.child_id];
            break;
        case VITRO_OP_DESTROY_NODE:
            [driver handleDestroyNode:op->as.destroy_node.node_id];
            break;
        case VITRO_OP_COMMIT_BATCH:
            [driver handleCommitBatch];
            break;
    }
    return 0;
}

- (int)applyBatchBytes:(const uint8_t *)buf length:(size_t)len {
    /* Drain transient Obj-C allocations per batch and disable implicit CoreAnimation actions so
     * multi-node layout/frame updates commit atomically without unintended slide animations. */
    @autoreleasepool {
        Class txnCls = vitro_qc_class(@"CATransaction");
        [txnCls begin];
        [txnCls setDisableActions:YES];
        int rc = vitro_protocol_decode_batch(buf, len, vitro_driver_op_cb, (__bridge void *)self);
        [txnCls commit];
        return rc;
    }
}

@end

static void vitro_draw_squircle_dock_bg(void) {
    NSRect squircleRect = NSMakeRect(36.0, 36.0, 440.0, 440.0);
    NSBezierPath *squircle = [NSBezierPath bezierPathWithRoundedRect:squircleRect
                                                             xRadius:104.0
                                                             yRadius:104.0];

    /* Subtle outer drop shadow behind the rounded squircle */
    [NSGraphicsContext saveGraphicsState];
    NSShadow *outerShadow = [[NSShadow alloc] init];
    outerShadow.shadowColor = [NSColor colorWithSRGBRed:0.0
                                                  green:0.0
                                                   blue:0.0
                                                  alpha:0.45];
    outerShadow.shadowOffset = NSMakeSize(0.0, -10.0);
    outerShadow.shadowBlurRadius = 18.0;
    [outerShadow set];
    [[NSColor colorWithSRGBRed:11.0 / 255.0
                         green:17.0 / 255.0
                          blue:32.0 / 255.0
                         alpha:1.0] setFill];
    [squircle fill];
    [NSGraphicsContext restoreGraphicsState];

    /* Rich vertical/diagonal gradient background: #1E1B4B -> #0B1120 */
    NSColor *bgTop = [NSColor colorWithSRGBRed:30.0 / 255.0
                                         green:27.0 / 255.0
                                          blue:75.0 / 255.0
                                         alpha:1.0];
    NSColor *bgBottom = [NSColor colorWithSRGBRed:11.0 / 255.0
                                            green:17.0 / 255.0
                                             blue:32.0 / 255.0
                                            alpha:1.0];
    NSGradient *bgGradient = [[NSGradient alloc] initWithStartingColor:bgTop
                                                           endingColor:bgBottom];
    [bgGradient drawInBezierPath:squircle angle:-75.0];

    /* Subtle translucent glass top-edge inner highlight stroke */
    [NSGraphicsContext saveGraphicsState];
    [squircle addClip];
    NSBezierPath *innerHighlight =
        [NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(squircleRect, 0.0, -1.5)
                                        xRadius:104.0
                                        yRadius:104.0];
    innerHighlight.lineWidth = 3.0;
    [[NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.14] setStroke];
    [innerHighlight stroke];
    [NSGraphicsContext restoreGraphicsState];
}

NSImage *vitro_create_default_app_icon(void) {
    return [NSImage imageWithSize:NSMakeSize(512.0, 512.0)
                          flipped:NO
                   drawingHandler:^BOOL(NSRect dstRect) {
        (void)dstRect;
        vitro_draw_squircle_dock_bg();

        /* Stylized geometric crystal "V" emblem optically centered in the squircle */
        NSPoint topLeftOuter = NSMakePoint(126.0, 384.0);
        NSPoint topLeftInner = NSMakePoint(196.0, 384.0);
        NSPoint centerNotch = NSMakePoint(256.0, 224.0);
        NSPoint topRightInner = NSMakePoint(316.0, 384.0);
        NSPoint topRightOuter = NSMakePoint(386.0, 384.0);
        NSPoint bottomApex = NSMakePoint(256.0, 136.0);

        NSBezierPath *vSilhouette = [NSBezierPath bezierPath];
        [vSilhouette moveToPoint:topLeftOuter];
        [vSilhouette lineToPoint:topLeftInner];
        [vSilhouette lineToPoint:centerNotch];
        [vSilhouette lineToPoint:topRightInner];
        [vSilhouette lineToPoint:topRightOuter];
        [vSilhouette lineToPoint:bottomApex];
        [vSilhouette closePath];

        NSColor *skyBlue = [NSColor colorWithSRGBRed:56.0 / 255.0
                                               green:189.0 / 255.0
                                                blue:248.0 / 255.0
                                               alpha:1.0];
        NSColor *indigo = [NSColor colorWithSRGBRed:99.0 / 255.0
                                              green:102.0 / 255.0
                                               blue:241.0 / 255.0
                                              alpha:1.0];
        NSGradient *vGradient = [[NSGradient alloc] initWithStartingColor:skyBlue
                                                              endingColor:indigo];

        /* Soft luminous glow behind the crystal "V" + base fill to avoid facet seams */
        [NSGraphicsContext saveGraphicsState];
        NSShadow *vGlow = [[NSShadow alloc] init];
        vGlow.shadowColor = [NSColor colorWithSRGBRed:56.0 / 255.0
                                                green:189.0 / 255.0
                                                 blue:248.0 / 255.0
                                                alpha:0.28];
        vGlow.shadowOffset = NSMakeSize(0.0, -4.0);
        vGlow.shadowBlurRadius = 18.0;
        [vGlow set];
        [skyBlue setFill];
        [vSilhouette fill];
        [NSGraphicsContext restoreGraphicsState];

        [vGradient drawInBezierPath:vSilhouette angle:-90.0];

        /* Left crystal facet */
        NSBezierPath *leftFacet = [NSBezierPath bezierPath];
        [leftFacet moveToPoint:topLeftOuter];
        [leftFacet lineToPoint:topLeftInner];
        [leftFacet lineToPoint:centerNotch];
        [leftFacet lineToPoint:bottomApex];
        [leftFacet closePath];
        [vGradient drawInBezierPath:leftFacet angle:-65.0];

        /* Right crystal facet with subtle depth shading along the central ridge */
        NSBezierPath *rightFacet = [NSBezierPath bezierPath];
        [rightFacet moveToPoint:bottomApex];
        [rightFacet lineToPoint:centerNotch];
        [rightFacet lineToPoint:topRightInner];
        [rightFacet lineToPoint:topRightOuter];
        [rightFacet closePath];
        [vGradient drawInBezierPath:rightFacet angle:-115.0];
        [[NSColor colorWithSRGBRed:11.0 / 255.0
                             green:17.0 / 255.0
                              blue:32.0 / 255.0
                             alpha:0.15] setFill];
        [rightFacet fill];

        /* Crisp facet highlight strokes */
        vSilhouette.lineWidth = 2.0;
        vSilhouette.lineJoinStyle = NSLineJoinStyleRound;
        [[NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.24] setStroke];
        [vSilhouette stroke];

        NSBezierPath *centerSpine = [NSBezierPath bezierPath];
        [centerSpine moveToPoint:centerNotch];
        [centerSpine lineToPoint:bottomApex];
        centerSpine.lineWidth = 2.0;
        centerSpine.lineCapStyle = NSLineCapStyleRound;
        [[NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.36] setStroke];
        [centerSpine stroke];

        return YES;
    }];
}

NSImage *vitro_create_app_icon_from_spec(NSString * _Nullable spec) {
    if (spec == nil || spec.length == 0 || [spec isEqualToString:@"default"]) {
        return vitro_create_default_app_icon();
    }

    if ([spec hasPrefix:@"sf:"]) {
        NSString *rest = [spec substringFromIndex:3];
        if (rest.length > 0) {
            NSString *symbolName = rest;
            NSColor *accentColor = [NSColor colorWithSRGBRed:56.0 / 255.0
                                                       green:189.0 / 255.0
                                                        blue:248.0 / 255.0
                                                       alpha:1.0];
            NSRange colon = [rest rangeOfString:@":"];
            if (colon.location != NSNotFound) {
                symbolName = [rest substringToIndex:colon.location];
                NSString *colorStr = [rest substringFromIndex:colon.location + 1];
                CGFloat r = 0.0, g = 0.0, b = 0.0, a = 1.0;
                if (vitro_parse_hex_rgba(colorStr, &r, &g, &b, &a)) {
                    accentColor = [NSColor colorWithSRGBRed:r green:g blue:b alpha:a];
                }
            }

            if (symbolName.length > 0) {
                if (@available(macOS 11.0, *)) {
                    NSImage *symbolImg = [NSImage imageWithSystemSymbolName:symbolName
                                                   accessibilityDescription:symbolName];
                    if (symbolImg != nil) {
                        NSImageSymbolConfiguration *cfg =
                            [NSImageSymbolConfiguration configurationWithPointSize:200.0
                                                                            weight:NSFontWeightMedium];
                        NSImage *configured = [symbolImg imageWithSymbolConfiguration:cfg] ?: symbolImg;
                        return [NSImage imageWithSize:NSMakeSize(512.0, 512.0)
                                              flipped:NO
                                       drawingHandler:^BOOL(NSRect dstRect) {
                            (void)dstRect;
                            vitro_draw_squircle_dock_bg();

                            NSSize symSize = configured.size;
                            CGFloat targetBox = 230.0;
                            CGFloat scale = 1.0;
                            if (symSize.width > 0.0 && symSize.height > 0.0) {
                                scale = MIN(targetBox / symSize.width, targetBox / symSize.height);
                            }
                            CGFloat drawW = (symSize.width > 0.0) ? (symSize.width * scale) : targetBox;
                            CGFloat drawH = (symSize.height > 0.0) ? (symSize.height * scale) : targetBox;
                            NSRect symRect = NSMakeRect(
                                256.0 - drawW * 0.5,
                                256.0 - drawH * 0.5,
                                drawW,
                                drawH
                            );

                            NSImage *tinted = [NSImage imageWithSize:symRect.size
                                                             flipped:NO
                                                      drawingHandler:^BOOL(NSRect rect) {
                                [configured drawInRect:rect
                                              fromRect:NSZeroRect
                                             operation:NSCompositingOperationSourceOver
                                              fraction:1.0];
                                [accentColor setFill];
                                NSRectFillUsingOperation(rect, NSCompositingOperationSourceIn);
                                return YES;
                            }];

                            [NSGraphicsContext saveGraphicsState];
                            NSShadow *glow = [[NSShadow alloc] init];
                            glow.shadowColor = [accentColor colorWithAlphaComponent:0.38];
                            glow.shadowOffset = NSMakeSize(0.0, -4.0);
                            glow.shadowBlurRadius = 18.0;
                            [glow set];
                            [tinted drawInRect:symRect
                                      fromRect:NSZeroRect
                                     operation:NSCompositingOperationSourceOver
                                      fraction:1.0];
                            [NSGraphicsContext restoreGraphicsState];

                            return YES;
                        }];
                    }
                }
            }
        }
        return vitro_create_default_app_icon();
    }

    NSImage *fileImg = [[NSImage alloc] initWithContentsOfFile:spec];
    if (fileImg != nil && fileImg.isValid && fileImg.size.width > 0.0 && fileImg.size.height > 0.0) {
        return fileImg;
    }

    return vitro_create_default_app_icon();
}

/* Update app/Dock branding dynamically at runtime because `vitro_macos_host` runs as a bare
 * binary without an Info.plist `.app` bundle. */
void vitro_apply_app_name(NSString * _Nullable name) {
    NSString *resolved = (name != nil && name.length > 0)
        ? name
        : [[NSProcessInfo processInfo] processName];
    if (resolved == nil || resolved.length == 0) {
        resolved = @"Vitro";
    }
    NSMenu *mainMenu = [NSApp mainMenu];
    if (mainMenu == nil || mainMenu.numberOfItems == 0) {
        return;
    }
    NSMenuItem *appMenuItem = [mainMenu itemAtIndex:0];
    appMenuItem.title = resolved;
    NSMenu *appMenu = appMenuItem.submenu;
    if (appMenu != nil) {
        appMenu.title = resolved;
        for (NSMenuItem *item in appMenu.itemArray) {
            if (item.action == @selector(terminate:)) {
                item.title = [NSString stringWithFormat:@"Quit %@", resolved];
            }
        }
    }
}

void vitro_apply_app_icon(NSString * _Nullable spec) {
    NSImage *icon = vitro_create_app_icon_from_spec(spec);
    if (icon != nil) {
        [NSApp setApplicationIconImage:icon];
    }
}

int vitro_appkit_apply_batch(VitroAppKitDriver *driver, const uint8_t *buf, size_t len) {
    if (driver == nil) {
        return VITRO_ERR_NULL_ARG;
    }
    return [driver applyBatchBytes:buf length:len];
}
