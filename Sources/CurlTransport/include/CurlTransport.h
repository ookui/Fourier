#pragma once
#include <stddef.h>
typedef struct FourierCurl FourierCurl;
FourierCurl *fourier_curl_open(const char *library, char *error,
                               size_t error_capacity);
void fourier_curl_close(FourierCurl *client);
int fourier_curl_send(FourierCurl *client, const char *url, const char *method,
                      const char *headers, const char *body, size_t body_size,
                      long timeout_ms, unsigned char **bytes, size_t *size,
                      long *status, char *error, size_t error_capacity);
