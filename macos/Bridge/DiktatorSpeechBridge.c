#include "DiktatorSpeechBridge.h"

#include <nemo_speech/asr.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct ls_engine {
    nemo_speech_asr_recognizer *recognizer;
    nemo_speech_asr_stream *stream;
    char *model_path;
    char *diarization_model_path;
    char *language_code;
    bool batch_only;
};

static _Thread_local char error_message[1024];

static void set_error(const char *context) {
    const char *detail = nemo_speech_asr_last_error();
    snprintf(error_message, sizeof(error_message), "%s: %s", context,
             detail && detail[0] ? detail : "unknown inference error");
}

static int open_stream(ls_engine *engine) {
    nemo_speech_asr_recognition_options options = nemo_speech_asr_recognition_options_default();
    options.language_code = engine->language_code;
    options.interim_results = true;
    options.enable_automatic_punctuation = true;
    options.enable_speaker_diarization = engine->diarization_model_path != NULL;
    options.enable_word_time_offsets = engine->diarization_model_path != NULL;
    if (nemo_speech_asr_streaming_recognize(engine->recognizer, &options, &engine->stream) != NEMO_SPEECH_ASR_OK) {
        set_error("Starting transcription");
        return -1;
    }
    return 0;
}

const char *ls_last_error(void) { return error_message; }

static ls_engine *create_engine(const char *model_path, const char *language_code,
                                const char *diarization_model_path, bool batch_only) {
    error_message[0] = '\0';
    if (!model_path || !model_path[0] || !language_code || !language_code[0]) {
        snprintf(error_message, sizeof(error_message), "A local model and language are required");
        return NULL;
    }
    ls_engine *engine = calloc(1, sizeof(*engine));
    if (!engine) {
        snprintf(error_message, sizeof(error_message), "Out of memory");
        return NULL;
    }
    engine->model_path = strdup(model_path);
    if (diarization_model_path && diarization_model_path[0]) {
        engine->diarization_model_path = strdup(diarization_model_path);
    }
    engine->language_code = strdup(language_code);
    engine->batch_only = batch_only;
    if (!engine->model_path || !engine->language_code ||
        (diarization_model_path && diarization_model_path[0] &&
         !engine->diarization_model_path)) {
        snprintf(error_message, sizeof(error_message), "Out of memory");
        ls_engine_destroy(engine);
        return NULL;
    }

    const nemo_speech_asr_backend_config backend = {sizeof(backend), 0}; // Metal GPU 0
    const nemo_speech_asr_model_config model = {sizeof(model), engine->model_path, NULL};
    const nemo_speech_asr_endpointing_config endpointing = {sizeof(endpointing), true, false, 0};
    const nemo_speech_asr_diar_config diarization = {
        .size = sizeof(diarization),
        .model_path = engine->diarization_model_path,
        .left_context_frames = -1,
    };
    const nemo_speech_asr_recognizer_config config = {
        .size = sizeof(config), .backend = &backend, .model = &model,
        .endpointing = &endpointing,
        .diar = engine->diarization_model_path ? &diarization : NULL,
    };
    if (nemo_speech_asr_create(&config, &engine->recognizer) != NEMO_SPEECH_ASR_OK) {
        set_error("Loading model");
        ls_engine_destroy(engine);
        return NULL;
    }

    if (!batch_only && open_stream(engine) != 0) {
        ls_engine_destroy(engine);
        return NULL;
    }
    return engine;
}

ls_engine *ls_engine_create(const char *model_path, const char *language_code) {
    return create_engine(model_path, language_code, NULL, false);
}

ls_engine *ls_engine_create_with_diarization(const char *model_path,
                                             const char *language_code,
                                             const char *diarization_model_path) {
    return create_engine(model_path, language_code, diarization_model_path, false);
}

ls_engine *ls_engine_create_batch(const char *model_path, const char *language_code) {
    return create_engine(model_path, language_code, NULL, true);
}

ls_engine *ls_engine_create_batch_with_diarization(const char *model_path,
                                                   const char *language_code,
                                                   const char *diarization_model_path) {
    return create_engine(model_path, language_code, diarization_model_path, true);
}

int ls_engine_reset_stream(ls_engine *engine, const char *language_code) {
    if (!engine || !engine->recognizer || !language_code || !language_code[0]) {
        snprintf(error_message, sizeof(error_message), "Invalid language or recognizer");
        return -1;
    }
    char *new_language = strdup(language_code);
    if (!new_language) {
        snprintf(error_message, sizeof(error_message), "Out of memory");
        return -1;
    }
    if (engine->stream) {
        nemo_speech_asr_stream_close(engine->stream);
        engine->stream = NULL;
    }
    free(engine->language_code);
    engine->language_code = new_language;
    return engine->batch_only ? 0 : open_stream(engine);
}

int ls_engine_push(ls_engine *engine, const float *samples, size_t count, int32_t sample_rate) {
    if (!engine || !engine->stream || (!samples && count)) {
        snprintf(error_message, sizeof(error_message), "Invalid audio stream");
        return -1;
    }
    if (nemo_speech_asr_stream_push_f32(engine->stream, samples, count, sample_rate) != NEMO_SPEECH_ASR_OK) {
        set_error("Feeding audio");
        return -1;
    }
    return 0;
}

void ls_words_free(ls_word *words, size_t word_count) {
    if (!words) return;
    for (size_t i = 0; i < word_count; ++i) free(words[i].text);
    free(words);
}

static int copy_result(const nemo_speech_asr_result *result, char **text,
                       char **detected_language_code,
                       ls_word **words, size_t *word_count) {
    if (words) *words = NULL;
    if (word_count) *word_count = 0;
    const char *value = result ? nemo_speech_asr_result_transcript(result, 0) : NULL;
    *text = strdup(value ? value : "");
    if (!*text) {
        snprintf(error_message, sizeof(error_message), "Out of memory");
        return -1;
    }
    if (detected_language_code) {
        *detected_language_code = NULL;
        if (result && nemo_speech_asr_result_language_count(result, 0) > 0) {
            const char *language = nemo_speech_asr_result_language_code(result, 0, 0);
            if (language && language[0]) {
                *detected_language_code = strdup(language);
                if (!*detected_language_code) {
                    snprintf(error_message, sizeof(error_message), "Out of memory");
                    goto fail;
                }
            }
        }
    }
    if (words && word_count && result &&
        nemo_speech_asr_result_alternative_count(result) > 0) {
        size_t count = nemo_speech_asr_result_word_count(result, 0);
        if (count > 0) {
            ls_word *copied = calloc(count, sizeof(*copied));
            if (!copied) {
                snprintf(error_message, sizeof(error_message), "Out of memory");
                goto fail;
            }
            for (size_t i = 0; i < count; ++i) {
                const char *word = nemo_speech_asr_result_word_text(result, 0, i);
                copied[i].text = strdup(word ? word : "");
                if (!copied[i].text) {
                    ls_words_free(copied, count);
                    snprintf(error_message, sizeof(error_message), "Out of memory");
                    goto fail;
                }
                copied[i].start_time_ms = nemo_speech_asr_result_word_start_time(result, 0, i);
                copied[i].end_time_ms = nemo_speech_asr_result_word_end_time(result, 0, i);
                copied[i].speaker_tag = nemo_speech_asr_result_word_speaker_tag(result, 0, i);
            }
            *words = copied;
            *word_count = count;
        }
    }
    return 0;

fail:
    free(*text);
    *text = NULL;
    if (detected_language_code) {
        free(*detected_language_code);
        *detected_language_code = NULL;
    }
    return -1;
}

int ls_engine_next_with_words(ls_engine *engine, char **text, int *is_final,
                              char **detected_language_code,
                              ls_word **words, size_t *word_count) {
    if (!engine || !engine->stream || !text || !is_final) {
        snprintf(error_message, sizeof(error_message), "Invalid transcription result request");
        return -1;
    }
    if ((words == NULL) != (word_count == NULL)) {
        snprintf(error_message, sizeof(error_message), "Word output requires both pointers");
        return -1;
    }
    *text = NULL;
    *is_final = 0;
    if (detected_language_code) *detected_language_code = NULL;
    if (words) *words = NULL;
    if (word_count) *word_count = 0;
    nemo_speech_asr_result *result = NULL;
    if (nemo_speech_asr_stream_next(engine->stream, &result) != NEMO_SPEECH_ASR_OK) {
        set_error("Decoding audio");
        return -1;
    }
    if (!result) return 0;
    *is_final = nemo_speech_asr_result_is_final(result) ? 1 : 0;
    const int copied = copy_result(result, text, detected_language_code,
                                   engine->diarization_model_path && *is_final ? words : NULL,
                                   engine->diarization_model_path && *is_final ? word_count : NULL);
    nemo_speech_asr_result_destroy(result);
    return copied == 0 ? 1 : -1;
}

int ls_engine_next_with_language(ls_engine *engine, char **text, int *is_final,
                                 char **detected_language_code) {
    return ls_engine_next_with_words(engine, text, is_final,
                                     detected_language_code, NULL, NULL);
}

int ls_engine_next(ls_engine *engine, char **text, int *is_final) {
    return ls_engine_next_with_language(engine, text, is_final, NULL);
}

int ls_engine_recognize_batch_with_words(ls_engine *engine, const float *samples,
                                         size_t count, int32_t sample_rate,
                                         char **text, char **detected_language_code,
                                         ls_word **words, size_t *word_count) {
    if (!engine || !engine->recognizer || !engine->batch_only ||
        (!samples && count) || !text) {
        snprintf(error_message, sizeof(error_message), "Invalid batch recognition request");
        return -1;
    }
    if ((words == NULL) != (word_count == NULL)) {
        snprintf(error_message, sizeof(error_message), "Word output requires both pointers");
        return -1;
    }
    *text = NULL;
    if (detected_language_code) *detected_language_code = NULL;
    if (words) *words = NULL;
    if (word_count) *word_count = 0;
    nemo_speech_asr_recognition_options options = nemo_speech_asr_recognition_options_default();
    options.language_code = engine->language_code;
    options.enable_automatic_punctuation = true;
    options.enable_speaker_diarization = engine->diarization_model_path != NULL;
    options.enable_word_time_offsets = engine->diarization_model_path != NULL;
    nemo_speech_asr_result *result = NULL;
    if (nemo_speech_asr_recognize_f32(engine->recognizer, &options, samples, count,
                                     sample_rate, &result) != NEMO_SPEECH_ASR_OK) {
        set_error("Recognizing utterance");
        return -1;
    }
    const int copied = copy_result(result, text, detected_language_code,
                                   engine->diarization_model_path ? words : NULL,
                                   engine->diarization_model_path ? word_count : NULL);
    if (result) nemo_speech_asr_result_destroy(result);
    return copied;
}

int ls_engine_recognize_batch(ls_engine *engine, const float *samples, size_t count,
                              int32_t sample_rate, char **text,
                              char **detected_language_code) {
    return ls_engine_recognize_batch_with_words(engine, samples, count,
                                                sample_rate, text,
                                                detected_language_code, NULL, NULL);
}

int ls_engine_finish(ls_engine *engine) {
    if (!engine || !engine->stream) {
        snprintf(error_message, sizeof(error_message), "Invalid audio stream");
        return -1;
    }
    if (nemo_speech_asr_stream_finish(engine->stream) != NEMO_SPEECH_ASR_OK) {
        set_error("Finishing transcription");
        return -1;
    }
    return 0;
}

void ls_engine_destroy(ls_engine *engine) {
    if (!engine) return;
    if (engine->stream) nemo_speech_asr_stream_close(engine->stream);
    if (engine->recognizer) nemo_speech_asr_destroy(engine->recognizer);
    free(engine->model_path);
    free(engine->diarization_model_path);
    free(engine->language_code);
    free(engine);
}

void ls_string_free(char *text) { free(text); }
