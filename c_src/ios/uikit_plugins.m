/*
 * uikit_plugins.m — Default iOS UIKit native plugins registered via `vitro_plugin_register`.
 */

#import <UIKit/UIKit.h>
#include <stdbool.h>
#include <string.h>

#include "../vitro_plugin.h"

void vitro_ios_register_default_plugins(void);

static bool vitro_ios_args_contains(const uint8_t *buf, size_t len, const char *needle) {
    if (buf == NULL || needle == NULL) {
        return false;
    }
    size_t nlen = strlen(needle);
    if (nlen == 0U || len < nlen) {
        return false;
    }
    for (size_t i = 0U; i <= len - nlen; i++) {
        if (memcmp(buf + i, needle, nlen) == 0) {
            return true;
        }
    }
    return false;
}

static void vitro_ios_run_on_main(dispatch_block_t block) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_sync(dispatch_get_main_queue(), block);
    }
}

static int vitro_ios_haptics_handler(
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len,
    void *userdata
) {
    (void)out_buf;
    (void)out_cap;
    (void)userdata;

    if (method == NULL || out_len == NULL) {
        return VITRO_ERR_NULL_ARG;
    }
    *out_len = 0U;

    if (strcmp(method, "impact") == 0) {
        UIImpactFeedbackStyle style = UIImpactFeedbackStyleMedium;
        if (vitro_ios_args_contains(args_buf, args_len, "light")) {
            style = UIImpactFeedbackStyleLight;
        } else if (vitro_ios_args_contains(args_buf, args_len, "heavy")) {
            style = UIImpactFeedbackStyleHeavy;
        }
        vitro_ios_run_on_main(^{
            @autoreleasepool {
                UIImpactFeedbackGenerator *gen =
                    [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
                [gen prepare];
                [gen impactOccurred];
            }
        });
        return VITRO_OK;
    }

    if (strcmp(method, "selection") == 0) {
        vitro_ios_run_on_main(^{
            @autoreleasepool {
                UISelectionFeedbackGenerator *gen = [[UISelectionFeedbackGenerator alloc] init];
                [gen prepare];
                [gen selectionChanged];
            }
        });
        return VITRO_OK;
    }

    if (strcmp(method, "notification") == 0) {
        UINotificationFeedbackType ntype = UINotificationFeedbackTypeSuccess;
        if (vitro_ios_args_contains(args_buf, args_len, "warning")) {
            ntype = UINotificationFeedbackTypeWarning;
        } else if (vitro_ios_args_contains(args_buf, args_len, "error")) {
            ntype = UINotificationFeedbackTypeError;
        }
        vitro_ios_run_on_main(^{
            @autoreleasepool {
                UINotificationFeedbackGenerator *gen =
                    [[UINotificationFeedbackGenerator alloc] init];
                [gen prepare];
                [gen notificationOccurred:ntype];
            }
        });
        return VITRO_OK;
    }

    return VITRO_ERR_INVALID_ARG;
}

static int vitro_ios_device_info_handler(
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len,
    void *userdata
) {
    (void)args_buf;
    (void)args_len;
    (void)userdata;

    if (method == NULL || out_len == NULL) {
        return VITRO_ERR_NULL_ARG;
    }
    *out_len = 0U;

    if (strcmp(method, "info") != 0 &&
        strcmp(method, "get") != 0 &&
        strcmp(method, "get_info") != 0 &&
        strcmp(method, "device_info") != 0) {
        return VITRO_ERR_INVALID_ARG;
    }

    __block NSString *payload = nil;
    vitro_ios_run_on_main(^{
        @autoreleasepool {
            UIDevice *device = [UIDevice currentDevice];
            NSString *sysName = device.systemName ?: @"iOS";
            NSString *sysVersion = device.systemVersion ?: @"unknown";
            NSString *model = device.model ?: @"iPhone";
            NSString *localeId = [[NSLocale currentLocale] localeIdentifier] ?: @"en_US";

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            CGFloat scale = [UIScreen mainScreen].scale;
#pragma clang diagnostic pop

            payload = [NSString stringWithFormat:
                @"os=ios\nplatform=ios\nsystem_name=%@\nsystem_version=%@\nmodel=%@\nscale=%.2f\nlocale=%@\n",
                sysName, sysVersion, model, (double)scale, localeId];
        }
    });

    @autoreleasepool {
        if (payload == nil) {
            return VITRO_ERR_ALLOC;
        }
        const char *utf8 = [payload UTF8String];
        if (utf8 == NULL) {
            return VITRO_ERR_ALLOC;
        }

        size_t len = strlen(utf8);
        *out_len = len;
        if (out_buf == NULL || out_cap < len) {
            return VITRO_ERR_BUFFER_TOO_SMALL;
        }
        memcpy(out_buf, utf8, len);
    }

    return VITRO_OK;
}

void vitro_ios_register_default_plugins(void) {
    (void)vitro_plugin_register("haptics", vitro_ios_haptics_handler, NULL);
    (void)vitro_plugin_register("device_info", vitro_ios_device_info_handler, NULL);
}
