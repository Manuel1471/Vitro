#include "gtk4_driver.h"
#include "../vitro_driver.h"
#include "../vitro_protocol.h"

#include <arpa/inet.h>
#include <errno.h>
#include <glib.h>
#include <gtk/gtk.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define VITRO_HOST_MAX_FRAME_SIZE (64U * 1024U * 1024U)
#define VITRO_HOST_EVENT_STACK_BUF 512U

typedef struct vitro_host_ctx {
    pthread_mutex_t stdout_lock;
    GMainLoop *loop;
    vitro_gtk4_driver_t *driver;
} vitro_host_ctx_t;

typedef struct vitro_batch_dispatch {
    vitro_gtk4_driver_t *driver;
    uint8_t *buf;
    size_t len;
    pthread_mutex_t mutex;
    pthread_cond_t cond;
    bool done;
} vitro_batch_dispatch_t;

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

static gboolean idle_apply_batch(gpointer data) {
    vitro_batch_dispatch_t *req = (vitro_batch_dispatch_t *)data;
    if (req->driver != NULL && req->buf != NULL) {
        (void)vitro_gtk4_apply_batch(req->driver, req->buf, req->len);
    }

    pthread_mutex_lock(&req->mutex);
    req->done = true;
    pthread_cond_signal(&req->cond);
    pthread_mutex_unlock(&req->mutex);
    return G_SOURCE_REMOVE;
}

static gboolean idle_quit_loop(gpointer data) {
    vitro_host_ctx_t *ctx = (vitro_host_ctx_t *)data;
    if (ctx != NULL && ctx->loop != NULL) {
        g_main_loop_quit(ctx->loop);
    }
    return G_SOURCE_REMOVE;
}

static void *stdin_reader_thread(void *arg) {
    vitro_host_ctx_t *ctx = (vitro_host_ctx_t *)arg;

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

        vitro_batch_dispatch_t req;
        req.driver = ctx->driver;
        req.buf = buf;
        req.len = msg_len;
        req.done = false;
        pthread_mutex_init(&req.mutex, NULL);
        pthread_cond_init(&req.cond, NULL);

        g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, idle_apply_batch, &req, NULL);

        pthread_mutex_lock(&req.mutex);
        while (!req.done) {
            pthread_cond_wait(&req.cond, &req.mutex);
        }
        pthread_mutex_unlock(&req.mutex);

        pthread_cond_destroy(&req.cond);
        pthread_mutex_destroy(&req.mutex);
        free(buf);
    }

    g_idle_add(idle_quit_loop, ctx);
    return NULL;
}

int main(int argc, char *argv[]) {
    const char *app_name = NULL;
    const char *app_icon = NULL;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--version") == 0) {
            printf("vitro_linux_host 1\n");
            fflush(stdout);
            return 0;
        } else if (strcmp(argv[i], "--name") == 0 && i + 1 < argc) {
            app_name = argv[++i];
        } else if (strcmp(argv[i], "--icon") == 0 && i + 1 < argc) {
            app_icon = argv[++i];
        }
    }

    gtk_init();

    if (app_name != NULL && app_name[0] != '\0') {
        g_set_prgname(app_name);
        g_set_application_name(app_name);
    }
    if (app_icon != NULL && app_icon[0] != '\0') {
        gtk_window_set_default_icon_name(app_icon);
    }

    vitro_host_ctx_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    pthread_mutex_init(&ctx.stdout_lock, NULL);
    ctx.loop = g_main_loop_new(NULL, FALSE);
    ctx.driver = vitro_gtk4_driver_new(host_event_callback, &ctx);

    pthread_t reader_tid;
    if (pthread_create(&reader_tid, NULL, stdin_reader_thread, &ctx) == 0) {
        g_main_loop_run(ctx.loop);
        pthread_join(reader_tid, NULL);
    }

    if (ctx.driver != NULL) {
        vitro_gtk4_driver_free(ctx.driver);
    }
    if (ctx.loop != NULL) {
        g_main_loop_unref(ctx.loop);
    }
    pthread_mutex_destroy(&ctx.stdout_lock);

    return 0;
}
