// Minimal stub of the transcribe.cpp C API for binding tests.
//
// Implements just enough of the streaming surface for the Dart FFI
// bindings to call through: canned version/status strings, a fake
// session handle, a revision counter, and a fixed transcript. It
// validates signatures and struct layout, not recognition behavior.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef struct {
  uint64_t struct_size;
  int32_t task;
  int32_t timestamps;
  int32_t pnc;
  int32_t itn;
  int32_t diarize;
  const char *language;
  const char *target_language;
  bool keep_special_tags;
  const void *family;
  int32_t spec_k_drafts;
  const char *const *vocabulary;
  int32_t n_vocabulary;
  const char *prompt;
  const char *prefix;
  int32_t transcript_style;
} stub_run_params;

typedef struct {
  uint64_t struct_size;
  int32_t n_threads;
  int32_t kv_type;
  int32_t n_ctx;
} stub_session_params;

typedef struct {
  uint64_t struct_size;
  const char *full_text;
  uint64_t full_text_bytes;
  const char *committed_text;
  uint64_t committed_text_bytes;
  const char *tentative_text;
  uint64_t tentative_text_bytes;
  uint64_t raw_tentative_start_bytes;
} stub_stream_text;

static int revision_counter = 0;
static int fed_samples = 0;
static char last_vocab_first[64] = "";
static int last_vocab_count = 0;
static int last_n_threads = -1;
static char last_language[16] = "";

const char *transcribe_version(void) { return "test-stub"; }

const char *transcribe_status_string(int status) {
  return status == 0 ? "ok" : "error";
}

void transcribe_session_params_init(stub_session_params *params) {
  if (params == NULL) return;
  memset(params, 0, sizeof(*params));
  params->struct_size = sizeof(*params);
}

int transcribe_open(const char *path, const void *load_params,
                    const stub_session_params *session_params,
                    void **out_session) {
  (void)load_params;
  last_n_threads = -1;
  if (session_params != NULL) {
    if (session_params->struct_size < sizeof(stub_session_params)) {
      *out_session = NULL;
      return 2;
    }
    last_n_threads = session_params->n_threads;
  }
  if (path == NULL || strstr(path, "missing") != NULL) {
    *out_session = NULL;
    return 3;
  }
  if (strstr(path, "bad-text") != NULL) {
    *out_session = (void *)0x2;
    return 0;
  }
  if (strstr(path, "offline") != NULL) {
    *out_session = (void *)0x3;
    return 0;
  }
  *out_session = (void *)0x1;
  return 0;
}

int transcribe_last_n_threads(void) { return last_n_threads; }

void transcribe_session_free(void *session) { (void)session; }

void transcribe_run_params_init(stub_run_params *params) {
  if (params == NULL) return;
  memset(params, 0, sizeof(*params));
  params->struct_size = sizeof(*params);
  params->spec_k_drafts = -1;
}

int transcribe_run(void *session, const float *pcm, int n_samples,
                   const stub_run_params *params) {
  if (session == NULL || pcm == NULL || n_samples <= 0) return 1;
  last_vocab_count = 0;
  last_vocab_first[0] = '\0';
  last_language[0] = '\0';
  if (params != NULL) {
    if (params->struct_size < sizeof(stub_run_params)) return 2;
    if (params->language != NULL) {
      strncpy(last_language, params->language, sizeof(last_language) - 1);
      last_language[sizeof(last_language) - 1] = '\0';
    }
    if (params->n_vocabulary > 0 && params->vocabulary != NULL &&
        params->vocabulary[0] != NULL) {
      last_vocab_count = params->n_vocabulary;
      strncpy(last_vocab_first, params->vocabulary[0],
              sizeof(last_vocab_first) - 1);
      last_vocab_first[sizeof(last_vocab_first) - 1] = '\0';
    }
  }
  fed_samples += n_samples;
  return 0;
}

const char *transcribe_full_text(const void *session) {
  static const char offline_text[] = "stub offline transcript";
  static char vocab_text[160];
  static const char empty[] = "";
  if (session == NULL) return empty;
  if (last_vocab_count > 0 && last_language[0] != '\0') {
    snprintf(vocab_text, sizeof(vocab_text), "lang:%s:vocab:%d:%s",
             last_language, last_vocab_count, last_vocab_first);
    return vocab_text;
  }
  if (last_vocab_count > 0) {
    snprintf(vocab_text, sizeof(vocab_text), "vocab:%d:%s", last_vocab_count,
             last_vocab_first);
    return vocab_text;
  }
  if (last_language[0] != '\0') {
    snprintf(vocab_text, sizeof(vocab_text), "lang:%s", last_language);
    return vocab_text;
  }
  return offline_text;
}

static char last_stream_summary[160] = "";

int transcribe_stream_begin(void *session, const stub_run_params *run_params,
                            const void *stream_params) {
  (void)stream_params;
  if (session == NULL) return 1;
  if (session == (void *)0x3) return 2;
  last_stream_summary[0] = '\0';
  if (run_params != NULL) {
    if (run_params->struct_size < sizeof(stub_run_params)) return 2;
    const char *lang = run_params->language != NULL ? run_params->language : "";
    int count = (run_params->n_vocabulary > 0 && run_params->vocabulary != NULL &&
                 run_params->vocabulary[0] != NULL)
                    ? run_params->n_vocabulary
                    : 0;
    const char *first = count > 0 ? run_params->vocabulary[0] : "";
    if (count > 0 && lang[0] != '\0') {
      snprintf(last_stream_summary, sizeof(last_stream_summary),
               "lang:%s:vocab:%d:%s", lang, count, first);
    } else if (count > 0) {
      snprintf(last_stream_summary, sizeof(last_stream_summary),
               "vocab:%d:%s", count, first);
    } else if (lang[0] != '\0') {
      snprintf(last_stream_summary, sizeof(last_stream_summary),
               "lang:%s", lang);
    }
  }
  revision_counter++;
  return 0;
}

const char *transcribe_last_stream_summary(void) { return last_stream_summary; }

int transcribe_stream_feed(void *session, const float *pcm, int n_samples,
                           void *update) {
  (void)update;
  if (session == NULL || pcm == NULL || n_samples <= 0) return 1;
  fed_samples += n_samples;
  revision_counter++;
  return 0;
}

int transcribe_stream_finalize(void *session, void *update) {
  (void)update;
  if (session == NULL) return 1;
  revision_counter++;
  return 0;
}

void transcribe_stream_reset(void *session) { (void)session; }

int transcribe_stream_set_vocabulary(void *session,
                                     const stub_run_params *run_params) {
  if (session == NULL) return 1;
  if (session == (void *)0x3) return 2;
  last_stream_summary[0] = '\0';
  if (run_params != NULL) {
    if (run_params->struct_size < sizeof(stub_run_params)) return 2;
    const char *lang = run_params->language != NULL ? run_params->language : "";
    int count = (run_params->n_vocabulary > 0 && run_params->vocabulary != NULL &&
                 run_params->vocabulary[0] != NULL)
                    ? run_params->n_vocabulary
                    : 0;
    const char *first = count > 0 ? run_params->vocabulary[0] : "";
    if (count > 0 && lang[0] != '\0') {
      snprintf(last_stream_summary, sizeof(last_stream_summary),
               "lang:%s:vocab:%d:%s", lang, count, first);
    } else if (count > 0) {
      snprintf(last_stream_summary, sizeof(last_stream_summary),
               "vocab:%d:%s", count, first);
    } else if (lang[0] != '\0') {
      snprintf(last_stream_summary, sizeof(last_stream_summary),
               "lang:%s", lang);
    }
  }
  return 0;
}

int transcribe_stream_revision(void *session) {
  if (session == NULL) return 0;
  return revision_counter;
}

void transcribe_stream_text_init(stub_stream_text *out) {
  if (out == NULL) return;
  memset(out, 0, sizeof(*out));
  out->struct_size = sizeof(*out);
}

int transcribe_stream_get_text(void *session, stub_stream_text *out) {
  static const char text[] = "stub transcript";
  static const char empty[] = "";
  if (out == NULL) return 1;
  // Mirrors upstream check_struct_size(out->struct_size, k_min_stream_text_size):
  // uninitialized or truncated structs must be rejected.
  if (out->struct_size < sizeof(stub_stream_text)) return 2;
  if (session == (void *)0x2) return 8;
  if (session == NULL) {
    out->full_text = empty;
    out->full_text_bytes = 0;
    out->committed_text = empty;
    out->committed_text_bytes = 0;
    out->tentative_text = empty;
    out->tentative_text_bytes = 0;
    out->raw_tentative_start_bytes = 0;
    return 0;
  }
  out->full_text = text;
  out->full_text_bytes = sizeof(text) - 1;
  out->committed_text = text;
  out->committed_text_bytes = sizeof(text) - 1;
  out->tentative_text = empty;
  out->tentative_text_bytes = 0;
  out->raw_tentative_start_bytes = sizeof(text) - 1;
  return 0;
}

int transcribe_fed_samples(void) { return fed_samples; }

typedef struct {
  uint64_t struct_size;
  int32_t n_probs;
  int64_t first_frame;
  int32_t n_segments;
} stub_vad_result;

static float stub_vad_last_prob = 0.0f;
static int32_t stub_vad_last_count = 0;

int transcribe_model_load_file(const char *path, const void *params,
                               void **out_model) {
  (void)params;
  if (path == NULL || strstr(path, "missing") != NULL) {
    *out_model = NULL;
    return 3;
  }
  if (strstr(path, "bad-vad-init") != NULL) {
    *out_model = (void *)0x11;
    return 0;
  }
  if (strstr(path, "bad-vad-res") != NULL) {
    *out_model = (void *)0x12;
    return 0;
  }
  *out_model = (void *)0x10;
  return 0;
}

void transcribe_model_free(void *model) { (void)model; }

int transcribe_vad_session_init(void *model, const void *params,
                                void **out_session) {
  (void)params;
  if (model == NULL || model == (void *)0x11) {
    *out_session = NULL;
    return 4;
  }
  if (model == (void *)0x12) {
    *out_session = (void *)0x22;
    return 0;
  }
  *out_session = (void *)0x20;
  return 0;
}

void transcribe_vad_session_free(void *session) { (void)session; }

int transcribe_vad_stream_feed(void *session, const float *pcm, int n_samples) {
  if (session == NULL || (n_samples > 0 && pcm == NULL) || n_samples < 0) {
    return 1;
  }
  if (n_samples == 0) {
    stub_vad_last_count = 0;
    return 0;
  }
  float peak = 0.0f;
  for (int i = 0; i < n_samples; ++i) {
    float v = pcm[i] < 0 ? -pcm[i] : pcm[i];
    if (v > peak) peak = v;
  }
  stub_vad_last_prob = peak >= 0.1f ? 0.9f : 0.05f;
  stub_vad_last_count = 1;
  return 0;
}

int transcribe_vad_stream_flush(void *session) {
  if (session == NULL) return 1;
  stub_vad_last_prob = 0.2f;
  stub_vad_last_count = 1;
  return 0;
}

void transcribe_vad_stream_reset(void *session) {
  (void)session;
  stub_vad_last_count = 0;
}

void transcribe_vad_result_init(stub_vad_result *out) {
  if (out == NULL) return;
  memset(out, 0, sizeof(*out));
  out->struct_size = sizeof(*out);
}

int transcribe_vad_get_result(const void *session, stub_vad_result *out) {
  if (session == NULL || out == NULL) return 1;
  if (out->struct_size < sizeof(stub_vad_result)) return 2;
  if (session == (void *)0x22) return 8;
  out->n_probs = stub_vad_last_count;
  out->first_frame = 0;
  out->n_segments = 0;
  return 0;
}

const float *transcribe_vad_probs(const void *session) {
  if (session == NULL || stub_vad_last_count <= 0) return NULL;
  return &stub_vad_last_prob;
}

typedef struct {
  uint64_t struct_size;
  int32_t id;
  float p;
  int64_t t0_ms;
  int64_t t1_ms;
  int32_t seg_index;
  int32_t word_index;
  const char *text;
} stub_token;

typedef struct {
  uint64_t struct_size;
  float expected_score;
  float heard_score;
  float delta_score;
  float expected_min_token_logp;
  float heard_min_token_logp;
  int32_t n_expected_tokens;
  int32_t n_heard_tokens;
  int32_t n_frames;
} stub_gigaam_rescore_result;

int transcribe_n_tokens(const void *session) {
  if (session == NULL) return 0;
  return 2;
}

void transcribe_token_init(stub_token *out) {
  if (out == NULL) return;
  memset(out, 0, sizeof(*out));
  out->struct_size = sizeof(*out);
}

int transcribe_get_token(const void *session, int i, stub_token *out) {
  if (out == NULL) return 1;
  if (out->struct_size < sizeof(stub_token)) return 2;
  if (session == NULL || i < 0 || i >= 2) return 0;
  out->id = i;
  out->p = 0.9f;
  if (i == 0) {
    out->t0_ms = 0;
    out->t1_ms = 80;
    out->text = "stub ";
  } else {
    out->t0_ms = 80;
    out->t1_ms = 240;
    out->text = "transcript";
  }
  out->seg_index = 0;
  out->word_index = i;
  return 0;
}

#ifndef STUB_NO_RESCORE
void transcribe_gigaam_rescore_result_init(stub_gigaam_rescore_result *out) {
  if (out == NULL) return;
  memset(out, 0, sizeof(*out));
  out->struct_size = sizeof(*out);
}

int transcribe_gigaam_rescore_span(void *session, int64_t t0_ms, int64_t t1_ms,
                                   const char *left_context,
                                   const char *expected_span,
                                   const char *heard_span,
                                   const char *right_context, float ilm_weight,
                                   stub_gigaam_rescore_result *out) {
  (void)left_context;
  (void)right_context;
  (void)ilm_weight;
  if (session == NULL || out == NULL || expected_span == NULL ||
      expected_span[0] == '\0') {
    return 1;
  }
  if (out->struct_size < sizeof(stub_gigaam_rescore_result)) return 2;
  if (t1_ms <= t0_ms) return 1;
  const bool positive = strncmp(expected_span, "ok:", 3) == 0;
  out->expected_score = positive ? -1.5f : -4.5f;
  out->heard_score = -2.5f;
  out->delta_score = out->expected_score - out->heard_score;
  out->expected_min_token_logp = positive ? -0.8f : -3.8f;
  out->heard_min_token_logp = -1.2f;
  out->n_expected_tokens = 2;
  out->n_heard_tokens = (heard_span != NULL && heard_span[0] != '\0') ? 1 : 0;
  out->n_frames = (int32_t)((t1_ms - t0_ms) / 40);
  return 0;
}

int transcribe_gigaam_redecode_span(void *session, int64_t t0_ms, int64_t t1_ms,
                                    const char *left_context,
                                    const char *expected_span,
                                    const char *right_context,
                                    int32_t beam_size, char *out_text,
                                    size_t out_cap, int32_t *out_n_frames) {
  (void)beam_size;
  if (out_text == NULL || out_cap == 0) return 1;
  out_text[0] = '\0';
  if (out_n_frames != NULL) *out_n_frames = 0;
  if (session == NULL || expected_span == NULL || expected_span[0] == '\0' ||
      t1_ms <= t0_ms) {
    return 1;
  }
  const bool positive = strncmp(expected_span, "ok:", 3) == 0;
  const char *mid = positive ? (expected_span + 3) : "wrong";
  int written = snprintf(out_text, out_cap, "%s%s%s%s%s",
                         (left_context != NULL && left_context[0] != '\0')
                             ? left_context
                             : "",
                         (left_context != NULL && left_context[0] != '\0')
                             ? " "
                             : "",
                         mid,
                         (right_context != NULL && right_context[0] != '\0')
                             ? " "
                             : "",
                         (right_context != NULL && right_context[0] != '\0')
                             ? right_context
                             : "");
  if (out_n_frames != NULL) *out_n_frames = (int32_t)((t1_ms - t0_ms) / 40);
  if (written < 0 || (size_t)written >= out_cap) return 18;
  return 0;
}
#endif
