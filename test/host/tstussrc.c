/*
 * tstussrc.c - #607: the return codes of UFSD 2.0 are answered, not reported
 * as "500 Unknown UFSD error".
 *
 * ====================================================================
 * This test drives the REAL table: src/ussrc.c is #included below.
 * ====================================================================
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/ussrc.c"

static void
answer(int rc, int http, int category, const char *message)
{
	CHECK_EQ(ufsd_rc_to_http(rc), http, message);
	CHECK_EQ(ufsd_rc_to_category(rc), category, message);
	CHECK_EQ(strcmp(ufsd_rc_message(rc), message), 0, message);
}

int
main(void)
{
	/* A refused access, the status of a refused data set (#228). */
	answer(UFSD_RC_EACCES, 500, 4, "Permission denied");
	answer(UFSD_RC_PERM,   500, 4, "Operation not permitted");

	/* The other codes libufs 1.x did not have. */
	answer(UFSD_RC_BUSY,       400, 4, "Resource is in use");
	answer(UFSD_RC_LOOP,       400, 2, "Too many levels of symbolic links");
	answer(UFSD_RC_XDEV,       400, 2, "Not the same file system");
	answer(UFSD_RC_MLINK,      500, 8, "Too many links");
	answer(UFSD_RC_WOULDBLOCK, 503, 8, "Resource is locked");

	/* The rows that were there stay as they were. */
	answer(UFSD_RC_NOFILE,      404, 6, "File or directory not found");
	answer(UFSD_RC_EXIST,       400, 4, "File or directory already exists");
	answer(UFSD_RC_NOTDIR,      400, 2, "Not a directory");
	answer(UFSD_RC_ISDIR,       400, 2, "Is a directory");
	answer(UFSD_RC_NOSPACE,     500, 8, "No space left on device");
	answer(UFSD_RC_NOINODES,    500, 8, "No inodes available");
	answer(UFSD_RC_IO,          500, 10, "I/O error");
	answer(UFSD_RC_BADFD,       500, 10, "Bad file descriptor");
	answer(UFSD_RC_NOTEMPTY,    400, 4, "Directory not empty");
	answer(UFSD_RC_NAMETOOLONG, 400, 2, "Path name too long");
	answer(UFSD_RC_ROFS,        400, 4, "Read-only file system");

	/* A code nobody knows, and libufs' "the request never went out". */
	answer(999, 500, 10, "Unknown UFSD error");
	answer(-1,  500, 10, "Unknown UFSD error");

	return mbt_test_summary("TSTUSSRC");
}
