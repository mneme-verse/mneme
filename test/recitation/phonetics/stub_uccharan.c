#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct UccharanPhonemizer {
  int dummy;
} UccharanPhonemizer;

static char *dup_str(const char *s) {
  size_t len = strlen(s);
  char *out = (char *)malloc(len + 1);
  if (!out) return NULL;
  memcpy(out, s, len + 1);
  return out;
}

const char *uccharan_version(void) {
  return "1.2.2-stub";
}

const char *uccharan_last_error(void) {
  return "stub error";
}

UccharanPhonemizer *uccharan_new(void) {
  UccharanPhonemizer *p = (UccharanPhonemizer *)malloc(sizeof(*p));
  if (p) p->dummy = 1;
  return p;
}

void uccharan_free(UccharanPhonemizer *p) {
  free(p);
}

int32_t uccharan_load_pack(UccharanPhonemizer *p, const uint8_t *data, uintptr_t len) {
  if (!p || !data || len == 0) return -1;
  return data[0] == 0x55 ? 0 : -2;
}

char *uccharan_phonemize(
    const UccharanPhonemizer *p,
    const char *text,
    const char *lang,
    const char *profile,
    uint32_t flags) {
  (void)profile;
  (void)flags;
  if (!p || !text || !lang) return NULL;
  if (strcmp(text, "fail") == 0) return NULL;
  if (strcmp(text, "blank") == 0) return dup_str("   ");
  if (strcmp(lang, "fr") == 0 && strcmp(text, "monsieur") == 0) {
    return dup_str("məsjˈø");
  }
  if (strcmp(lang, "fr") == 0 && strcmp(text, "l'abbé") == 0) {
    return dup_str("labˈe");
  }
  if (strcmp(lang, "fr") == 0 && strcmp(text, "comme il faut") == 0) {
    return dup_str("kɔm il fˈo");
  }
  if (strcmp(lang, "ru") == 0 && strcmp(text, "месье") == 0) {
    return dup_str("mʲˈesʲjə");
  }
  if (strcmp(lang, "ru") == 0 && strcmp(text, "мсье") == 0) {
    return dup_str("msʲjˈe");
  }
  if (strcmp(lang, "ru") == 0 && strcmp(text, "лабе") == 0) {
    return dup_str("ɫˈabʲɪ");
  }
  if (strcmp(lang, "ru") == 0 && strcmp(text, "лаббе") == 0) {
    return dup_str("ɫˈabʲɪ");
  }
  if (strcmp(lang, "ru") == 0 && strcmp(text, "комильфо") == 0) {
    return dup_str("kɐmʲˈilʲfə");
  }
  return dup_str("");
}

void uccharan_string_free(char *s) {
  free(s);
}
