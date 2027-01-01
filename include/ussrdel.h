#ifndef USSRDEL_H
#define USSRDEL_H

/**
 * @file ussrdel.h
 * @brief The recursive delete of a USS directory tree (issue #549).
 *
 * DELETE with `X-IBM-Option: recursive` walks the tree depth-first. Only the
 * target is named by its path. Everything below it is named by the open
 * directory that holds it and its name in there (libufs 2.1.0), so what the
 * walk acts on does not change when a directory of the tree, or one above it,
 * is renamed while the walk runs and something else takes its name.
 *
 * No path is built below the target, so the 255 characters of a request do
 * not limit how long the paths in a tree may be. USS_DEL_MAX_DEPTH limits how
 * deep it may be.
 *
 * The walk lives here, apart from ussapi.c, so the host test can drive the
 * real one: ussapi.c pulls in the httpd session headers and libufs, neither of
 * which exists on the host. The services it needs are injected through
 * USS_DEL_OPS; ussapi.c supplies the real ones, the test an in-memory tree
 * (see test/host/tstussdl.c).
 */

/**
 * @brief Directory levels one walk opens at most, the target included.
 *
 * Every level keeps its directory open until the levels below are done, and
 * UFSD has one table of open files for the whole system (256 entries, and 64
 * per session). With the 9 workers HTTPD starts by default, 24 levels each
 * leave that table some room even when every worker deletes such a tree.
 */
#define USS_DEL_MAX_DEPTH 24

/** UFSD return code of a refused access (UFSD_RC_EACCES). */
#define USS_DEL_EACCES 72

/** UFSD return code of an I/O error (UFSD_RC_IO): a failure no op could name. */
#define USS_DEL_IO 52

/** The tree is deeper than USS_DEL_MAX_DEPTH. Not a UFSD return code. */
#define USS_DEL_TOODEEP (-100)

/** The target is the root of a file system. Not a UFSD return code. */
#define USS_DEL_MOUNTPOINT (-101)

/**
 * The inode of the root directory of a UFS file system (UFSD_ROOT_INO). A
 * directory listing and ufs_stat() report it for a mount point, because the
 * root of what is mounted there covers the directory.
 */
#define USS_DEL_ROOT_INODE 2

/**
 * @brief The services the walk needs.
 *
 * Every member is required. The instance is read-only -- keep it
 * `static const` in the caller, since MVSMF is link-edited RENT and a
 * writable static would S0C4.
 *
 * Every return code is a UFSD return code: 0, or the code of the failure
 * (never 0 for a failure -- an op that cannot name one reports UFSD_RC_IO).
 *
 * @p dir is a handle returned by open() or openat(), @p name one entry of
 * that directory. No op follows a link.
 */
typedef struct uss_del_ops {
	/**
	 * The inode of @p path in @p *inode, following links. Returns 0, or the
	 * UFSD return code of the failure.
	 */
	int         (*stat)(void *ctx, const char *path, unsigned *inode);

	/**
	 * Open the directory @p path, the target of the delete. Returns a
	 * handle, or NULL with the UFSD return code of the failure in @p *rc.
	 * A link is not followed.
	 */
	void       *(*open)(void *ctx, const char *path, int *rc);

	/** Open a subdirectory. Returns like open(). */
	void       *(*openat)(void *ctx, const void *dir, const char *name,
		int *rc);

	/**
	 * The next entry of an open directory, or NULL at its end. @p *is_dir is
	 * set to 1 for a directory, 0 for anything else (a file, a link: a link
	 * is removed, never followed), @p *inode to its inode. The name is valid until the next call of
	 * next() on the same handle. "." and ".." are not skipped here; the walk
	 * skips them.
	 */
	const char *(*next)(void *dir, int *is_dir, unsigned *inode);

	/** Close a handle returned by open() or openat(). */
	void        (*close)(void *dir);

	/** Remove a file or link. */
	int         (*removeat)(void *ctx, const void *dir, const char *name);

	/** Remove an empty subdirectory. */
	int         (*rmdirat)(void *ctx, const void *dir, const char *name);

	/** Remove the target, once it is empty. */
	int         (*rmdir)(void *ctx, const char *path);
} USS_DEL_OPS;

/**
 * @brief Remove the directory @p path and everything below it.
 *
 * Nothing on another file system is removed, and nothing at all if a mount
 * point is in the way (#746). So the tree is gone through twice: the first
 * pass only reads it, the second removes.
 *
 * The first pass ends the delete, with nothing removed, when
 * - the target is the root of a file system: USS_DEL_MOUNTPOINT, seen at the
 *   inode of its "." entry, which a listing returns first;
 * - a file system is mounted below the target: openat() answers
 *   UFSD_RC_XDEV there;
 * - a subdirectory lies below level USS_DEL_MAX_DEPTH (the target is level 1):
 *   USS_DEL_TOODEEP, before it is opened;
 * - a directory cannot be opened for any other reason than
 *   USS_DEL_EACCES. One that may not be read is passed over: the second pass
 *   cannot list it either, so nothing below it is removed.
 *
 * The second pass goes depth-first: files and links with removeat(),
 * subdirectories by descending and rmdirat() once they are empty, and at last
 * rmdir() of the target. It stops at the first failure and goes no further --
 * what was removed before it stays removed. An entry that is no longer what
 * the listing said it was fails like any other; it is not looked at a second
 * time. It checks the same things as the first pass, so a file system mounted
 * while the delete runs is not entered either.
 *
 * A directory open() or openat() refuses with USS_DEL_EACCES is tried with
 * rmdir() or rmdirat(): an empty one goes that way. If that fails, the walk
 * returns USS_DEL_EACCES.
 *
 * Stack: one small frame per level, at most USS_DEL_MAX_DEPTH of them.
 *
 * @param ctx   Opaque context handed to every op.
 * @param ops   Service table.
 * @param path  The directory.
 * @return 0 when the directory is gone, otherwise the UFSD return code of the
 *         failure that stopped the walk, USS_DEL_TOODEEP or
 *         USS_DEL_MOUNTPOINT.
 */
int uss_delete_tree(void *ctx, const USS_DEL_OPS *ops, const char *path)
	asm("USD0001");

/**
 * @brief Whether @p path is a mount point (or "/").
 *
 * For the caller whose remove() was refused before it could be told that the
 * path is a directory: UFSD answers the remove of a file system's root with
 * "invalid", not "is a directory".
 *
 * @return 1 if it is, 0 if it is not or stat() fails.
 */
int uss_delete_is_mount(void *ctx, const USS_DEL_OPS *ops, const char *path)
	asm("USD0003");

/**
 * @brief Does @p path end in "." or ".."?
 *
 * Slashes behind the last name are ignored. Such a path names a directory by
 * way of another one, and "." and ".." cannot be removed, so a delete refuses
 * it before it does anything. HTTPD refuses such a path before that.
 *
 * @return 1 if it does, 0 if not.
 */
int uss_del_dot_target(const char *path) asm("USD0002");

#endif /* USSRDEL_H */
