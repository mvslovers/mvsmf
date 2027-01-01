/*
 * tstbody.c - #412 regression: a request body is allocated once, at its size,
 * and a failure the server caused still reaches the client.
 *
 * read_request_content() started a Content-Length body at 4 KB and doubled
 * it: 4, 8, 16, 32, 64, 128 KB. A 72 KB body needed one contiguous 128 KB
 * block while the 64 KB one was still held, so a fragmented region failed it
 * -- measured, 69 KB went through and 72 KB did not. And when it failed, the
 * handler's 400 was lost: about 70 KB of the body was still unread, and
 * closing a socket with unread data makes TCP send a reset. The client saw
 * "connection closed without response".
 *
 * ====================================================================
 * This test drives the REAL reader: src/reqbody.c is #included below.
 * common.c cannot compile on the host (it pulls in the httpd session
 * headers), which is why the reader lives in its own TU with its
 * services injected through BODY_OPS.
 * ====================================================================
 *
 * Runs on host via `mbt test`.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/reqbody.c"

static char msg[160];

/*
 * A client and an allocator in one. The client is a byte stream read from
 * the front; the allocator records every request and fails the fail_at-th one
 * (0-based, across alloc and resize; -1 = never) and every request larger
 * than max_request (0 = no limit). budget (0 = none) limits the storage held
 * in total: a resize holds the old block and the new one at once, as
 * realloc() does on MVS. allocs and resizes count the successful ones, calls
 * every attempt.
 */
struct env {
	const char *data;
	size_t      len;
	size_t      pos;          /* bytes the reader consumed */

	int         fail_at;
	size_t      max_request;
	size_t      budget;
	size_t      held;         /* size of the one block the reader holds */
	int         calls;        /* alloc + resize calls */
	int         allocs;
	int         resizes;
	int         nomems;       /* nomem() reports */
	size_t      largest;      /* largest single request */
	long        live;         /* blocks currently held */
};

static int
op_recv(void *ctx, char *buf, int len)
{
	struct env *e = (struct env *)ctx;
	size_t n = e->len - e->pos;

	if ((size_t)len < n) {
		n = (size_t)len;
	}
	memcpy(buf, e->data + e->pos, n);
	e->pos += n;
	return (int)n;
}

static int
refuses(const struct env *e, size_t size)
{
	return (e->max_request && size > e->max_request) ||
		(e->budget && e->held + size > e->budget);
}

static void *
op_alloc(void *ctx, size_t size)
{
	struct env *e = (struct env *)ctx;
	void *p;

	if (e->calls++ == e->fail_at || refuses(e, size)) {
		return NULL;
	}
	e->allocs++;
	if (size > e->largest) {
		e->largest = size;
	}
	p = malloc(size);
	if (p) {
		e->live++;
		e->held = size;
	}
	return p;
}

static void *
op_resize(void *ctx, void *ptr, size_t size)
{
	struct env *e = (struct env *)ctx;

	if (e->calls++ == e->fail_at || refuses(e, size)) {
		return NULL;
	}
	e->resizes++;
	if (size > e->largest) {
		e->largest = size;
	}
	e->held = size;
	return realloc(ptr, size);
}

static void
op_release(void *ctx, void *ptr)
{
	struct env *e = (struct env *)ctx;

	if (ptr) {
		e->live--;
		e->held = 0;
	}
	free(ptr);
}

static void
op_nomem(void *ctx)
{
	((struct env *)ctx)->nomems++;
}

static void
op_atoe(void *ctx, char *buf, int len)
{
	(void)ctx;      /* the host is ASCII: the line is native already */
	(void)buf;
	(void)len;
}

static const BODY_OPS ops = {
	op_recv, op_alloc, op_resize, op_release, op_nomem, op_atoe
};

static void
env_init(struct env *e, const char *data, size_t len)
{
	memset(e, 0, sizeof(*e));
	e->data = data;
	e->len = len;
	e->fail_at = -1;
}

static void
done(struct env *e, char *content)
{
	if (content) {
		op_release(e, content);
	}
}

#define BIG 73728       /* 72 KB: the size that failed in #412 */

static char big[BIG];

/* --- Content-Length ------------------------------------------------------ */

static void
test_exact_size(void)
{
	struct env e;
	char *content = NULL;
	size_t size = 0;
	int rc;

	env_init(&e, big, BIG);
	rc = read_body(&e, &ops, "73728", 0, REQBODY_DATA_MAX,
		&content, &size);

	CHECK_EQ(rc, REQBODY_OK, "72 KB body is read");
	CHECK_EQ((long)size, (long)BIG, "all of it");
	CHECK(content && memcmp(content, big, BIG) == 0, "byte for byte");
	CHECK(content && content[BIG] == '\0', "and NUL-terminated");

	snprintf(msg, sizeof(msg), "one allocation (got %d) and no resize (got %d)",
		e.allocs, e.resizes);
	CHECK(e.allocs == 1 && e.resizes == 0, msg);
	snprintf(msg, sizeof(msg),
		"largest request is the body + 1 = %d, never 128 KB (got %lu)",
		BIG + 1, (unsigned long)e.largest);
	CHECK(e.largest == BIG + 1, msg);

	done(&e, content);
	CHECK_EQ(e.live, 0L, "nothing leaked");
}

static void
test_nomem_drains(void)
{
	struct env e;
	char *content = (char *)1;
	size_t size = 0;
	int rc;

	env_init(&e, big, BIG);
	e.fail_at = 0;
	rc = read_body(&e, &ops, "73728", 0, REQBODY_DATA_MAX,
		&content, &size);

	CHECK_EQ(rc, REQBODY_NOMEM, "no storage is NOMEM, not the request's fault");
	CHECK(content == NULL, "no buffer handed out");
	snprintf(msg, sizeof(msg),
		"the body is drained, so the answer is not reset away (%lu of %d)",
		(unsigned long)e.pos, BIG);
	CHECK(e.pos == BIG, msg);
	CHECK_EQ(e.nomems, 1, "reported to the operator once");
	CHECK_EQ(e.live, 0L, "nothing leaked");
}

static void
test_too_large(void)
{
	struct env e;
	char *content = NULL;
	size_t size = 0;

	env_init(&e, big, BIG);
	CHECK_EQ(read_body(&e, &ops, "16777216", 0, REQBODY_DATA_MAX,
		&content, &size),
		REQBODY_TOO_LARGE, "16 MB cannot be held in 24-bit storage");
	CHECK(e.pos == 0 && e.calls == 0, "nothing read, nothing allocated");

	env_init(&e, big, BIG);
	CHECK_EQ(read_body(&e, &ops, "99999999999999999999999", 0, REQBODY_DATA_MAX,
		&content, &size),
		REQBODY_TOO_LARGE, "a length past ULONG_MAX does not wrap");
	CHECK(e.calls == 0, "and allocates nothing");

	env_init(&e, big, BIG);
#ifdef __MVS__
	/* No region holds 16 MB below the line: the request is made and the
	   storage refuses it, which is the point of the length check. */
	CHECK_EQ(read_body(&e, &ops, "16777215", 0, REQBODY_DATA_MAX,
		&content, &size),
		REQBODY_NOMEM, "16 MB - 1 is attempted, and 24-bit storage refuses");
	CHECK(e.calls == 1 && e.nomems == 1,
		"the storage decides, not a limit below 16 MB");
#else
	CHECK_EQ(read_body(&e, &ops, "16777215", 0, REQBODY_DATA_MAX,
		&content, &size),
		REQBODY_BAD, "16 MB - 1 is attempted, and the client sent less");
	CHECK(e.allocs == 1 && e.largest == 16777216UL,
		"the storage decides, not a limit below 16 MB");
#endif
	done(&e, content);
	CHECK_EQ(e.live, 0L, "nothing leaked");
}

static void
test_bad_length(void)
{
	static const char *const bad[] = { "", "12a", "-5", "0x10", " " };
	struct env e;
	char *content = NULL;
	size_t size = 0;
	unsigned i;

	for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
		env_init(&e, big, BIG);
		snprintf(msg, sizeof(msg), "Content-Length \"%s\" is BAD", bad[i]);
		CHECK_EQ(read_body(&e, &ops, bad[i], 0, REQBODY_DATA_MAX,
		&content, &size),
			REQBODY_BAD, msg);
		CHECK(e.calls == 0, "and allocates nothing");
	}

	env_init(&e, "hello", 5);
	CHECK_EQ(read_body(&e, &ops, " 5 ", 0, REQBODY_DATA_MAX,
		&content, &size), REQBODY_OK,
		"blanks around the digits are allowed");
	CHECK(content && strcmp(content, "hello") == 0, "and the body is read");
	done(&e, content);

	env_init(&e, big, BIG);
	CHECK_EQ(read_body(&e, &ops, NULL, 0, REQBODY_DATA_MAX,
		&content, &size), REQBODY_BAD,
		"no length and not chunked is BAD");
}

static void
test_short_body(void)
{
	struct env e;
	char *content = NULL;
	size_t size = 0;

	env_init(&e, big, 40);
	CHECK_EQ(read_body(&e, &ops, "100", 0, REQBODY_DATA_MAX,
		&content, &size), REQBODY_BAD,
		"a client that stops early is BAD");
	CHECK(content == NULL, "no buffer handed out");
	CHECK_EQ(e.live, 0L, "nothing leaked");
}

static void
test_empty(void)
{
	struct env e;
	char *content = NULL;
	size_t size = 99;

	env_init(&e, "", 0);
	CHECK_EQ(read_body(&e, &ops, "0", 0, REQBODY_DATA_MAX,
		&content, &size), REQBODY_OK,
		"an empty body is a body");
	CHECK(content && content[0] == '\0' && size == 0, "empty and terminated");
	done(&e, content);
	CHECK_EQ(e.live, 0L, "nothing leaked");
}

/* --- chunked ------------------------------------------------------------- */

static const char chunked[] = "5\r\nhello\r\n3\r\nabc\r\n0\r\n\r\n";

static void
test_chunked(void)
{
	struct env e;
	char *content = NULL;
	size_t size = 0;

	env_init(&e, chunked, sizeof(chunked) - 1);
	CHECK_EQ(read_body(&e, &ops, "999", 1, REQBODY_DATA_MAX,
		&content, &size), REQBODY_OK,
		"chunked wins over a Content-Length");
	CHECK(content && strcmp(content, "helloabc") == 0 && size == 8,
		"chunks are joined");
	CHECK(e.pos == sizeof(chunked) - 1, "the terminating CRLF is read too");
	done(&e, content);
	CHECK_EQ(e.live, 0L, "nothing leaked");
}

/* A chunked stream of n bytes of big[] (repeated): a first chunk of `first`
   bytes, then chunks of `step`. */
static char *
chunk_stream_first(size_t first, size_t n, size_t step, size_t *len)
{
	const size_t cap = n + (n / step + 3) * 16;
	char *stream = malloc(cap);
	size_t pos = 0;
	size_t out = 0;

	if (!stream) {
		return NULL;
	}
	while (pos < n) {
		const size_t next = pos == 0 ? first : step;
		size_t c = n - pos < next ? n - pos : next;

		out += (size_t)snprintf(stream + out, cap - out, "%lX\r\n",
			(unsigned long)c);
		for (size_t i = 0; i < c; i++) {
			stream[out++] = big[(pos + i) % BIG];
		}
		memcpy(stream + out, "\r\n", 2);
		out += 2;
		pos += c;
	}
	memcpy(stream + out, "0\r\n\r\n", 5);
	*len = out + 5;
	return stream;
}

/* A chunked stream of n bytes, in chunks of `step`. */
static char *
chunk_stream(size_t n, size_t step, size_t *len)
{
	return chunk_stream_first(step, n, step, len);
}

static int
body_matches(const char *content, size_t n)
{
	for (size_t i = 0; i < n; i++) {
		if (content[i] != big[i % BIG]) {
			return 0;
		}
	}
	return content[n] == '\0';
}

/* One-byte chunks: the buffer still grows in steps of 16 KB or more. */
static void
test_chunked_many_small(void)
{
	static const size_t lengths[] = { 1, 10000, 16384, 16385, BIG, 300000 };

	for (unsigned t = 0; t < sizeof(lengths) / sizeof(lengths[0]); t++) {
		const size_t n = lengths[t];
		const int bound = 1 + (int)((n + 16383) / 16384);
		struct env e;
		char *content = NULL;
		char *stream;
		size_t size = 0;
		size_t len = 0;

		stream = chunk_stream(n, 1, &len);
		CHECK(stream != NULL, "host storage for the test body");
		if (!stream) {
			return;
		}
		env_init(&e, stream, len);
		CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
		&content, &size),
			REQBODY_OK, "a body of one-byte chunks is read");
		CHECK_EQ((long)size, (long)n, "all of it");
		CHECK(content && body_matches(content, n),
			"byte for byte and NUL-terminated");
		snprintf(msg, sizeof(msg),
			"%lu bytes in 1-byte chunks: %d storage requests, at most %d",
			(unsigned long)n, e.calls, bound);
		CHECK(e.calls <= bound, msg);
		snprintf(msg, sizeof(msg),
			"%lu bytes: largest request %lu, at most length + 64 KB",
			(unsigned long)n, (unsigned long)e.largest);
		CHECK(e.largest <= n + 65536, msg);
		done(&e, content);
		CHECK_EQ(e.live, 0L, "nothing leaked");
		free(stream);
	}
}

/*
 * The limit is on the sum of the chunks: one byte, then a second chunk that
 * brings the body to REQBODY_MAX - 1 (still attempted) or to REQBODY_MAX.
 */
static void
test_chunked_limit(void)
{
	static const char head[] = "1\r\nA\r\n";
	const size_t rest = REQBODY_MAX - 2;
	char over[32];
	struct env e;
	char *content = NULL;
	size_t size = 0;
	int len;

	len = snprintf(over, sizeof(over), "%s%lX\r\n", head,
		(unsigned long)(rest + 1));
	env_init(&e, over, (size_t)len);
	CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
		&content, &size),
		REQBODY_TOO_LARGE, "chunks adding up to 16 MB are TOO_LARGE");
	CHECK(content == NULL, "no buffer handed out");
	CHECK(e.calls == 1, "nothing was requested for the refused chunk");
	CHECK_EQ(e.live, 0L, "nothing leaked");

#ifdef __MVS__
	len = snprintf(over, sizeof(over), "%s%lX\r\n", head,
		(unsigned long)rest);
	env_init(&e, over, (size_t)len);
	CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
		&content, &size), REQBODY_NOMEM,
		"one byte less is attempted, and 24-bit storage refuses");
#else
	{
		static const char tail[] = "\r\n0\r\n\r\n";
		const size_t cap = sizeof(head) + 16 + rest + sizeof(tail);
		char *stream = malloc(cap);
		size_t n;

		CHECK(stream != NULL, "host storage for the test body");
		if (!stream) {
			return;
		}
		n = (size_t)snprintf(stream, cap, "%s%lX\r\n", head,
			(unsigned long)rest);
		memset(stream + n, 'B', rest);
		n += rest;
		memcpy(stream + n, tail, sizeof(tail) - 1);
		n += sizeof(tail) - 1;

		env_init(&e, stream, n);
		CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
		&content, &size),
			REQBODY_OK, "one byte less is read");
		CHECK(size == REQBODY_MAX - 1, "all of it");
		CHECK(content && content[0] == 'A' && content[size - 1] == 'B' &&
			content[size] == '\0', "both chunks, NUL-terminated");
		done(&e, content);
		free(stream);
	}
#endif
	CHECK_EQ(e.live, 0L, "nothing leaked");
}

static void
test_chunked_nomem_drains(void)
{
	struct env e;
	char *content = (char *)1;
	size_t size = 0;
	int rc;

	env_init(&e, chunked, sizeof(chunked) - 1);
	e.max_request = 6;      /* the first chunk fits, the second does not */
	rc = read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
		&content, &size);

	CHECK_EQ(rc, REQBODY_NOMEM, "chunked: no storage is NOMEM");
	CHECK(content == NULL, "no buffer handed out");
	snprintf(msg, sizeof(msg), "the rest of the chunks is drained (%lu of %lu)",
		(unsigned long)e.pos, (unsigned long)(sizeof(chunked) - 1));
	CHECK(e.pos == sizeof(chunked) - 1, msg);
	CHECK_EQ(e.nomems, 1, "reported once");
	CHECK_EQ(e.live, 0L, "nothing leaked");
}

/* A request with room to spare that fails is repeated with less, down to the
   exact size: what fits the storage is still read. */
static void
test_chunked_tight_storage(void)
{
	struct env e;
	char *content = NULL;
	char *stream;
	size_t size = 0;
	size_t len = 0;

	env_init(&e, chunked, sizeof(chunked) - 1);
	e.max_request = 9;      /* 8 bytes and the NUL, nothing to spare */
	CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
		&content, &size), REQBODY_OK, "a body that just fits is read");
	CHECK(content && strcmp(content, "helloabc") == 0, "all of it");
	CHECK_EQ(e.nomems, 0, "nothing reported");
	done(&e, content);
	CHECK_EQ(e.live, 0L, "nothing leaked");

	content = NULL;
	stream = chunk_stream(199000, 1, &len);
	CHECK(stream != NULL, "host storage for the test body");
	if (!stream) {
		return;
	}
	env_init(&e, stream, len);
	e.max_request = 200000;
	CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
		&content, &size), REQBODY_OK, "read although large requests fail");
	CHECK(content && size == 199000 && body_matches(content, size),
		"all of it");
	snprintf(msg, sizeof(msg),
		"short storage: %d blocks obtained, at most 40",
		e.allocs + e.resizes);
	CHECK(e.allocs + e.resizes <= 40, msg);
	done(&e, content);
	CHECK_EQ(e.live, 0L, "nothing leaked");
	free(stream);
}

/*
 * A refused request is not silent on MVS: malloc() writes a message and a
 * traceback to the console for each one. So a step the storage has refused is
 * not asked for again within the same body, whether the body fits in the end
 * or not.
 */
static void
test_chunked_refused_requests(void)
{
	static const size_t max_request = 200000;
	static const size_t lengths[] = { 199999, 200000 };

	for (unsigned t = 0; t < sizeof(lengths) / sizeof(lengths[0]); t++) {
		const size_t n = lengths[t];
		const int fits = n + 1 <= max_request;
		struct env e;
		char *content = NULL;
		char *stream;
		size_t size = 0;
		size_t len = 0;
		int refused;

		stream = chunk_stream(n, 1, &len);
		CHECK(stream != NULL, "host storage for the test body");
		if (!stream) {
			return;
		}
		env_init(&e, stream, len);
		e.max_request = max_request;
		snprintf(msg, sizeof(msg), "%lu bytes with requests up to %lu",
			(unsigned long)n, (unsigned long)max_request);
		CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
			&content, &size),
			fits ? REQBODY_OK : REQBODY_NOMEM, msg);
		CHECK(fits ? content && size == n && body_matches(content, n)
			: content == NULL, "all of it, or no buffer");
		CHECK(e.pos == len, "the whole stream is consumed");
		CHECK_EQ(e.nomems, fits ? 0 : 1, "reported only if refused");
		refused = e.calls - e.allocs - e.resizes;
		snprintf(msg, sizeof(msg),
			"%lu bytes: %d refused requests, at most 5",
			(unsigned long)n, refused);
		CHECK(refused <= 5, msg);
		done(&e, content);
		CHECK_EQ(e.live, 0L, "nothing leaked");
		free(stream);
	}
}

#define LARGE_CHUNK 70000       /* past 65536: no reserve between the two */

/* A chunk past 64 KB that does not fit is asked for three times: with the
   large reserve, with 16 KB and at its exact size. Once as the first chunk,
   once behind one. */
static void
test_chunked_large_chunk_refused(void)
{
	static const size_t leads[] = { LARGE_CHUNK, 100 };

	for (unsigned t = 0; t < sizeof(leads) / sizeof(leads[0]); t++) {
		const size_t lead = leads[t];
		const size_t n = lead == LARGE_CHUNK ? lead : lead + LARGE_CHUNK;
		struct env e;
		char *content = (char *)1;
		char *stream;
		size_t size = 0;
		size_t len = 0;
		int refused;

		stream = chunk_stream_first(lead, n, LARGE_CHUNK, &len);
		CHECK(stream != NULL, "host storage for the test body");
		if (!stream) {
			return;
		}
		env_init(&e, stream, len);
		e.max_request = LARGE_CHUNK;    /* no room for chunk and NUL */
		CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
			&content, &size), REQBODY_NOMEM,
			"a large chunk that does not fit is NOMEM");
		CHECK(content == NULL, "no buffer handed out");
		CHECK(e.pos == len, "the whole stream is consumed");
		CHECK_EQ(e.nomems, 1, "reported once");
		refused = e.calls - e.allocs - e.resizes;
		snprintf(msg, sizeof(msg),
			"first chunk %lu: %d refused requests, expected 3",
			(unsigned long)lead, refused);
		CHECK(refused == 3, msg);
		CHECK_EQ(e.live, 0L, "nothing leaked");
		free(stream);
	}
}

/* A large chunk that fits with 16 KB to spare or only at its exact size: only
   what was refused counts as refused, so the small chunks behind it are not
   asked for one by one. */
static void
test_chunked_large_chunk_fits(void)
{
	static const struct {
		size_t max_request;
		int    refused;
		int    blocks;          /* at most */
	} cases[] = {
		{ 100000, 1, 1 },       /* the 16 KB reserve fits */
		{  80000, 2, 2 },       /* only the exact size fits */
	};
	const size_t n = LARGE_CHUNK + 3000;

	for (unsigned t = 0; t < sizeof(cases) / sizeof(cases[0]); t++) {
		struct env e;
		char *content = NULL;
		char *stream;
		size_t size = 0;
		size_t len = 0;
		int refused;

		stream = chunk_stream_first(LARGE_CHUNK, n, 1, &len);
		CHECK(stream != NULL, "host storage for the test body");
		if (!stream) {
			return;
		}
		env_init(&e, stream, len);
		e.max_request = cases[t].max_request;
		CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
			&content, &size), REQBODY_OK,
			"large chunk, then small ones");
		CHECK(content && size == n && body_matches(content, n),
			"all of it");
		refused = e.calls - e.allocs - e.resizes;
		snprintf(msg, sizeof(msg),
			"requests up to %lu: %d refused, expected %d",
			(unsigned long)e.max_request, refused,
			cases[t].refused);
		CHECK(refused == cases[t].refused, msg);
		snprintf(msg, sizeof(msg),
			"requests up to %lu: %d blocks obtained, at most %d",
			(unsigned long)e.max_request, e.allocs + e.resizes,
			cases[t].blocks);
		CHECK(e.allocs + e.resizes <= cases[t].blocks, msg);
		done(&e, content);
		CHECK_EQ(e.live, 0L, "nothing leaked");
		free(stream);
	}
}

/* Storage for a large chunk and 16 KB, not for the large reserve: a small
   chunk behind it lands in that reserve, where a second block would not fit
   beside the first. */
static void
test_chunked_large_chunk_budget(void)
{
	static const size_t budgets[] = { 90000, 135000 };
	const size_t n = LARGE_CHUNK + 100;

	for (unsigned t = 0; t < sizeof(budgets) / sizeof(budgets[0]); t++) {
		struct env e;
		char *content = NULL;
		char *stream;
		size_t size = 0;
		size_t len = 0;

		stream = chunk_stream_first(LARGE_CHUNK, n, 100, &len);
		CHECK(stream != NULL, "host storage for the test body");
		if (!stream) {
			return;
		}
		env_init(&e, stream, len);
		e.budget = budgets[t];
		snprintf(msg, sizeof(msg), "%lu + 100 bytes in %lu of storage",
			(unsigned long)LARGE_CHUNK, (unsigned long)budgets[t]);
		CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
			&content, &size), REQBODY_OK, msg);
		CHECK(content && size == n && body_matches(content, n),
			"all of it");
		done(&e, content);
		CHECK_EQ(e.live, 0L, "nothing leaked");
		free(stream);
	}
}

/* A large chunk and many small ones with storage running out behind it: still
   no more than five refused requests in one body. */
static void
test_chunked_large_then_small_refused(void)
{
	static const size_t tails[] = { 50, 500 };
	static const size_t max_request = LARGE_CHUNK + 100;

	for (unsigned t = 0; t < sizeof(tails) / sizeof(tails[0]); t++) {
		const size_t n = LARGE_CHUNK + tails[t];
		const int fits = n + 1 <= max_request;
		struct env e;
		char *content = NULL;
		char *stream;
		size_t size = 0;
		size_t len = 0;
		int refused;

		stream = chunk_stream_first(LARGE_CHUNK, n, 1, &len);
		CHECK(stream != NULL, "host storage for the test body");
		if (!stream) {
			return;
		}
		env_init(&e, stream, len);
		e.max_request = max_request;
		CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
			&content, &size),
			fits ? REQBODY_OK : REQBODY_NOMEM,
			"large chunk, then small ones, short storage");
		CHECK(fits ? content && size == n && body_matches(content, n)
			: content == NULL, "all of it, or no buffer");
		CHECK(e.pos == len, "the whole stream is consumed");
		refused = e.calls - e.allocs - e.resizes;
		snprintf(msg, sizeof(msg),
			"%lu bytes: %d refused requests, at most 5",
			(unsigned long)n, refused);
		CHECK(refused <= 5, msg);
		done(&e, content);
		CHECK_EQ(e.live, 0L, "nothing leaked");
		free(stream);
	}
}

/* --- the caller's limit -------------------------------------------------- */

static void
test_limit_length(void)
{
	static char stream[REQBODY_CONTROL_MAX + 1];
	struct env e;
	char *content = NULL;
	size_t size = 0;

	memset(stream, 'x', sizeof(stream));

	env_init(&e, stream, sizeof(stream));
	CHECK_EQ(read_body(&e, &ops, "65536", 0, REQBODY_CONTROL_MAX,
		&content, &size), REQBODY_OK, "65536 bytes are accepted");
	CHECK_EQ((long)size, 65536L, "all of it");
	CHECK(e.largest == 65537, "for the body and the NUL");
	done(&e, content);
	CHECK_EQ(e.live, 0L, "nothing leaked");

	content = NULL;
	env_init(&e, stream, sizeof(stream));
	CHECK_EQ(read_body(&e, &ops, "65537", 0, REQBODY_CONTROL_MAX,
		&content, &size), REQBODY_TOO_LARGE, "65537 bytes are TOO_LARGE");
	CHECK(content == NULL && e.calls == 0, "nothing allocated");
	CHECK_EQ((long)e.pos, 65537L, "the refused body is drained");
}

/* A refused body is read to its end only up to REQBODY_DRAIN_MAX. */
static void
test_drain_bound(void)
{
	static const size_t lengths[] = {
		REQBODY_DRAIN_MAX, REQBODY_DRAIN_MAX + 1
	};

	for (unsigned t = 0; t < 2; t++) {
		const size_t n = lengths[t];
		const int over = n > REQBODY_DRAIN_MAX;
		char length[24];
		struct env e;
		char *content = NULL;
		char *stream;
		size_t size = 0;
		size_t len = 0;

		stream = chunk_stream(n, 4096, &len);
		CHECK(stream != NULL, "host storage for the test body");
		if (!stream) {
			return;
		}

		env_init(&e, stream, len);
		CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_CONTROL_MAX,
			&content, &size), REQBODY_TOO_LARGE, "chunked: refused");
		snprintf(msg, sizeof(msg),
			"chunked %lu bytes: consumed %lu of %lu",
			(unsigned long)n, (unsigned long)e.pos,
			(unsigned long)len);
		CHECK(over ? e.pos < len : e.pos == len, msg);
		CHECK_EQ(e.live, 0L, "nothing leaked");
		CHECK_EQ(e.nomems, 0, "no storage report");

		/* the bytes behind the header do not matter here */
		snprintf(length, sizeof(length), "%lu", (unsigned long)n);
		env_init(&e, stream, len);
		CHECK_EQ(read_body(&e, &ops, length, 0, REQBODY_CONTROL_MAX,
			&content, &size), REQBODY_TOO_LARGE, "length: refused");
		snprintf(msg, sizeof(msg), "length %lu: consumed %lu",
			(unsigned long)n, (unsigned long)e.pos);
		CHECK(e.pos == (over ? 0 : n), msg);
		CHECK(e.calls == 0, "nothing allocated");
		free(stream);
	}
}

/*
 * #758: a PUT the server refuses reads its body away with a limit of 0.
 * Nothing is kept, nothing allocated, and the whole body is off the socket.
 */
static void
test_discard(void)
{
	static const size_t lengths[] = { 24, REQBODY_DRAIN_MAX };

	for (unsigned t = 0; t < 2; t++) {
		const size_t n = lengths[t];
		char length[24];
		struct env e;
		char *content = NULL;
		char *stream;
		size_t size = 0;
		size_t len = 0;

		stream = chunk_stream(n, 4096, &len);
		CHECK(stream != NULL, "host storage for the test body");
		if (!stream) {
			return;
		}

		env_init(&e, stream, len);
		CHECK_EQ(read_body(&e, &ops, NULL, 1, 0, &content, &size),
			REQBODY_TOO_LARGE, "chunked: discarded");
		CHECK(e.pos == len, "the whole stream is consumed");
		CHECK(e.calls == 0 && content == NULL, "nothing allocated");

		/* the bytes behind the header do not matter here */
		snprintf(length, sizeof(length), "%lu", (unsigned long)n);
		env_init(&e, stream, len);
		CHECK_EQ(read_body(&e, &ops, length, 0, 0, &content, &size),
			REQBODY_TOO_LARGE, "length: discarded");
		CHECK(e.pos == n, "exactly the declared length is consumed");
		CHECK(e.calls == 0 && content == NULL, "nothing allocated");
		free(stream);
	}
}

static void
test_limit_chunked(void)
{
	static const size_t steps[] = { 1, 1000, 65536, 70000 };

	for (unsigned t = 0; t < sizeof(steps) / sizeof(steps[0]); t++) {
		for (size_t n = REQBODY_CONTROL_MAX;
				n <= REQBODY_CONTROL_MAX + 1; n++) {
			const int over = n > REQBODY_CONTROL_MAX;
			struct env e;
			char *content = NULL;
			char *stream;
			size_t size = 0;
			size_t len = 0;

			stream = chunk_stream(n, steps[t], &len);
			CHECK(stream != NULL, "host storage for the test body");
			if (!stream) {
				return;
			}
			env_init(&e, stream, len);
			snprintf(msg, sizeof(msg), "%lu bytes in chunks of %lu",
				(unsigned long)n, (unsigned long)steps[t]);
			CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_CONTROL_MAX,
				&content, &size),
				over ? REQBODY_TOO_LARGE : REQBODY_OK, msg);
			CHECK(over ? content == NULL :
				content && size == n && body_matches(content, n),
				"all of it, or no buffer");
			CHECK(e.pos == len, "the whole stream is consumed");
			snprintf(msg, sizeof(msg),
				"no request past the limit and the NUL (largest %lu)",
				(unsigned long)e.largest);
			CHECK(e.largest <= REQBODY_CONTROL_MAX + 1, msg);
			done(&e, content);
			CHECK_EQ(e.live, 0L, "nothing leaked");
			free(stream);
		}
	}
}

static void
test_chunked_bad(void)
{
	static const char huge[] = "FFFFFFFF\r\n";
	static const char noeol[] = "123456789abcdef";
	struct env e;
	char *content = NULL;
	size_t size = 0;

	env_init(&e, huge, sizeof(huge) - 1);
	CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
		&content, &size), REQBODY_TOO_LARGE,
		"a 4 GB chunk is TOO_LARGE, not a negative int");
	CHECK_EQ(e.live, 0L, "nothing leaked");

	env_init(&e, noeol, sizeof(noeol) - 1);
	CHECK_EQ(read_body(&e, &ops, NULL, 1, REQBODY_DATA_MAX,
		&content, &size), REQBODY_BAD,
		"a chunk-size line with no CR is BAD");
	CHECK_EQ(e.live, 0L, "nothing leaked");
}

/*
 * #738: HTTPD hands a POST body to the module after one recv(). The handlers
 * check its length against the Content-Length before they act on it, and take
 * the rest off the socket before they refuse it.
 */
static void
test_held_body(void)
{
	static const char rest[] = "\"mode\":\"rw-------\"}NEXT";
	const size_t missing = sizeof(rest) - 1 - 4;
	struct env e;
	char length[16];

	snprintf(length, sizeof(length), "%lu",
		(unsigned long)(14 + missing));

	env_init(&e, "", 0);
	CHECK_EQ(check_held_body(&e, &ops, 34, "34"), REQBODY_OK,
		"a body of the declared length");
	CHECK_EQ(check_held_body(&e, &ops, 34, NULL), REQBODY_OK,
		"no Content-Length, nothing to miss");
	CHECK_EQ(check_held_body(&e, &ops, 34, " 34 "), REQBODY_OK,
		"blanks around the number");
	CHECK_EQ(check_held_body(&e, &ops, 35, "34"), REQBODY_OK,
		"more than declared is not short");

	env_init(&e, rest, sizeof(rest) - 1);
	CHECK_EQ(check_held_body(&e, &ops, 14, length), REQBODY_BAD,
		"a shorter one is refused");
	CHECK(e.pos == missing, "the rest is read, and no byte more");
	CHECK(e.calls == 0, "without storage");

	env_init(&e, "}", 1);
	CHECK_EQ(check_held_body(&e, &ops, 33, "34"), REQBODY_BAD,
		"one byte short is short");
	CHECK(e.pos == 1, "and that byte is read");

	env_init(&e, "abc", 3);
	CHECK_EQ(check_held_body(&e, &ops, 0, "34"), REQBODY_BAD,
		"a client that stops sending is refused as well");
	CHECK(e.pos == 3, "after reading what it sent");

	env_init(&e, "abc", 3);
	CHECK_EQ(check_held_body(&e, &ops, 34, "34x"), REQBODY_BAD,
		"not a number");
	CHECK_EQ(check_held_body(&e, &ops, 34, ""), REQBODY_BAD,
		"an empty value");
	CHECK_EQ(check_held_body(&e, &ops, 34, "99999999999999999999"),
		REQBODY_BAD, "a length no body can have");
	CHECK(e.pos == 0, "none of which reads anything");
}

int
main(void)
{
	unsigned i;

	for (i = 0; i < BIG; i++) {
		big[i] = (char)('A' + i % 26);
	}

	test_exact_size();
	test_nomem_drains();
	test_too_large();
	test_bad_length();
	test_short_body();
	test_empty();
	test_chunked();
	test_chunked_many_small();
	test_chunked_limit();
	test_chunked_nomem_drains();
	test_chunked_tight_storage();
	test_chunked_refused_requests();
	test_chunked_large_chunk_refused();
	test_chunked_large_chunk_fits();
	test_chunked_large_chunk_budget();
	test_chunked_large_then_small_refused();
	test_limit_length();
	test_limit_chunked();
	test_drain_bound();
	test_discard();
	test_chunked_bad();
	test_held_body();

	return mbt_test_summary("TSTBODY");
}
