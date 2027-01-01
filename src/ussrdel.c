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

/*
 * Go through the open directory @p dir, which is level @p depth. With
 * @p removing 0 the tree is only read, to find what refuses the delete before
 * anything is gone; with 1 everything in it is removed.
 */
#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_del_entries'");
#endif
static int
uss_del_entries(void *ctx, const USS_DEL_OPS *ops, void *dir, int depth,
	int removing)
{
	void *sub;
	const char *name;
	unsigned inode;
	int is_dir;
	int rc = 0;

	while (rc == 0 && (name = ops->next(dir, &is_dir, &inode)) != NULL) {
		// "." comes first in a listing. The target is looked at here, on
		// the handle the walk acts on, not by its path again.
		if (depth == 1 && strcmp(name, ".") == 0 &&
			inode == USS_DEL_ROOT_INODE) {
			rc = USS_DEL_MOUNTPOINT;
			continue;
		}
		if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) {
			continue;
		}

		if (!is_dir) {
			if (removing) {
				rc = ops->removeat(ctx, dir, name);
			}
			continue;
		}

		if (depth >= USS_DEL_MAX_DEPTH) {
			rc = USS_DEL_TOODEEP;
			continue;
		}

		// A mount point is refused here (UFSD_RC_XDEV), so neither pass
		// ever gets onto what is mounted there.
		sub = ops->openat(ctx, dir, name, &rc);
		if (!sub) {
			// A directory that may not be read is not looked into.
			// It can still be removed when it is empty (#607), as
			// the target below.
			if (rc == USS_DEL_EACCES && (!removing ||
				ops->rmdirat(ctx, dir, name) == 0)) {
				rc = 0;
			} else if (rc == 0) {
				rc = USS_DEL_IO;
			}
			continue;
		}

		rc = uss_del_entries(ctx, ops, sub, depth + 1, removing);
		ops->close(sub);
		if (rc == 0 && removing) {
			rc = ops->rmdirat(ctx, dir, name);
		}
	}

	return rc;
}

/* One pass over the tree: see uss_del_entries() for @p removing. */
#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_del_pass'");
#endif
static int
uss_del_pass(void *ctx, const USS_DEL_OPS *ops, const char *path, int removing)
{
	void *dir;
	int rc = 0;

	dir = ops->open(ctx, path, &rc);
	if (!dir) {
		// A directory that may not be read can still be removed when it
		// is empty: rmdir() asks about the directory above it, not about
		// this one (#607). With entries in it rmdir() fails, and the
		// refusal of the open is the answer.
		if (rc == USS_DEL_EACCES && (!removing ||
			ops->rmdir(ctx, path) == 0)) {
			return 0;
		}
		return rc ? rc : USS_DEL_IO;
	}

	rc = uss_del_entries(ctx, ops, dir, 1, removing);
	ops->close(dir);
	if (rc != 0 || !removing) {
		return rc;
	}
	return ops->rmdir(ctx, path);
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_delete_tree'");
#endif
int
uss_delete_tree(void *ctx, const USS_DEL_OPS *ops, const char *path)
{
	int rc;

	rc = uss_del_pass(ctx, ops, path, 0);
	if (rc != 0) {
		return rc;
	}
	return uss_del_pass(ctx, ops, path, 1);
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_delete_is_mount'");
#endif
int
uss_delete_is_mount(void *ctx, const USS_DEL_OPS *ops, const char *path)
{
	unsigned inode = 0;

	return ops->stat(ctx, path, &inode) == 0 && inode == USS_DEL_ROOT_INODE;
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
