/*
 * tstbrecv.c - #741 regression: the time a request may wait for its body must
 * not depend on single bytes arriving.
 *
 * mvsMF gave up on a request body after 200 waits of 50 ms without a byte, and
 * every byte received started the count again. A client that sent one byte
 * every 9 s held its worker, the write lock and an open DCB for as long as it
 * liked, and a few such clients held every worker of the server.
 *
 * ====================================================================
 * This test drives the REAL loop: src/bodyrecv.c is #included below, and
 * src/reqbody.c for the one case that runs the body reader on top of it.
 * The client is scripted in virtual time: one pause is one wait of 50 ms,
 * and the reader itself takes no time.
 * ====================================================================
 *
 * Runs on host via `mbt test`.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/bodyrecv.c"
#include "../../src/reqbody.c"

static char msg[160];

#define MB              (1024L * 1024L)
#define WAITS_PER_SEC   20              /* 50 ms each */
#define WAIT_CAP        200000L         /* far above any legal wait count */

/*
 * A client that has `burst` bytes there at once and then sends `per` more
 * every `every` waits, `total` bytes altogether. Behind the last byte it
 * closes, or just goes silent.
 */
struct client {
	long        burst;
	long        per;
	long        every;
	long        total;
	int         closes;
	const char *data;         /* what it sends; NULL: zeros */

	long        now;          /* waits taken */
	long        taken;        /* bytes handed out */
	long        calls;        /* recv() calls */
	int         largest;      /* largest length asked for */
	int         intr;         /* EINTR this many times first */
	int         fail;         /* every recv() fails */
	int         giveups;
	int         reported;     /* the count giveup() was given */

	long        yields;
	long        yielded_at;   /* bytes taken at the last yield */
	long        gap_min;      /* fewest and most bytes between two */
	long        gap_max;
};

static int
op_recv(void *ctx, char *buf, int len)
{
	struct client *c = (struct client *)ctx;
	long there;
	long n;

	c->calls++;
	if (len > c->largest) {
		c->largest = len;
	}
	if (c->intr > 0) {
		c->intr--;
		return RECV_AGAIN;
	}
	/* A loop that never ends must fail the test, not hang the suite. */
	if (c->fail || c->now >= WAIT_CAP) {
		return RECV_ERROR;
	}

	there = c->burst;
	if (c->every > 0) {
		there += (c->now / c->every) * c->per;
	}
	if (there > c->total) {
		there = c->total;
	}
	n = there - c->taken;
	if (n <= 0) {
		return (c->closes && c->taken >= c->total) ? 0 : RECV_WAIT;
	}
	if (n > len) {
		n = len;
	}
	if (c->data) {
		memcpy(buf, c->data + c->taken, (size_t)n);
	} else {
		memset(buf, 0, (size_t)n);
	}
	c->taken += n;
	return (int)n;
}

static void
op_pause(void *ctx)
{
	((struct client *)ctx)->now++;
}

static void
op_yield(void *ctx)
{
	struct client *c = (struct client *)ctx;
	long gap = c->taken - c->yielded_at;

	if (c->yields == 0 || gap < c->gap_min) {
		c->gap_min = gap;
	}
	if (gap > c->gap_max) {
		c->gap_max = gap;
	}
	c->yielded_at = c->taken;
	c->yields++;
}

static void
op_giveup(void *ctx, int waits)
{
	struct client *c = (struct client *)ctx;

	c->giveups++;
	c->reported = waits;
}

static const RECV_OPS ops = { op_recv, op_pause, op_yield, op_giveup };

static void
set_client(struct client *c, long burst, long per, long every, long total)
{
	memset(c, 0, sizeof(*c));
	c->burst = burst;
	c->per = per;
	c->every = every;
	c->total = total;
}

/*
 * Read the client's whole body the way the upload paths do, in pieces of
 * `piece` bytes (1: byte by byte). Returns the bytes read; *gave_up says
 * whether the read failed.
 */
static long
drive(struct client *c, int piece, int *gave_up)
{
	RECV_STATE state = { 0, 0, 0, 0, 0 };
	char buf[256];
	long got = 0;

	int n = 1;

	*gave_up = 0;
	/* ends at the last byte, on a close (0) or on a give-up (-1) */
	while (n > 0 && got < c->total) {
		long left = c->total - got;
		int want = left < piece ? (int)left : piece;

		n = piece == 1
			? recv_body_all(c, &ops, &state, buf, 1)
			: recv_body_some(c, &ops, &state, buf, want);
		if (n < 0) {
			*gave_up = 1;
		} else {
			got += n;
		}
	}

	return got;
}

static void
expect_cut(struct client *c, int piece, long after_sec, long within_sec,
	const char *what)
{
	int gave_up;

	(void)drive(c, piece, &gave_up);

	snprintf(msg, sizeof(msg), "%s: given up", what);
	CHECK(gave_up, msg);
	snprintf(msg, sizeof(msg), "%s: after %ld s, expected %ld..%ld s", what,
		c->now / WAITS_PER_SEC, after_sec, within_sec);
	CHECK(c->now >= after_sec * WAITS_PER_SEC &&
		c->now <= within_sec * WAITS_PER_SEC, msg);
	snprintf(msg, sizeof(msg), "%s: reported once", what);
	CHECK_EQ(c->giveups, 1, msg);
}

static void
expect_through(struct client *c, int piece, const char *what)
{
	int gave_up;
	long got = drive(c, piece, &gave_up);

	snprintf(msg, sizeof(msg), "%s: %ld of %ld bytes, %ld s", what, got, c->total,
		c->now / WAITS_PER_SEC);
	CHECK(!gave_up && got == c->total, msg);
	snprintf(msg, sizeof(msg), "%s: nothing reported", what);
	CHECK_EQ(c->giveups, 0, msg);
}

static void *
body_alloc(void *ctx, size_t size)
{
	(void)ctx;
	return malloc(size);
}

static void *
body_resize(void *ctx, void *ptr, size_t size)
{
	(void)ctx;
	return realloc(ptr, size);
}

static void
body_release(void *ctx, void *ptr)
{
	(void)ctx;
	free(ptr);
}

static void
body_nomem(void *ctx)
{
	(void)ctx;
}

static void
body_atoe(void *ctx, char *buf, int len)
{
	(void)ctx;      /* the host is ASCII: the line is native already */
	(void)buf;
	(void)len;
}

/* The body reader's recv op, on top of the real loop. */
static RECV_STATE body_state;

static int
body_recv(void *ctx, char *buf, int len)
{
	return recv_body_all(ctx, &ops, &body_state, buf, len);
}

static const BODY_OPS body_ops = {
	body_recv,
	body_alloc,
	body_resize,
	body_release,
	body_nomem,
	body_atoe
};

int
main(void)
{
	struct client c;
	int gave_up;

	printf("\n--- a silent client: 10 s, as before ---\n");
	{
		set_client(&c, 0, 0, 0, 1000);
		(void)drive(&c, 1, &gave_up);
		CHECK(gave_up, "a client that sends nothing is given up");
		CHECK_EQ(c.now, RECV_SILENCE_MAX, "after 200 waits");
		CHECK_EQ(c.reported, RECV_SILENCE_MAX + 1,
			"the report counts the waits in a row");
		CHECK_EQ(c.giveups, 1, "reported once");
	}

	printf("\n--- a dribbling client is cut off after about 30 s ---\n");
	{
		set_client(&c, 0, 1, 6 * WAITS_PER_SEC, 1000);
		expect_cut(&c, 1, 30, 31, "1 byte every 6 s, byte by byte");
		CHECK_EQ(c.reported, RECV_BUDGET_MAX / RECV_WAIT_COST + 1,
			"the report counts all waits of the request");

		set_client(&c, 0, 1, 6 * WAITS_PER_SEC, 1000);
		expect_cut(&c, 256, 30, 31, "1 byte every 6 s, in pieces");

		set_client(&c, 0, 1, 9 * WAITS_PER_SEC, 1000);
		expect_cut(&c, 1, 30, 31, "1 byte every 9 s");
	}

	printf("\n--- the budget cannot be saved up ---\n");
	{
		set_client(&c, 10 * MB, 1, 6 * WAITS_PER_SEC, 10 * MB + 1000);
		expect_cut(&c, 256, 30, 31, "10 MB at once, then 1 byte every 6 s");
	}

	printf("\n--- below about 4 KB/s the budget runs out, above it not ---\n");
	{
		/* 200 bytes per wait is 4000 B/s, 150 is 3000 B/s */
		set_client(&c, 0, 200, 1, 16 * MB);
		expect_cut(&c, 256, 1200, 1260, "16 MB at 4000 B/s");

		set_client(&c, 0, 150, 1, 200 * 1024L);
		expect_through(&c, 256, "200 KB at 3000 B/s");
	}

	printf("\n--- slow, but steady and fast enough ---\n");
	{
		set_client(&c, 0, 500, 1, 16 * MB);
		expect_through(&c, 256, "16 MB at 10000 B/s");

		set_client(&c, 0, 500, 1, 16 * MB);
		expect_through(&c, 1, "16 MB at 10000 B/s, byte by byte");

		set_client(&c, 0, 64 * 1024L, 9 * WAITS_PER_SEC, 1 * MB);
		expect_through(&c, 256, "64 KB every 9 s");

		/* A pause that spends most of the budget is paid back. */
		set_client(&c, 64 * 1024L, 64 * 1024L, 9 * WAITS_PER_SEC,
			10 * 64 * 1024L);
		expect_through(&c, 1, "9 s pauses between blocks of 64 KB");
	}

	printf("\n--- no request waits longer than 30 minutes ---\n");
	{
		/* 400 bytes per wait is 8000 B/s: fast enough for the budget */
		set_client(&c, 0, 400, 1, 16 * MB);
		expect_cut(&c, 256, 1800, 1800, "16 MB at 8000 B/s");
		CHECK_EQ(c.reported, RECV_WAITS_MAX + 1,
			"the report counts all waits of the request");
	}

	printf("\n--- once given up, the request does not wait again ---\n");
	{
		RECV_STATE state = { 0, 0, 0, 0, 0 };
		char buf[16];
		long waits;
		long calls;

		set_client(&c, 0, 0, 0, 1000);
		CHECK_EQ(recv_body_all(&c, &ops, &state, buf, 1), -1,
			"the first read gives up");
		waits = c.now;
		calls = c.calls;

		CHECK_EQ(recv_body_all(&c, &ops, &state, buf, 2), -1,
			"the next read fails");
		CHECK_EQ(recv_body_some(&c, &ops, &state, buf, sizeof(buf)), -1,
			"so does a bulk read");
		CHECK_EQ(c.now, waits, "without another wait");
		CHECK_EQ(c.calls, calls, "without touching the socket");
		CHECK_EQ(c.giveups, 1, "and without a second MVSMF007W");
	}

	printf("\n--- a chunked body that stops behind the CR of a size line ---\n");
	{
		/* The body reader does not look at the result of the LF read; the
		   data read behind it must not wait a second time. */
		static const char partial[] = "5\r";
		char *content = NULL;
		size_t size = 0;
		int rc;

		set_client(&c, 2, 0, 0, 2);
		c.data = partial;
		memset(&body_state, 0, sizeof(body_state));
		rc = read_body(&c, &body_ops, NULL, 1, REQBODY_DATA_MAX,
			&content, &size);

		CHECK_EQ(rc, REQBODY_BAD, "the body is refused");
		CHECK(content == NULL, "nothing is handed to the caller");
		CHECK_EQ(c.now, RECV_SILENCE_MAX, "one 10 s wait, not two");
		CHECK_EQ(c.giveups, 1, "reported once");
	}

	printf("\n--- an exact read takes what is there, not a byte at a time ---\n");
	{
		static char big[4096];
		RECV_STATE state = { 0, 0, 0, 0, 0 };

		/* #594: one recv() per byte left the other workers without CPU. */
		set_client(&c, 4096, 0, 0, 4096);
		CHECK_EQ(recv_body_all(&c, &ops, &state, big, sizeof(big)), 4096,
			"all 4096 bytes");
		CHECK_EQ(c.calls, 4096 / RECV_PIECE_MAX, "in 16 recv() calls");

		/* Never past the length the caller asked for. */
		set_client(&c, 4096, 0, 0, 4096);
		CHECK_EQ(recv_body_all(&c, &ops, &state, big, 300), 300,
			"300 of 4096 bytes");
		CHECK_EQ(c.taken, 300, "the rest stays on the socket");
	}

	printf("\n--- no recv() asks for more than 256 bytes ---\n");
	{
		static char big[4096];
		RECV_STATE state = { 0, 0, 0, 0, 0 };
		int n;

		set_client(&c, 4096, 0, 0, 4096);
		n = recv_body_some(&c, &ops, &state, big, sizeof(big));
		CHECK_EQ(n, RECV_PIECE_MAX, "a bulk read is cut to one piece");
		CHECK_EQ(c.largest, RECV_PIECE_MAX, "recv() was asked for 256");

		set_client(&c, 4096, 0, 0, 4096);
		n = recv_body_all(&c, &ops, &state, big, sizeof(big));
		CHECK_EQ(n, 4096, "an exact read returns all of it");
		CHECK_EQ(c.largest, RECV_PIECE_MAX, "never for more");
	}

	printf("\n--- close, error, interrupt ---\n");
	{
		RECV_STATE state = { 0, 0, 0, 0, 0 };
		char buf[16];

		set_client(&c, 3, 0, 0, 3);
		c.closes = 1;
		CHECK_EQ(recv_body_all(&c, &ops, &state, buf, 8), 3,
			"a closing client gives a short read");
		CHECK_EQ(recv_body_some(&c, &ops, &state, buf, 8), 0,
			"and then 0");

		set_client(&c, 8, 0, 0, 8);
		c.intr = 3;
		CHECK_EQ(recv_body_all(&c, &ops, &state, buf, 8), 8,
			"EINTR is retried");

		set_client(&c, 8, 0, 0, 8);
		c.fail = 1;
		CHECK_EQ(recv_body_some(&c, &ops, &state, buf, 8), -1,
			"a socket error fails the read");
		CHECK_EQ(c.now, 0, "at once");
		CHECK_EQ(c.giveups, 0, "and is not a give-up");
		CHECK_EQ(recv_body_some(&c, &ops, &state, buf, 0), 0,
			"a read of nothing is not an error");
	}

	printf("\n--- a text upload gives up the CPU every N bytes ---\n");
	{
		static char big[64 * 1024];
		RECV_STATE state = { 0, 0, 0, 0, 0 };

		state.yield_every = RECV_YIELD_BYTES;
		set_client(&c, sizeof(big), 0, 0, sizeof(big));
		CHECK_EQ(recv_body_all(&c, &ops, &state, big, sizeof(big)),
			(int)sizeof(big), "64 KB of a text upload");
		CHECK_EQ(c.yields, 16, "a pause for every 4 KB");
		CHECK_EQ(c.gap_min, RECV_YIELD_BYTES, "never sooner");
		CHECK_EQ(c.gap_max, RECV_YIELD_BYTES, "never later");

		memset(&state, 0, sizeof(state));
		set_client(&c, sizeof(big), 0, 0, sizeof(big));
		CHECK_EQ(recv_body_all(&c, &ops, &state, big, sizeof(big)),
			(int)sizeof(big), "64 KB of any other body");
		CHECK_EQ(c.yields, 0, "no pause at all");
	}

	printf("\n--- the count runs on across chunks ---\n");
	{
		static char big[1000];
		RECV_STATE state = { 0, 0, 0, 0, 0 };
		long got = 0;

		/* A chunked body: no single read reaches 4 KB. */
		state.yield_every = RECV_YIELD_BYTES;
		set_client(&c, 64000, 0, 0, 64000);
		while (got < 64000) {
			int n = recv_body_all(&c, &ops, &state, big,
				sizeof(big));

			if (n <= 0) {
				break;
			}
			got += n;
		}
		CHECK_EQ(got, 64000, "64 chunks of 1000 bytes");
		CHECK(c.yields >= 64000 / (RECV_YIELD_BYTES + RECV_PIECE_MAX),
			"pauses although no chunk is 4 KB");
		CHECK(c.gap_min >= RECV_YIELD_BYTES, "never sooner than 4 KB");
		CHECK(c.gap_max < RECV_YIELD_BYTES + RECV_PIECE_MAX,
			"at most one piece later");
	}

	printf("\n--- the pause counts against no wait limit ---\n");
	{
		static char big[32 * 1024];
		RECV_STATE plain = { 0, 0, 0, 0, 0 };
		RECV_STATE paced = { 0, 0, 0, 0, 0 };
		long waits;

		set_client(&c, 0, 512, 3, sizeof(big));
		CHECK_EQ(recv_body_all(&c, &ops, &plain, big, sizeof(big)),
			(int)sizeof(big), "a slow client, no pause");
		waits = c.now;

		paced.yield_every = RECV_YIELD_BYTES;
		set_client(&c, 0, 512, 3, sizeof(big));
		CHECK_EQ(recv_body_all(&c, &ops, &paced, big, sizeof(big)),
			(int)sizeof(big), "the same client with it");
		CHECK_EQ(c.yields, 8, "which did pause");
		CHECK_EQ(c.now, waits, "the same number of waits");
		CHECK_EQ(paced.waits, plain.waits, "waits unchanged");
		CHECK_EQ(paced.spent, plain.spent, "budget unchanged");
	}

	return mbt_test_summary("TSTBRECV");
}
