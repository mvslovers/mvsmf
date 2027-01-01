/*
 * tstussmk.c - #599, #605: POST /zosmf/restfiles/fs/<path> must never answer
 * 2xx for a file it did not create, or with a mode it did not apply.
 *
 * ufs_fopen() can return NULL without storing a code: it does not send a path
 * of 256 characters or more, and it drops a reply too short to hold a
 * descriptor. ufs_last_rc() then holds what an earlier call left, 0 after a
 * successful one, and the handler mapped 0 to "Success".
 *
 * The test scripts libufs with the stale last_rc a session really carries
 * between calls (0 after a success, 28 after a miss):
 *
 *   1. Total path lengths 249, 251, 252, 255 and 256. Up to 255 the file is
 *      created; 256 is "path too long" with no file. A failure never carries
 *      the code 0 ("Success").
 *   2. A file that exists is "exists" at every length. So does a directory of
 *      that name.
 *   3. A missing parent is "no such file" (28), a parent that is a file
 *      "not a directory" (36); a long path does not hide either.
 *   4. A failure the server reports (read-only, no space) keeps its code.
 *   5. An open that returns a handle carrying an error closes the handle and
 *      keeps the error.
 *   6. An open that answers NULL without a code is an I/O error at every
 *      length, never "path too long" for a path that was sent.
 *   7. A mode is applicable up to 251 characters; without a mode the path
 *      length does not matter here (#605).
 *
 * ====================================================================
 * This test drives the REAL decision: src/ussmkfil.c is #included below.
 * ====================================================================
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/ussmkfil.c"

#define RC_NOFILE 28
#define RC_NOTDIR 36
#define RC_NOSPAC 44
#define RC_ROFS   68

#define NENT      8
#define PATHBUF   400

/* The simulated server and library. */
static char ent_path[NENT][PATHBUF];
static int  ent_isdir[NENT];
static int  nent;
static int  last_rc;         /* what the library stored last */
static int  force_rc;        /* a failure the server answers on an open "w" */
static int  fp_err;          /* error carried by a handle that was opened */
static int  no_code;         /* the open answers NULL and stores nothing */
static int  open_handles;    /* handles not yet closed */
static int  server_calls;

static int  handle;          /* the one handle value */

static void
reset(int stale)
{
	memset(ent_path, 0, sizeof(ent_path));
	memset(ent_isdir, 0, sizeof(ent_isdir));
	nent = 0;
	last_rc = stale;
	force_rc = 0;
	fp_err = 0;
	no_code = 0;
	open_handles = 0;
	server_calls = 0;
}

static void
add(const char *path, int isdir)
{
	strcpy(ent_path[nent], path);
	ent_isdir[nent] = isdir;
	nent++;
}

static int
find(const char *path)
{
	int i;

	for (i = 0; i < nent; i++) {
		if (strcmp(ent_path[i], path) == 0) return i;
	}
	return -1;
}

/* The parent of an absolute path: -1 missing, 0 a file, 1 a directory. */
static int
parent_kind(const char *path)
{
	char par[PATHBUF];
	char *slash;
	int i;

	strcpy(par, path);
	slash = strrchr(par, '/');
	if (slash == par) return 1;                  /* the root */
	*slash = '\0';
	i = find(par);
	if (i < 0) return -1;
	return ent_isdir[i] ? 1 : 0;
}

/* A path of 'total' characters in the directory 'dir'. */
static void
make_path(char *out, const char *dir, int total)
{
	size_t n = strlen(dir);

	memcpy(out, dir, n);
	out[n++] = '/';
	memset(out + n, 'x', (size_t)total - n);
	out[total] = '\0';
}

/* ufs_fopen() of libufs. */
static void *
op_fopen(void *ctx, const char *path, const char *mode)
{
	size_t len = strlen(path);
	int i, pk;

	(void)ctx;

	/* The NULL returns that store nothing. */
	if (len > 255 || no_code) return NULL;

	server_calls++;
	pk = parent_kind(path);
	if (pk < 0) { last_rc = RC_NOFILE; return NULL; }
	if (pk == 0) { last_rc = RC_NOTDIR; return NULL; }
	i = find(path);

	if (mode[0] == 'r') {
		if (i < 0) { last_rc = RC_NOFILE; return NULL; }
		if (ent_isdir[i]) { last_rc = 40; return NULL; }   /* ISDIR */
		last_rc = 0;
		open_handles++;
		return &handle;
	}

	if (force_rc) { last_rc = force_rc; return NULL; }
	if (i >= 0 && ent_isdir[i]) { last_rc = 40; return NULL; }
	if (i < 0) add(path, 0);
	last_rc = 0;
	open_handles++;
	return &handle;
}

static int
op_fp_error(void *ctx, void *fp)
{
	(void)ctx;
	(void)fp;
	return fp_err;
}

static void
op_fclose(void *ctx, void *fp)
{
	(void)ctx;
	(void)fp;
	open_handles--;
}

static int
op_last_rc(void *ctx)
{
	(void)ctx;
	return last_rc;
}

/* ufs_stat(): the path travels alone, up to 255 characters. */
static int
op_stat(void *ctx, const char *path)
{
	int pk;

	(void)ctx;
	if (strlen(path) > 255) return -1;
	server_calls++;
	if (strcmp(path, "/") == 0) { last_rc = 0; return 0; }
	if (find(path) >= 0) { last_rc = 0; return 0; }
	pk = parent_kind(path);
	last_rc = (pk == 0) ? RC_NOTDIR : RC_NOFILE;
	return last_rc;
}

static const USS_MKFIL_OPS ops = {
	op_fopen, op_fp_error, op_fclose, op_last_rc, op_stat
};

static int
create(const char *path, int *rc)
{
	return uss_create_file(NULL, &ops, path, rc);
}

int
main(void)
{
	static const int totals[] = { 249, 251, 252, 255, 256 };
	static const int stales[] = { 0, RC_NOFILE };
	char path[PATHBUF];
	int rc;
	int r;
	int i;
	int st;
	int made;

	/* 1. Lengths, with a stale last_rc of 0 and 28. */
	for (st = 0; st < 2; st++) {
		for (i = 0; i < 5; i++) {
			reset(stales[st]);
			make_path(path, "", totals[i]);
			CHECK_EQ((int)strlen(path), totals[i], "the path has its length");
			r = create(path, &rc);
			made = (find(path) >= 0);

			CHECK_EQ(r == USS_MKFIL_CREATED, made,
				"CREATED if and only if the file is there");
			CHECK(!(r == USS_MKFIL_FAILED && rc == 0),
				"a failure never carries the code of success");
			CHECK_EQ(r, totals[i] <= 255 ? USS_MKFIL_CREATED
				: USS_MKFIL_TOOLONG, "created up to 255, then too long");
			CHECK_EQ(open_handles, 0, "no handle is left open");
		}
	}

	/* The boundary itself. */
	reset(0);
	make_path(path, "", 256);
	CHECK_EQ(create(path, &rc), USS_MKFIL_TOOLONG, "256 is too long");
	CHECK_EQ(rc, 0, "with no UFSD code");
	CHECK_EQ(nent, 0, "and no file");
	CHECK_EQ(server_calls, 0, "the server is not asked");

	/* 2. Existing entries. */
	for (i = 0; i < 4; i++) {
		reset(0);
		make_path(path, "", totals[i]);
		add(path, 0);
		r = create(path, &rc);
		CHECK_EQ(r, USS_MKFIL_EXISTS, "an existing file is reported");
		CHECK_EQ(rc, 0, "with no code");
		CHECK_EQ(nent, 1, "and nothing is added");
		CHECK_EQ(open_handles, 0, "no handle is left open");

		reset(0);
		make_path(path, "", totals[i]);
		add(path, 1);
		r = create(path, &rc);
		CHECK_EQ(r, USS_MKFIL_EXISTS, "an existing directory is reported");
	}

	/* 3. Parents, also at the long end. */
	for (i = 0; i < 4; i++) {
		reset(0);
		make_path(path, "/nodir", totals[i]);
		r = create(path, &rc);
		CHECK_EQ(r, USS_MKFIL_FAILED, "a missing parent fails");
		CHECK_EQ(rc, RC_NOFILE, "with 'no such file'");
		CHECK_EQ(nent, 0, "and no file");

		reset(0);
		add("/afile", 0);
		make_path(path, "/afile", totals[i]);
		r = create(path, &rc);
		CHECK(r == USS_MKFIL_FAILED || r == USS_MKFIL_TOOLONG,
			"a parent that is a file fails");
		CHECK(!(r == USS_MKFIL_FAILED && rc == 0), "never with code 0");
		CHECK_EQ(nent, 1, "and no file is made");
	}

	reset(0);
	add("/afile", 0);
	r = create("/afile/below", &rc);
	CHECK_EQ(r, USS_MKFIL_FAILED, "a short path below a file fails");
	CHECK_EQ(rc, RC_NOTDIR, "with 'not a directory'");

	/* 4. Failures the server reports keep their code. */
	reset(0);
	force_rc = RC_ROFS;
	r = create("/short", &rc);
	CHECK_EQ(r, USS_MKFIL_FAILED, "a read-only file system fails");
	CHECK_EQ(rc, RC_ROFS, "and keeps its code");
	reset(0);
	force_rc = RC_NOSPAC;
	make_path(path, "", 251);
	r = create(path, &rc);
	CHECK_EQ(r, USS_MKFIL_FAILED, "no space fails");
	CHECK_EQ(rc, RC_NOSPAC, "and keeps its code");

	/* 5. An opened handle that carries an error. */
	reset(0);
	fp_err = 40;
	r = create("/short", &rc);
	CHECK_EQ(r, USS_MKFIL_FAILED, "a handle with an error fails");
	CHECK_EQ(rc, 40, "and keeps the error");
	CHECK_EQ(open_handles, 0, "the handle is closed");

	/* 6. NULL without a code: a reply the library could not use. */
	for (st = 0; st < 2; st++) {
		for (i = 0; i < 4; i++) {
			reset(stales[st]);
			no_code = 1;
			make_path(path, "", totals[i]);
			CHECK_EQ(create(path, &rc), USS_MKFIL_FAILED,
				"an open with no answer fails");
			CHECK_EQ(rc, USS_MKFIL_RC_IO, "as an I/O error");
		}
	}

	/* 7. A mode with a long path: refused before anything is created, since
	 * libufs would drop it (file) or refuse the request (directory). Without
	 * a mode the path keeps working up to 255. */
	make_path(path, "", 251);
	CHECK_EQ(uss_mode_fits(path, 1), 1, "a mode fits at 251");
	CHECK_EQ(uss_mode_fits(path, 0), 1, "251 without a mode");
	for (i = 252; i <= 255; i++) {
		make_path(path, "", i);
		CHECK_EQ(uss_mode_fits(path, 1), 0, "no mode from 252 on");
		CHECK_EQ(uss_mode_fits(path, 0), 1,
			"without a mode the create goes on");
	}
	CHECK_EQ(uss_mode_fits("/short", 1), 1, "a short path takes a mode");

	return mbt_test_summary("TSTUSSMK");
}
