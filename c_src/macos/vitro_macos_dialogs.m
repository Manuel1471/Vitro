/*
 * vitro_macos_dialogs.m — Short-lived CLI helper (`priv/vitro_macos_dialogs`) presenting native
 * macOS `NSOpenPanel`, `NSSavePanel`, and `NSAlert` modals and printing results to stdout.
 *
 * Threading model: Single-threaded on the AppKit main thread; runs one synchronous `runModal`
 * call and exits immediately (0 = confirmed, 1 = cancelled, 2 = invalid CLI usage).
 *
 * Memory ownership: Compiled under ARC; all Cocoa panels and strings live inside `main`'s
 * `@autoreleasepool` and are released automatically when the process exits.
 */

#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <stdio.h>
#include <string.h>

/* Use Accessory activation so the transient helper brings modal panels to the foreground without
 * flashing a persistent Dock icon. */
static void activate_app_for_modal(void) {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    if (@available(macOS 14.0, *)) {
        [NSApp activate];
    } else {
        [[NSRunningApplication currentApplication] activateWithOptions:0];
    }
}

static NSString *nsstring_from_arg(const char *arg) {
    if (arg == NULL) {
        return @"";
    }
    NSString *str = [NSString stringWithUTF8String:arg];
    return str != nil ? str : @"";
}

static int run_open_panel(int argc, const char *argv[]) {
    NSString *title = nil;
    NSString *defaultPath = nil;
    BOOL multiple = NO;
    BOOL directories = NO;
    NSMutableArray<NSString *> *filters = [NSMutableArray array];

    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--title") == 0 && i + 1 < argc) {
            title = nsstring_from_arg(argv[++i]);
        } else if (strcmp(argv[i], "--default-path") == 0 && i + 1 < argc) {
            defaultPath = nsstring_from_arg(argv[++i]);
        } else if (strcmp(argv[i], "--multiple") == 0) {
            multiple = YES;
        } else if (strcmp(argv[i], "--directories") == 0) {
            directories = YES;
        } else if (strcmp(argv[i], "--filter") == 0 && i + 1 < argc) {
            [filters addObject:nsstring_from_arg(argv[++i])];
        } else {
            fprintf(stderr, "unknown or incomplete open option: %s\n", argv[i]);
            return 2;
        }
    }

    activate_app_for_modal();

    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = !directories;
    panel.canChooseDirectories = directories;
    panel.allowsMultipleSelection = multiple;

    if (title != nil) {
        panel.title = title;
        panel.message = title;
    }

    if (defaultPath != nil && defaultPath.length > 0) {
        panel.directoryURL = [NSURL fileURLWithPath:defaultPath];
    }

    if (!directories && filters.count > 0) {
        NSMutableArray<UTType *> *types = [NSMutableArray array];
        for (NSString *rawExt in filters) {
            NSString *ext = [rawExt hasPrefix:@"."] ? [rawExt substringFromIndex:1] : rawExt;
            if (ext.length > 0) {
                UTType *ut = [UTType typeWithFilenameExtension:ext];
                if (ut != nil) {
                    [types addObject:ut];
                }
            }
        }
        if (types.count > 0) {
            panel.allowedContentTypes = types;
        }
    }

    NSModalResponse response = [panel runModal];
    if (response != NSModalResponseOK) {
        return 1;
    }

    for (NSURL *url in panel.URLs) {
        if (url.path != nil) {
            printf("%s\n", url.path.UTF8String);
        }
    }
    fflush(stdout);
    return 0;
}

static int run_save_panel(int argc, const char *argv[]) {
    NSString *title = nil;
    NSString *defaultPath = nil;
    NSString *defaultName = nil;

    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--title") == 0 && i + 1 < argc) {
            title = nsstring_from_arg(argv[++i]);
        } else if (strcmp(argv[i], "--default-path") == 0 && i + 1 < argc) {
            defaultPath = nsstring_from_arg(argv[++i]);
        } else if (strcmp(argv[i], "--default-name") == 0 && i + 1 < argc) {
            defaultName = nsstring_from_arg(argv[++i]);
        } else {
            fprintf(stderr, "unknown or incomplete save option: %s\n", argv[i]);
            return 2;
        }
    }

    activate_app_for_modal();

    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.canCreateDirectories = YES;

    if (title != nil) {
        panel.title = title;
        panel.message = title;
    }

    if (defaultPath != nil && defaultPath.length > 0) {
        panel.directoryURL = [NSURL fileURLWithPath:defaultPath];
    }

    if (defaultName != nil && defaultName.length > 0) {
        panel.nameFieldStringValue = defaultName;
    }

    NSModalResponse response = [panel runModal];
    if (response != NSModalResponseOK || panel.URL == nil || panel.URL.path == nil) {
        return 1;
    }

    printf("%s\n", panel.URL.path.UTF8String);
    fflush(stdout);
    return 0;
}

static int run_alert(int argc, const char *argv[]) {
    NSString *title = nil;
    NSString *message = nil;
    NSString *kind = @"info";
    NSMutableArray<NSString *> *buttons = [NSMutableArray array];

    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--title") == 0 && i + 1 < argc) {
            title = nsstring_from_arg(argv[++i]);
        } else if (strcmp(argv[i], "--message") == 0 && i + 1 < argc) {
            message = nsstring_from_arg(argv[++i]);
        } else if (strcmp(argv[i], "--kind") == 0 && i + 1 < argc) {
            kind = nsstring_from_arg(argv[++i]);
        } else if (strcmp(argv[i], "--button") == 0 && i + 1 < argc) {
            if (buttons.count < 3) {
                [buttons addObject:nsstring_from_arg(argv[++i])];
            }
        } else {
            fprintf(stderr, "unknown or incomplete alert option: %s\n", argv[i]);
            return 2;
        }
    }

    if (title == nil) {
        fprintf(stderr, "alert requires --title\n");
        return 2;
    }

    activate_app_for_modal();

    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    if (message != nil) {
        alert.informativeText = message;
    }

    if ([kind isEqualToString:@"warning"]) {
        alert.alertStyle = NSAlertStyleWarning;
    } else if ([kind isEqualToString:@"critical"] || [kind isEqualToString:@"error"]) {
        alert.alertStyle = NSAlertStyleCritical;
    } else {
        alert.alertStyle = NSAlertStyleInformational;
    }

    if (buttons.count == 0) {
        [buttons addObject:@"OK"];
    }
    for (NSString *btnTitle in buttons) {
        [alert addButtonWithTitle:btnTitle];
    }

    NSModalResponse response = [alert runModal];
    if (response == NSModalResponseAbort || response == NSModalResponseCancel) {
        return 1;
    }

    NSInteger idx = response - NSAlertFirstButtonReturn;
    if (idx >= 0 && (NSUInteger)idx < buttons.count) {
        printf("%s\n", buttons[(NSUInteger)idx].UTF8String);
        fflush(stdout);
        return 0;
    }

    return 1;
}

static int run_notify(int argc, const char *argv[]) {
    NSString *title = nil;
    NSString *body = @"";

    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--title") == 0 && i + 1 < argc) {
            title = nsstring_from_arg(argv[++i]);
        } else if (strcmp(argv[i], "--body") == 0 && i + 1 < argc) {
            body = nsstring_from_arg(argv[++i]);
        } else {
            fprintf(stderr, "unknown or incomplete notify option: %s\n", argv[i]);
            return 2;
        }
    }

    if (title == nil) {
        fprintf(stderr, "notify requires --title\n");
        return 2;
    }

    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"];
    task.arguments = @[
        @"-e", @"on run argv",
        @"-e", @"display notification (item 2 of argv) with title (item 1 of argv)",
        @"-e", @"end run",
        title,
        body
    ];

    NSError *err = nil;
    if (![task launchAndReturnError:&err]) {
        fprintf(stderr, "notify failed: %s\n",
                err ? err.localizedDescription.UTF8String : "launch error");
        return 1;
    }
    [task waitUntilExit];
    return (task.terminationStatus == 0) ? 0 : 1;
}

int main(int argc, const char *argv[]) {
    if (argc >= 2 && strcmp(argv[1], "--version") == 0) {
        printf("vitro_macos_dialogs 1\n");
        fflush(stdout);
        return 0;
    }

    if (argc < 2) {
        fprintf(stderr,
                "usage: vitro_macos_dialogs [--version | open | save | alert | notify ...]\n");
        return 2;
    }

    /* ARC + top-level autoreleasepool manage the synchronous modal panel lifecycle across
     * open/save/alert/notify subcommands until process exit. */
    @autoreleasepool {
        if (strcmp(argv[1], "open") == 0) {
            return run_open_panel(argc, argv);
        }
        if (strcmp(argv[1], "save") == 0) {
            return run_save_panel(argc, argv);
        }
        if (strcmp(argv[1], "alert") == 0) {
            return run_alert(argc, argv);
        }
        if (strcmp(argv[1], "notify") == 0) {
            return run_notify(argc, argv);
        }

        fprintf(stderr, "unknown subcommand: %s\n", argv[1]);
        return 2;
    }
}
