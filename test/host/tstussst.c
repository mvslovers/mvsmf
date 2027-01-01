/*
 * tstussst.c - #596: GET /zosmf/restfiles/fs?path=<file> must find a file
 * whatever the length of its name.
 *
 * uss_stat_file() looked the file up by scanning its parent directory and kept
 * the name in a buffer of 60 bytes, the size of a UFSD 1.x directory entry. A
 * name of 60 characters or more was refused with 400 "Filename too long" for a
 * file that exists and can be read. UFSD 2.0 names go up to 255 characters
 * (a path of 255, so 254 under the root).
 *
 *   1. A name of 59, 60, 100 and 254 characters under the root, and of 60 and
 *      200 characters in a directory, is found; the stat gets the whole path
 *      and the entry it fills is handed back unchanged.
 *   2. A file that is not there, and a path that runs through a file, are
 *      "no such entry" -- not an error of the server.
 *   3. A path of 255 characters is looked up, one of 256 is refused before
 *      UFSD is asked.
 *   4. A path with no name (no slash, or a slash at the end, or empty) is
 *      refused before UFSD is asked.
 *   5. Every UFSD return code, 0 to 72 in steps of 4, and the -1 libufs
 *      answers when the request never went out: 0 is found, 28 and 36 are
 *      "no such entry", everything else is a failure that keeps its code
 *      (-1 becomes the I/O code) and leaves the entry alone.
 *
 * ====================================================================
 * This test drives the REAL decision: src/ussstat.c is #included below.
 * ====================================================================
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/ussstat.c"

#define RC_NOFILE 28
#define RC_NOTDIR 36
#define RC_IO     52

#define NFILES    8
#define PATHBUF   400

struct fent {
	unsigned size;
	unsigned inode;
};

/* What UFSD holds: full path, entry. */
static char        file_path[NFILES][PATHBUF];
static struct fent file_ent[NFILES];
static int         nfiles;

static int  stat_calls;
static char stat_last[PATHBUF];
static int  stat_force;       /* >= -1: answer this instead of looking */
static int  stat_forced;

static void
reset(void)
{
	memset(file_path, 0, sizeof(file_path));
	memset(file_ent, 0, sizeof(file_ent));
	nfiles = 0;
	stat_calls = 0;
	stat_last[0] = '\0';
	stat_forced = 0;
}

static void
add_file(const char *path, unsigned size, unsigned inode)
{
	strcpy(file_path[nfiles], path);
	file_ent[nfiles].size = size;
	file_ent[nfiles].inode = inode;
	nfiles++;
}

/* A path of the form "<prefix>/" + a name of namelen 'x' characters. */
static void
make_path(char *out, const char *dir, int namelen)
{
	size_t n = strlen(dir);

	memcpy(out, dir, n);
	out[n++] = '/';
	memset(out + n, 'x', (size_t)namelen);
	out[n + (size_t)namelen] = '\0';
}

static int
op_stat(void *ctx, const char *path, void *entry)
{
	int i;

	(void)ctx;
	stat_calls++;
	strncpy(stat_last, path, sizeof(stat_last) - 1);

	if (stat_forced) {
		return stat_force;
	}
	for (i = 0; i < nfiles; i++) {
		if (strcmp(file_path[i], path) == 0) {
			memcpy(entry, &file_ent[i], sizeof(struct fent));
			return 0;
		}
	}
	return RC_NOFILE;
}

static const USS_STAT_OPS ops = { op_stat };

static int
lookup(const char *path, struct fent *e, int *rc)
{
	return uss_stat_path(NULL, &ops, path, e, rc);
}

int
main(void)
{
	static const int names[] = { 59, 60, 100, 254 };
	char path[PATHBUF];
	struct fent e;
	int rc, i, r;

	/* 1. Names of every length are found. */
	for (i = 0; i < 4; i++) {
		reset();
		make_path(path, "", names[i]);
		add_file(path, 1000U + (unsigned)names[i], 7U + (unsigned)i);
		memset(&e, 0, sizeof(e));
		r = lookup(path, &e, &rc);
		CHECK_EQ(r, USS_STAT_OK, "a file with this name is found");
		CHECK_EQ(rc, 0, "and there is no failure code");
		CHECK_EQ((int)e.size, 1000 + names[i], "the entry's size comes through");
		CHECK_EQ((int)e.inode, 7 + i, "and its inode");
		CHECK_EQ((int)strlen(stat_last), names[i] + 1,
			"UFSD was asked for the whole path");
		CHECK_EQ(stat_calls, 1, "with one request");
	}

	reset();
	make_path(path, "/some/dir", 60);
	add_file(path, 5U, 9U);
	r = lookup(path, &e, &rc);
	CHECK_EQ(r, USS_STAT_OK, "a 60-character name in a directory is found");
	make_path(path, "/some/dir", 200);
	add_file(path, 6U, 10U);
	r = lookup(path, &e, &rc);
	CHECK_EQ(r, USS_STAT_OK, "a 200-character name in a directory is found");
	CHECK_EQ((int)e.inode, 10, "and it is that one");

	/* 2. Missing, and through a file. */
	reset();
	make_path(path, "", 80);
	r = lookup(path, &e, &rc);
	CHECK_EQ(r, USS_STAT_NOFILE, "a missing file is no such entry");
	CHECK_EQ(rc, 0, "not a failure");

	reset();
	stat_forced = 1;
	stat_force = RC_NOTDIR;
	r = lookup("/a/file/below", &e, &rc);
	CHECK_EQ(r, USS_STAT_NOFILE, "a path through a file is no such entry");
	CHECK_EQ(rc, 0, "not a failure");

	/* 3. Path length. */
	reset();
	make_path(path, "", 254);
	CHECK_EQ((int)strlen(path), 255, "the longest path is 255 characters");
	add_file(path, 1U, 1U);
	r = lookup(path, &e, &rc);
	CHECK_EQ(r, USS_STAT_OK, "a path of 255 characters is looked up");

	reset();
	make_path(path, "", 255);
	CHECK_EQ((int)strlen(path), 256, "one more is 256");
	add_file(path, 1U, 1U);
	r = lookup(path, &e, &rc);
	CHECK_EQ(r, USS_STAT_TOOLONG, "a path of 256 characters is refused");
	CHECK_EQ(stat_calls, 0, "before UFSD is asked");

	/* 4. No name to look for. */
	reset();
	r = lookup("name", &e, &rc);
	CHECK_EQ(r, USS_STAT_NOPATH, "a path without a slash has no name");
	r = lookup("/dir/", &e, &rc);
	CHECK_EQ(r, USS_STAT_NOPATH, "a path that ends in a slash has none");
	r = lookup("/", &e, &rc);
	CHECK_EQ(r, USS_STAT_NOPATH, "nor does the root");
	r = lookup("", &e, &rc);
	CHECK_EQ(r, USS_STAT_NOPATH, "nor does an empty path");
	CHECK_EQ(stat_calls, 0, "UFSD is not asked for any of them");

	/* 5. Every return code. */
	for (i = -1; i <= 72; i += (i < 0) ? 1 : 4) {
		int expect;

		reset();
		stat_forced = 1;
		stat_force = i;
		memset(&e, 0xAA, sizeof(e));
		r = lookup("/a/b", &e, &rc);

		if (i == 0) {
			expect = USS_STAT_OK;
		} else if (i == RC_NOFILE || i == RC_NOTDIR) {
			expect = USS_STAT_NOFILE;
		} else {
			expect = USS_STAT_FAILED;
		}
		CHECK_EQ(r, expect, "the return code is classified");

		if (expect == USS_STAT_FAILED) {
			CHECK_EQ(rc, (i > 0) ? i : RC_IO, "a failure keeps its code");
		} else {
			CHECK_EQ(rc, 0, "no failure code");
		}
		if (expect != USS_STAT_OK) {
			CHECK_EQ((int)e.size, (int)0xAAAAAAAA, "the entry is not touched");
		}
	}

	/* #607: a directory that cannot be opened is not a file. */
	CHECK(uss_list_as_file(36), "NOTDIR: the path may be a file");
	CHECK(uss_list_as_file(28), "NOFILE: the lookup says which is missing");
	CHECK(uss_list_as_file(0), "no code recorded: as before");
	CHECK(uss_list_as_file(-1), "the request never went out: the stat says so");
	CHECK(!uss_list_as_file(72), "a directory without read permission");
	CHECK(!uss_list_as_file(52), "an I/O error");
	CHECK(!uss_list_as_file(4), "no request block or descriptor free");
	CHECK(!uss_list_as_file(76), "a symbolic link loop");

	return mbt_test_summary("TSTUSSST");
}
