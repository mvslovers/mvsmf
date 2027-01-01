#ifndef USSRDEL_H
#define USSRDEL_H

/**
 * @file ussrdel.h
 * @brief The recursive delete of a USS directory tree (issue #549).
 *
 * DELETE with `X-IBM-Option: recursive` walks the tree depth-first and builds
 * each child's path as "<directory>/<name>". Every path handed to UFSD has to
 * fit one request block: 255 characters and the NUL. A path that is longer
 * must stop the delete -- cut to fit, it names a different entry (or none),
 * and the walk would remove or descend into that one instead of the entry it
 * listed.
 *
 * The walk lives here, apart from ussapi.c, so the host test can drive the
 * real one: ussapi.c pulls in the httpd session headers and libufs, neither of
 * which exists on the host. The services it needs are injected through
 * USS_DEL_OPS; ussapi.c supplies the real ones, the test an in-memory tree
 * (see test/host/tstussdl.c).
 */

/** Size of the buffer a path is built in, NUL included (UFS_PATH_MAX). */
#define USS_DEL_PATH_MAX 256

/** UFSD return code of a refused access (UFSD_RC_EACCES). */
#define USS_DEL_EACCES 72

/** UFSD return code of an I/O error (UFSD_RC_IO): a failure no op could name. */
#define USS_DEL_IO 52

/** UFSD return code of a name or path too long for a request (UFSD_RC_NAMETOOLONG). */
#define USS_DEL_NAMETOOLONG 64

/**
 * @brief The services the walk needs.
 *
 * Every member is required. The instance is read-only -- keep it
 * `static const` in the caller, since MVSMF is link-edited RENT and a
 * writable static would S0C4.
 *
 * Every return code is a UFSD return code: 0, or the code of the failure
 * (never 0 for a failure -- an op that cannot name one reports UFSD_RC_IO).
 */
typedef struct uss_del_ops {
	/**
	 * Open the directory @p path for reading. Returns a handle, or NULL with
	 * the UFSD return code of the failure in @p *rc.
	 */
	void       *(*open)(void *ctx, const char *path, int *rc);

	/**
	 * The next entry of an open directory, or NULL at its end. @p *is_dir is
	 * set to 1 for a directory, 0 for anything else (a file, a link: a link
	 * is removed, never followed). The name is valid until the next call.
	 * "." and ".." are not skipped here; the walk skips them.
	 */
	const char *(*next)(void *dir, int *is_dir);

	/** Close a handle returned by open(). */
	void        (*close)(void *dir);

	/** Remove a file or link. */
	int         (*remove)(void *ctx, const char *path);

	/** Remove an empty directory. */
	int         (*rmdir)(void *ctx, const char *path);
} USS_DEL_OPS;

/**
 * @brief Remove the directory @p path and everything below it.
 *
 * Depth-first: files and links with remove(), subdirectories by descending,
 * then rmdir() of the directory once it is empty. Stops at the first failure
 * and goes no further -- what was removed before it stays removed.
 *
 * A child path of USS_DEL_PATH_MAX characters or more stops the walk with
 * USS_DEL_NAMETOOLONG before anything is done to that entry. Entries listed
 * before it in the same directory, and in directories finished before, have
 * already been removed.
 *
 * A directory open() refuses with USS_DEL_EACCES is tried with rmdir(): an
 * empty one goes that way. If that fails, the walk returns USS_DEL_EACCES.
 *
 * Stack: one buffer of USS_DEL_PATH_MAX bytes per level, and a path of at
 * most 255 characters holds at most 127 levels ("/a/a/a/..."), so about
 * 127 * (256 + frame) bytes, 40 KB at the outside. Each level also keeps its
 * directory open until the level below has finished.
 *
 * @param ctx   Opaque context handed to every op.
 * @param ops   Service table.
 * @param path  The directory; at most USS_DEL_PATH_MAX - 1 characters.
 * @return 0 when the directory is gone, otherwise the UFSD return code of the
 *         failure that stopped the walk.
 */
int uss_delete_tree(void *ctx, const USS_DEL_OPS *ops, const char *path)
	asm("USD0001");

#endif /* USSRDEL_H */
