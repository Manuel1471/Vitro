/*
 * vitro_macos_host.m — Standalone macOS GUI host binary (`priv/vitro_macos_host`) bridging an
 * Elixir `{:packet, 4}` Port over stdin/stdout to `VitroAppKitDriver`.
 *
 * Threading model: AppKit runs on the main thread; a high-QoS GCD queue reads length-prefixed
 * batches from stdin and dispatches `vitro_appkit_apply_batch` synchronously onto the main queue.
 * Outbound event writes to stdout are serialized via `stdout_lock`.
 *
 * Memory ownership: Compiled under ARC; batch buffers allocated by the stdin reader are handed
 * off zero-copy to `NSData` (`freeWhenDone:YES`) before crossing onto the main queue.
 */

#import <Cocoa/Cocoa.h>
#include <arpa/inet.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#import "appkit_driver.h"
#include "../vitro_protocol.h"

#define VITRO_HOST_MAX_FRAME_SIZE (64U * 1024U * 1024U)
#define VITRO_HOST_EVENT_STACK_BUF 512U

typedef struct vitro_host_ctx {
    pthread_mutex_t stdout_lock;
} vitro_host_ctx_t;

static int read_exact(int fd, uint8_t *buf, size_t len) {
    size_t offset = 0;
    while (offset < len) {
        ssize_t n = read(fd, buf + offset, len - offset);
        if (n == 0) {
            return 0; /* EOF */
        }
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return -1;
        }
        offset += (size_t)n;
    }
    return 1;
}

static int write_exact(int fd, const uint8_t *buf, size_t len) {
    size_t offset = 0;
    while (offset < len) {
        ssize_t n = write(fd, buf + offset, len - offset);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return -1;
        }
        offset += (size_t)n;
    }
    return 0;
}

static void host_event_callback(const vitro_event_t *ev, void *userdata) {
    if (ev == NULL || userdata == NULL) {
        return;
    }
    vitro_host_ctx_t *ctx = (vitro_host_ctx_t *)userdata;

    /* Encode the 4-byte Big-Endian length prefix and payload into one contiguous buffer before
     * taking stdout_lock so the Port pipe sees an atomic frame rather than interleaved writes. */
    uint8_t stack_buf[4U + VITRO_HOST_EVENT_STACK_BUF];
    uint8_t *frame = stack_buf;
    size_t payload_cap = VITRO_HOST_EVENT_STACK_BUF;
    size_t out_len = 0;

    int rc = vitro_protocol_encode_event(ev, frame + 4U, payload_cap, &out_len);
    if (rc == VITRO_ERR_BUFFER_TOO_SMALL && out_len > 0 && out_len <= (size_t)UINT32_MAX) {
        frame = (uint8_t *)malloc(4U + out_len);
        if (frame == NULL) {
            return;
        }
        rc = vitro_protocol_encode_event(ev, frame + 4U, out_len, &out_len);
    }

    if (rc == VITRO_OK && out_len <= (size_t)UINT32_MAX) {
        uint32_t be_len = htonl((uint32_t)out_len);
        memcpy(frame, &be_len, 4U);

        pthread_mutex_lock(&ctx->stdout_lock);
        (void)write_exact(STDOUT_FILENO, frame, 4U + out_len);
        pthread_mutex_unlock(&ctx->stdout_lock);
    }

    if (frame != stack_buf) {
        free(frame);
    }
}

static void vitro_setup_main_menu(void) {
    NSString *appName = [[NSProcessInfo processInfo] processName];
    if (appName == nil || appName.length == 0) {
        appName = @"Vitro";
    }

    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"MainMenu"];

    /* App menu */
    NSMenuItem *appMenuItem = [[NSMenuItem alloc] init];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:appName];
    NSString *quitTitle = [NSString stringWithFormat:@"Quit %@", appName];
    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:quitTitle
                                                      action:@selector(terminate:)
                                               keyEquivalent:@"q"];
    quitItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [appMenu addItem:quitItem];
    appMenuItem.submenu = appMenu;
    [mainMenu addItem:appMenuItem];

    /* Edit menu */
    NSMenuItem *editMenuItem = [[NSMenuItem alloc] init];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];

    NSMenuItem *undoItem = [[NSMenuItem alloc] initWithTitle:@"Undo"
                                                      action:@selector(undo:)
                                               keyEquivalent:@"z"];
    undoItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [editMenu addItem:undoItem];

    NSMenuItem *redoItem = [[NSMenuItem alloc] initWithTitle:@"Redo"
                                                      action:@selector(redo:)
                                               keyEquivalent:@"z"];
    redoItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [editMenu addItem:redoItem];

    [editMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *cutItem = [[NSMenuItem alloc] initWithTitle:@"Cut"
                                                     action:@selector(cut:)
                                              keyEquivalent:@"x"];
    cutItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [editMenu addItem:cutItem];

    NSMenuItem *copyItem = [[NSMenuItem alloc] initWithTitle:@"Copy"
                                                      action:@selector(copy:)
                                               keyEquivalent:@"c"];
    copyItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [editMenu addItem:copyItem];

    NSMenuItem *pasteItem = [[NSMenuItem alloc] initWithTitle:@"Paste"
                                                       action:@selector(paste:)
                                                keyEquivalent:@"v"];
    pasteItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [editMenu addItem:pasteItem];

    NSMenuItem *selectAllItem = [[NSMenuItem alloc] initWithTitle:@"Select All"
                                                           action:@selector(selectAll:)
                                                    keyEquivalent:@"a"];
    selectAllItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [editMenu addItem:selectAllItem];

    editMenuItem.submenu = editMenu;
    [mainMenu addItem:editMenuItem];

    [NSApp setMainMenu:mainMenu];
}

int main(int argc, const char *argv[]) {
    const char *app_name_cstr = NULL;
    const char *app_icon_cstr = NULL;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--version") == 0) {
            printf("vitro_macos_host 1\n");
            fflush(stdout);
            return 0;
        } else if (strcmp(argv[i], "--name") == 0 && i + 1 < argc) {
            app_name_cstr = argv[++i];
        } else if (strcmp(argv[i], "--icon") == 0 && i + 1 < argc) {
            app_icon_cstr = argv[++i];
        }
    }

    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        vitro_setup_main_menu();

        NSString *initialAppName = (app_name_cstr != NULL)
            ? [NSString stringWithUTF8String:app_name_cstr]
            : nil;
        NSString *initialAppIcon = (app_icon_cstr != NULL)
            ? [NSString stringWithUTF8String:app_icon_cstr]
            : nil;
        vitro_apply_app_name(initialAppName);
        vitro_apply_app_icon(initialAppIcon);

        vitro_host_ctx_t ctx;
        pthread_mutex_init(&ctx.stdout_lock, NULL);

        VitroAppKitDriver *driver =
            [[VitroAppKitDriver alloc] initWithEventCallback:host_event_callback
                                                     userdata:&ctx];

        /* Read blocking `{:packet, 4}` frames off the main run loop, then dispatch_sync to the main
         * queue to apply backpressure on the Elixir Port until AppKit finishes the batch. */
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
            for (;;) {
                uint8_t hdr[4];
                int rc = read_exact(STDIN_FILENO, hdr, 4);
                if (rc <= 0) {
                    break;
                }

                uint32_t be_len = 0;
                memcpy(&be_len, hdr, 4);
                uint32_t msg_len = ntohl(be_len);

                if (msg_len == 0) {
                    continue;
                }
                if (msg_len > VITRO_HOST_MAX_FRAME_SIZE) {
                    break;
                }

                uint8_t *buf = (uint8_t *)malloc(msg_len);
                if (buf == NULL) {
                    break;
                }

                rc = read_exact(STDIN_FILENO, buf, msg_len);
                if (rc <= 0) {
                    free(buf);
                    break;
                }

                NSData *batchData = [NSData dataWithBytesNoCopy:buf length:msg_len freeWhenDone:YES];
                dispatch_sync(dispatch_get_main_queue(), ^{
                    (void)vitro_appkit_apply_batch(
                        driver,
                        (const uint8_t *)batchData.bytes,
                        batchData.length
                    );
                });
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                [NSApp terminate:nil];
            });
        });

        [NSApp run];
        pthread_mutex_destroy(&ctx.stdout_lock);
    }

    return 0;
}
