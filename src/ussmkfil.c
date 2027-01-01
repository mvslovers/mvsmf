/*
 * ussmkfil.c - the create decisions of USS files (issues #599, #605).
 *
 * See include/ussmkfil.h for why this is its own TU.
 *
 * Portable C on purpose: no httpd headers, no libufs, no statics. The host
 * test #includes it (test/host/tstussmk.c) so the decision it drives is the
 * one that runs on MVS, not a copy of it.
 */

#include <string.h>

#include "ussmkfil.h"

// The code of a failed op as a UFSD return code that is never 0: 0 would be
// read as success further on, and a negative one is libufs saying the request
// never went out.
static int
failure_rc(int urc)
{
	return (urc > 0) ? urc : USS_MKFIL_RC_IO;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_create_file'");
#endif
int
uss_create_file(void *ctx, const USS_MKFIL_OPS *ops, const char *path,
	int *rc)
{
	char parent[USS_MKFIL_PATH_MAX];
	size_t plen = strlen(path);
	const char *slash;
	void *fp;
	int urc;

	*rc = 0;

	// UFSD takes a path of at most 255 characters.
	if (plen >= USS_MKFIL_PATH_MAX) {
		return USS_MKFIL_TOOLONG;
	}

	// Is there an entry already? ufs_fopen "w" would truncate a file, and
	// the answer must not depend on how long the path is: ufs_stat() sends
	// the path alone and takes all 255 characters, an open of "r" does not.
	// A path that runs through a file (NOTDIR) names nothing either; the
	// open reports that one below.
	urc = ops->stat(ctx, path);
	if (urc == 0) {
		return USS_MKFIL_EXISTS;
	}
	if (urc != USS_MKFIL_RC_NOFILE && urc != USS_MKFIL_RC_NOTDIR) {
		*rc = failure_rc(urc);
		return USS_MKFIL_FAILED;
	}

	// ufs_last_rc() is the code of the last call that reached the server,
	// and a ufs_fopen() that cannot send its request returns NULL without
	// storing one (see ussmkfil.h). The code left by the stat above is a
	// "not found", which is not the open's answer either. Look up the parent
	// directory, which the open needs anyway: a missing parent is the same
	// "no such file" the server would answer, and a stat that succeeds leaves
	// the library at 0, so a NULL with 0 after the open is exactly an open
	// that never went out.
	slash = strrchr(path, '/');
	if (slash == NULL) {
		// Not an absolute path: there is no parent to create it in.
		*rc = USS_MKFIL_RC_NOFILE;
		return USS_MKFIL_FAILED;
	}
	if (slash == path) {
		parent[0] = '/';
		parent[1] = '\0';
	} else {
		memcpy(parent, path, (size_t)(slash - path));
		parent[slash - path] = '\0';
	}
	urc = ops->stat(ctx, parent);
	if (urc != 0) {
		*rc = failure_rc(urc);
		return USS_MKFIL_FAILED;
	}

	fp = ops->fopen(ctx, path, "w");
	if (!fp) {
		urc = ops->last_rc(ctx);
		if (urc > 0) {
			*rc = urc;
			return USS_MKFIL_FAILED;
		}
		// Nothing came back from the server, or a reply the library
		// could not use.
		*rc = USS_MKFIL_RC_IO;
		return USS_MKFIL_FAILED;
	}
	urc = ops->fp_error(ctx, fp);
	ops->fclose(ctx, fp);
	if (urc != 0) {
		*rc = failure_rc(urc);
		return USS_MKFIL_FAILED;
	}
	return USS_MKFIL_CREATED;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_mode_fits'");
#endif
int
uss_mode_fits(const char *path, int has_mode)
{
	return !has_mode || strlen(path) <= USS_MKFIL_MODE_PATH_MAX;
}
