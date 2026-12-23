/*
 * tstussmk.c - #599: POST /zosmf/restfiles/fs/<path> with {"type":"file"} must
 * never answer 2xx for a file it did not create.
 *
 * At a path of 252 to 255 characters the handler answered 200 with
 * {"rc":8,"category":10,"message":"Success"} and no file. ufs_fopen() of
 * libufs 1.x does not send a path that does not fit its request (4-byte mode,
 * path, NUL in 256 bytes: 251 characters at most), returns NULL and stores no
 * code; ufs_last_rc() then held 0 and the handler mapped 0 to "Success".
 * libufs 2.0 sends a longer path in a short form and fails the same way from
 * 256 on. Directories were never affected.
 *
 * The test scripts both libufs generations, each with the stale last_rc a
 * session really carries between calls (0 after a success, 28 after a miss):
 *
 *   1. Total path lengths 249, 251, 252, 255 and 256. A file is created or
 *      the answer is "path too long" with no file; a failure never carries
 *      the code 0 ("Success"). libufs 2.0 creates up to 255, libufs 1.x up to
 *      251 and says "too long" above; 256 is refused by both.
 *   2. A file that exists is "exists" at every length, in both generations.
 *      So does a directory of that name.
 *   3. A missing parent is "no such file" (28), a parent that is a file
 *      "not a directory" (36); a long path does not hide either.
 *   4. A failure the server reports (read-only, no space) keeps its code.
 *   5. An open that returns a handle carrying an error closes the handle and
 *      keeps the error.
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

#define LIBUFS_1X 1
#define LIBUFS_20 2

/* The simulated server and library. */
static char ent_path[NENT][PATHBUF];
static int  ent_isdir[NENT];
static int  nent;
static int  libufs;          /* LIBUFS_1X or LIBUFS_20 */
static int  last_rc;         /* what the library stored last */
static int  force_rc;        /* a failure the server answers on an open "w" */
static int  fp_err;          /* error carried by a handle that was opened */
static int  open_handles;    /* handles not yet closed */
static int  server_calls;

static int  handle;          /* the one handle value */

static void
reset(int lib, int stale)
{
	memset(ent_path, 0, sizeof(ent_path));
	memset(ent_isdir, 0, sizeof(ent_isdir));
	nent = 0;
	libufs = lib;
	last_rc = stale;
	force_rc = 0;
	fp_err = 0;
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

/* ufs_fopen() of the library generation under test. */
static void *
op_fopen(void *ctx, const char *path, const char *mode)
{
	size_t len = strlen(path);
	int i, pk;

	(void)ctx;

	/* The NULL returns that never reach the server and store nothing. */
	if (libufs == LIBUFS_1X && len > (size_t)USS_MKFIL_OPEN_MAX) return NULL;
	if (libufs == LIBUFS_20 && len > 255) return NULL;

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

/* ufs_stat(): the path travels alone, up to 255 characters, in both. */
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
	int rc, r, i, s, lib, made, expect_made;

	/* 1. Lengths, in both generations, with a stale last_rc of 0 and 28. */
	for (lib = LIBUFS_1X; lib <= LIBUFS_20; lib++) {
		for (s = 0; s < 2; s++) {
			for (i = 0; i < 5; i++) {
				reset(lib, stales[s]);
				make_path(path, "", totals[i]);
				CHECK_EQ((int)strlen(path), totals[i], "the path has its length");
				r = create(path, &rc);
				made = (find(path) >= 0);

				CHECK_EQ(r == USS_MKFIL_CREATED, made,
					"CREATED if and only if the file is there");
				CHECK(!(r == USS_MKFIL_FAILED && rc == 0),
					"a failure never carries the code of success");
				CHECK(r == USS_MKFIL_CREATED || r == USS_MKFIL_TOOLONG,
					"the answer is created or too long, nothing else");
				CHECK_EQ(open_handles, 0, "no handle is left open");

				/* libufs 2.0 sends up to 255, 1.x up to 251; 256 never. */
				expect_made = (totals[i] <= 255) &&
					(lib == LIBUFS_20 || totals[i] <= USS_MKFIL_OPEN_MAX);
				CHECK_EQ(made, expect_made,
					"made exactly where the library can send the path");
			}
		}
	}

	/* The boundary itself, per generation. */
	reset(LIBUFS_1X, 0);
	make_path(path, "", 251);
	CHECK_EQ(create(path, &rc), USS_MKFIL_CREATED, "1.x: 251 is created");
	reset(LIBUFS_1X, 0);
	make_path(path, "", 252);
	CHECK_EQ(create(path, &rc), USS_MKFIL_TOOLONG, "1.x: 252 is too long");
	CHECK_EQ(rc, 0, "with no UFSD code");
	CHECK_EQ(nent, 0, "and no file");
	reset(LIBUFS_20, 0);
	make_path(path, "", 252);
	CHECK_EQ(create(path, &rc), USS_MKFIL_CREATED, "2.0: 252 is created");
	reset(LIBUFS_20, 0);
	make_path(path, "", 255);
	CHECK_EQ(create(path, &rc), USS_MKFIL_CREATED, "2.0: 255 is created");
	reset(LIBUFS_20, 0);
	make_path(path, "", 256);
	CHECK_EQ(create(path, &rc), USS_MKFIL_TOOLONG, "2.0: 256 is too long");
	CHECK_EQ(nent, 0, "and no file");
	CHECK_EQ(server_calls, 0, "the server is not asked");

	/* 2. Existing entries. */
	for (lib = LIBUFS_1X; lib <= LIBUFS_20; lib++) {
		for (i = 0; i < 4; i++) {
			reset(lib, 0);
			make_path(path, "", totals[i]);
			add(path, 0);
			r = create(path, &rc);
			CHECK_EQ(r, USS_MKFIL_EXISTS, "an existing file is reported");
			CHECK_EQ(rc, 0, "with no code");
			CHECK_EQ(nent, 1, "and nothing is added");
			CHECK_EQ(open_handles, 0, "no handle is left open");

			reset(lib, 0);
			make_path(path, "", totals[i]);
			add(path, 1);
			r = create(path, &rc);
			CHECK_EQ(r, USS_MKFIL_EXISTS, "an existing directory is reported");
		}
	}

	/* 3. Parents, also at the long end. */
	for (lib = LIBUFS_1X; lib <= LIBUFS_20; lib++) {
		for (i = 0; i < 4; i++) {
			reset(lib, 0);
			make_path(path, "/nodir", totals[i]);
			r = create(path, &rc);
			CHECK_EQ(r, USS_MKFIL_FAILED, "a missing parent fails");
			CHECK_EQ(rc, RC_NOFILE, "with 'no such file'");
			CHECK_EQ(nent, 0, "and no file");

			reset(lib, 0);
			add("/afile", 0);
			make_path(path, "/afile", totals[i]);
			r = create(path, &rc);
			CHECK(r == USS_MKFIL_FAILED || r == USS_MKFIL_TOOLONG,
				"a parent that is a file fails");
			CHECK(!(r == USS_MKFIL_FAILED && rc == 0), "never with code 0");
			CHECK_EQ(nent, 1, "and no file is made");
		}
	}
	reset(LIBUFS_1X, 0);
	add("/afile", 0);
	r = create("/afile/below", &rc);
	CHECK_EQ(r, USS_MKFIL_FAILED, "a short path below a file fails");
	CHECK_EQ(rc, RC_NOTDIR, "with 'not a directory'");

	/* 4. Failures the server reports keep their code. */
	for (lib = LIBUFS_1X; lib <= LIBUFS_20; lib++) {
		reset(lib, 0);
		force_rc = RC_ROFS;
		r = create("/short", &rc);
		CHECK_EQ(r, USS_MKFIL_FAILED, "a read-only file system fails");
		CHECK_EQ(rc, RC_ROFS, "and keeps its code");
		reset(lib, 0);
		force_rc = RC_NOSPAC;
		make_path(path, "", 251);
		r = create(path, &rc);
		CHECK_EQ(r, USS_MKFIL_FAILED, "no space fails");
		CHECK_EQ(rc, RC_NOSPAC, "and keeps its code");
	}

	/* 5. An opened handle that carries an error. */
	reset(LIBUFS_20, 0);
	fp_err = 40;
	r = create("/short", &rc);
	CHECK_EQ(r, USS_MKFIL_FAILED, "a handle with an error fails");
	CHECK_EQ(rc, 40, "and keeps the error");
	CHECK_EQ(open_handles, 0, "the handle is closed");

	return mbt_test_summary("TSTUSSMK");
}
