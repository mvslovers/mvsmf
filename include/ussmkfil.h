#ifndef USSMKFIL_H
#define USSMKFIL_H

/**
 * @file ussmkfil.h
 * @brief Creating an empty USS file for POST /zosmf/restfiles/fs (issue #599).
 *
 * ussCreateHandler() made a file by ufs_fopen(path, "w") and read the reason
 * for a NULL from ufs_last_rc(). libufs has NULL returns that never reach the
 * server and so store no code: an open whose request does not fit one request
 * block. With libufs 1.x that is a path of 252 characters or more (the open
 * request carries a 4-byte mode ahead of the path), with libufs 2.0 one of 256.
 * last_rc then still holds what an earlier call left, and 0 after a successful
 * one; the handler mapped 0 to "Success" and answered 200 with rc 8 and no
 * file. Directories were not affected: ufs_mkdir() has no mode and takes 255.
 *
 * What the open's answer means is decided here, apart from ussapi.c, so the
 * host test can drive the real decision: ussapi.c pulls in the httpd session
 * headers and libufs, neither of which exists on the host. The libufs calls
 * come in through USS_MKFIL_OPS; ussapi.c supplies the real ones, the test a
 * scripted libufs (see test/host/tstussmk.c).
 */

/** The file was created (and closed again). */
#define USS_MKFIL_CREATED  0

/** An entry of that name is there already. 400 "File or directory already exists". */
#define USS_MKFIL_EXISTS   1

/** The path does not fit one request. 400 "Path name too long". */
#define USS_MKFIL_TOOLONG  2

/** UFSD failed; the code is in @p *rc (never 0) and ussapi.c maps it. */
#define USS_MKFIL_FAILED   3

/** Longest path UFSD takes, NUL included (UFS_PATH_MAX, one request block). */
#define USS_MKFIL_PATH_MAX 256

/**
 * Longest path a libufs 1.x ufs_fopen() sends, in characters: the request is
 * 256 bytes, of which 4 are the mode and 1 the NUL. A longer path is not sent
 * and the library stores no code.
 */
#define USS_MKFIL_OPEN_MAX 251

/** UFSD return code of "no such file or path" (UFSD_RC_NOFILE). */
#define USS_MKFIL_RC_NOFILE 28

/** UFSD return code of "a component is not a directory" (UFSD_RC_NOTDIR). */
#define USS_MKFIL_RC_NOTDIR 36

/** UFSD return code of an I/O error (UFSD_RC_IO): a failure no op could name. */
#define USS_MKFIL_RC_IO     52

/**
 * @brief The libufs services the create needs.
 *
 * The instance is read-only -- keep it `static const` in the caller, since
 * MVSMF is link-edited RENT and a writable static would S0C4. A handle is
 * opaque here.
 */
typedef struct uss_mkfil_ops {
	/** ufs_fopen(): the handle, or NULL. */
	void *(*fopen)(void *ctx, const char *path, const char *mode);
	/** The error carried by an opened handle (fp->error), 0 for none. */
	int   (*fp_error)(void *ctx, void *fp);
	/** ufs_fclose(). */
	void  (*fclose)(void *ctx, void *fp);
	/** ufs_last_rc(): the code of the last call that reached the server. */
	int   (*last_rc)(void *ctx);
	/** ufs_stat() of @p path: 0, or the UFSD return code (-1: not issued). */
	int   (*stat)(void *ctx, const char *path);
} USS_MKFIL_OPS;

/**
 * @brief Create the empty file @p path and say what happened.
 *
 * @param ctx   Opaque context handed to the ops.
 * @param ops   Service table.
 * @param path  Absolute path, at most 255 characters.
 * @param rc    Out: the UFSD return code on USS_MKFIL_FAILED (never 0),
 *              otherwise 0.
 * @return one of the USS_MKFIL_* codes above.
 */
int uss_create_file(void *ctx, const USS_MKFIL_OPS *ops, const char *path,
	int *rc) asm("UMK0001");

#endif /* USSMKFIL_H */
