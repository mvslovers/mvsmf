/*
 * tstussmd.c - #731: POST /zosmf/restfiles/fs/<path> must not answer a "mode"
 * it cannot read like a request without one.
 *
 * "0600" and 600 created a world-readable file with 201, nine blanks created
 * one with -rwxrwxrwx.
 *
 * ====================================================================
 * This test drives the REAL reader: src/ussmode.c is #included below.
 * ====================================================================
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/ussmode.c"

#define UNTOUCHED 07777u

/* The result for a body, and the bits it left in *perm. */
static unsigned int perm;

static int
mode_of(const char *body)
{
	perm = UNTOUCHED;
	return uss_body_mode(body, &perm);
}

static void
readable(const char *body, unsigned int want)
{
	CHECK_EQ(mode_of(body), USS_MODE_SET, body);
	CHECK_EQ((int)perm, (int)want, body);
}

static void
refused(const char *body)
{
	CHECK_EQ(mode_of(body), USS_MODE_BAD, body);
	CHECK_EQ((int)perm, (int)UNTOUCHED, body);
}

static void
absent(const char *body)
{
	CHECK_EQ(mode_of(body), USS_MODE_NONE, body);
	CHECK_EQ((int)perm, (int)UNTOUCHED, body);
}

int
main(void)
{
	/* Readable: every position on its own, all, none. */
	readable("{\"type\":\"file\",\"mode\":\"rw-------\"}", 0600);
	readable("{\"mode\":\"rwxr-xr-x\",\"type\":\"dir\"}", 0755);
	readable("{\"mode\":\"rwxrwxrwx\"}", 0777);
	readable("{\"mode\":\"---------\"}", 0);
	readable("{\"mode\":\"r--------\"}", 0400);
	readable("{\"mode\":\"-w-------\"}", 0200);
	readable("{\"mode\":\"--x------\"}", 0100);
	readable("{\"mode\":\"--------x\"}", 0001);
	readable("{ \"mode\" :\t\"rw-r-----\" }", 0640);
	readable("{\"mode\"\r\n:\r\n\"rw-------\"}", 0600);

	/* The letters count in either case: IBM's file example is uppercase. */
	readable("{\"type\":\"file\",\"mode\":\"RWXRW-RW-\"}", 0766);
	readable("{\"mode\":\"RW-------\"}", 0600);
	readable("{\"mode\":\"rWxR-xr-X\"}", 0755);

	/* The strings of the issue. */
	refused("{\"type\":\"file\",\"mode\":\"0600\"}");
	refused("{\"type\":\"file\",\"mode\":\"drwx------\"}");
	refused("{\"type\":\"file\",\"mode\":\"         \"}");

	/* Wrong length, also longer than any buffer. */
	refused("{\"mode\":\"\"}");
	refused("{\"mode\":\"rw------\"}");
	refused("{\"mode\":\"rw-------x\"}");
	refused("{\"mode\":\"rw-------rw-------rw-------\"}");

	/* Nine characters, but not r, w, x or - at their positions. */
	refused("{\"mode\":\"wr-------\"}");
	refused("{\"mode\":\"rrr------\"}");
	refused("{\"mode\":\"rws------\"}");
	refused("{\"mode\":\"rwxrwxrwt\"}");
	refused("{\"mode\":\"WR-------\"}");
	refused("{\"mode\":\"--R------\"}");
	refused("{\"mode\":\"RWXRWXRWT\"}");
	refused("{\"mode\":\"rw- --- -\"}");
	refused("{\"mode\":\"rw-----\\\"\"}");

	/* Not a string. */
	refused("{\"type\":\"file\",\"mode\":600}");
	refused("{\"type\":\"file\",\"mode\":null}");
	refused("{\"mode\":true}");
	refused("{\"mode\":[\"rw-------\"]}");
	refused("{\"mode\":{\"u\":\"rw-\"}}");

	/* Cut off. */
	refused("{\"mode\":\"rw-------");
	refused("{\"mode\":\"rw-");
	refused("{\"mode\":");

	/* No "mode": as before. */
	absent("{\"type\":\"file\"}");
	absent("{}");
	absent("");
	absent("{\"type\":\"file\",\"Mode\":\"0600\"}");
	absent("{\"type\":\"file\",\"modes\":\"0600\"}");
	absent("{\"type\":\"file\",\"note\":\"mode\"}");

	/* The word as a value does not hide the key behind it. */
	refused("{\"note\":\"mode\",\"mode\":\"0600\"}");
	readable("{\"note\":\"mode\",\"mode\":\"rw-------\"}", 0600);

	return mbt_test_summary("TSTUSSMD");
}
