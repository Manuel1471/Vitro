CC ?= x86_64-w64-mingw32-gcc
ERTS_INCLUDE_DIR ?= $(shell erl -noshell -eval 'io:format("~s/erts-~s/include~n", [code:root_dir(), erlang:system_info(version)]), halt().')

PRIV_DIR := ../../priv
NIF_DLL := $(PRIV_DIR)/vitro_windows_nif.dll
HOST_EXE := $(PRIV_DIR)/vitro_windows_host.exe

CFLAGS := -std=c11 -O2 -Wall -Wextra -Werror -DUNICODE -D_UNICODE -I..
WIN_LIBS := -lgdi32 -luser32 -lcomctl32 -lole32 -lm

NIF_SRCS := ../vitro_protocol.c ../vitro_plugin.c ../vitro_nif.c dwrite_measurer.c
HOST_SRCS := ../vitro_protocol.c win32_driver.c vitro_windows_host.c

.PHONY: all nif host clean

all: nif host

nif: $(NIF_DLL)

host: $(HOST_EXE)

$(PRIV_DIR):
	mkdir -p $(PRIV_DIR)

$(NIF_DLL): $(NIF_SRCS) ../vitro_driver.h ../vitro_protocol.h ../vitro_plugin.h | $(PRIV_DIR)
	$(CC) $(CFLAGS) -I"$(ERTS_INCLUDE_DIR)" -shared \
		$(NIF_SRCS) $(WIN_LIBS) -o $(NIF_DLL)

$(HOST_EXE): $(HOST_SRCS) ../vitro_driver.h ../vitro_protocol.h win32_driver.h | $(PRIV_DIR)
	$(CC) $(CFLAGS) -mwindows \
		$(HOST_SRCS) $(WIN_LIBS) -o $(HOST_EXE)

clean:
	rm -f $(NIF_DLL) $(HOST_EXE)
