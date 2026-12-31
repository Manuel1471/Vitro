#import "uikit_driver.h"

#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static Class _Nullable vitro_ios_qc_class(NSString *name) {
    Class cls = NSClassFromString(name);
    if (cls == Nil) {
        dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY | RTLD_GLOBAL);
        cls = NSClassFromString(name);
    }
    return cls;
}

@interface VitroUIKitDriver ()
@property (nonatomic, strong, nullable) UIWindow *hostWindow;
- (void)emitEvent:(const vitro_event_t *)event;
- (void)notifySafeAreaDidChange:(UIEdgeInsets)insets;
@end

@interface VitroUIKitDriver (VitroHostWindow)
- (instancetype)initWithWindow:(nullable UIWindow *)window
                 eventCallback:(nullable vitro_event_cb)callback
                      userdata:(nullable void *)userdata;
- (void)attachHostWindow:(nullable UIWindow *)window;
- (void)resetTree;
@end

static UIWindowScene * _Nullable vitro_ios_active_window_scene(void) {
    UIApplication *app = [UIApplication sharedApplication];
    UIWindowScene *fallback = nil;
    for (UIScene *scene in app.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState == UISceneActivationStateForegroundActive) {
                return ws;
            }
            if (fallback == nil) {
                fallback = ws;
            }
        }
    }
    return fallback;
}

static CGRect vitro_ios_default_screen_bounds(void) {
    UIWindowScene *ws = vitro_ios_active_window_scene();
    if (ws != nil) {
        return ws.coordinateSpace.bounds;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return [UIScreen mainScreen].bounds;
#pragma clang diagnostic pop
}

/* --- Value Decoding Helpers --- */

static NSString * _Nullable vitro_ios_string_from_val(const vitro_val_t *val) {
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

static BOOL vitro_ios_bool_from_val(const vitro_val_t *val, BOOL defaultVal) {
    if (val->type == VITRO_VAL_BOOL) {
        return val->as.bool_val ? YES : NO;
    }
    return defaultVal;
}

static double vitro_ios_number_from_val(const vitro_val_t *val, double defaultVal) {
    if (val->type == VITRO_VAL_FLOAT64) {
        return isfinite(val->as.float64_val) ? val->as.float64_val : defaultVal;
    }
    if (val->type == VITRO_VAL_INT64) {
        return (double)val->as.int64_val;
    }
    return defaultVal;
}

static UIColor * _Nullable vitro_ios_color_from_val(const vitro_val_t *val) {
    if (val->type == VITRO_VAL_RGBA) {
        return [UIColor colorWithRed:(CGFloat)val->as.rgba_val.r / 255.0
                               green:(CGFloat)val->as.rgba_val.g / 255.0
                                blue:(CGFloat)val->as.rgba_val.b / 255.0
                               alpha:(CGFloat)val->as.rgba_val.a / 255.0];
    }
    return nil;
}

static BOOL vitro_ios_key_equals(const vitro_prop_t *prop, const char *lit) {
    size_t len = strlen(lit);
    return (prop->key_len == len && prop->key != NULL && memcmp(prop->key, lit, len) == 0);
}

static UIFontWeight vitro_uifont_weight(const vitro_val_t *val) {
    if (val->type == VITRO_VAL_ATOM || val->type == VITRO_VAL_BINARY) {
        NSString *s = vitro_ios_string_from_val(val);
        if ([s isEqualToString:@"bold"]) return UIFontWeightBold;
        if ([s isEqualToString:@"semibold"]) return UIFontWeightSemibold;
        if ([s isEqualToString:@"medium"]) return UIFontWeightMedium;
        if ([s isEqualToString:@"light"]) return UIFontWeightLight;
        return UIFontWeightRegular;
    }
    if (val->type == VITRO_VAL_INT64) {
        int64_t w = val->as.int64_val;
        if (w >= 700) return UIFontWeightBold;
        if (w >= 600) return UIFontWeightSemibold;
        if (w >= 500) return UIFontWeightMedium;
        if (w <= 300) return UIFontWeightLight;
        return UIFontWeightRegular;
    }
    return UIFontWeightRegular;
}

static UIFont *vitro_make_uifont(
    NSString * _Nullable family,
    CGFloat size,
    UIFontWeight weight,
    BOOL tabularNums
) {
    CGFloat sz = (size > 0.0 && isfinite(size)) ? size : 14.0;
    if (tabularNums) {
        return [UIFont monospacedDigitSystemFontOfSize:sz weight:weight];
    }
    if (family != nil && family.length > 0 && ![family isEqualToString:@"system"]) {
        UIFont *named = [UIFont fontWithName:family size:sz];
        if (named != nil) {
            return named;
        }
    }
    return [UIFont systemFontOfSize:sz weight:weight];
}

static BOOL vitro_ios_parse_hex_rgba(NSString *hex, CGFloat *r, CGFloat *g, CGFloat *b, CGFloat *a) {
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

static BOOL vitro_ios_parse_linear_gradient(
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
        if (!vitro_ios_parse_hex_rgba(part, &r, &g, &b, &a)) {
            return NO;
        }
        UIColor *col = [UIColor colorWithRed:r green:g blue:b alpha:a];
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

static CAGradientLayer * _Nullable vitro_ios_find_gradient_layer(UIView *view) {
    for (CALayer *sub in view.layer.sublayers) {
        if ([sub.name isEqualToString:@"vitroGradient"]) {
            return (CAGradientLayer *)sub;
        }
    }
    return nil;
}

static UIVisualEffectView * _Nullable vitro_ios_find_vibrancy_view(UIView *view) {
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UIVisualEffectView class]] &&
            (sub.tag == 998877 ||
             [sub.accessibilityIdentifier isEqualToString:@"vitroVibrancy"] ||
             [sub.layer.name isEqualToString:@"vitroVibrancy"])) {
            return (UIVisualEffectView *)sub;
        }
    }
    return nil;
}

static void vitro_ios_sync_decorations(UIView *view) {
    if (view == nil) {
        return;
    }
    CAGradientLayer *grad = vitro_ios_find_gradient_layer(view);
    if (grad != nil) {
        Class txnCls = vitro_ios_qc_class(@"CATransaction");
        [txnCls begin];
        [txnCls setDisableActions:YES];
        grad.frame = view.bounds;
        grad.cornerRadius = view.layer.cornerRadius;
        grad.masksToBounds = (view.layer.cornerRadius > 0.0 || view.clipsToBounds);
        [txnCls commit];
    }
    UIVisualEffectView *vev = vitro_ios_find_vibrancy_view(view);
    if (vev != nil) {
        vev.frame = view.bounds;
        vev.layer.cornerRadius = view.layer.cornerRadius;
        vev.clipsToBounds = (view.layer.cornerRadius > 0.0 || view.clipsToBounds);
    }
}

static void vitro_ios_apply_vibrancy(UIView *view, NSString * _Nullable style) {
    if (view == nil) {
        return;
    }
    UIVisualEffectView *existing = vitro_ios_find_vibrancy_view(view);
    if (style == nil || style.length == 0 || [style isEqualToString:@"none"]) {
        if (existing != nil) {
            [existing removeFromSuperview];
        }
        return;
    }

    UIBlurEffectStyle blurStyle = UIBlurEffectStyleSystemChromeMaterial;
    if ([style isEqualToString:@"sidebar"]) {
        blurStyle = UIBlurEffectStyleSystemChromeMaterial;
    } else if ([style isEqualToString:@"header"]) {
        blurStyle = UIBlurEffectStyleSystemThinMaterial;
    } else if ([style isEqualToString:@"hud"]) {
        blurStyle = UIBlurEffectStyleSystemMaterialDark;
    } else if ([style isEqualToString:@"popover"]) {
        blurStyle = UIBlurEffectStyleSystemMaterial;
    } else if ([style isEqualToString:@"under_window"]) {
        blurStyle = UIBlurEffectStyleSystemUltraThinMaterial;
    } else {
        return;
    }

    UIBlurEffect *effect = [UIBlurEffect effectWithStyle:blurStyle];
    if (existing == nil) {
        UIVisualEffectView *vev = [[UIVisualEffectView alloc] initWithEffect:effect];
        vev.tag = 998877;
        vev.accessibilityIdentifier = @"vitroVibrancy";
        vev.layer.name = @"vitroVibrancy";
        vev.frame = view.bounds;
        vev.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        vev.userInteractionEnabled = NO;
        vev.layer.cornerRadius = view.layer.cornerRadius;
        vev.clipsToBounds = (view.layer.cornerRadius > 0.0 || view.clipsToBounds);
        [view insertSubview:vev atIndex:0];
    } else {
        existing.effect = effect;
        existing.frame = view.bounds;
        existing.layer.cornerRadius = view.layer.cornerRadius;
        existing.clipsToBounds = (view.layer.cornerRadius > 0.0 || view.clipsToBounds);
        if (view.subviews.firstObject != existing) {
            [view insertSubview:existing atIndex:0];
        }
    }
}

static void vitro_ios_apply_gradient(UIView *view, NSString * _Nullable spec) {
    if (view == nil) {
        return;
    }
    CAGradientLayer *existing = vitro_ios_find_gradient_layer(view);
    CGPoint startPt = CGPointZero;
    CGPoint endPt = CGPointZero;
    NSArray *cgColors = nil;
    if (!vitro_ios_parse_linear_gradient(spec, &startPt, &endPt, &cgColors)) {
        if (existing != nil) {
            [existing removeFromSuperlayer];
        }
        return;
    }

    if (existing == nil) {
        Class gradCls = vitro_ios_qc_class(@"CAGradientLayer");
        if (gradCls == Nil) {
            return;
        }
        existing = [gradCls layer];
        existing.name = @"vitroGradient";
        [view.layer insertSublayer:existing atIndex:0];
    }

    Class txnCls = vitro_ios_qc_class(@"CATransaction");
    [txnCls begin];
    [txnCls setDisableActions:YES];
    existing.zPosition = -1000.0;
    existing.colors = cgColors;
    existing.startPoint = startPt;
    existing.endPoint = endPt;
    existing.frame = view.bounds;
    existing.cornerRadius = view.layer.cornerRadius;
    existing.masksToBounds = (view.layer.cornerRadius > 0.0 || view.clipsToBounds);
    [txnCls commit];
}

static void vitro_ios_dispatch_touch(
    VitroUIKitDriver *driver,
    uint32_t nodeId,
    vitro_event_type_t type,
    UIView *view,
    NSSet<UITouch *> *touches
) {
    if (driver == nil || nodeId == 0) {
        return;
    }
    UITouch *touch = [touches anyObject];
    if (touch == nil) {
        return;
    }
    CGPoint pt = [touch locationInView:view];
    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.node_id = nodeId;
    ev.as.pointer.x = (float)pt.x;
    ev.as.pointer.y = (float)pt.y;
    ev.as.pointer.button = VITRO_BUTTON_PRIMARY;
    ev.as.pointer.modifiers = 0;
    [driver emitEvent:&ev];
}

/* --- Root ViewController (Window + Safe Area Insets) --- */

@interface VitroRootViewController : UIViewController
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak, nullable) VitroUIKitDriver *driver;
@end

@implementation VitroRootViewController

- (UIStatusBarStyle)preferredStatusBarStyle {
    UIColor *bg = self.view.backgroundColor;
    if (bg != nil) {
        CGFloat r = 0.0, g = 0.0, b = 0.0, a = 1.0;
        if ([bg getRed:&r green:&g blue:&b alpha:&a]) {
            CGFloat lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            if (lum > 0.6) {
                return UIStatusBarStyleDarkContent;
            }
        }
    }
    return UIStatusBarStyleLightContent;
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self.driver notifySafeAreaDidChange:self.view.safeAreaInsets];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.driver != nil && self.nodeId != 0) {
        CGSize sz = self.view.bounds.size;
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = VITRO_EVENT_WINDOW_RESIZE;
        ev.node_id = self.nodeId;
        ev.as.window_resize.width = (float)sz.width;
        ev.as.window_resize.height = (float)sz.height;
        [self.driver emitEvent:&ev];
    }
}

@end

/* --- UIView Primitive --- */

@interface VitroTouchView : UIView
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak, nullable) VitroUIKitDriver *driver;
@property (nonatomic, assign) double animateMs;
@end

@implementation VitroTouchView

- (void)layoutSubviews {
    [super layoutSubviews];
    vitro_ios_sync_decorations(self);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_DOWN, self, touches);
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_MOVE, self, touches);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, touches);
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, touches);
}

@end

/* --- UILabel Primitive --- */

@interface VitroLabel : UILabel
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak, nullable) VitroUIKitDriver *driver;
@property (nonatomic, copy, nullable) NSString *fontFamily;
@property (nonatomic, assign) CGFloat fontSize;
@property (nonatomic, assign) UIFontWeight fontWeight;
@property (nonatomic, assign) BOOL tabularNums;
@property (nonatomic, assign) BOOL hasLetterSpacing;
@property (nonatomic, assign) double letterSpacing;
@property (nonatomic, copy) NSString *rawText;
- (void)applyTextContentAndAttributes;
@end

@implementation VitroLabel

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self != nil) {
        self.userInteractionEnabled = YES;
        self.numberOfLines = 0;
        _rawText = @"";
        _fontSize = 14.0;
        _fontWeight = UIFontWeightRegular;
        self.font = [UIFont systemFontOfSize:_fontSize weight:_fontWeight];
    }
    return self;
}

- (void)applyTextContentAndAttributes {
    NSString *txt = self.rawText ?: @"";
    if (self.hasLetterSpacing) {
        NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
        ps.alignment = self.textAlignment;
        ps.lineBreakMode = self.lineBreakMode;
        NSDictionary *attrs = @{
            NSFontAttributeName: self.font ?: [UIFont systemFontOfSize:14.0],
            NSForegroundColorAttributeName: self.textColor ?: UIColor.blackColor,
            NSKernAttributeName: @(self.letterSpacing),
            NSParagraphStyleAttributeName: ps
        };
        self.attributedText = [[NSAttributedString alloc] initWithString:txt attributes:attrs];
    } else {
        self.text = txt;
    }
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_DOWN, self, touches);
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_MOVE, self, touches);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, touches);
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, touches);
}

@end

/* --- UITextField / UITextView Primitive --- */

@interface VitroSingleLineTextField : UITextField
@end

@implementation VitroSingleLineTextField

- (CGRect)textRectForBounds:(CGRect)bounds {
    CGFloat pad = MIN(10.0, MAX(0.0, bounds.size.width * 0.5));
    return UIEdgeInsetsInsetRect(bounds, UIEdgeInsetsMake(0.0, pad, 0.0, pad));
}

- (CGRect)editingRectForBounds:(CGRect)bounds {
    return [self textRectForBounds:bounds];
}

- (CGRect)placeholderRectForBounds:(CGRect)bounds {
    return [self textRectForBounds:bounds];
}

@end

@interface VitroIOSTextInputView : UIView <UITextFieldDelegate, UITextViewDelegate>
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak, nullable) VitroUIKitDriver *driver;
@property (nonatomic, strong, nullable) VitroSingleLineTextField *field;
@property (nonatomic, strong, nullable) UITextView *textView;
@property (nonatomic, strong, nullable) UILabel *placeholderLabel;
@property (nonatomic, assign) BOOL isMultiline;
@property (nonatomic, assign) BOOL isSecure;
@property (nonatomic, assign) BOOL isDisabled;
@property (nonatomic, assign) BOOL suppressChange;
@property (nonatomic, assign) NSInteger maxLength;
@property (nonatomic, copy) NSString *currentValue;
@property (nonatomic, copy, nullable) NSString *placeholderText;
@property (nonatomic, strong, nullable) UIColor *placeholderColor;
@property (nonatomic, copy, nullable) NSString *fontFamily;
@property (nonatomic, assign) CGFloat fontSize;
@property (nonatomic, assign) UIFontWeight fontWeight;
@property (nonatomic, assign) BOOL tabularNums;
@property (nonatomic, strong) UIFont *inputFont;
@property (nonatomic, strong) UIColor *inputColor;
@property (nonatomic, assign) NSTextAlignment textAlignment;
@property (nonatomic, strong, nullable) UIColor *focusRingColor;
@property (nonatomic, strong, nullable) UIColor *baseBorderColor;
@property (nonatomic, assign) CGFloat baseBorderWidth;
@property (nonatomic, assign) BOOL isFocused;
- (void)rebuildControlWithMultiline:(BOOL)multiline;
- (void)applyPlaceholder;
- (void)applyFont;
- (void)setControlledValue:(NSString *)value;
- (void)refreshBorderAppearance;
@end

@implementation VitroIOSTextInputView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self != nil) {
        _maxLength = -1;
        _fontSize = 14.0;
        _fontWeight = UIFontWeightRegular;
        _inputFont = [UIFont systemFontOfSize:_fontSize weight:_fontWeight];
        _inputColor = UIColor.blackColor;
        _textAlignment = NSTextAlignmentLeft;
        _currentValue = @"";
        self.clipsToBounds = YES;
        [self rebuildControlWithMultiline:NO];
    }
    return self;
}

- (void)dealloc {
    _field.delegate = nil;
    _textView.delegate = nil;
}

- (void)rebuildControlWithMultiline:(BOOL)multiline {
    if (self.field != nil) {
        self.field.delegate = nil;
        [self.field removeTarget:self
                          action:@selector(editingChanged:)
                forControlEvents:UIControlEventEditingChanged];
        [self.field removeFromSuperview];
        self.field = nil;
    }
    if (self.textView != nil) {
        self.textView.delegate = nil;
        [self.textView removeFromSuperview];
        self.textView = nil;
    }
    if (self.placeholderLabel != nil) {
        [self.placeholderLabel removeFromSuperview];
        self.placeholderLabel = nil;
    }

    self.isMultiline = multiline;

    if (multiline) {
        UITextView *tv = [[UITextView alloc] initWithFrame:self.bounds];
        tv.delegate = self;
        tv.backgroundColor = UIColor.clearColor;
        tv.font = self.inputFont ?: [UIFont systemFontOfSize:14.0];
        tv.textColor = self.inputColor ?: UIColor.blackColor;
        tv.tintColor = self.inputColor ?: UIColor.blackColor;
        tv.textAlignment = self.textAlignment;
        tv.editable = !self.isDisabled;
        tv.selectable = YES;
        tv.textContainerInset = UIEdgeInsetsMake(8.0, 6.0, 8.0, 6.0);
        self.suppressChange = YES;
        tv.text = self.currentValue ?: @"";
        self.suppressChange = NO;
        self.textView = tv;
        [self addSubview:tv];

        UILabel *ph = [[UILabel alloc] initWithFrame:CGRectZero];
        ph.numberOfLines = 0;
        ph.userInteractionEnabled = NO;
        ph.backgroundColor = UIColor.clearColor;
        self.placeholderLabel = ph;
        [self addSubview:ph];
        [self applyPlaceholder];
    } else {
        VitroSingleLineTextField *tf = [[VitroSingleLineTextField alloc] initWithFrame:self.bounds];
        tf.delegate = self;
        tf.borderStyle = UITextBorderStyleNone;
        tf.backgroundColor = UIColor.clearColor;
        tf.font = self.inputFont ?: [UIFont systemFontOfSize:14.0];
        tf.textColor = self.inputColor ?: UIColor.blackColor;
        tf.textAlignment = self.textAlignment;
        tf.secureTextEntry = self.isSecure;
        tf.enabled = !self.isDisabled;
        self.suppressChange = YES;
        tf.text = self.currentValue ?: @"";
        self.suppressChange = NO;
        [tf addTarget:self
               action:@selector(editingChanged:)
             forControlEvents:UIControlEventEditingChanged];
        self.field = tf;
        [self addSubview:tf];
        [self applyPlaceholder];
    }

    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    vitro_ios_sync_decorations(self);
    if (self.isMultiline) {
        self.textView.frame = self.bounds;
        if (self.placeholderLabel != nil && self.textView != nil) {
            UIEdgeInsets inset = self.textView.textContainerInset;
            CGFloat linePad = self.textView.textContainer.lineFragmentPadding;
            CGFloat px = inset.left + linePad;
            CGFloat py = inset.top;
            CGFloat maxW = MAX(0.0, self.bounds.size.width - px - inset.right - linePad);
            CGFloat maxH = MAX(0.0, self.bounds.size.height - py - inset.bottom);
            CGSize fit = [self.placeholderLabel sizeThatFits:CGSizeMake(maxW, maxH)];
            self.placeholderLabel.frame = CGRectMake(px, py, maxW, MIN(maxH, ceil(fit.height)));
        }
    } else if (self.field != nil) {
        self.field.frame = self.bounds;
    }
}

- (void)updateMultilinePlaceholderVisibility {
    if (self.placeholderLabel == nil) {
        return;
    }
    BOOL empty = (self.currentValue == nil || self.currentValue.length == 0);
    self.placeholderLabel.hidden =
        (!empty || self.placeholderText == nil || self.placeholderText.length == 0);
}

- (void)applyPlaceholder {
    NSString *ph = self.placeholderText ?: @"";
    UIFont *f = self.inputFont ?: [UIFont systemFontOfSize:14.0];
    if (self.field != nil) {
        if (self.placeholderColor != nil && ph.length > 0) {
            NSDictionary *attrs = @{
                NSForegroundColorAttributeName: self.placeholderColor,
                NSFontAttributeName: f
            };
            self.field.attributedPlaceholder =
                [[NSAttributedString alloc] initWithString:ph attributes:attrs];
        } else {
            self.field.attributedPlaceholder = nil;
            self.field.placeholder = ph;
        }
    }
    if (self.placeholderLabel != nil) {
        self.placeholderLabel.font = f;
        self.placeholderLabel.textColor =
            self.placeholderColor ?: [UIColor placeholderTextColor];
        self.placeholderLabel.text = ph;
        self.placeholderLabel.textAlignment = self.textAlignment;
        [self updateMultilinePlaceholderVisibility];
        [self setNeedsLayout];
    }
}

- (void)applyFont {
    UIFont *f = vitro_make_uifont(
        self.fontFamily, self.fontSize, self.fontWeight, self.tabularNums);
    self.inputFont = f;
    self.field.font = f;
    self.textView.font = f;
    [self applyPlaceholder];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)setControlledValue:(NSString *)value {
    NSString *next = value ?: @"";
    self.currentValue = next;
    if (self.isMultiline) {
        if (self.textView != nil && self.textView.markedTextRange == nil &&
            ![(self.textView.text ?: @"") isEqualToString:next]) {
            self.suppressChange = YES;
            self.textView.text = next;
            self.suppressChange = NO;
        }
        [self updateMultilinePlaceholderVisibility];
    } else if (self.field != nil && self.field.markedTextRange == nil &&
               ![(self.field.text ?: @"") isEqualToString:next]) {
        self.suppressChange = YES;
        self.field.text = next;
        self.suppressChange = NO;
    }
}

- (void)handleTextDidChangeWithString:(NSString *)raw {
    if (self.suppressChange || self.driver == nil || self.nodeId == 0) {
        return;
    }
    NSString *str = raw ?: @"";
    BOOL hasMarked = self.isMultiline
        ? (self.textView != nil && self.textView.markedTextRange != nil)
        : (self.field != nil && self.field.markedTextRange != nil);
    if (self.maxLength > 0 && (NSInteger)str.length > self.maxLength && !hasMarked) {
        str = [str substringToIndex:(NSUInteger)self.maxLength];
        self.suppressChange = YES;
        if (self.isMultiline) {
            self.textView.text = str;
        } else {
            self.field.text = str;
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
    [self refreshBorderAppearance];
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

- (void)editingChanged:(UITextField *)sender {
    [self handleTextDidChangeWithString:sender.text];
}

- (void)textFieldDidBeginEditing:(UITextField *)textField {
    (void)textField;
    [self emitFocusChanged:YES];
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
    (void)textField;
    [self emitFocusChanged:NO];
}

- (void)textViewDidChange:(UITextView *)textView {
    [self handleTextDidChangeWithString:textView.text];
}

- (void)textViewDidBeginEditing:(UITextView *)textView {
    (void)textView;
    [self emitFocusChanged:YES];
}

- (void)textViewDidEndEditing:(UITextView *)textView {
    (void)textView;
    [self emitFocusChanged:NO];
}

- (void)refreshBorderAppearance {
    if (self.isFocused && self.focusRingColor != nil) {
        self.layer.borderColor = self.focusRingColor.CGColor;
        self.layer.borderWidth = MAX(self.baseBorderWidth, 2.0);
    } else {
        self.layer.borderColor = self.baseBorderColor ? self.baseBorderColor.CGColor : nil;
        self.layer.borderWidth = self.baseBorderWidth;
    }
}

@end

/* --- UIImageView Primitive --- */

@interface VitroImageView : UIImageView
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak, nullable) VitroUIKitDriver *driver;
@end

@implementation VitroImageView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self != nil) {
        self.userInteractionEnabled = YES;
        self.contentMode = UIViewContentModeScaleAspectFit;
        self.clipsToBounds = YES;
    }
    return self;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_DOWN, self, touches);
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_MOVE, self, touches);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, touches);
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, touches);
}

@end

/* --- UIScrollView Primitive --- */

@interface VitroScrollView : UIScrollView <UIScrollViewDelegate>
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak, nullable) VitroUIKitDriver *driver;
@property (nonatomic, assign) BOOL suppressScroll;
@end

@implementation VitroScrollView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self != nil) {
        self.delegate = self;
        self.showsVerticalScrollIndicator = YES;
        self.showsHorizontalScrollIndicator = NO;
    }
    return self;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (self.suppressScroll || self.driver == nil || self.nodeId == 0) {
        return;
    }
    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_SCROLL;
    ev.node_id = self.nodeId;
    ev.as.scroll.scroll_x = (float)scrollView.contentOffset.x;
    ev.as.scroll.scroll_y = (float)scrollView.contentOffset.y;
    [self.driver emitEvent:&ev];
}

@end

/* --- VitroCanvasUIView Primitive --- */

@interface VitroCanvasUIView : UIView
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, weak, nullable) VitroUIKitDriver *driver;
@property (nonatomic, copy, nullable) NSData *commandsData;
@property (nonatomic, assign) BOOL antialias;
@property (nonatomic, strong, nullable) UIColor *canvasBgColor;
@end

@implementation VitroCanvasUIView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self != nil) {
        _antialias = YES;
        self.opaque = NO;
        self.backgroundColor = UIColor.clearColor;
    }
    return self;
}

static uint32_t vitro_ios_read_u32_be(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static float vitro_ios_read_f32_be(const uint8_t *p) {
    uint32_t bits = vitro_ios_read_u32_be(p);
    float val = 0.0f;
    memcpy(&val, &bits, sizeof(val));
    return val;
}

- (void)drawRect:(CGRect)rect {
    (void)rect;
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (ctx == NULL) {
        return;
    }

    CGContextSaveGState(ctx);
    CGContextSetShouldAntialias(ctx, self.antialias ? true : false);

    if (self.canvasBgColor != nil) {
        CGContextSetFillColorWithColor(ctx, self.canvasBgColor.CGColor);
        CGContextFillRect(ctx, self.bounds);
    }

    if (self.commandsData != nil && self.commandsData.length > 0) {
        const uint8_t *bytes = (const uint8_t *)self.commandsData.bytes;
        size_t len = self.commandsData.length;
        size_t pos = 0;

        while (pos < len) {
            uint8_t cmd = bytes[pos++];
            if (cmd == 0x01 && len - pos >= 20) {
                float x = vitro_ios_read_f32_be(bytes + pos);
                float y = vitro_ios_read_f32_be(bytes + pos + 4);
                float w = vitro_ios_read_f32_be(bytes + pos + 8);
                float h = vitro_ios_read_f32_be(bytes + pos + 12);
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
                float x = vitro_ios_read_f32_be(bytes + pos);
                float y = vitro_ios_read_f32_be(bytes + pos + 4);
                float w = vitro_ios_read_f32_be(bytes + pos + 8);
                float h = vitro_ios_read_f32_be(bytes + pos + 12);
                float radius = vitro_ios_read_f32_be(bytes + pos + 16);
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
                float x = vitro_ios_read_f32_be(bytes + pos);
                float y = vitro_ios_read_f32_be(bytes + pos + 4);
                float w = vitro_ios_read_f32_be(bytes + pos + 8);
                float h = vitro_ios_read_f32_be(bytes + pos + 12);
                float lw = vitro_ios_read_f32_be(bytes + pos + 16);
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
                float cx = vitro_ios_read_f32_be(bytes + pos);
                float cy = vitro_ios_read_f32_be(bytes + pos + 4);
                float r = vitro_ios_read_f32_be(bytes + pos + 8);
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
                float x1 = vitro_ios_read_f32_be(bytes + pos);
                float y1 = vitro_ios_read_f32_be(bytes + pos + 4);
                float x2 = vitro_ios_read_f32_be(bytes + pos + 8);
                float y2 = vitro_ios_read_f32_be(bytes + pos + 12);
                float lw = vitro_ios_read_f32_be(bytes + pos + 16);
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

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_DOWN, self, touches);
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_MOVE, self, touches);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, touches);
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    vitro_ios_dispatch_touch(self.driver, self.nodeId, VITRO_EVENT_POINTER_UP, self, touches);
}

@end

/* --- Node Registry Entry --- */

@interface VitroIOSNodeEntry : NSObject
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, assign) vitro_primitive_t primitive;
@property (nonatomic, strong, nullable) UIWindow *window;
@property (nonatomic, strong, nullable) VitroRootViewController *rootController;
@property (nonatomic, strong, nullable) UIView *view;
@property (nonatomic, strong, nullable) UIView *containerView;
@property (nonatomic, assign) uint32_t parentId;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *childIds;
@property (nonatomic, assign) CGFloat absX;
@property (nonatomic, assign) CGFloat absY;
@property (nonatomic, assign) CGFloat absW;
@property (nonatomic, assign) CGFloat absH;
@property (nonatomic, assign) BOOL visible;
@property (nonatomic, assign) BOOL isHostWindow;
@property (nonatomic, assign) BOOL hasShown;
@end

@implementation VitroIOSNodeEntry
@end

/* --- VitroUIKitDriver --- */

@implementation VitroUIKitDriver {
    vitro_event_cb _eventCallback;
    void *_eventUserdata;
    vitro_ios_safe_area_cb _safeAreaCallback;
    void *_safeAreaUserdata;
    NSMutableDictionary<NSNumber *, VitroIOSNodeEntry *> *_nodes;
    NSMutableArray<VitroIOSNodeEntry *> *_windowsToShow;
    UIEdgeInsets _safeAreaInsets;
}

- (UIEdgeInsets)safeAreaInsets {
    return _safeAreaInsets;
}

- (instancetype)initWithEventCallback:(vitro_event_cb)callback userdata:(void *)userdata {
    self = [super init];
    if (self != nil) {
        _eventCallback = callback;
        _eventUserdata = userdata;
        _nodes = [NSMutableDictionary dictionary];
        _windowsToShow = [NSMutableArray array];
        _safeAreaInsets = UIEdgeInsetsZero;
    }
    return self;
}

- (void)setSafeAreaCallback:(vitro_ios_safe_area_cb)callback userdata:(void *)userdata {
    _safeAreaCallback = callback;
    _safeAreaUserdata = userdata;
}

- (void)emitEvent:(const vitro_event_t *)event {
    if (_eventCallback != NULL && event != NULL) {
        _eventCallback(event, _eventUserdata);
    }
}

- (void)notifySafeAreaDidChange:(UIEdgeInsets)insets {
    _safeAreaInsets = insets;
    if (_safeAreaCallback != NULL) {
        vitro_safe_area_insets_t out = {
            .top = insets.top,
            .right = insets.right,
            .bottom = insets.bottom,
            .left = insets.left
        };
        _safeAreaCallback(out, _safeAreaUserdata);
    }
}

- (void)handleCreateNode:(uint32_t)nodeId primitive:(vitro_primitive_t)primitive {
    if (nodeId == 0) {
        return;
    }
    if (_nodes[@(nodeId)] != nil) {
        [self handleDestroyNode:nodeId];
    }

    VitroIOSNodeEntry *entry = [[VitroIOSNodeEntry alloc] init];
    entry.nodeId = nodeId;
    entry.primitive = primitive;
    entry.parentId = 0;
    entry.childIds = [NSMutableArray array];
    entry.visible = YES;

    switch (primitive) {
        case VITRO_PRIM_WINDOW: {
            UIWindow *win = self.hostWindow;
            BOOL isHost = (win != nil);
            if (win == nil) {
                UIWindowScene *scene = vitro_ios_active_window_scene();
                if (scene != nil) {
                    win = [[UIWindow alloc] initWithWindowScene:scene];
                    win.frame = scene.coordinateSpace.bounds;
                } else {
                    win = [[UIWindow alloc] initWithFrame:vitro_ios_default_screen_bounds()];
                }
            }

            VitroRootViewController *vc = [[VitroRootViewController alloc] init];
            vc.nodeId = nodeId;
            vc.driver = self;
            VitroTouchView *rootView = [[VitroTouchView alloc] initWithFrame:win.bounds];
            rootView.nodeId = nodeId;
            rootView.driver = self;
            rootView.autoresizingMask =
                UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            if (isHost && win.rootViewController != nil &&
                win.rootViewController.view.backgroundColor != nil) {
                rootView.backgroundColor = win.rootViewController.view.backgroundColor;
            } else {
                rootView.backgroundColor = UIColor.whiteColor;
            }
            vc.view = rootView;
            win.rootViewController = vc;

            entry.window = win;
            entry.isHostWindow = isHost;
            entry.rootController = vc;
            entry.view = rootView;
            entry.containerView = rootView;
            [_windowsToShow addObject:entry];
            break;
        }
        case VITRO_PRIM_VIEW: {
            VitroTouchView *v = [[VitroTouchView alloc] initWithFrame:CGRectZero];
            v.nodeId = nodeId;
            v.driver = self;
            entry.view = v;
            entry.containerView = v;
            break;
        }
        case VITRO_PRIM_TEXT: {
            VitroLabel *lbl = [[VitroLabel alloc] initWithFrame:CGRectZero];
            lbl.nodeId = nodeId;
            lbl.driver = self;
            entry.view = lbl;
            break;
        }
        case VITRO_PRIM_TEXT_INPUT: {
            VitroIOSTextInputView *ti = [[VitroIOSTextInputView alloc] initWithFrame:CGRectZero];
            ti.nodeId = nodeId;
            ti.driver = self;
            entry.view = ti;
            break;
        }
        case VITRO_PRIM_IMAGE: {
            VitroImageView *iv = [[VitroImageView alloc] initWithFrame:CGRectZero];
            iv.nodeId = nodeId;
            iv.driver = self;
            entry.view = iv;
            break;
        }
        case VITRO_PRIM_SCROLL_VIEW: {
            VitroScrollView *sv = [[VitroScrollView alloc] initWithFrame:CGRectZero];
            sv.nodeId = nodeId;
            sv.driver = self;
            entry.view = sv;
            entry.containerView = sv;
            break;
        }
        case VITRO_PRIM_CANVAS: {
            VitroCanvasUIView *cv = [[VitroCanvasUIView alloc] initWithFrame:CGRectZero];
            cv.nodeId = nodeId;
            cv.driver = self;
            entry.view = cv;
            break;
        }
    }

    _nodes[@(nodeId)] = entry;
}

- (void)applyCommonLayerProp:(const vitro_prop_t *)prop toView:(UIView *)view {
    if (view == nil) {
        return;
    }
    if (vitro_ios_key_equals(prop, "animate_ms")) {
        double ms = vitro_ios_number_from_val(&prop->value, 0.0);
        if (ms < 0.0) ms = 0.0;
        if ([view isKindOfClass:[VitroTouchView class]]) {
            ((VitroTouchView *)view).animateMs = ms;
        }
    } else if (vitro_ios_key_equals(prop, "opacity")) {
        double op = vitro_ios_number_from_val(&prop->value, 1.0);
        if (op < 0.0) op = 0.0;
        if (op > 1.0) op = 1.0;
        double animMs = [view isKindOfClass:[VitroTouchView class]]
            ? ((VitroTouchView *)view).animateMs
            : 0.0;
        if (animMs > 0.0) {
            [UIView animateWithDuration:(animMs / 1000.0) animations:^{
                view.alpha = (CGFloat)op;
            }];
        } else {
            view.alpha = (CGFloat)op;
        }
    } else if (vitro_ios_key_equals(prop, "visible")) {
        view.hidden = !vitro_ios_bool_from_val(&prop->value, YES);
    } else if (vitro_ios_key_equals(prop, "clip")) {
        view.clipsToBounds = vitro_ios_bool_from_val(&prop->value, NO);
        vitro_ios_sync_decorations(view);
    } else if (vitro_ios_key_equals(prop, "background_color")) {
        UIColor *c = vitro_ios_color_from_val(&prop->value);
        if ([view isKindOfClass:[VitroCanvasUIView class]]) {
            ((VitroCanvasUIView *)view).canvasBgColor = c;
            [view setNeedsDisplay];
        } else {
            double animMs = [view isKindOfClass:[VitroTouchView class]]
                ? ((VitroTouchView *)view).animateMs
                : 0.0;
            if (animMs > 0.0) {
                [UIView animateWithDuration:(animMs / 1000.0) animations:^{
                    view.backgroundColor = c;
                }];
            } else {
                view.backgroundColor = c;
            }
        }
    } else if (vitro_ios_key_equals(prop, "vibrancy")) {
        vitro_ios_apply_vibrancy(view, vitro_ios_string_from_val(&prop->value));
    } else if (vitro_ios_key_equals(prop, "background_gradient")) {
        vitro_ios_apply_gradient(view, vitro_ios_string_from_val(&prop->value));
    } else if (vitro_ios_key_equals(prop, "border_color")) {
        UIColor *c = vitro_ios_color_from_val(&prop->value);
        if ([view isKindOfClass:[VitroIOSTextInputView class]]) {
            VitroIOSTextInputView *ti = (VitroIOSTextInputView *)view;
            ti.baseBorderColor = c;
            [ti refreshBorderAppearance];
        } else {
            view.layer.borderColor = c ? c.CGColor : nil;
        }
    } else if (vitro_ios_key_equals(prop, "border_width")) {
        double bw = vitro_ios_number_from_val(&prop->value, 0.0);
        CGFloat width = (CGFloat)(bw > 0.0 ? bw : 0.0);
        if ([view isKindOfClass:[VitroIOSTextInputView class]]) {
            VitroIOSTextInputView *ti = (VitroIOSTextInputView *)view;
            ti.baseBorderWidth = width;
            [ti refreshBorderAppearance];
        } else {
            view.layer.borderWidth = width;
        }
    } else if (vitro_ios_key_equals(prop, "border_radius")) {
        double br = vitro_ios_number_from_val(&prop->value, 0.0);
        view.layer.cornerRadius = (CGFloat)(br > 0.0 ? br : 0.0);
        vitro_ios_sync_decorations(view);
    }
}

- (void)handleUpdateProps:(uint32_t)nodeId
                    props:(const vitro_prop_t *)props
                    count:(uint16_t)count {
    VitroIOSNodeEntry *entry = _nodes[@(nodeId)];
    if (entry == nil || props == NULL) {
        return;
    }

    BOOL textDirty = NO;
    BOOL alignDirty = NO;

    for (uint16_t i = 0; i < count; i++) {
        if (vitro_ios_key_equals(&props[i], "animate_ms")) {
            [self applyCommonLayerProp:&props[i] toView:entry.view];
        } else if (entry.primitive == VITRO_PRIM_TEXT_INPUT &&
                   vitro_ios_key_equals(&props[i], "multiline")) {
            VitroIOSTextInputView *ti = (VitroIOSTextInputView *)entry.view;
            BOOL ml = vitro_ios_bool_from_val(&props[i].value, NO);
            if (ml != ti.isMultiline) {
                [ti rebuildControlWithMultiline:ml];
            }
        }
    }

    for (uint16_t i = 0; i < count; i++) {
        const vitro_prop_t *p = &props[i];
        if (vitro_ios_key_equals(p, "animate_ms")) {
            continue;
        }
        if (entry.primitive == VITRO_PRIM_TEXT_INPUT && vitro_ios_key_equals(p, "multiline")) {
            continue;
        }
        [self applyCommonLayerProp:p toView:entry.view];

        switch (entry.primitive) {
            case VITRO_PRIM_WINDOW: {
                if (vitro_ios_key_equals(p, "visible")) {
                    entry.visible = vitro_ios_bool_from_val(&p->value, YES);
                    if (!entry.isHostWindow) {
                        entry.window.hidden = !entry.visible;
                    }
                } else if (vitro_ios_key_equals(p, "background_color")) {
                    [entry.rootController setNeedsStatusBarAppearanceUpdate];
                }
                break;
            }
            case VITRO_PRIM_VIEW:
                break;
            case VITRO_PRIM_TEXT: {
                VitroLabel *lbl = (VitroLabel *)entry.view;
                if (vitro_ios_key_equals(p, "content")) {
                    lbl.rawText = vitro_ios_string_from_val(&p->value) ?: @"";
                    textDirty = YES;
                } else if (vitro_ios_key_equals(p, "color")) {
                    lbl.textColor = vitro_ios_color_from_val(&p->value) ?: UIColor.blackColor;
                    textDirty = YES;
                } else if (vitro_ios_key_equals(p, "font_family")) {
                    lbl.fontFamily = vitro_ios_string_from_val(&p->value);
                    lbl.font = vitro_make_uifont(
                        lbl.fontFamily, lbl.fontSize, lbl.fontWeight, lbl.tabularNums);
                    textDirty = YES;
                } else if (vitro_ios_key_equals(p, "font_size")) {
                    lbl.fontSize = (CGFloat)vitro_ios_number_from_val(&p->value, 14.0);
                    lbl.font = vitro_make_uifont(
                        lbl.fontFamily, lbl.fontSize, lbl.fontWeight, lbl.tabularNums);
                    textDirty = YES;
                } else if (vitro_ios_key_equals(p, "font_weight")) {
                    lbl.fontWeight = vitro_uifont_weight(&p->value);
                    lbl.font = vitro_make_uifont(
                        lbl.fontFamily, lbl.fontSize, lbl.fontWeight, lbl.tabularNums);
                    textDirty = YES;
                } else if (vitro_ios_key_equals(p, "tabular_nums")) {
                    lbl.tabularNums = vitro_ios_bool_from_val(&p->value, NO);
                    lbl.font = vitro_make_uifont(
                        lbl.fontFamily, lbl.fontSize, lbl.fontWeight, lbl.tabularNums);
                    textDirty = YES;
                } else if (vitro_ios_key_equals(p, "letter_spacing")) {
                    if (p->value.type == VITRO_VAL_NIL) {
                        lbl.hasLetterSpacing = NO;
                        lbl.letterSpacing = 0.0;
                    } else {
                        lbl.hasLetterSpacing = YES;
                        lbl.letterSpacing = vitro_ios_number_from_val(&p->value, 0.0);
                    }
                    textDirty = YES;
                } else if (vitro_ios_key_equals(p, "text_overflow")) {
                    NSString *ov = vitro_ios_string_from_val(&p->value);
                    if ([ov isEqualToString:@"ellipsis"]) {
                        lbl.lineBreakMode = NSLineBreakByTruncatingTail;
                    } else if ([ov isEqualToString:@"clip"]) {
                        lbl.lineBreakMode = NSLineBreakByClipping;
                    } else {
                        lbl.lineBreakMode = NSLineBreakByWordWrapping;
                    }
                    textDirty = YES;
                } else if (vitro_ios_key_equals(p, "max_lines")) {
                    if (p->value.type == VITRO_VAL_INT64) {
                        lbl.numberOfLines = (NSInteger)MAX(0, p->value.as.int64_val);
                    }
                } else if (vitro_ios_key_equals(p, "align")) {
                    NSString *al = vitro_ios_string_from_val(&p->value);
                    if ([al isEqualToString:@"center"]) {
                        lbl.textAlignment = NSTextAlignmentCenter;
                    } else if ([al isEqualToString:@"right"]) {
                        lbl.textAlignment = NSTextAlignmentRight;
                    } else {
                        lbl.textAlignment = NSTextAlignmentLeft;
                    }
                    textDirty = YES;
                    alignDirty = YES;
                }
                break;
            }
            case VITRO_PRIM_TEXT_INPUT: {
                VitroIOSTextInputView *ti = (VitroIOSTextInputView *)entry.view;
                if (vitro_ios_key_equals(p, "value")) {
                    [ti setControlledValue:vitro_ios_string_from_val(&p->value) ?: @""];
                } else if (vitro_ios_key_equals(p, "placeholder")) {
                    ti.placeholderText = vitro_ios_string_from_val(&p->value) ?: @"";
                    [ti applyPlaceholder];
                } else if (vitro_ios_key_equals(p, "placeholder_color")) {
                    ti.placeholderColor = vitro_ios_color_from_val(&p->value);
                    [ti applyPlaceholder];
                } else if (vitro_ios_key_equals(p, "focus_ring_color")) {
                    ti.focusRingColor = vitro_ios_color_from_val(&p->value);
                    [ti refreshBorderAppearance];
                } else if (vitro_ios_key_equals(p, "secure")) {
                    ti.isSecure = vitro_ios_bool_from_val(&p->value, NO);
                    ti.field.secureTextEntry = ti.isSecure;
                } else if (vitro_ios_key_equals(p, "disabled")) {
                    ti.isDisabled = vitro_ios_bool_from_val(&p->value, NO);
                    ti.field.enabled = !ti.isDisabled;
                    ti.textView.editable = !ti.isDisabled;
                } else if (vitro_ios_key_equals(p, "max_length")) {
                    if (p->value.type == VITRO_VAL_INT64 && p->value.as.int64_val >= 0) {
                        ti.maxLength = (NSInteger)p->value.as.int64_val;
                    } else {
                        ti.maxLength = -1;
                    }
                } else if (vitro_ios_key_equals(p, "color")) {
                    ti.inputColor = vitro_ios_color_from_val(&p->value) ?: UIColor.blackColor;
                    ti.field.textColor = ti.inputColor;
                    ti.textView.textColor = ti.inputColor;
                    ti.textView.tintColor = ti.inputColor;
                } else if (vitro_ios_key_equals(p, "font_family")) {
                    ti.fontFamily = vitro_ios_string_from_val(&p->value);
                    [ti applyFont];
                } else if (vitro_ios_key_equals(p, "font_size")) {
                    ti.fontSize = (CGFloat)vitro_ios_number_from_val(&p->value, 14.0);
                    [ti applyFont];
                } else if (vitro_ios_key_equals(p, "font_weight")) {
                    ti.fontWeight = vitro_uifont_weight(&p->value);
                    [ti applyFont];
                } else if (vitro_ios_key_equals(p, "tabular_nums")) {
                    ti.tabularNums = vitro_ios_bool_from_val(&p->value, NO);
                    [ti applyFont];
                } else if (vitro_ios_key_equals(p, "align")) {
                    NSString *al = vitro_ios_string_from_val(&p->value);
                    if ([al isEqualToString:@"center"]) {
                        ti.textAlignment = NSTextAlignmentCenter;
                    } else if ([al isEqualToString:@"right"]) {
                        ti.textAlignment = NSTextAlignmentRight;
                    } else {
                        ti.textAlignment = NSTextAlignmentLeft;
                    }
                    ti.field.textAlignment = ti.textAlignment;
                    ti.textView.textAlignment = ti.textAlignment;
                    ti.placeholderLabel.textAlignment = ti.textAlignment;
                }
                break;
            }
            case VITRO_PRIM_IMAGE: {
                VitroImageView *iv = (VitroImageView *)entry.view;
                if (vitro_ios_key_equals(p, "source")) {
                    NSString *src = vitro_ios_string_from_val(&p->value);
                    if (src != nil && src.length > 0) {
                        UIImage *img = [UIImage imageWithContentsOfFile:src];
                        if (img == nil) {
                            img = [UIImage imageNamed:src];
                        }
                        iv.image = img;
                    } else {
                        iv.image = nil;
                    }
                } else if (vitro_ios_key_equals(p, "symbol")) {
                    NSString *sym = vitro_ios_string_from_val(&p->value);
                    if (sym != nil && sym.length > 0) {
                        iv.image = [UIImage systemImageNamed:sym];
                    } else {
                        iv.image = nil;
                    }
                } else if (vitro_ios_key_equals(p, "symbol_color")) {
                    iv.tintColor = vitro_ios_color_from_val(&p->value);
                } else if (vitro_ios_key_equals(p, "fit")) {
                    NSString *fit = vitro_ios_string_from_val(&p->value);
                    if ([fit isEqualToString:@"cover"]) {
                        iv.contentMode = UIViewContentModeScaleAspectFill;
                    } else if ([fit isEqualToString:@"fill"]) {
                        iv.contentMode = UIViewContentModeScaleToFill;
                    } else if ([fit isEqualToString:@"none"]) {
                        iv.contentMode = UIViewContentModeCenter;
                    } else {
                        iv.contentMode = UIViewContentModeScaleAspectFit;
                    }
                }
                break;
            }
            case VITRO_PRIM_SCROLL_VIEW: {
                VitroScrollView *sv = (VitroScrollView *)entry.view;
                CGSize cs = sv.contentSize;
                CGPoint offset = sv.contentOffset;
                if (vitro_ios_key_equals(p, "content_width")) {
                    cs.width = (CGFloat)vitro_ios_number_from_val(&p->value, cs.width);
                    sv.contentSize = cs;
                } else if (vitro_ios_key_equals(p, "content_height")) {
                    cs.height = (CGFloat)vitro_ios_number_from_val(&p->value, cs.height);
                    sv.contentSize = cs;
                } else if (vitro_ios_key_equals(p, "scroll_x")) {
                    offset.x = (CGFloat)vitro_ios_number_from_val(&p->value, offset.x);
                    sv.suppressScroll = YES;
                    [sv setContentOffset:offset animated:NO];
                    sv.suppressScroll = NO;
                } else if (vitro_ios_key_equals(p, "scroll_y")) {
                    offset.y = (CGFloat)vitro_ios_number_from_val(&p->value, offset.y);
                    sv.suppressScroll = YES;
                    [sv setContentOffset:offset animated:NO];
                    sv.suppressScroll = NO;
                } else if (vitro_ios_key_equals(p, "show_scrollbars")) {
                    BOOL show = vitro_ios_bool_from_val(&p->value, YES);
                    sv.showsVerticalScrollIndicator = show;
                    sv.showsHorizontalScrollIndicator = show;
                }
                break;
            }
            case VITRO_PRIM_CANVAS: {
                VitroCanvasUIView *cv = (VitroCanvasUIView *)entry.view;
                if (vitro_ios_key_equals(p, "commands") && p->value.type == VITRO_VAL_BINARY) {
                    if (p->value.as.binary_val.data != NULL && p->value.as.binary_val.len > 0) {
                        cv.commandsData = [NSData dataWithBytes:p->value.as.binary_val.data
                                                         length:p->value.as.binary_val.len];
                    } else {
                        cv.commandsData = nil;
                    }
                    [cv setNeedsDisplay];
                } else if (vitro_ios_key_equals(p, "antialias")) {
                    cv.antialias = vitro_ios_bool_from_val(&p->value, YES);
                    [cv setNeedsDisplay];
                }
                break;
            }
        }
    }

    if (textDirty && entry.primitive == VITRO_PRIM_TEXT) {
        [(VitroLabel *)entry.view applyTextContentAndAttributes];
    }

    if (alignDirty && entry.primitive == VITRO_PRIM_TEXT &&
        (entry.absW > 0.0 || entry.absH > 0.0)) {
        [self syncFrameForEntry:entry];
    }
}

- (void)syncFrameForEntry:(VitroIOSNodeEntry *)entry {
    if (entry == nil || entry.view == nil || entry.primitive == VITRO_PRIM_WINDOW) {
        return;
    }

    CGFloat localX = entry.absX;
    CGFloat localY = entry.absY;
    if (entry.parentId != 0) {
        VitroIOSNodeEntry *parent = _nodes[@(entry.parentId)];
        if (parent != nil && parent.primitive != VITRO_PRIM_WINDOW) {
            localX -= parent.absX;
            localY -= parent.absY;
        }
    }

    CGFloat localW = (entry.absW > 0.0 && isfinite(entry.absW)) ? entry.absW : 0.0;
    CGFloat localH = (entry.absH > 0.0 && isfinite(entry.absH)) ? entry.absH : 0.0;
    if (entry.primitive == VITRO_PRIM_TEXT) {
        VitroLabel *lbl = (VitroLabel *)entry.view;
        if (localW > 0.0) {
            if (lbl.textAlignment == NSTextAlignmentCenter) {
                localX -= 2.0;
            }
            localW += 4.0;
        }
        if (localH > 0.0) {
            if (lbl.textAlignment == NSTextAlignmentCenter) {
                localY -= 1.0;
            }
            localH += 2.0;
        }
    }

    entry.view.frame = CGRectMake(localX, localY, localW, localH);
    vitro_ios_sync_decorations(entry.view);
}

- (void)handleSetFrame:(uint32_t)nodeId x:(float)x y:(float)y w:(float)w h:(float)h {
    VitroIOSNodeEntry *entry = _nodes[@(nodeId)];
    if (entry == nil || entry.view == nil) {
        return;
    }
    CGFloat cx = isfinite(x) ? (CGFloat)x : 0.0;
    CGFloat cy = isfinite(y) ? (CGFloat)y : 0.0;
    CGFloat cw = (w > 0.0f && isfinite(w)) ? (CGFloat)w : 0.0;
    CGFloat ch = (h > 0.0f && isfinite(h)) ? (CGFloat)h : 0.0;

    if (entry.primitive == VITRO_PRIM_WINDOW && entry.window != nil) {
        entry.absX = 0.0;
        entry.absY = 0.0;
        entry.absW = cw;
        entry.absH = ch;
        if (!entry.isHostWindow && entry.window.windowScene == nil && cw > 0.0 && ch > 0.0) {
            entry.window.frame = CGRectMake(cx, cy, cw, ch);
        }
        entry.view.frame = entry.window.bounds;
        if (entry.visible && !entry.hasShown && ![_windowsToShow containsObject:entry]) {
            [_windowsToShow addObject:entry];
        }
        return;
    }

    BOOL posChanged = (entry.absX != cx || entry.absY != cy);
    entry.absX = cx;
    entry.absY = cy;
    entry.absW = cw;
    entry.absH = ch;

    [self syncFrameForEntry:entry];

    if (posChanged && entry.childIds.count > 0) {
        for (NSNumber *cid in entry.childIds) {
            VitroIOSNodeEntry *child = _nodes[cid];
            if (child != nil) {
                [self syncFrameForEntry:child];
            }
        }
    }
}

- (void)handleInsertChild:(uint32_t)parentId child:(uint32_t)childId index:(uint32_t)index {
    VitroIOSNodeEntry *parent = _nodes[@(parentId)];
    VitroIOSNodeEntry *child = _nodes[@(childId)];
    if (parent == nil || child == nil || parent.containerView == nil || child.view == nil) {
        return;
    }

    if (child.parentId != 0 && child.parentId != parentId) {
        VitroIOSNodeEntry *oldParent = _nodes[@(child.parentId)];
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
    NSUInteger count = parent.containerView.subviews.count;
    NSUInteger offset = (vitro_ios_find_vibrancy_view(parent.containerView) != nil) ? 1 : 0;
    NSInteger clamped = ((NSUInteger)index + offset <= count)
        ? (NSInteger)((NSUInteger)index + offset)
        : (NSInteger)count;
    [parent.containerView insertSubview:child.view atIndex:clamped];

    [self syncFrameForEntry:child];
}

- (void)handleRemoveNode:(uint32_t)parentId child:(uint32_t)childId {
    VitroIOSNodeEntry *parent = _nodes[@(parentId)];
    VitroIOSNodeEntry *child = _nodes[@(childId)];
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
    VitroIOSNodeEntry *entry = _nodes[@(nodeId)];
    if (entry == nil) {
        return;
    }
    [_windowsToShow removeObject:entry];

    if (entry.parentId != 0) {
        VitroIOSNodeEntry *parent = _nodes[@(entry.parentId)];
        if (parent != nil) {
            [parent.childIds removeObject:@(nodeId)];
        }
        entry.parentId = 0;
    }
    for (NSNumber *cid in entry.childIds) {
        VitroIOSNodeEntry *child = _nodes[cid];
        if (child != nil && child.parentId == nodeId) {
            child.parentId = 0;
        }
    }
    [entry.childIds removeAllObjects];

    if (entry.window != nil) {
        if (!entry.isHostWindow) {
            entry.window.hidden = YES;
            entry.window.rootViewController = nil;
        }
        entry.window = nil;
    }
    if (entry.view != nil) {
        [entry.view removeFromSuperview];
        entry.view = nil;
    }
    entry.containerView = nil;
    entry.rootController = nil;
    [_nodes removeObjectForKey:@(nodeId)];
}

- (void)handleCommitBatch {
    for (VitroIOSNodeEntry *entry in _windowsToShow) {
        if (entry.window != nil && entry.visible) {
            if (!entry.hasShown) {
                entry.hasShown = YES;
            }
            [entry.window makeKeyAndVisible];
        }
    }
    [_windowsToShow removeAllObjects];
}

static int vitro_ios_op_cb(const vitro_op_t *op, void *userdata) {
    VitroUIKitDriver *driver = (__bridge VitroUIKitDriver *)userdata;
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
    @autoreleasepool {
        Class txnCls = vitro_ios_qc_class(@"CATransaction");
        [txnCls begin];
        [txnCls setDisableActions:YES];
        int rc = vitro_protocol_decode_batch(buf, len, vitro_ios_op_cb, (__bridge void *)self);
        [txnCls commit];
        return rc;
    }
}

@end

@implementation VitroUIKitDriver (VitroHostWindow)

- (instancetype)initWithWindow:(nullable UIWindow *)window
                 eventCallback:(nullable vitro_event_cb)callback
                      userdata:(nullable void *)userdata {
    self = [self initWithEventCallback:callback userdata:userdata];
    if (self != nil) {
        self.hostWindow = window;
    }
    return self;
}

- (void)attachHostWindow:(nullable UIWindow *)window {
    self.hostWindow = window;
}

- (void)resetTree {
    NSArray<NSNumber *> *allKeys = [_nodes allKeys];
    for (NSNumber *key in allKeys) {
        [self handleDestroyNode:(uint32_t)[key unsignedIntValue]];
    }
    [_windowsToShow removeAllObjects];
}

@end

int vitro_uikit_apply_batch(VitroUIKitDriver *driver, const uint8_t *buf, size_t len) {
    if (driver == nil) {
        return VITRO_ERR_NULL_ARG;
    }
    return [driver applyBatchBytes:buf length:len];
}

int vitro_ios_measure_text_batch(
    const vitro_text_query_t *queries,
    size_t count,
    vitro_text_result_t *out_results
) {
    if (count == 0) {
        return 0;
    }
    if (queries == NULL || out_results == NULL) {
        return VITRO_ERR_NULL_ARG;
    }

    for (size_t i = 0; i < count; i++) {
        const vitro_text_query_t *q = &queries[i];
        CGFloat size = (q->font_size > 0.0 && isfinite(q->font_size)) ? (CGFloat)q->font_size : 14.0;
        NSString *family = nil;
        if (q->font_family != NULL && q->font_family_len > 0) {
            family = [[NSString alloc] initWithBytes:q->font_family
                                              length:q->font_family_len
                                            encoding:NSUTF8StringEncoding];
        }

        UIFontWeight weight = UIFontWeightRegular;
        switch (q->font_weight) {
            case VITRO_FONT_WEIGHT_BOLD: weight = UIFontWeightBold; break;
            case VITRO_FONT_WEIGHT_MEDIUM: weight = UIFontWeightMedium; break;
            case VITRO_FONT_WEIGHT_LIGHT: weight = UIFontWeightLight; break;
            case VITRO_FONT_WEIGHT_SEMIBOLD: weight = UIFontWeightSemibold; break;
            default: weight = UIFontWeightRegular; break;
        }

        UIFont *font = vitro_make_uifont(family, size, weight, NO);
        NSString *text = @"";
        if (q->text != NULL && q->text_len > 0) {
            text = [[NSString alloc] initWithBytes:q->text
                                            length:q->text_len
                                          encoding:NSUTF8StringEncoding] ?: @"";
        }

        NSDictionary *attrs = @{(__bridge NSString *)kCTFontAttributeName: font};
        NSAttributedString *attrStr = [[NSAttributedString alloc] initWithString:text attributes:attrs];
        CTFramesetterRef framesetter =
            CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)attrStr);

        if (framesetter == NULL) {
            out_results[i].width = 0.0;
            out_results[i].height = (double)(size * (q->line_height > 0.0 ? q->line_height : 1.2));
            out_results[i].baseline = (double)font.ascender;
            out_results[i].line_count = 1;
            continue;
        }

        CGFloat maxW = (q->max_width > 0.0 && isfinite(q->max_width)) ? (CGFloat)q->max_width : CGFLOAT_MAX;
        CFRange fitRange = CFRangeMake(0, 0);
        CGSize suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRangeMake(0, (CFIndex)attrStr.length),
            NULL,
            CGSizeMake(maxW, CGFLOAT_MAX),
            &fitRange
        );

        CGPathRef path = CGPathCreateWithRect(CGRectMake(0.0, 0.0, maxW, suggested.height + size), NULL);
        CTFrameRef frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, NULL);
        CFArrayRef lines = (frame != NULL) ? CTFrameGetLines(frame) : NULL;
        CFIndex lineCount = (lines != NULL) ? CFArrayGetCount(lines) : 1;
        if (lineCount < 1) {
            lineCount = 1;
        }

        if (frame != NULL) CFRelease(frame);
        if (path != NULL) CGPathRelease(path);
        CFRelease(framesetter);

        double lh = (q->line_height > 0.0 && isfinite(q->line_height)) ? q->line_height : 1.2;
        double minHeight = (double)lineCount * (double)size * lh;

        out_results[i].width = (double)ceil(suggested.width);
        out_results[i].height = fmax((double)ceil(suggested.height), minHeight);
        out_results[i].baseline = (double)font.ascender;
        out_results[i].line_count = (uint32_t)lineCount;
    }

    return VITRO_OK;
}
