// Optional runtime linkage to curl-impersonate. Keep a cookie jar and a
// connection pool on the session handle. The Swift actor serializes all
// accesses to that handle.
#include "CurlTransport.h"
#include <curl/curl.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct FourierCurl {
  void *library;
  CURL *handle;
  __typeof__(&curl_easy_init) init;
  __typeof__(&curl_easy_cleanup) cleanup;
  __typeof__(&curl_easy_reset) reset;
  CURLcode (*setopt)(CURL *, CURLoption, ...);
  CURLcode (*getinfo)(CURL *, CURLINFO, ...);
  __typeof__(&curl_easy_perform) perform;
  __typeof__(&curl_easy_strerror) strerror;
  __typeof__(&curl_slist_append) append;
  __typeof__(&curl_slist_free_all) free_list;
  CURLcode (*impersonate)(CURL *, const char *, int);
};

FourierCurl *fourier_curl_open(const char *library, char *error,
                               size_t capacity) {
  FourierCurl *c = calloc(1, sizeof(*c));
  if (!c)
    return NULL;
  c->library = dlopen(library, RTLD_LOCAL | RTLD_NOW);
  if (!c->library)
    goto failure;
#define LOAD(prop, name)                                                       \
  if (!(c->prop = dlsym(c->library, name)))                                    \
    goto failure;
  LOAD(init, "curl_easy_init")
  LOAD(cleanup, "curl_easy_cleanup")
  LOAD(reset, "curl_easy_reset")
  LOAD(setopt, "curl_easy_setopt")
  LOAD(getinfo, "curl_easy_getinfo")
  LOAD(perform, "curl_easy_perform")
  LOAD(strerror, "curl_easy_strerror")
  LOAD(append, "curl_slist_append")
  LOAD(free_list, "curl_slist_free_all")
  LOAD(impersonate, "curl_easy_impersonate")
#undef LOAD
  c->handle = c->init();
  if (c->handle)
    return c;
failure: {
  const char *msg = dlerror();
  snprintf(error, capacity, "%s",
           msg ? msg : "curl-impersonate initialization failed");
  fourier_curl_close(c);
  return NULL;
}
}

void fourier_curl_close(FourierCurl *c) {
  if (!c)
    return;
  if (c->handle)
    c->cleanup(c->handle);
  if (c->library)
    dlclose(c->library);
  free(c);
}

struct Buffer {
  unsigned char *data;
  size_t count;
};
static size_t receive(char *ptr, size_t size, size_t nmemb, void *opaque) {
  struct Buffer *b = opaque;
  if (nmemb && size > SIZE_MAX / nmemb)
    return 0;
  size_t count = size * nmemb;
  if (count > SIZE_MAX - b->count)
    return 0;
  void *p = realloc(b->data, b->count + count);
  if (!p)
    return 0;
  b->data = p;
  memcpy(b->data + b->count, ptr, count);
  b->count += count;
  return count;
}

int fourier_curl_send(FourierCurl *c, const char *url, const char *method,
                      const char *headers, const char *body, size_t body_size,
                      long timeout_ms, unsigned char **bytes, size_t *size,
                      long *status, char *error, size_t capacity) {
  struct Buffer b = {0};
  struct curl_slist *list = NULL;
  char *copy = strdup(headers), *cursor = copy, *line;
  CURLcode rc = CURLE_OUT_OF_MEMORY;
  if (!copy)
    goto end;
  while ((line = strsep(&cursor, "\n"))) {
    if (!*line)
      continue;
    struct curl_slist *updated = c->append(list, line);
    if (!updated)
      goto end;
    list = updated;
  }
  c->reset(c->handle);
  rc = c->impersonate(c->handle, "chrome152", 1);
  if (rc)
    goto end;
#define OPT(k, v)                                                              \
  if ((rc = c->setopt(c->handle, k, v)) != CURLE_OK)                           \
    goto end;
  OPT(CURLOPT_URL, url)
  OPT(CURLOPT_TIMEOUT_MS, timeout_ms)
  OPT(CURLOPT_NOSIGNAL, 1L)
  OPT(CURLOPT_COOKIEFILE, "")
  OPT(CURLOPT_CAINFO, "/etc/ssl/cert.pem")
  OPT(CURLOPT_FOLLOWLOCATION, 1L)
  OPT(CURLOPT_MAXREDIRS, 10L)
  OPT(CURLOPT_ACCEPT_ENCODING, "")
  OPT(CURLOPT_WRITEFUNCTION, receive)
  OPT(CURLOPT_WRITEDATA, &b)
  if (list) {
    OPT(CURLOPT_HTTPHEADER, list)
  }
  if (strcmp(method, "POST") == 0) {
    OPT(CURLOPT_POST, 1L)
    OPT(CURLOPT_POSTFIELDS, body ? body : "")
    OPT(CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)body_size)
  }
#undef OPT
  rc = c->perform(c->handle);
  if (rc == CURLE_OK)
    rc = c->getinfo(c->handle, CURLINFO_RESPONSE_CODE, status);
end:
  c->free_list(list);
  free(copy);
  if (rc) {
    snprintf(error, capacity, "%s", c->strerror(rc));
    free(b.data);
  } else {
    *bytes = b.data;
    *size = b.count;
  }
  return (int)rc;
}
