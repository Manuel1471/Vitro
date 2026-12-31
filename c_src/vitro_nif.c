/*
 * vitro_nif.c — Erlang/Elixir NIF bridge (`Elixir.Vitro.Driver.MacOS.NIF`) for ABI checks,
 * wire batch validation, and batched CoreText text measurement.
 *
 * Threading model: Invoked on BEAM scheduler threads; must remain thread-safe and non-blocking.
 *
 * Memory ownership: Inspected `ErlNifBinary` payloads borrow BEAM binary memory for the duration
 * of the NIF call; dynamic scratch arrays are allocated with `enif_alloc` and freed on exit.
 */

#include <erl_nif.h>
#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "vitro_driver.h"
#include "vitro_plugin.h"
#include "vitro_protocol.h"

#define VITRO_NIF_STACK_QUERIES 16U
#define VITRO_NIF_PLUGIN_NAME_MAX 128U
#define VITRO_NIF_PLUGIN_STACK_BUF 4096U

#ifdef __APPLE__
extern void vitro_macos_register_default_plugins(void);
#endif

static int nif_load(ErlNifEnv *env, void **priv_data, ERL_NIF_TERM load_info) {
    (void)env;
    (void)priv_data;
    (void)load_info;
#ifdef __APPLE__
    vitro_macos_register_default_plugins();
#endif
    return 0;
}

static int nif_upgrade(
    ErlNifEnv *env,
    void **priv_data,
    void **old_priv_data,
    ERL_NIF_TERM load_info
) {
    (void)env;
    (void)priv_data;
    (void)old_priv_data;
    (void)load_info;
    return 0;
}

static int noop_op_cb(const vitro_op_t *op, void *userdata) {
    (void)op;
    (void)userdata;
    return 0;
}

static int get_number_as_double(ErlNifEnv *env, ERL_NIF_TERM term, double *out) {
    if (enif_get_double(env, term, out)) {
        return isfinite(*out);
    }
    ErlNifSInt64 i64 = 0;
    if (enif_get_int64(env, term, &i64)) {
        *out = (double)i64;
        return isfinite(*out);
    }
    return 0;
}

static ERL_NIF_TERM nif_abi_version(
    ErlNifEnv *env,
    int argc,
    const ERL_NIF_TERM argv[]
) {
    (void)argv;
    if (argc != 0) {
        return enif_make_badarg(env);
    }
    return enif_make_int(env, VITRO_ABI_VERSION);
}

static ERL_NIF_TERM nif_validate_batch(
    ErlNifEnv *env,
    int argc,
    const ERL_NIF_TERM argv[]
) {
    if (argc != 1) {
        return enif_make_badarg(env);
    }

    ErlNifBinary bin;
    if (!enif_inspect_binary(env, argv[0], &bin)) {
        return enif_make_badarg(env);
    }

    /* enif_inspect_binary may leave bin.data == NULL for an empty binary; substitute a valid
     * sentinel pointer because vitro_protocol_decode_batch rejects NULL `buf`. */
    const uint8_t empty = 0;
    const uint8_t *data = (bin.data != NULL) ? bin.data : &empty;

    int rc = vitro_protocol_decode_batch(data, bin.size, noop_op_cb, NULL);
    if (rc == VITRO_OK) {
        return enif_make_atom(env, "ok");
    }

    return enif_make_tuple2(
        env,
        enif_make_atom(env, "error"),
        enif_make_int(env, rc)
    );
}

static ERL_NIF_TERM nif_measure_text_batch(
    ErlNifEnv *env,
    int argc,
    const ERL_NIF_TERM argv[]
) {
    if (argc != 1) {
        return enif_make_badarg(env);
    }

    unsigned int list_len = 0;
    if (!enif_get_list_length(env, argv[0], &list_len)) {
        return enif_make_badarg(env);
    }

    if (list_len == 0U) {
        return enif_make_tuple2(
            env,
            enif_make_atom(env, "ok"),
            enif_make_list(env, 0)
        );
    }

    /* Fast path: keep typical <= 16-item layout batches on the stack to avoid enif_alloc churn,
     * spilling to the heap only when a single batch exceeds VITRO_NIF_STACK_QUERIES. */
    vitro_text_query_t stack_queries[VITRO_NIF_STACK_QUERIES];
    vitro_text_result_t stack_results[VITRO_NIF_STACK_QUERIES];
    ERL_NIF_TERM stack_terms[VITRO_NIF_STACK_QUERIES];

    vitro_text_query_t *queries = stack_queries;
    vitro_text_result_t *results = stack_results;
    ERL_NIF_TERM *out_terms = stack_terms;
    bool using_heap = false;

    if (list_len > VITRO_NIF_STACK_QUERIES) {
        using_heap = true;
        queries = (vitro_text_query_t *)enif_alloc((size_t)list_len * sizeof(vitro_text_query_t));
        results = (vitro_text_result_t *)enif_alloc((size_t)list_len * sizeof(vitro_text_result_t));
        out_terms = (ERL_NIF_TERM *)enif_alloc((size_t)list_len * sizeof(ERL_NIF_TERM));

        if (queries == NULL || results == NULL || out_terms == NULL) {
            if (queries != NULL) enif_free(queries);
            if (results != NULL) enif_free(results);
            if (out_terms != NULL) enif_free(out_terms);
            return enif_make_tuple2(
                env,
                enif_make_atom(env, "error"),
                enif_make_int(env, VITRO_ERR_ALLOC)
            );
        }
    }

    ERL_NIF_TERM cur = argv[0];
    ERL_NIF_TERM head;
    ERL_NIF_TERM tail;

    for (unsigned int i = 0; i < list_len; i++) {
        if (!enif_get_list_cell(env, cur, &head, &tail)) {
            goto badarg;
        }
        cur = tail;

        int arity = 0;
        const ERL_NIF_TERM *tuple = NULL;
        if (!enif_get_tuple(env, head, &arity, &tuple) || arity != 6) {
            goto badarg;
        }

        ErlNifBinary text_bin;
        ErlNifBinary family_bin;
        double font_size = 0.0;
        int font_weight = 0;
        double max_width = 0.0;
        double line_height = 0.0;

        if (!enif_inspect_binary(env, tuple[0], &text_bin) ||
            !enif_inspect_binary(env, tuple[1], &family_bin) ||
            !get_number_as_double(env, tuple[2], &font_size) ||
            !enif_get_int(env, tuple[3], &font_weight) ||
            !get_number_as_double(env, tuple[4], &max_width) ||
            !get_number_as_double(env, tuple[5], &line_height)) {
            goto badarg;
        }

        if (font_weight < 0 || font_weight > 255 || font_size <= 0.0 || line_height <= 0.0) {
            goto badarg;
        }

        queries[i].text = (text_bin.data != NULL) ? (const char *)text_bin.data : "";
        queries[i].text_len = text_bin.size;
        queries[i].font_family = (family_bin.data != NULL) ? (const char *)family_bin.data : "";
        queries[i].font_family_len = family_bin.size;
        queries[i].font_size = font_size;
        queries[i].font_weight = (uint8_t)font_weight;
        queries[i].max_width = max_width;
        queries[i].line_height = line_height;
    }

    int rc = vitro_measure_text_batch(queries, (size_t)list_len, results);
    if (rc != 0) {
        if (using_heap) {
            enif_free(queries);
            enif_free(results);
            enif_free(out_terms);
        }
        return enif_make_tuple2(
            env,
            enif_make_atom(env, "error"),
            enif_make_int(env, rc)
        );
    }

    for (unsigned int i = 0; i < list_len; i++) {
        out_terms[i] = enif_make_tuple4(
            env,
            enif_make_double(env, results[i].width),
            enif_make_double(env, results[i].height),
            enif_make_double(env, results[i].baseline),
            enif_make_uint(env, results[i].line_count)
        );
    }

    ERL_NIF_TERM result_list = enif_make_list_from_array(env, out_terms, list_len);

    if (using_heap) {
        enif_free(queries);
        enif_free(results);
        enif_free(out_terms);
    }

    return enif_make_tuple2(env, enif_make_atom(env, "ok"), result_list);

badarg:
    if (using_heap) {
        enif_free(queries);
        enif_free(results);
        enif_free(out_terms);
    }
    return enif_make_badarg(env);
}

static ERL_NIF_TERM nif_invoke_plugin(
    ErlNifEnv *env,
    int argc,
    const ERL_NIF_TERM argv[]
) {
    if (argc != 3) {
        return enif_make_badarg(env);
    }

    ErlNifBinary plugin_bin;
    ErlNifBinary method_bin;
    ErlNifBinary args_bin;

    if (!enif_inspect_binary(env, argv[0], &plugin_bin) ||
        !enif_inspect_binary(env, argv[1], &method_bin) ||
        !enif_inspect_binary(env, argv[2], &args_bin)) {
        return enif_make_badarg(env);
    }

    if (plugin_bin.size == 0U || plugin_bin.size > VITRO_NIF_PLUGIN_NAME_MAX ||
        method_bin.size == 0U || method_bin.size > VITRO_NIF_PLUGIN_NAME_MAX) {
        return enif_make_tuple2(
            env,
            enif_make_atom(env, "error"),
            enif_make_int(env, VITRO_ERR_INVALID_ARG)
        );
    }

    if (memchr(plugin_bin.data, '\0', plugin_bin.size) != NULL ||
        memchr(method_bin.data, '\0', method_bin.size) != NULL) {
        return enif_make_tuple2(
            env,
            enif_make_atom(env, "error"),
            enif_make_int(env, VITRO_ERR_INVALID_ARG)
        );
    }

    char plugin_name[VITRO_NIF_PLUGIN_NAME_MAX + 1U];
    char method_name[VITRO_NIF_PLUGIN_NAME_MAX + 1U];

    memcpy(plugin_name, plugin_bin.data, plugin_bin.size);
    plugin_name[plugin_bin.size] = '\0';

    memcpy(method_name, method_bin.data, method_bin.size);
    method_name[method_bin.size] = '\0';

    const uint8_t empty = 0;
    const uint8_t *args_ptr =
        (args_bin.size > 0U && args_bin.data != NULL) ? args_bin.data : &empty;

    uint8_t stack_out[VITRO_NIF_PLUGIN_STACK_BUF];
    uint8_t *out_buf = stack_out;
    size_t out_cap = sizeof(stack_out);
    size_t out_len = 0U;
    bool using_heap = false;

    int rc = vitro_plugin_invoke(
        plugin_name,
        method_name,
        args_ptr,
        args_bin.size,
        out_buf,
        out_cap,
        &out_len
    );

    if (rc == VITRO_ERR_BUFFER_TOO_SMALL && out_len > out_cap) {
        uint8_t *heap_buf = (uint8_t *)enif_alloc(out_len);
        if (heap_buf == NULL) {
            return enif_make_tuple2(
                env,
                enif_make_atom(env, "error"),
                enif_make_int(env, VITRO_ERR_ALLOC)
            );
        }

        out_buf = heap_buf;
        out_cap = out_len;
        using_heap = true;
        out_len = 0U;

        rc = vitro_plugin_invoke(
            plugin_name,
            method_name,
            args_ptr,
            args_bin.size,
            out_buf,
            out_cap,
            &out_len
        );
    }

    if (rc != VITRO_OK) {
        if (using_heap) {
            enif_free(out_buf);
        }
        return enif_make_tuple2(
            env,
            enif_make_atom(env, "error"),
            enif_make_int(env, rc)
        );
    }

    ERL_NIF_TERM out_term;
    unsigned char *dst = enif_make_new_binary(env, out_len, &out_term);
    if (dst == NULL) {
        if (using_heap) {
            enif_free(out_buf);
        }
        return enif_make_tuple2(
            env,
            enif_make_atom(env, "error"),
            enif_make_int(env, VITRO_ERR_ALLOC)
        );
    }

    if (out_len > 0U) {
        memcpy(dst, out_buf, out_len);
    }

    if (using_heap) {
        enif_free(out_buf);
    }

    return enif_make_tuple2(env, enif_make_atom(env, "ok"), out_term);
}

static ErlNifFunc nif_funcs[] = {
    {"abi_version", 0, nif_abi_version, 0},
    {"validate_batch", 1, nif_validate_batch, 0},
    {"measure_text_batch", 1, nif_measure_text_batch, 0},
    {"invoke_plugin", 3, nif_invoke_plugin, 0}
};

ERL_NIF_INIT(
    Elixir.Vitro.Driver.MacOS.NIF,
    nif_funcs,
    nif_load,
    NULL,
    nif_upgrade,
    NULL
)
