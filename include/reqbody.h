#ifndef REQBODY_H
#define REQBODY_H

#include <stddef.h>

/**
 * @file reqbody.h
 * @brief Reading a request body into one buffer (issue #412).
 *
 * The caller sets the largest body it accepts: REQBODY_CONTROL_MAX for a
 * JSON control body, REQBODY_DATA_MAX for JCL and file contents.
 *
 * A body past that limit is read and thrown away before the 413 as well, as
 * long as it is no longer than REQBODY_DRAIN_MAX: without that the reset
 * takes the 413 with it.
 *
 * A chunked body's buffer grows in steps of at least 16 KB. A step the storage
 * refuses is replaced by a smaller one for the rest of that body. A chunk of
 * more than 64 KB is asked for with the large step, else with 16 KB to spare,
 * else at its exact size.
 *
 * A body with a Content-Length is allocated once, at its exact size. It used
 * to start at 4 KB and double: a 72 KB body asked for one contiguous 128 KB
 * block while the 64 KB one was still held, so a region with no 128 KB hole
 * failed a body it had room for -- 69 KB went through and 72 KB did not.
 *
 * A failure that is the server's, not the request's, is drained: the rest of
 * the body is read and thrown away before the caller answers. Closing a socket
 * with unread data makes TCP send a reset, and the reset takes the answer with
 * it, so the client saw "connection closed without response" where a 500 had
 * been sent.
 *
 * ====================================================================
 * The reader lives here, apart from common.c, so the host test can drive
 * the real one. Its services -- the socket read, the allocator, the
 * console report and the chunk-size translation -- are injected through
 * BODY_OPS, so this TU is portable C with no httpd session headers.
 * common.c supplies the real ops; the test supplies scripted ones (see
 * test/host/tstbody.c).
 * ====================================================================
 */

/** @brief The body was read; *content holds it, NUL-terminated. */
#define REQBODY_OK          0

/**
 * @brief The request's fault: no Content-Length and not chunked, a malformed
 *        length, or a client that stopped sending. Answer 400.
 */
#define REQBODY_BAD         (-1)

/**
 * @brief No storage for the body. The body has been drained (as far as the
 *        client sent it), so an answer reaches the client. Answer 500.
 */
#define REQBODY_NOMEM       (-2)

/**
 * @brief The body is longer than the caller accepts: the declared length, or
 *        the chunks read so far, pass max_len. Up to REQBODY_DRAIN_MAX bytes
 *        of the body have been drained. Answer 413.
 */
#define REQBODY_TOO_LARGE   (-3)

/**
 * @brief 16 MB, all of 24-bit storage: no body of this size can be held.
 */
#define REQBODY_MAX         0x01000000UL

/**
 * @brief The limit for JCL and file contents. Anything up to it is attempted
 *        and fails, if it fails, as REQBODY_NOMEM -- the storage decides, not
 *        a guess at a limit.
 */
#define REQBODY_DATA_MAX    (REQBODY_MAX - 1)

/** @brief The limit for a JSON control body: 64 KB. */
#define REQBODY_CONTROL_MAX 0x00010000UL

/** @brief The longest refused body that is still read to its end: 1 MB. */
#define REQBODY_DRAIN_MAX   0x00100000UL

/**
 * @brief The services the reader needs.
 *
 * Every member is required. The instance is read-only -- keep it
 * `static const` in the caller, since MVSMF is link-edited RENT and a
 * writable static would S0C4.
 */
typedef struct body_ops {
	/**
	 * Read up to @p len bytes into @p buf, waiting for a slow client.
	 * Returns the number read (fewer only when the client closed), or
	 * <= 0 when nothing more will come.
	 */
	int   (*recv)(void *ctx, char *buf, int len);

	/** malloc(): the body buffer the caller later free()s. */
	void *(*alloc)(void *ctx, size_t size);

	/** realloc(), for a chunked body; on failure ptr stays valid. */
	void *(*resize)(void *ctx, void *ptr, size_t size);

	/** free(). */
	void  (*release)(void *ctx, void *ptr);

	/** Report a failed allocation to the operator, once per request. */
	void  (*nomem)(void *ctx);

	/** Translate a chunk-size line, as received, to the native code page. */
	void  (*atoe)(void *ctx, char *buf, int len);
} BODY_OPS;

/**
 * @brief Read the whole request body.
 *
 * @param ctx            Opaque context handed to every op.
 * @param ops            Service table; must be fully populated.
 * @param content_length The Content-Length header value, or NULL.
 * @param chunked        Non-zero for Transfer-Encoding: chunked, which wins
 *                       over a Content-Length.
 * @param max_len        The longest body accepted; capped at
 *                       REQBODY_DATA_MAX.
 * @param content        Out: the body, NUL-terminated; NULL on failure.
 * @param content_size   Out: its length, without the NUL.
 * @return REQBODY_OK, or one of the negative REQBODY_* codes.
 */
int read_body(void *ctx, const BODY_OPS *ops, const char *content_length,
	int chunked, size_t max_len, char **content, size_t *content_size)
	asm("RBD0001");

/**
 * @brief Check a body HTTPD has already read against the Content-Length.
 *
 * For a POST with a Content-Type HTTPD reads a small body itself, with one
 * recv(), and hands over what had arrived by then (POST_STRING,
 * mvslovers/httpd#634). A body that came in pieces is cut there, and what is
 * left can still look like a valid request -- one without its "mode", for
 * instance (#738). The request is not completed here: a short body is to be
 * refused. What is still to come is read and thrown away first, as far as the
 * client sends it and up to REQBODY_DRAIN_MAX, so the answer is not reset
 * away.
 *
 * @param ctx            Opaque context handed to every op.
 * @param ops            Service table; only recv is used.
 * @param received       The length of the body in hand. A NUL byte ends the
 *                       string HTTPD hands over, so such a body counts as
 *                       short.
 * @param content_length The Content-Length header value, or NULL.
 * @return REQBODY_OK when nothing is missing or no length was declared;
 *         REQBODY_BAD when the body is shorter, or the header is not a number.
 */
int check_held_body(void *ctx, const BODY_OPS *ops, size_t received,
	const char *content_length) asm("RBD0002");

#endif /* REQBODY_H */
