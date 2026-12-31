/*
 * vitro_macos_plugins.m — Default macOS native plugins registered via `vitro_plugin_register`.
 */

#import <Cocoa/Cocoa.h>
#include <stdbool.h>
#include <string.h>
#include <sys/utsname.h>

#include "../vitro_plugin.h"

void vitro_macos_register_default_plugins(void);

static bool vitro_args_contains(const uint8_t *buf, size_t len, const char *needle) {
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

static void vitro_macos_run_on_main(dispatch_block_t block) {
    if ([NSThread isMainThread]) {
        block();
    } else if (NSApp != nil && [NSApp isRunning]) {
        dispatch_sync(dispatch_get_main_queue(), block);
    } else {
        /* Headless host (e.g. BEAM NIF): no AppKit main runloop is pumping
         * dispatch_get_main_queue(), so execute directly without deadlocking. */
        block();
    }
}

static int vitro_macos_haptics_handler(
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

    NSHapticFeedbackPattern pattern = NSHapticFeedbackPatternGeneric;
    if (strcmp(method, "impact") == 0) {
        if (vitro_args_contains(args_buf, args_len, "light")) {
            pattern = NSHapticFeedbackPatternAlignment;
        } else if (vitro_args_contains(args_buf, args_len, "heavy")) {
            pattern = NSHapticFeedbackPatternLevelChange;
        } else {
            pattern = NSHapticFeedbackPatternGeneric;
        }
    } else if (strcmp(method, "selection") == 0) {
        pattern = NSHapticFeedbackPatternAlignment;
    } else if (strcmp(method, "notification") == 0) {
        if (vitro_args_contains(args_buf, args_len, "warning") ||
            vitro_args_contains(args_buf, args_len, "error")) {
            pattern = NSHapticFeedbackPatternLevelChange;
        } else {
            pattern = NSHapticFeedbackPatternGeneric;
        }
    } else {
        return VITRO_ERR_INVALID_ARG;
    }

    vitro_macos_run_on_main(^{
        @autoreleasepool {
            id<NSHapticFeedbackPerformer> performer = [NSHapticFeedbackManager defaultPerformer];
            [performer performFeedbackPattern:pattern
                              performanceTime:NSHapticFeedbackPerformanceTimeNow];
        }
    });

    return VITRO_OK;
}

static int vitro_macos_device_info_handler(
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

    @autoreleasepool {
        NSString *osVersion = [[NSProcessInfo processInfo] operatingSystemVersionString];
        if (osVersion == nil) {
            osVersion = @"unknown";
        }

        struct utsname uts;
        const char *arch =
#if defined(__arm64__) || defined(__aarch64__)
            "arm64";
#elif defined(__x86_64__)
            "x86_64";
#else
            "unknown";
#endif
        if (uname(&uts) == 0 && uts.machine[0] != '\0') {
            arch = uts.machine;
        }

        NSString *localeId = [[NSLocale currentLocale] localeIdentifier];
        if (localeId == nil) {
            localeId = @"en_US";
        }

        NSString *payload = [NSString stringWithFormat:
            @"os=macos\nplatform=macos\nversion=%@\narch=%s\nlocale=%@\n",
            osVersion, arch, localeId];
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

void vitro_macos_register_default_plugins(void) {
    (void)vitro_plugin_register("haptics", vitro_macos_haptics_handler, NULL);
    (void)vitro_plugin_register("device_info", vitro_macos_device_info_handler, NULL);
}
