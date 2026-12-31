#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include "win32_driver.h"
#include "../vitro_driver.h"
#include "../vitro_protocol.h"

#include <fcntl.h>
#include <io.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

#define VITRO_HOST_MAX_FRAME_SIZE (64U * 1024U * 1024U)
#define VITRO_HOST_EVENT_STACK_BUF 512U

#define WM_VITRO_APPLY_BATCH (WM_APP + 1)
#define WM_VITRO_QUIT (WM_APP + 2)

typedef struct vitro_host_ctx {
    CRITICAL_SECTION stdout_lock;
    HWND msg_hwnd;
    vitro_win32_driver_t *driver;
} vitro_host_ctx_t;

typedef struct vitro_batch_payload {
    const uint8_t *buf;
    size_t len;
} vitro_batch_payload_t;

static uint32_t read_u32_be(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static void write_u32_be(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)((v >> 24) & 0xFFU);
    p[1] = (uint8_t)((v >> 16) & 0xFFU);
    p[2] = (uint8_t)((v >> 8) & 0xFFU);
    p[3] = (uint8_t)(v & 0xFFU);
}

static int read_exact_fd(int fd, uint8_t *buf, size_t len) {
    size_t offset = 0;
    while (offset < len) {
        int chunk = (len - offset > 0x7FFFFFFFU) ? 0x7FFFFFFF : (int)(len - offset);
        int n = _read(fd, buf + offset, (unsigned int)chunk);
        if (n == 0) {
            return 0; /* EOF */
        }
        if (n < 0) {
            return -1;
        }
        offset += (size_t)n;
    }
    return 1;
}

static int write_exact_fd(int fd, const uint8_t *buf, size_t len) {
    size_t offset = 0;
    while (offset < len) {
        int chunk = (len - offset > 0x7FFFFFFFU) ? 0x7FFFFFFF : (int)(len - offset);
        int n = _write(fd, buf + offset, (unsigned int)chunk);
        if (n < 0) {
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
        write_u32_be(len_hdr, (uint32_t)out_len);

        int out_fd = _fileno(stdout);
        EnterCriticalSection(&ctx->stdout_lock);
        (void)write_exact_fd(out_fd, len_hdr, 4);
        (void)write_exact_fd(out_fd, payload, out_len);
        LeaveCriticalSection(&ctx->stdout_lock);
    }

    if (payload != stack_buf) {
        free(payload);
    }
}

static LRESULT CALLBACK msg_window_proc(
    HWND hwnd,
    UINT msg,
    WPARAM wparam,
    LPARAM lparam
) {
    vitro_host_ctx_t *ctx = (vitro_host_ctx_t *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    switch (msg) {
        case WM_VITRO_APPLY_BATCH: {
            vitro_batch_payload_t *payload = (vitro_batch_payload_t *)lparam;
            if (ctx != NULL && ctx->driver != NULL && payload != NULL) {
                (void)vitro_win32_apply_batch(ctx->driver, payload->buf, payload->len);
            }
            return 0;
        }
        case WM_VITRO_QUIT: {
            PostQuitMessage(0);
            return 0;
        }
        default:
            return DefWindowProcW(hwnd, msg, wparam, lparam);
    }
}

static DWORD WINAPI stdin_reader_thread(LPVOID arg) {
    vitro_host_ctx_t *ctx = (vitro_host_ctx_t *)arg;
    int in_fd = _fileno(stdin);

    for (;;) {
        uint8_t hdr[4];
        int rc = read_exact_fd(in_fd, hdr, 4);
        if (rc <= 0) {
            break;
        }

        uint32_t msg_len = read_u32_be(hdr);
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

        rc = read_exact_fd(in_fd, buf, msg_len);
        if (rc <= 0) {
            free(buf);
            break;
        }

        vitro_batch_payload_t payload;
        payload.buf = buf;
        payload.len = msg_len;
        SendMessageW(ctx->msg_hwnd, WM_VITRO_APPLY_BATCH, (WPARAM)msg_len, (LPARAM)&payload);
        free(buf);
    }

    PostMessageW(ctx->msg_hwnd, WM_VITRO_QUIT, 0, 0);
    return 0;
}

int main(int argc, char *argv[]) {
    const char *app_name = NULL;
    const char *app_icon = NULL;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--version") == 0) {
            printf("vitro_windows_host 1\n");
            fflush(stdout);
            return 0;
        } else if (strcmp(argv[i], "--name") == 0 && i + 1 < argc) {
            app_name = argv[++i];
        } else if (strcmp(argv[i], "--icon") == 0 && i + 1 < argc) {
            app_icon = argv[++i];
        }
    }

    if (app_name != NULL && app_name[0] != '\0') {
        SetEnvironmentVariableA("VITRO_APP_NAME", app_name);
    }
    if (app_icon != NULL && app_icon[0] != '\0') {
        SetEnvironmentVariableA("VITRO_APP_ICON", app_icon);
    }

    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);

    vitro_win32_enable_dpi_awareness();

    HINSTANCE hinst = GetModuleHandleW(NULL);

    WNDCLASSEXW wc;
    memset(&wc, 0, sizeof(wc));
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = msg_window_proc;
    wc.hInstance = hinst;
    wc.lpszClassName = L"VitroHostMessageWindow";
    RegisterClassExW(&wc);

    vitro_host_ctx_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    InitializeCriticalSection(&ctx.stdout_lock);

    ctx.msg_hwnd = CreateWindowExW(
        0,
        L"VitroHostMessageWindow",
        L"",
        0,
        0,
        0,
        0,
        0,
        HWND_MESSAGE,
        NULL,
        hinst,
        NULL
    );
    SetWindowLongPtrW(ctx.msg_hwnd, GWLP_USERDATA, (LONG_PTR)&ctx);

    ctx.driver = vitro_win32_driver_new(hinst, host_event_callback, &ctx);

    HANDLE thread = CreateThread(NULL, 0, stdin_reader_thread, &ctx, 0, NULL);

    MSG msg;
    while (GetMessageW(&msg, NULL, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    if (thread != NULL) {
        WaitForSingleObject(thread, 2000);
        CloseHandle(thread);
    }

    if (ctx.driver != NULL) {
        vitro_win32_driver_free(ctx.driver);
    }
    if (ctx.msg_hwnd != NULL) {
        DestroyWindow(ctx.msg_hwnd);
    }
    DeleteCriticalSection(&ctx.stdout_lock);

    return 0;
}
