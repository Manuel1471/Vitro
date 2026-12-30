#ifndef VITRO_MACOS_CORETEXT_MEASURER_H
#define VITRO_MACOS_CORETEXT_MEASURER_H

#include "../vitro_driver.h"

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Measures a batch of text queries using macOS CoreText.
 * Thread-safe: safe to invoke concurrently from any BEAM scheduler thread.
 */
int vitro_measure_text_batch(
    const vitro_text_query_t *queries,
    size_t count,
    vitro_text_result_t *out_results
);

#ifdef __cplusplus
}
#endif

#endif /* VITRO_MACOS_CORETEXT_MEASURER_H */
