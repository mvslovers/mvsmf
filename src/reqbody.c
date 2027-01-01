/*
 * reqbody.c - reading a request body into one buffer (issue #412).
 *
 * See include/reqbody.h for why a Content-Length body is allocated once and
 * why a failure the server caused drains the body before anyone answers.
 *
 * Portable C on purpose: no httpd headers, no MVS services, no statics. The
 * host test #includes it (test/host/tstbody.c) so the reader it drives is the
 * one that runs on MVS, not a copy of it.
 */

#include <stdlib.h>
#include <string.h>

#include "reqbody.h"

/* Chunk-size line: up to 9 hex digits and the CR. A longer line is refused,
   not read past -- that covers chunk extensions too, which no client of
   ours sends. */
#define CHUNK_LINE_MAX  10

/* Drain scratch: on the stack, so a drain needs no storage -- it runs
   precisely when there is none. */
#define DRAIN_BUF       256

/*
 * Parse a Content-Length: decimal digits, blanks allowed around them.
 * Accumulation stops at REQBODY_MAX, so no value can wrap. *out is set for
 * a well-formed number, saturated if it is REQBODY_MAX or more.
 */
#ifdef __MVS__
__asm__("\n&FUNC    SETC 'parse_length'");
#endif
static int
parse_length(const char *s, size_t max_len, size_t *out)
{
	unsigned long v = 0;
	int digits = 0;

	while (*s == ' ') {
		s++;
	}
	while (*s >= '0' && *s <= '9') {
		if (v < REQBODY_MAX) {
			v = v * 10 + (unsigned long)(*s - '0');
		}
		digits++;
		s++;
	}
	while (*s == ' ') {
		s++;
	}

	if (digits == 0 || *s != '\0') {
		return REQBODY_BAD;
	}
	*out = (size_t)v;
	return v > max_len ? REQBODY_TOO_LARGE : REQBODY_OK;
}

/* Read and discard n bytes. -1 when the client stops before. */
#ifdef __MVS__
__asm__("\n&FUNC    SETC 'drain'");
#endif
static int
drain(void *ctx, const BODY_OPS *ops, size_t n)
{
	char scratch[DRAIN_BUF];

	while (n > 0) {
		int want = n < sizeof(scratch) ? (int)n : (int)sizeof(scratch);
		int got = ops->recv(ctx, scratch, want);

		if (got <= 0) {
			return -1;
		}
		n -= (size_t)got;
	}

	return 0;
}

/* Read exactly n bytes into buf. -1 when the client stops before. */
#ifdef __MVS__
__asm__("\n&FUNC    SETC 'read_exact'");
#endif
static int
read_exact(void *ctx, const BODY_OPS *ops, char *buf, size_t n)
{
	size_t pos = 0;

	while (pos < n) {
		int got = ops->recv(ctx, buf + pos, (int)(n - pos));

		if (got <= 0) {
			return -1;
		}
		pos += (size_t)got;
	}

	return 0;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'read_length'");
#endif
static int
read_length(void *ctx, const BODY_OPS *ops, const char *content_length,
	size_t max_len, char **content, size_t *content_size)
{
	size_t len = 0;
	char *buf;
	int rc;

	rc = parse_length(content_length, max_len, &len);
	if (rc == REQBODY_TOO_LARGE && len <= REQBODY_DRAIN_MAX) {
		(void)drain(ctx, ops, len);
	}
	if (rc != REQBODY_OK) {
		return rc;
	}

	/* Once, at its size. Doubling held the old block while asking for one
	   twice its size, so a 72 KB body needed a 128 KB hole (#412). */
	buf = ops->alloc(ctx, len + 1);
	if (!buf) {
		ops->nomem(ctx);
		(void)drain(ctx, ops, len);
		return REQBODY_NOMEM;
	}

	if (read_exact(ctx, ops, buf, len) < 0) {
		ops->release(ctx, buf);
		return REQBODY_BAD;
	}

	buf[len] = '\0';
	*content = buf;
	*content_size = len;
	return REQBODY_OK;
}

struct growth {
	size_t cap;             /* size of *buf */
	unsigned step;          /* the storage's refusals so far */
};

/*
 * Make room for `need` bytes (data plus NUL) in *buf, with room to spare for
 * the chunks that follow: 16 KB, and just under 64 KB once the body is past
 * 64 KB -- not a doubling, which needs one hole twice the body's size. No
 * request goes past max_len + 1.
 *
 * A request the storage refuses is repeated with less to spare and finally
 * with none, so a body that fits exactly is still held. -1 when even that
 * fails; *buf is then unchanged. For a chunk of more than 64 KB (`large`)
 * three sizes are asked for: the large step, 16 KB and none. 4096 and 256
 * are left out.
 *
 * g->step is the first entry of spare[] the storage has not refused yet, kept
 * by the caller for the whole body. A refused step is never asked for again:
 * each refusal is not only wasted, on MVS malloc() writes it to the console
 * with a traceback. So one body sees at most one refusal per entry.
 */
#ifdef __MVS__
__asm__("\n&FUNC    SETC 'grow'");
#endif
static int
grow(void *ctx, const BODY_OPS *ops, char **buf, struct growth *g,
	size_t need, size_t max_len, int large)
{
	static const size_t spare[] = { 65535, 16384, 4096, 256, 0 };
	const unsigned exact = sizeof(spare) / sizeof(spare[0]) - 1;
	size_t last = 0;
	unsigned i = need > 65536 ? 0 : 1;

	if (i < g->step) {
		i = g->step;
	}
	for (; i < sizeof(spare) / sizeof(spare[0]); i++) {
		size_t want = need + spare[i];
		char *grown;

		if (large && i > 1 && i < exact) {
			continue;       /* not asked for, so not refused either */
		}
		if (want > max_len + 1) {
			want = max_len + 1;
		}
		if (want == last) {
			continue;       /* the limit made two steps one */
		}
		last = want;

		grown = *buf ? ops->resize(ctx, *buf, want) : ops->alloc(ctx, want);
		if (grown) {
			*buf = grown;
			g->cap = want;
			return 0;
		}
		g->step = i + 1;
	}

	return -1;
}

/*
 * Chunked: the size is not known up front, so the buffer grows as the chunks
 * arrive. Once the body is refused -- no storage, or past max_len -- the rest
 * of the chunks are still parsed and thrown away, so the answer is not reset
 * away: all of them for a storage failure, up to REQBODY_DRAIN_MAX bytes of
 * data for a body that is too long.
 */
#ifdef __MVS__
__asm__("\n&FUNC    SETC 'read_chunked'");
#endif
static int
read_chunked(void *ctx, const BODY_OPS *ops, size_t max_len, char **content,
	size_t *content_size)
{
	char *buf = NULL;
	size_t size = 0;        /* data bytes read, kept or thrown away */
	struct growth g = { 0, 0 };
	int refused = 0;        /* REQBODY_NOMEM or REQBODY_TOO_LARGE */

	for (;;) {
		char line[CHUNK_LINE_MAX];
		char crlf[2];
		char *end = NULL;
		unsigned long chunk;
		int i = 0;

		/* Chunk-size line, up to its CR; then the LF. */
		for (;;) {
			if (i >= CHUNK_LINE_MAX - 1 ||
					ops->recv(ctx, line + i, 1) != 1) {
				goto fail;
			}
			if (line[i] == '\r') {
				break;
			}
			i++;
		}
		line[i] = '\0';
		(void)ops->recv(ctx, crlf, 1);

		ops->atoe(ctx, line, i);
		chunk = strtoul(line, &end, 16);
		if (end == line) {
			goto fail;
		}
		if (chunk == 0) {
			/* The terminating CRLF (RFC 7230 4.1). Left unread, it makes
			   the close reset the connection, which strict clients (Zowe,
			   Node) report as ECONNRESET. Best effort: the body is complete.
			   Trailers are not expected; no client of ours sends them. */
			(void)ops->recv(ctx, crlf, 2);
			break;
		}

		if (!refused) {
			if (chunk > max_len - size) {
				refused = REQBODY_TOO_LARGE;
			} else if (size + chunk + 1 > g.cap && grow(ctx, ops,
					&buf, &g, size + chunk + 1, max_len,
					chunk > 65536) < 0) {
				ops->nomem(ctx);
				refused = REQBODY_NOMEM;
			}
			if (refused && buf) {
				ops->release(ctx, buf);
				buf = NULL;
			}
		}

		if (refused) {
			size_t bound = refused == REQBODY_NOMEM
				? REQBODY_DATA_MAX : REQBODY_DRAIN_MAX;

			if (size > bound || chunk > bound - size ||
					drain(ctx, ops, chunk) < 0) {
				goto fail;
			}
		} else if (read_exact(ctx, ops, buf + size, chunk) < 0) {
			goto fail;
		}
		size += chunk;

		/* The CRLF behind the chunk data. */
		if (ops->recv(ctx, crlf, 2) != 2) {
			goto fail;
		}
	}

	if (refused) {
		return refused;
	}

	if (!buf) {
		buf = ops->alloc(ctx, 1);   /* an empty body is still a body */
		if (!buf) {
			ops->nomem(ctx);
			return REQBODY_NOMEM;
		}
	}

	buf[size] = '\0';
	*content = buf;
	*content_size = size;
	return REQBODY_OK;

fail:
	if (buf) {
		ops->release(ctx, buf);
	}
	return refused ? refused : REQBODY_BAD;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'read_body'");
#endif
int
read_body(void *ctx, const BODY_OPS *ops, const char *content_length,
	int chunked, size_t max_len, char **content, size_t *content_size)
{
	*content = NULL;
	*content_size = 0;

	if (max_len > REQBODY_DATA_MAX) {
		max_len = REQBODY_DATA_MAX;
	}

	if (chunked) {
		return read_chunked(ctx, ops, max_len, content, content_size);
	}
	if (content_length) {
		return read_length(ctx, ops, content_length, max_len,
			content, content_size);
	}

	return REQBODY_BAD;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'check_held'");
#endif
int
check_held_body(void *ctx, const BODY_OPS *ops, size_t received,
	const char *content_length)
{
	size_t len = 0;
	int rc;

	if (!content_length) {
		return REQBODY_OK;
	}
	rc = parse_length(content_length, REQBODY_DRAIN_MAX, &len);
	if (rc == REQBODY_BAD) {
		return REQBODY_BAD;
	}
	if (received >= len) {
		return REQBODY_OK;
	}
	if (rc == REQBODY_OK) {
		(void)drain(ctx, ops, len - received);
	}

	return REQBODY_BAD;
}
