/*
 * ussmkfil.c - create an empty USS file (issue #599).
 *
 * See include/ussmkfil.h for why this is its own TU.
 *
 * Portable C on purpose: no httpd headers, no libufs, no statics. The host
 * test #includes it (test/host/tstussmk.c) so the decision it drives is the
 * one that runs on MVS, not a copy of it.
 */

#include <string.h>

#include "ussmkfil.h"

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_create_file'");
#endif
int
uss_create_file(void *ctx, const USS_MKFIL_OPS *ops, const char *path,
	int *rc)
{
	void *fp;
	int urc;

	*rc = 0;

	// ufs_fopen "w" would truncate: look first.
	fp = ops->fopen(ctx, path, "r");
	if (fp) {
		ops->fclose(ctx, fp);
		return USS_MKFIL_EXISTS;
	}

	fp = ops->fopen(ctx, path, "w");
	if (!fp) {
		*rc = ops->last_rc(ctx);
		return USS_MKFIL_FAILED;
	}
	urc = ops->fp_error(ctx, fp);
	ops->fclose(ctx, fp);
	if (urc != 0) {
		*rc = urc;
		return USS_MKFIL_FAILED;
	}
	return USS_MKFIL_CREATED;
}
