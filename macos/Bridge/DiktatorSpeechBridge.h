#ifndef DIKTATOR_SPEECH_BRIDGE_H
#define DIKTATOR_SPEECH_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ls_engine ls_engine;
typedef struct ls_word {
    char *text;
    int32_t start_time_ms;
    int32_t end_time_ms;
    int32_t speaker_tag; // 1-based; 0 means untagged.
} ls_word;

// Every engine uses a local GGUF file. These functions never fetch a model.
ls_engine *ls_engine_create(const char *model_path, const char *language_code);
ls_engine *ls_engine_create_with_diarization(const char *model_path,
                                             const char *language_code,
                                             const char *diarization_model_path);
// Parakeet TDT accepts complete utterances, not the streaming functions below.
ls_engine *ls_engine_create_batch(const char *model_path, const char *language_code);
ls_engine *ls_engine_create_batch_with_diarization(const char *model_path,
                                                   const char *language_code,
                                                   const char *diarization_model_path);
int ls_engine_reset_stream(ls_engine *engine, const char *language_code);
int ls_engine_push(ls_engine *engine, const float *samples, size_t count, int32_t sample_rate);
// Returns 1 for a result, 0 when more audio is needed, and -1 on failure.
// A returned text pointer must be released with ls_string_free.
int ls_engine_next(ls_engine *engine, char **text, int *is_final);
int ls_engine_next_with_language(ls_engine *engine, char **text, int *is_final,
                                 char **detected_language_code);
int ls_engine_next_with_words(ls_engine *engine, char **text, int *is_final,
                              char **detected_language_code,
                              ls_word **words, size_t *word_count);
int ls_engine_finish(ls_engine *engine);
// Returns 0 on success; text (and optional language) must be released with ls_string_free.
int ls_engine_recognize_batch(ls_engine *engine, const float *samples, size_t count,
                              int32_t sample_rate, char **text,
                              char **detected_language_code);
int ls_engine_recognize_batch_with_words(ls_engine *engine, const float *samples,
                                         size_t count, int32_t sample_rate,
                                         char **text, char **detected_language_code,
                                         ls_word **words, size_t *word_count);
void ls_engine_destroy(ls_engine *engine);
void ls_string_free(char *text);
void ls_words_free(ls_word *words, size_t word_count);
const char *ls_last_error(void);

#ifdef __cplusplus
}
#endif

#endif
