#ifndef USSMKFIL_H
#define USSMKFIL_H

/**
 * @file ussmkfil.h
 * @brief The create decisions of POST /zosmf/restfiles/fs (issues #599, #605).
 *
 * ussCreateHandler() made a file by ufs_fopen(path, "w") and read the reason
 * for a NULL from ufs_last_rc(). libufs has NULL returns that store no code: a
 * path of 256 characters or more, which is not sent at all, and a reply too
 * short to hold a descriptor. last_rc then still holds what an earlier call
 * left, and 0 after a successful one; the handler mapped 0 to "Success" and
 * answered 200 with rc 8 and no file.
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

/** Longest path that still takes permission bits: libufs sends them in the
 * same request block, 4 bytes beside the path and its NUL. */
#define USS_MKFIL_MODE_PATH_MAX 251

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

/**
 * @brief Can @p path be created with the "mode" the client asked for?
 *
 * Applies to a file and a directory alike. libufs drops the bits of a file at
 * a longer path without an error, and refuses the directory as an invalid
 * request, so the caller asks before it creates anything.
 *
 * @param path     Absolute path.
 * @param has_mode Non-zero if a mode is to be applied.
 * @return 1 if the create may go on, 0 if the mode cannot be applied.
 */
int uss_mode_fits(const char *path, int has_mode) asm("UMK0002");

#endif /* USSMKFIL_H */
