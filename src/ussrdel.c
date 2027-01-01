/*
 * ussrdel.c - the recursive delete of a USS directory tree (issue #549).
 *
 * See include/ussrdel.h for why this is its own TU.
 *
 * Portable C on purpose: no httpd headers, no libufs, no statics. The host
 * test #includes it (test/host/tstussdl.c) so the walk it drives is the one
 * that runs on MVS, not a copy of it.
 */

#include <string.h>

#include "ussrdel.h"

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_del_entries'");
#endif
/* Remove everything in the open directory @p dir, which is level @p depth. */
static int
uss_del_entries(void *ctx, const USS_DEL_OPS *ops, void *dir, int depth)
{
	void *sub;
	const char *name;
	int is_dir;
	int rc = 0;

	while (rc == 0 && (name = ops->next(dir, &is_dir)) != NULL) {
		if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) {
			continue;
		}

		if (!is_dir) {
			rc = ops->removeat(ctx, dir, name);
			continue;
		}

		if (depth >= USS_DEL_MAX_DEPTH) {
			rc = USS_DEL_TOODEEP;
			continue;
		}

		sub = ops->openat(ctx, dir, name, &rc);
		if (!sub) {
			// A directory that may not be read can still be removed
			// when it is empty (#607), as the target below.
			if (rc == USS_DEL_EACCES &&
				ops->rmdirat(ctx, dir, name) == 0) {
				rc = 0;
			} else if (rc == 0) {
				rc = USS_DEL_IO;
			}
			continue;
		}

		rc = uss_del_entries(ctx, ops, sub, depth + 1);
		ops->close(sub);
		if (rc == 0) {
			rc = ops->rmdirat(ctx, dir, name);
		}
	}

	return rc;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_delete_tree'");
#endif
int
uss_delete_tree(void *ctx, const USS_DEL_OPS *ops, const char *path)
{
	void *dir;
	int rc = 0;

	dir = ops->open(ctx, path, &rc);
	if (!dir) {
		// A directory that may not be read can still be removed when it
		// is empty: rmdir() asks about the directory above it, not about
		// this one (#607). With entries in it rmdir() fails, and the
		// refusal of the open is the answer.
		if (rc == USS_DEL_EACCES && ops->rmdir(ctx, path) == 0) {
			return 0;
		}
		return rc ? rc : USS_DEL_IO;
	}

	rc = uss_del_entries(ctx, ops, dir, 1);
	ops->close(dir);
	if (rc != 0) {
		return rc;
	}
	return ops->rmdir(ctx, path);
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_del_dot_target'");
#endif
int
uss_del_dot_target(const char *path)
{
	size_t end = strlen(path);
	size_t start;

	while (end > 0 && path[end - 1] == '/') {
		end--;
	}
	start = end;
	while (start > 0 && path[start - 1] != '/') {
		start--;
	}

	return (end - start == 1 && path[start] == '.') ||
		(end - start == 2 && path[start] == '.' && path[start + 1] == '.');
}
