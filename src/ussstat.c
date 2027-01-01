/*
 * ussstat.c - the stat of a single USS file (issue #596).
 *
 * See include/ussstat.h for why this is its own TU.
 *
 * Portable C on purpose: no httpd headers, no libufs, no statics. The host
 * test #includes it (test/host/tstussst.c) so the decision it drives is the
 * one that runs on MVS, not a copy of it.
 */

#include <string.h>

#include "ussstat.h"

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_stat_path'");
#endif
int
uss_stat_path(void *ctx, const USS_STAT_OPS *ops, const char *path,
	void *entry, int *rc)
{
	size_t plen = strlen(path);
	int urc;

	*rc = 0;

	// A path with no name to look for: no slash at all, or one at the end.
	// The directory case has been answered before this is called, so this is
	// a request that cannot be a file.
	if (plen == 0 || strchr(path, '/') == NULL || path[plen - 1] == '/') {
		return USS_STAT_NOPATH;
	}

	// UFSD takes a path of at most 255 characters. Longer is refused here:
	// handing it on would only have the library turn it into an anonymous
	// "invalid", which is not what the client did wrong.
	if (plen >= USS_STAT_PATH_MAX) {
		return USS_STAT_TOOLONG;
	}

	urc = ops->stat(ctx, path, entry);
	if (urc == 0) {
		return USS_STAT_OK;
	}

	// The two answers that mean "there is no such entry". A path that runs
	// through a file (NOTDIR) names nothing either. Anything else is not the
	// client's doing and keeps its code for the caller's table; a value that
	// is not a UFSD code at all (-1: the request never went out) is an I/O
	// failure.
	if (urc == USS_STAT_RC_NOFILE || urc == USS_STAT_RC_NOTDIR) {
		return USS_STAT_NOFILE;
	}

	*rc = (urc > 0) ? urc : USS_STAT_RC_IO;
	return USS_STAT_FAILED;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_list_as_file'");
#endif
int
uss_list_as_file(int dir_rc)
{
	return dir_rc <= 0 || dir_rc == USS_STAT_RC_NOTDIR
		|| dir_rc == USS_STAT_RC_NOFILE;
}
