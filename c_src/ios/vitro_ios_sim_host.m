#import <UIKit/UIKit.h>
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#import "uikit_driver.h"
#include "../vitro_protocol.h"

#define VITRO_IOS_SIM_HOST_IP "127.0.0.1"
#define VITRO_IOS_SIM_DEFAULT_PORT 47891
#define VITRO_IOS_SIM_RETRY_USEC 200000
#define VITRO_IOS_SIM_MAX_FRAME_SIZE (64U * 1024U * 1024U)
#define VITRO_IOS_SIM_EVENT_STACK_BUF 512U

@interface VitroUIKitDriver (VitroHostWindow)
- (instancetype)initWithWindow:(nullable UIWindow *)window
                 eventCallback:(nullable vitro_event_cb)callback
                      userdata:(nullable void *)userdata;
- (void)attachHostWindow:(nullable UIWindow *)window;
- (void)resetTree;
@end

typedef struct vitro_ios_sim_ctx {
    pthread_mutex_t write_lock;
    int sock_fd;
    BOOL stop_requested;
    uint16_t port;
} vitro_ios_sim_ctx_t;

static int vitro_read_exact(int fd, uint8_t *buf, size_t len) {
    size_t offset = 0;
    while (offset < len) {
        ssize_t n = recv(fd, buf + offset, len - offset, 0);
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

static int vitro_write_exact(int fd, const uint8_t *buf, size_t len) {
    size_t offset = 0;
    while (offset < len) {
        ssize_t n = send(fd, buf + offset, len - offset, 0);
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

static void vitro_sim_event_callback(const vitro_event_t *ev, void *userdata) {
    if (ev == NULL || userdata == NULL) {
        return;
    }
    vitro_ios_sim_ctx_t *ctx = (vitro_ios_sim_ctx_t *)userdata;

    uint8_t stack_buf[VITRO_IOS_SIM_EVENT_STACK_BUF];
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

        pthread_mutex_lock(&ctx->write_lock);
        int fd = ctx->sock_fd;
        if (fd >= 0) {
            if (vitro_write_exact(fd, len_hdr, 4) != 0 ||
                vitro_write_exact(fd, payload, out_len) != 0) {
                /* Reader thread handles closing and reconnecting. */
            }
        }
        pthread_mutex_unlock(&ctx->write_lock);
    }

    if (payload != stack_buf) {
        free(payload);
    }
}

static uint16_t vitro_sim_resolve_port(void) {
    const char *env = getenv("VITRO_IOS_PORT");
    if (env != NULL && env[0] != '\0') {
        long p = strtol(env, NULL, 10);
        if (p > 0 && p <= 65535) {
            return (uint16_t)p;
        }
    }
    return VITRO_IOS_SIM_DEFAULT_PORT;
}

static int vitro_sim_connect_once(uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        return -1;
    }

    int one = 1;
    (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (inet_pton(AF_INET, VITRO_IOS_SIM_HOST_IP, &addr.sin_addr) != 1) {
        close(fd);
        return -1;
    }

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

@interface VitroSimPlaceholderViewController : UIViewController
@end

@implementation VitroSimPlaceholderViewController

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

@end

@interface VitroSimAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong, nullable) UIWindow *window;
@property (nonatomic, strong, nullable) VitroUIKitDriver *driver;
@end

@implementation VitroSimAppDelegate {
    vitro_ios_sim_ctx_t _ctx;
    pthread_t _netThread;
    BOOL _netThreadStarted;
}

static void *vitro_sim_tcp_thread(void *arg) {
    VitroSimAppDelegate *delegate = (__bridge VitroSimAppDelegate *)arg;
    vitro_ios_sim_ctx_t *ctx = &delegate->_ctx;
    VitroUIKitDriver *driver = delegate.driver;
    BOOL hasConnectedOnce = NO;

    for (;;) {
        pthread_mutex_lock(&ctx->write_lock);
        BOOL stopping = ctx->stop_requested;
        uint16_t port = ctx->port;
        pthread_mutex_unlock(&ctx->write_lock);
        if (stopping) {
            break;
        }

        int fd = vitro_sim_connect_once(port);
        if (fd < 0) {
            usleep(VITRO_IOS_SIM_RETRY_USEC);
            continue;
        }

        pthread_mutex_lock(&ctx->write_lock);
        ctx->sock_fd = fd;
        pthread_mutex_unlock(&ctx->write_lock);

        if (hasConnectedOnce) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [driver resetTree];
            });
        }
        hasConnectedOnce = YES;

        for (;;) {
            uint8_t hdr[4];
            int rc = vitro_read_exact(fd, hdr, 4);
            if (rc <= 0) {
                break;
            }

            uint32_t be_len = 0;
            memcpy(&be_len, hdr, 4);
            uint32_t msg_len = ntohl(be_len);

            if (msg_len == 0) {
                continue;
            }
            if (msg_len > VITRO_IOS_SIM_MAX_FRAME_SIZE) {
                break;
            }

            uint8_t *buf = (uint8_t *)malloc(msg_len);
            if (buf == NULL) {
                break;
            }

            rc = vitro_read_exact(fd, buf, msg_len);
            if (rc <= 0) {
                free(buf);
                break;
            }

            NSData *batchData = [NSData dataWithBytesNoCopy:buf length:msg_len freeWhenDone:YES];
            dispatch_async(dispatch_get_main_queue(), ^{
                (void)[driver applyBatchBytes:(const uint8_t *)batchData.bytes
                                       length:batchData.length];
            });
        }

        pthread_mutex_lock(&ctx->write_lock);
        if (ctx->sock_fd == fd) {
            ctx->sock_fd = -1;
        }
        pthread_mutex_unlock(&ctx->write_lock);
        close(fd);

        usleep(VITRO_IOS_SIM_RETRY_USEC);
    }

    return NULL;
}

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary<UIApplicationLaunchOptionsKey, id> *)launchOptions {
    (void)application;
    (void)launchOptions;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CGRect bounds = [UIScreen mainScreen].bounds;
#pragma clang diagnostic pop

    self.window = [[UIWindow alloc] initWithFrame:bounds];

    VitroSimPlaceholderViewController *rootVC =
        [[VitroSimPlaceholderViewController alloc] init];
    rootVC.view.backgroundColor = [UIColor colorWithRed:11.0 / 255.0
                                                  green:17.0 / 255.0
                                                   blue:32.0 / 255.0
                                                  alpha:1.0];
    self.window.rootViewController = rootVC;
    [self.window makeKeyAndVisible];

    pthread_mutex_init(&_ctx.write_lock, NULL);
    _ctx.sock_fd = -1;
    _ctx.stop_requested = NO;
    _ctx.port = vitro_sim_resolve_port();

    self.driver = [[VitroUIKitDriver alloc] initWithWindow:self.window
                                             eventCallback:vitro_sim_event_callback
                                                  userdata:&_ctx];

    if (pthread_create(&_netThread, NULL, vitro_sim_tcp_thread, (__bridge void *)self) == 0) {
        _netThreadStarted = YES;
        pthread_detach(_netThread);
    }

    return YES;
}

- (void)applicationWillTerminate:(UIApplication *)application {
    (void)application;
    pthread_mutex_lock(&_ctx.write_lock);
    _ctx.stop_requested = YES;
    if (_ctx.sock_fd >= 0) {
        shutdown(_ctx.sock_fd, SHUT_RDWR);
        close(_ctx.sock_fd);
        _ctx.sock_fd = -1;
    }
    pthread_mutex_unlock(&_ctx.write_lock);
}

@end

int main(int argc, char *argv[]) {
    signal(SIGPIPE, SIG_IGN);
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([VitroSimAppDelegate class]));
    }
}
