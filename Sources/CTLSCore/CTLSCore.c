#include "CTLSCore.h"

#include <openssl/bio.h>
#include <openssl/crypto.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CTLS_ALPN "shabby-touchpad/1"
#define CTLS_MAX_IDENTITY 64
#define CTLS_KEY_LENGTH 32
#define CTLS_PUBLIC_KEY_ID_LENGTH 32

typedef struct {
  unsigned char identity[CTLS_MAX_IDENTITY];
  size_t identity_len;
  unsigned char psk[CTLS_KEY_LENGTH];
} ctls_psk_credential;

struct ctls_conn {
  SSL_CTX *ctx;
  SSL *ssl;
  BIO *rbio;
  BIO *wbio;
  int is_server;
  int handshake_done;
  int failed;
  ctls_psk_credential *credentials;
  size_t credential_count;
  size_t selected_credential;
  int error_kind;
  int error_reason;
  char error_detail[256];
};

static const unsigned char ctls_alpn_wire[] = {
    sizeof(CTLS_ALPN) - 1,
    's', 'h', 'a', 'b', 'b', 'y', '-', 't', 'o', 'u', 'c', 'h', 'p', 'a', 'd', '/', '1'};

static void clear_errors(ctls_conn *conn) {
  conn->error_kind = CTLS_ERROR_NONE;
  conn->error_reason = 0;
  conn->error_detail[0] = '\0';
}

static void record_failure(ctls_conn *conn, int kind, int reason, const char *detail) {
  conn->failed = 1;
  conn->error_kind = kind;
  conn->error_reason = reason;
  if (detail != NULL) {
    snprintf(conn->error_detail, sizeof(conn->error_detail), "%s", detail);
  } else {
    conn->error_detail[0] = '\0';
  }
}

static void record_library_failure(ctls_conn *conn, int stage) {
  int kind = CTLS_ERROR_INTERNAL;
  int reason = 0;
  char detail[sizeof(conn->error_detail)] = "";
  unsigned long error = ERR_get_error();
  if (error == 0) {
    record_failure(conn, kind, 0, "TLS operation failed");
    return;
  }
  while (error != 0) {
    int current_reason = ERR_GET_REASON(error);
    const char *current_detail = ERR_reason_error_string(error);
    if (current_detail != NULL) {
      size_t used = strlen(detail);
      if (used != 0 && used + 3 < sizeof(detail)) {
        memcpy(detail + used, " | ", 3);
        used += 3;
        detail[used] = '\0';
      }
      if (used < sizeof(detail) - 1) {
        snprintf(detail + used, sizeof(detail) - used, "%s", current_detail);
      }
    }
    int current_kind = CTLS_ERROR_INTERNAL;
    if (stage == 1) {
      switch (current_reason) {
        case SSL_R_NO_APPLICATION_PROTOCOL:
        case SSL_R_TLSV1_ALERT_NO_APPLICATION_PROTOCOL:
        case SSL_R_UNSUPPORTED_PROTOCOL:
        case SSL_R_TLSV1_ALERT_PROTOCOL_VERSION:
        case SSL_R_WRONG_VERSION_NUMBER:
        case SSL_R_UNKNOWN_PROTOCOL:
        case SSL_R_BAD_RECORD_TYPE:
        case SSL_R_UNEXPECTED_RECORD:
        case SSL_R_UNEXPECTED_MESSAGE:
        case SSL_R_HTTP_REQUEST:
        case SSL_R_PACKET_LENGTH_TOO_LONG:
        case SSL_R_BAD_LENGTH:
        case SSL_R_BAD_HANDSHAKE_LENGTH:
          current_kind = CTLS_ERROR_PROTOCOL;
          break;
        case SSL_R_TLSV1_ALERT_DECRYPT_ERROR:
        case SSL_R_TLSV1_ALERT_UNKNOWN_PSK_IDENTITY:
        case SSL_R_DECRYPTION_FAILED_OR_BAD_RECORD_MAC:
        case SSL_R_BAD_PSK:
        case SSL_R_PSK_IDENTITY_NOT_FOUND:
          current_kind = CTLS_ERROR_AUTHENTICATION;
          break;
        default:
          current_kind = CTLS_ERROR_AUTHENTICATION;
          break;
      }
    } else {
      switch (current_reason) {
        case SSL_R_DECRYPTION_FAILED_OR_BAD_RECORD_MAC:
        case SSL_R_TLSV1_ALERT_DECRYPT_ERROR:
        case SSL_R_RECORD_LAYER_FAILURE:
          current_kind = CTLS_ERROR_INTEGRITY;
          break;
        default:
          current_kind = CTLS_ERROR_PROTOCOL;
          break;
      }
    }
    if (stage == 1 && current_kind == CTLS_ERROR_AUTHENTICATION) {
      kind = CTLS_ERROR_AUTHENTICATION;
    } else if (kind == CTLS_ERROR_INTERNAL || current_kind == CTLS_ERROR_INTEGRITY) {
      kind = current_kind;
    }
    reason = current_reason;
    error = ERR_get_error();
  }
  record_failure(conn, kind, reason, detail[0] != '\0' ? detail : "TLS operation failed");
}

static SSL_SESSION *new_psk_session(SSL *ssl, const unsigned char *key, size_t key_len) {
  SSL_SESSION *session = SSL_SESSION_new();
  if (session == NULL) {
    return NULL;
  }
  static const unsigned char cipher_id[2] = {0x13, 0x02};
  const SSL_CIPHER *cipher = SSL_CIPHER_find(ssl, cipher_id);
  if (cipher == NULL ||
      SSL_SESSION_set1_master_key(session, key, key_len) <= 0 ||
      SSL_SESSION_set_cipher(session, cipher) <= 0 ||
      SSL_SESSION_set_protocol_version(session, TLS1_3_VERSION) <= 0) {
    SSL_SESSION_free(session);
    return NULL;
  }
  static const unsigned char context[] = "shabby-touchpad-psk";
  if (SSL_SESSION_set1_id_context(session, context, sizeof(context) - 1) <= 0) {
    SSL_SESSION_free(session);
    return NULL;
  }
  return session;
}

static int psk_use_session(SSL *ssl,
                           const EVP_MD *md,
                           const unsigned char **id,
                           size_t *id_len,
                           SSL_SESSION **session) {
  ctls_conn *conn = (ctls_conn *)SSL_get_app_data(ssl);
  if (conn == NULL || conn->is_server || conn->credential_count == 0) {
    return 0;
  }
  if (md != NULL && EVP_MD_get_type(md) != NID_sha384) {
    return 0;
  }
  ctls_psk_credential *credential = &conn->credentials[0];
  SSL_SESSION *psk_session = new_psk_session(ssl, credential->psk, CTLS_KEY_LENGTH);
  if (psk_session == NULL) {
    return 0;
  }
  conn->selected_credential = 0;
  *id = credential->identity;
  *id_len = credential->identity_len;
  *session = psk_session;
  return 1;
}

static int psk_find_session(SSL *ssl,
                            const unsigned char *identity,
                            size_t identity_len,
                            SSL_SESSION **session) {
  ctls_conn *conn = (ctls_conn *)SSL_get_app_data(ssl);
  if (conn == NULL || !conn->is_server || identity == NULL || identity_len == 0) {
    *session = NULL;
    return 0;
  }
  ctls_psk_credential *matched = NULL;
  for (size_t index = 0; index < conn->credential_count; index++) {
    ctls_psk_credential *candidate = &conn->credentials[index];
    if (identity_len == candidate->identity_len &&
        CRYPTO_memcmp(identity, candidate->identity, identity_len) == 0) {
      matched = candidate;
      conn->selected_credential = index;
      break;
    }
  }
  if (matched == NULL) {
    *session = NULL;
    return 0;
  }
  SSL_SESSION *psk_session = new_psk_session(ssl, matched->psk, CTLS_KEY_LENGTH);
  if (psk_session == NULL) {
    return 0;
  }
  *session = psk_session;
  return 1;
}

static int alpn_select(SSL *ssl,
                       const unsigned char **out,
                       unsigned char *out_len,
                       const unsigned char *in,
                       unsigned int in_len,
                       void *arg) {
  (void)ssl;
  (void)arg;
  unsigned char *selected = NULL;
  unsigned char selected_len = 0;
  if (SSL_select_next_proto(&selected, &selected_len,
                            ctls_alpn_wire, sizeof(ctls_alpn_wire),
                            in, in_len) != OPENSSL_NPN_NEGOTIATED) {
    return SSL_TLSEXT_ERR_ALERT_FATAL;
  }
  *out = selected;
  *out_len = (unsigned char)selected_len;
  return SSL_TLSEXT_ERR_OK;
}

static int verify_negotiation(ctls_conn *conn) {
  if (SSL_version(conn->ssl) != TLS1_3_VERSION) {
    record_failure(conn, CTLS_ERROR_PROTOCOL, 0, "TLS 1.3 was not negotiated");
    return 0;
  }
  X509 *peer = SSL_get1_peer_certificate(conn->ssl);
  if (peer != NULL) {
    X509_free(peer);
    record_failure(conn, CTLS_ERROR_PROTOCOL, 0, "certificate authentication is not allowed");
    return 0;
  }
  const unsigned char *selected = NULL;
  unsigned int selected_len = 0;
  SSL_get0_alpn_selected(conn->ssl, &selected, &selected_len);
  if (selected_len != sizeof(CTLS_ALPN) - 1 ||
      CRYPTO_memcmp(selected, CTLS_ALPN, sizeof(CTLS_ALPN) - 1) != 0) {
    record_failure(conn, CTLS_ERROR_PROTOCOL, 0, "protocol ALPN did not match");
    return 0;
  }
  if (SSL_get_negotiated_group(conn->ssl) == 0) {
    record_failure(conn, CTLS_ERROR_PROTOCOL, 0, "ephemeral key agreement was not negotiated");
    return 0;
  }
  return 1;
}

static ctls_conn *allocate_conn(int is_server, size_t credential_count) {
  if (credential_count == 0 || credential_count > INT_MAX ||
      credential_count > SIZE_MAX / sizeof(ctls_psk_credential)) {
    return NULL;
  }
  ctls_conn *conn = (ctls_conn *)calloc(1, sizeof(ctls_conn));
  if (conn == NULL) {
    return NULL;
  }
  conn->credentials = (ctls_psk_credential *)calloc(credential_count, sizeof(ctls_psk_credential));
  if (conn->credentials == NULL) {
    free(conn);
    return NULL;
  }
  conn->is_server = is_server ? 1 : 0;
  conn->credential_count = credential_count;
  conn->selected_credential = SIZE_MAX;
  clear_errors(conn);
  return conn;
}

static ctls_conn *configure_conn(ctls_conn *conn) {
  const SSL_METHOD *method = conn->is_server ? TLS_server_method() : TLS_client_method();
  conn->ctx = SSL_CTX_new(method);
  if (conn->ctx == NULL ||
      SSL_CTX_set_min_proto_version(conn->ctx, TLS1_3_VERSION) != 1 ||
      SSL_CTX_set_max_proto_version(conn->ctx, TLS1_3_VERSION) != 1 ||
      SSL_CTX_set_ciphersuites(conn->ctx, "TLS_AES_256_GCM_SHA384") != 1 ||
      SSL_CTX_set1_groups_list(conn->ctx, "X25519:P-256:P-384") != 1) {
    ctls_conn_free(conn);
    return NULL;
  }
  SSL_CTX_set_options(conn->ctx, SSL_OP_NO_TICKET | SSL_OP_NO_RENEGOTIATION | SSL_OP_NO_COMPRESSION);
  SSL_CTX_set_session_cache_mode(conn->ctx, SSL_SESS_CACHE_OFF);
  SSL_CTX_set_num_tickets(conn->ctx, 0);
  SSL_CTX_set_max_early_data(conn->ctx, 0);
  SSL_CTX_set_verify(conn->ctx, SSL_VERIFY_NONE, NULL);
  SSL_CTX_set_read_ahead(conn->ctx, 0);

  if (conn->is_server) {
    SSL_CTX_set_psk_find_session_callback(conn->ctx, psk_find_session);
    SSL_CTX_set_alpn_select_cb(conn->ctx, alpn_select, NULL);
  } else {
    SSL_CTX_set_psk_use_session_callback(conn->ctx, psk_use_session);
    if (SSL_CTX_set_alpn_protos(conn->ctx, ctls_alpn_wire, sizeof(ctls_alpn_wire)) != 0) {
      ctls_conn_free(conn);
      return NULL;
    }
  }

  conn->ssl = SSL_new(conn->ctx);
  if (conn->ssl == NULL) {
    ctls_conn_free(conn);
    return NULL;
  }
  SSL_set_app_data(conn->ssl, conn);
  conn->rbio = BIO_new(BIO_s_mem());
  conn->wbio = BIO_new(BIO_s_mem());
  if (conn->rbio == NULL || conn->wbio == NULL) {
    BIO_free(conn->rbio);
    BIO_free(conn->wbio);
    conn->rbio = NULL;
    conn->wbio = NULL;
    ctls_conn_free(conn);
    return NULL;
  }
  BIO_set_mem_eof_return(conn->rbio, -1);
  SSL_set_bio(conn->ssl, conn->rbio, conn->wbio);
  if (conn->is_server) {
    SSL_set_accept_state(conn->ssl);
  } else {
    SSL_set_connect_state(conn->ssl);
  }
  ERR_clear_error();
  return conn;
}

ctls_conn *ctls_conn_new(int is_server,
                         const uint8_t *identity,
                         size_t identity_len,
                         const uint8_t *psk,
                         size_t psk_len) {
  if (identity == NULL || psk == NULL || identity_len == 0 ||
      identity_len > CTLS_MAX_IDENTITY || psk_len != CTLS_KEY_LENGTH) {
    return NULL;
  }
  ctls_conn *conn = allocate_conn(is_server, 1);
  if (conn == NULL) {
    return NULL;
  }
  ctls_psk_credential *credential = &conn->credentials[0];
  memcpy(credential->identity, identity, identity_len);
  credential->identity_len = identity_len;
  memcpy(credential->psk, psk, psk_len);
  return configure_conn(conn);
}

ctls_conn *ctls_conn_new_multi(int is_server,
                               const uint8_t *identities,
                               const uint8_t *psks,
                               size_t credential_count) {
  if (identities == NULL || psks == NULL) {
    return NULL;
  }
  ctls_conn *conn = allocate_conn(is_server, credential_count);
  if (conn == NULL) {
    return NULL;
  }
  for (size_t index = 0; index < credential_count; index++) {
    ctls_psk_credential *credential = &conn->credentials[index];
    memcpy(credential->identity,
           identities + index * CTLS_PUBLIC_KEY_ID_LENGTH,
           CTLS_PUBLIC_KEY_ID_LENGTH);
    credential->identity_len = CTLS_PUBLIC_KEY_ID_LENGTH;
    memcpy(credential->psk, psks + index * CTLS_KEY_LENGTH, CTLS_KEY_LENGTH);
  }
  return configure_conn(conn);
}

void ctls_conn_free(ctls_conn *conn) {
  if (conn == NULL) {
    return;
  }
  if (conn->ssl != NULL) {
    SSL_free(conn->ssl);
  } else if (conn->ctx != NULL) {
    SSL_CTX_free(conn->ctx);
  }
  if (conn->credentials != NULL) {
    OPENSSL_cleanse(conn->credentials, conn->credential_count * sizeof(ctls_psk_credential));
    free(conn->credentials);
  }
  OPENSSL_cleanse(conn, sizeof(*conn));
  free(conn);
}

ctls_result ctls_feed(ctls_conn *conn, const uint8_t *bytes, size_t length) {
  if (conn == NULL || conn->failed) {
    return CTLS_FAILED;
  }
  if (length == 0) {
    return CTLS_OK;
  }
  if (bytes == NULL || length > INT32_MAX) {
    record_failure(conn, CTLS_ERROR_INTERNAL, 0, "invalid input buffer");
    return CTLS_FAILED;
  }
  int written = BIO_write(conn->rbio, bytes, (int)length);
  if (written != (int)length) {
    record_failure(conn, CTLS_ERROR_INTERNAL, 0, "TLS input buffer rejected data");
    return CTLS_FAILED;
  }
  return CTLS_OK;
}

ctls_result ctls_handshake(ctls_conn *conn) {
  if (conn == NULL || conn->failed) {
    return CTLS_FAILED;
  }
  if (conn->handshake_done) {
    return CTLS_OK;
  }
  ERR_clear_error();
  int result = SSL_do_handshake(conn->ssl);
  if (result == 1) {
    if (!verify_negotiation(conn)) {
      return CTLS_FAILED;
    }
    conn->handshake_done = 1;
    ERR_clear_error();
    return CTLS_OK;
  }
  int ssl_error = SSL_get_error(conn->ssl, result);
  if (ssl_error == SSL_ERROR_WANT_READ) {
    return CTLS_WANT_READ;
  }
  if (ssl_error == SSL_ERROR_WANT_WRITE) {
    return CTLS_WANT_WRITE;
  }
  if (ssl_error == SSL_ERROR_ZERO_RETURN) {
    record_failure(conn, CTLS_ERROR_AUTHENTICATION, 0, "peer closed during handshake");
    return CTLS_FAILED;
  }
  record_library_failure(conn, 1);
  return CTLS_FAILED;
}

ctls_result ctls_write(ctls_conn *conn, const uint8_t *plaintext, size_t length) {
  if (conn == NULL || conn->failed || !conn->handshake_done || (plaintext == NULL && length > 0)) {
    return CTLS_FAILED;
  }
  if (length == 0) {
    return CTLS_OK;
  }
  ERR_clear_error();
  size_t written = 0;
  int result = SSL_write_ex(conn->ssl, plaintext, length, &written);
  if (result == 1 && written == length) {
    return CTLS_OK;
  }
  if (result != 1) {
    int ssl_error = SSL_get_error(conn->ssl, result);
    if (ssl_error == SSL_ERROR_WANT_WRITE || ssl_error == SSL_ERROR_WANT_READ) {
      return ssl_error == SSL_ERROR_WANT_WRITE ? CTLS_WANT_WRITE : CTLS_WANT_READ;
    }
  }
  record_library_failure(conn, 2);
  return CTLS_FAILED;
}

ctls_result ctls_read(ctls_conn *conn, uint8_t *plaintext, size_t capacity, size_t *read_length) {
  if (read_length == NULL) {
    return CTLS_FAILED;
  }
  *read_length = 0;
  if (conn == NULL || conn->failed || !conn->handshake_done || plaintext == NULL || capacity == 0) {
    return CTLS_FAILED;
  }
  ERR_clear_error();
  size_t length = 0;
  int result = SSL_read_ex(conn->ssl, plaintext, capacity, &length);
  if (result == 1) {
    *read_length = length;
    return CTLS_OK;
  }
  int ssl_error = SSL_get_error(conn->ssl, result);
  if (ssl_error == SSL_ERROR_WANT_READ || ssl_error == SSL_ERROR_WANT_WRITE) {
    return ssl_error == SSL_ERROR_WANT_READ ? CTLS_WANT_READ : CTLS_WANT_WRITE;
  }
  if (ssl_error == SSL_ERROR_ZERO_RETURN) {
    return CTLS_CLOSED;
  }
  record_library_failure(conn, 2);
  return CTLS_FAILED;
}

size_t ctls_pending(const ctls_conn *conn) {
  if (conn == NULL || conn->wbio == NULL) {
    return 0;
  }
  size_t pending = BIO_ctrl_pending(conn->wbio);
  return pending > 0 ? pending : 0;
}

ctls_result ctls_drain(ctls_conn *conn, uint8_t *out, size_t capacity, size_t *out_length) {
  if (out_length == NULL || conn == NULL || out == NULL || capacity == 0) {
    return CTLS_FAILED;
  }
  *out_length = 0;
  if (conn->wbio == NULL) {
    return CTLS_FAILED;
  }
  ERR_clear_error();
  int count = BIO_read(conn->wbio, out, (int)capacity);
  if (count > 0) {
    *out_length = (size_t)count;
    return CTLS_OK;
  }
  if (BIO_should_retry(conn->wbio)) {
    return CTLS_WANT_READ;
  }
  if (conn->failed) {
    return CTLS_FAILED;
  }
  return CTLS_OK;
}

int ctls_handshake_complete(const ctls_conn *conn) {
  return conn != NULL && conn->handshake_done;
}

int ctls_error_kind_code(const ctls_conn *conn) {
  return conn != NULL ? conn->error_kind : CTLS_ERROR_INTERNAL;
}

int ctls_error_reason(const ctls_conn *conn) {
  return conn != NULL ? conn->error_reason : 0;
}

const char *ctls_error_detail(const ctls_conn *conn) {
  return conn != NULL ? conn->error_detail : "TLS connection unavailable";
}

const char *ctls_cipher_name(const ctls_conn *conn) {
  if (conn == NULL || conn->ssl == NULL) {
    return "";
  }
  const SSL_CIPHER *cipher = SSL_get_current_cipher(conn->ssl);
  return cipher != NULL ? SSL_CIPHER_get_name(cipher) : "";
}

int ctls_selected_credential_index(const ctls_conn *conn) {
  if (conn == NULL || !conn->handshake_done ||
      conn->selected_credential >= conn->credential_count) {
    return -1;
  }
  return (int)conn->selected_credential;
}
