#ifndef DIKTATOR_SPEECH_BRIDGE_H
#define DIKTATOR_SPEECH_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ls_engine ls_engine;

// Every engine uses a local GGUF file. These functions never fetch a model.
ls_engine *ls_engine_create(const char *model_path, const char *language_code);
// Parakeet TDT accepts complete utterances, not the streaming functions below.
ls_engine *ls_engine_create_batch(const char *model_path, const char *language_code);
int ls_engine_reset_stream(ls_engine *engine, const char *language_code);
int ls_engine_push(ls_engine *engine, const float *samples, size_t count, int32_t sample_rate);
// Returns 1 for a result, 0 when more audio is needed, and -1 on failure.
// A returned text pointer must be released with ls_string_free.
int ls_engine_next(ls_engine *engine, char **text, int *is_final);
int ls_engine_next_with_language(ls_engine *engine, char **text, int *is_final,
                                 char **detected_language_code);
int ls_engine_finish(ls_engine *engine);
// Returns 0 on success; text (and optional language) must be released with ls_string_free.
int ls_engine_recognize_batch(ls_engine *engine, const float *samples, size_t count,
                              int32_t sample_rate, char **text,
                              char **detected_language_code);
void ls_engine_destroy(ls_engine *engine);
void ls_string_free(char *text);
const char *ls_last_error(void);

#ifdef __cplusplus
}
#endif

#endif
