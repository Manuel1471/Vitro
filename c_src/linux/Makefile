CC ?= gcc
PKG_CONFIG ?= pkg-config
ERTS_INCLUDE_DIR ?= $(shell erl -noshell -eval 'io:format("~s/erts-~s/include~n", [code:root_dir(), erlang:system_info(version)]), halt().')

PRIV_DIR := ../../priv
NIF_SO := $(PRIV_DIR)/vitro_linux_nif.so
HOST_BIN := $(PRIV_DIR)/vitro_linux_host

CFLAGS := -std=c11 -O2 -Wall -Wextra -Werror -I..
GTK_CFLAGS := $(shell $(PKG_CONFIG) --cflags gtk4 pangocairo)
GTK_LIBS := $(shell $(PKG_CONFIG) --libs gtk4 pangocairo)
PANGO_CFLAGS := $(shell $(PKG_CONFIG) --cflags pangocairo)
PANGO_LIBS := $(shell $(PKG_CONFIG) --libs pangocairo)

NIF_SRCS := ../vitro_protocol.c ../vitro_plugin.c ../vitro_nif.c pango_measurer.c
HOST_SRCS := ../vitro_protocol.c gtk4_driver.c vitro_linux_host.c

.PHONY: all nif host clean

all: nif host

nif: $(NIF_SO)

host: $(HOST_BIN)

$(PRIV_DIR):
	mkdir -p $(PRIV_DIR)

$(NIF_SO): $(NIF_SRCS) ../vitro_driver.h ../vitro_protocol.h ../vitro_plugin.h | $(PRIV_DIR)
	$(CC) $(CFLAGS) $(PANGO_CFLAGS) -I"$(ERTS_INCLUDE_DIR)" -shared -fPIC \
		$(NIF_SRCS) $(PANGO_LIBS) -lpthread -lm -o $(NIF_SO)

$(HOST_BIN): $(HOST_SRCS) ../vitro_driver.h ../vitro_protocol.h gtk4_driver.h | $(PRIV_DIR)
	$(CC) $(CFLAGS) $(GTK_CFLAGS) \
		$(HOST_SRCS) $(GTK_LIBS) -lpthread -lm -o $(HOST_BIN)

clean:
	rm -f $(NIF_SO) $(HOST_BIN)
