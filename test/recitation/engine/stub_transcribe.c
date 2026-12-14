// Minimal stub of the transcribe.cpp C API for binding tests.
//
// Implements just enough of the streaming surface for the Dart FFI
// bindings to call through: canned version/status strings, a fake
// session handle, a revision counter, and a fixed transcript. It
// validates signatures and struct layout, not recognition behavior.
#include <stddef.h>
#include <stdint.h>
#include <string.h>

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

const char *transcribe_version(void) { return "test-stub"; }

const char *transcribe_status_string(int status) {
  return status == 0 ? "ok" : "error";
}

int transcribe_open(const char *path, const void *load_params,
                    const void *session_params, void **out_session) {
  (void)load_params;
  (void)session_params;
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

void transcribe_session_free(void *session) { (void)session; }

int transcribe_run(void *session, const float *pcm, int n_samples,
                   const void *params) {
  (void)params;
  if (session == NULL || pcm == NULL || n_samples <= 0) return 1;
  fed_samples += n_samples;
  return 0;
}

const char *transcribe_full_text(const void *session) {
  static const char offline_text[] = "stub offline transcript";
  static const char empty[] = "";
  if (session == NULL) return empty;
  return offline_text;
}

int transcribe_stream_begin(void *session, const void *run_params,
                            const void *stream_params) {
  (void)run_params;
  (void)stream_params;
  if (session == NULL) return 1;
  if (session == (void *)0x3) return 2;
  revision_counter++;
  return 0;
}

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
