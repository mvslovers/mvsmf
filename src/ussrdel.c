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
__asm__("\n&FUNC    SETC 'uss_delete_tree'");
#endif
int
uss_delete_tree(void *ctx, const USS_DEL_OPS *ops, const char *path)
{
	char fullpath[USS_DEL_PATH_MAX];
	void *dir;
	const char *name;
	size_t plen = strlen(path);
	size_t nlen;
	int is_dir;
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

	while ((name = ops->next(dir, &is_dir)) != NULL) {
		if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) {
			continue;
		}

		// The path must fit with its NUL. A cut path names some other entry,
		// or none; nothing is done to it, nor to anything after it.
		nlen = strlen(name);
		if (plen + 1 + nlen >= sizeof(fullpath)) {
			rc = USS_DEL_NAMETOOLONG;
			break;
		}
		memcpy(fullpath, path, plen);
		fullpath[plen] = '/';
		memcpy(fullpath + plen + 1, name, nlen + 1);

		if (is_dir) {
			rc = uss_delete_tree(ctx, ops, fullpath);
		} else {
			rc = ops->remove(ctx, fullpath);
		}
		if (rc != 0) {
			break;
		}
	}

	ops->close(dir);
	if (rc != 0) {
		return rc;
	}
	return ops->rmdir(ctx, path);
}
