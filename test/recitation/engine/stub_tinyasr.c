#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  uint32_t threads;
} stub_models;

typedef struct {
  char last_ctx[512];
  char out[640];
} stub_session;

uint32_t tinyasr_version(void) { return 9; }

stub_models *tinyasr_load(const uint8_t *asr, size_t asr_len,
                          const uint8_t *vad, size_t vad_len,
                          char *err, size_t err_len) {
  if (asr == NULL || asr_len == 0 || vad == NULL || vad_len == 0) {
    if (err != NULL && err_len > 0) {
      snprintf(err, err_len, "empty model bytes");
    }
    return NULL;
  }
  stub_models *m = (stub_models *)calloc(1, sizeof(stub_models));
  return m;
}

void tinyasr_free(stub_models *m) { free(m); }

void tinyasr_set_threads(stub_models *m, uint32_t threads) {
  if (m != NULL) {
    m->threads = threads;
  }
}

stub_session *tinyasr_session_new(const stub_models *m, const char *langs,
                                  const char *start_lang,
                                  double (*clock)(void), uint32_t beam,
                                  int low_cpu) {
  (void)clock;
  (void)beam;
  (void)low_cpu;
  if (m == NULL) return NULL;
  stub_session *s = (stub_session *)calloc(1, sizeof(stub_session));
  if (s != NULL && (langs != NULL || start_lang != NULL)) {
    snprintf(s->last_ctx, sizeof(s->last_ctx), "lang:%s:%s",
             langs != NULL ? langs : "", start_lang != NULL ? start_lang : "");
  }
  return s;
}

void tinyasr_session_set_context(stub_session *s, const char *title,
                                 const char *description, const char *caption,
                                 float score) {
  if (s == NULL) return;
  snprintf(s->last_ctx, sizeof(s->last_ctx), "t=%s|d=%s|c=%s|s=%.1f",
           title != NULL ? title : "",
           description != NULL ? description : "",
           caption != NULL ? caption : "", (double)score);
}

const char *tinyasr_session_push(stub_session *s, const float *pcm, size_t n) {
  (void)pcm;
  if (s == NULL) return NULL;
  snprintf(s->out, sizeof(s->out),
           "[{\"type\":\"partial\",\"open\":[{\"text\":\"n=%zu;%s\","
           "\"start\":0.0,\"end\":0.1}],\"tail\":[]}]",
           n, s->last_ctx);
  return s->out;
}

const char *tinyasr_session_finish(stub_session *s) {
  if (s == NULL) return NULL;
  snprintf(s->out, sizeof(s->out),
           "[{\"type\":\"commit\",\"words\":[{\"text\":\"done;%s\","
           "\"start\":0.0,\"end\":0.2}]}]",
           s->last_ctx);
  return s->out;
}

void tinyasr_session_free(stub_session *s) { free(s); }
