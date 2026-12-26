#ifndef CTLS_CORE_H
#define CTLS_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ctls_conn ctls_conn;

typedef enum {
  CTLS_OK = 0,
  CTLS_WANT_READ = 1,
  CTLS_WANT_WRITE = 2,
  CTLS_CLOSED = 3,
  CTLS_FAILED = -1
} ctls_result;

typedef enum {
  CTLS_ERROR_NONE = 0,
  CTLS_ERROR_AUTHENTICATION = 1,
  CTLS_ERROR_INTEGRITY = 2,
  CTLS_ERROR_PROTOCOL = 3,
  CTLS_ERROR_INTERNAL = 4
} ctls_error_kind;

ctls_conn *ctls_conn_new(int is_server,
                         const uint8_t *identity,
                         size_t identity_len,
                         const uint8_t *psk,
                         size_t psk_len);
ctls_conn *ctls_conn_new_multi(int is_server,
                               const uint8_t *identities,
                               const uint8_t *psks,
                               size_t credential_count);
void ctls_conn_free(ctls_conn *conn);

ctls_result ctls_feed(ctls_conn *conn, const uint8_t *bytes, size_t length);
ctls_result ctls_handshake(ctls_conn *conn);
ctls_result ctls_write(ctls_conn *conn, const uint8_t *plaintext, size_t length);
ctls_result ctls_read(ctls_conn *conn, uint8_t *plaintext, size_t capacity, size_t *read_length);
size_t ctls_pending(const ctls_conn *conn);
ctls_result ctls_drain(ctls_conn *conn, uint8_t *out, size_t capacity, size_t *out_length);

int ctls_handshake_complete(const ctls_conn *conn);
int ctls_error_kind_code(const ctls_conn *conn);
int ctls_error_reason(const ctls_conn *conn);
const char *ctls_error_detail(const ctls_conn *conn);
const char *ctls_cipher_name(const ctls_conn *conn);
int ctls_selected_credential_index(const ctls_conn *conn);

#ifdef __cplusplus
}
#endif

#endif
