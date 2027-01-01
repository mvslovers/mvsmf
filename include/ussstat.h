#ifndef USSSTAT_H
#define USSSTAT_H

/**
 * @file ussstat.h
 * @brief The stat of a single USS file for GET /zosmf/restfiles/fs (issue #596).
 *
 * `GET /zosmf/restfiles/fs?path=<file>` answers one list item for a path that
 * is not a directory. That item used to be found by opening the parent
 * directory and scanning it for the name, with the name copied into a buffer
 * of 60 bytes -- the size of a UFSD 1.x directory entry. A file whose name has
 * 60 characters or more could not be looked up at all and the request ended
 * as 400 "Filename too long", for a file that exists and can be read. With
 * UFSD 2.0 a name has up to 255 characters.
 *
 * The item now comes from one ufs_stat() of the whole path: no parent split,
 * no name buffer, so no limit on the name other than the path's own. What the
 * stat answers, and what each answer means, is decided here, apart from
 * ussapi.c, so the host test can drive the real decision: ussapi.c pulls in
 * the httpd session headers and libufs, neither of which exists on the host.
 * The one service it needs is injected through USS_STAT_OPS; ussapi.c supplies
 * ufs_stat(), the test a scripted one (see test/host/tstussst.c).
 */

/** Longest path UFSD takes, NUL included (UFS_PATH_MAX, one request block). */
#define USS_STAT_PATH_MAX 256

/** The stat found the entry; it is in the caller's buffer. */
#define USS_STAT_OK       0

/** The path names no entry: no slash, or it ends in one. 404 "Path not found". */
#define USS_STAT_NOPATH   1

/** UFSD has no such entry (UFSD_RC_NOFILE, UFSD_RC_NOTDIR). 404 "File not found". */
#define USS_STAT_NOFILE   2

/** The path does not fit one request. 400 "Path too long". */
#define USS_STAT_TOOLONG  3

/** UFSD failed for another reason; the code is in @p *rc and ussapi.c maps it. */
#define USS_STAT_FAILED   4

/** UFSD return code of "no such file or path" (UFSD_RC_NOFILE). */
#define USS_STAT_RC_NOFILE 28

/** UFSD return code of "a component is not a directory" (UFSD_RC_NOTDIR). */
#define USS_STAT_RC_NOTDIR 36

/** UFSD return code of an I/O error (UFSD_RC_IO): a failure no op could name. */
#define USS_STAT_RC_IO     52

/**
 * @brief The service the lookup needs.
 *
 * The instance is read-only -- keep it `static const` in the caller, since
 * MVSMF is link-edited RENT and a writable static would S0C4.
 */
typedef struct uss_stat_ops {
	/**
	 * Stat @p path and fill @p entry (the caller's UFSDLIST, opaque here).
	 * Returns 0, or the UFSD return code of the failure -- never 0 for a
	 * failure (libufs also answers -1 when the request could not be issued).
	 */
	int (*stat)(void *ctx, const char *path, void *entry);
} USS_STAT_OPS;

/**
 * @brief Look up the entry @p path and say what the answer means.
 *
 * @param ctx    Opaque context handed to the op.
 * @param ops    Service table.
 * @param path   The path of the entry, as the client gave it.
 * @param entry  Filled by the stat on USS_STAT_OK, otherwise untouched.
 * @param rc     Out: the UFSD return code of the failure on USS_STAT_FAILED
 *               (never 0 there; a non-UFSD value such as -1 becomes
 *               USS_STAT_RC_IO), otherwise 0.
 * @return one of the USS_STAT_* codes above.
 */
int uss_stat_path(void *ctx, const USS_STAT_OPS *ops, const char *path,
	void *entry, int *rc) asm("UST0001");

/**
 * @brief May a path ufs_diropen() failed on be answered as a single file?
 *
 * The list request tries the path as a directory first. Only "it is not a
 * directory" and "there is no such entry" lead on to the file lookup. Any
 * other answer of UFSD is the answer of the request: a directory the caller
 * may not read has permission bits a stat can still see, and was answered as
 * a file (#607).
 *
 * @param dir_rc ufs_last_rc() after the failed open; 0 or negative when the
 *               library recorded no answer of the server.
 * @return non-zero to look the path up as a file.
 */
int uss_list_as_file(int dir_rc) asm("UST0002");

#endif /* USSSTAT_H */
