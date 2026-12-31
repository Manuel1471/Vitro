CC := /usr/bin/clang
ERTS_INCLUDE_DIR ?= $(shell elixir -e 'IO.puts(Path.join(:code.root_dir(), "erts-\#{:erlang.system_info(:version)}/include"))')

PRIV_DIR := ../priv
NIF_SO := $(PRIV_DIR)/vitro_macos_nif.so
HOST_BIN := $(PRIV_DIR)/vitro_macos_host
DIALOGS_BIN := $(PRIV_DIR)/vitro_macos_dialogs

CFLAGS := -std=c11 -O2 -Wall -Wextra -Werror -I.
OBJCFLAGS := -O2 -Wall -Wextra -Werror -fobjc-arc -I.

UNAME_S := $(shell uname -s)
DARWIN_MAJOR := $(shell uname -r | cut -d. -f1)
ifeq ($(UNAME_S)-$(DARWIN_MAJOR),Darwin-25)
SANITIZE ?= undefined
TEST_RUN_ENV ?= DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib
else
SANITIZE ?= address,undefined
TEST_RUN_ENV ?=
endif

NIF_SRCS := vitro_protocol.c vitro_plugin.c vitro_nif.c macos/coretext_measurer.m macos/vitro_macos_plugins.m
HOST_SRCS := vitro_protocol.c vitro_plugin.c macos/appkit_driver.m macos/vitro_macos_host.m macos/vitro_macos_plugins.m
DIALOGS_SRCS := macos/vitro_macos_dialogs.m

.PHONY: all nif host dialogs test_c clean

all: nif host dialogs

nif: $(NIF_SO)

host: $(HOST_BIN)

dialogs: $(DIALOGS_BIN)

test_c: | $(PRIV_DIR)
	$(CC) -O1 -g -fsanitize=$(SANITIZE) -fno-omit-frame-pointer -Wall -Wextra -Werror -pthread -o ../priv/test_protocol test_protocol.c vitro_protocol.c vitro_plugin.c && $(TEST_RUN_ENV) ../priv/test_protocol && rm -f ../priv/test_protocol

$(PRIV_DIR):
	mkdir -p $(PRIV_DIR)

$(NIF_SO): $(NIF_SRCS) vitro_driver.h vitro_protocol.h vitro_plugin.h macos/coretext_measurer.h | $(PRIV_DIR)
	$(CC) $(CFLAGS) -I"$(ERTS_INCLUDE_DIR)" -shared -undefined dynamic_lookup -fPIC -fobjc-arc \
		$(NIF_SRCS) \
		-framework AppKit -framework CoreText -framework CoreFoundation -framework CoreGraphics \
		-o $(NIF_SO)

$(HOST_BIN): $(HOST_SRCS) vitro_driver.h vitro_protocol.h vitro_plugin.h macos/appkit_driver.h | $(PRIV_DIR)
	$(CC) $(OBJCFLAGS) \
		$(HOST_SRCS) \
		-framework Cocoa -framework CoreText -framework CoreGraphics \
		-o $(HOST_BIN)

$(DIALOGS_BIN): $(DIALOGS_SRCS) | $(PRIV_DIR)
	$(CC) $(OBJCFLAGS) \
		$(DIALOGS_SRCS) \
		-framework Cocoa -framework UniformTypeIdentifiers \
		-o $(DIALOGS_BIN)

clean:
	rm -f $(NIF_SO) $(HOST_BIN) $(DIALOGS_BIN)
