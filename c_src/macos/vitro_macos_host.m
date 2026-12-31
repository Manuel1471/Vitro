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

    uint8_t stack_buf[VITRO_HOST_EVENT_STACK_BUF];
    uint8_t *payload = stack_buf;
    size_t cap = sizeof(stack_buf);
    size_t out_len = 0;

    int rc = vitro_protocol_encode_event(ev, payload, cap, &out_len);
    if (rc == VITRO_ERR_BUFFER_TOO_SMALL && out_len > 0) {
        payload = (uint8_t *)malloc(out_len);
        if (payload == NULL) {
            return;
        }
        rc = vitro_protocol_encode_event(ev, payload, out_len, &out_len);
    }

    if (rc == VITRO_OK && out_len <= UINT32_MAX) {
        uint8_t len_hdr[4];
        uint32_t be_len = htonl((uint32_t)out_len);
        memcpy(len_hdr, &be_len, 4);

        pthread_mutex_lock(&ctx->stdout_lock);
        (void)write_exact(STDOUT_FILENO, len_hdr, 4);
        (void)write_exact(STDOUT_FILENO, payload, out_len);
        pthread_mutex_unlock(&ctx->stdout_lock);
    }

    if (payload != stack_buf) {
        free(payload);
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

static NSImage *vitro_create_app_icon(void) {
    return [NSImage imageWithSize:NSMakeSize(512.0, 512.0)
                          flipped:NO
                   drawingHandler:^BOOL(NSRect dstRect) {
        (void)dstRect;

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

int main(int argc, const char *argv[]) {
    if (argc >= 2 && strcmp(argv[1], "--version") == 0) {
        printf("vitro_macos_host 1\n");
        fflush(stdout);
        return 0;
    }

    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp setApplicationIconImage:vitro_create_app_icon()];
        vitro_setup_main_menu();

        vitro_host_ctx_t ctx;
        pthread_mutex_init(&ctx.stdout_lock, NULL);

        VitroAppKitDriver *driver =
            [[VitroAppKitDriver alloc] initWithEventCallback:host_event_callback
                                                     userdata:&ctx];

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
