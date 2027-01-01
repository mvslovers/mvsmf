/*
 * tstussdl.c - #549: the recursive delete of a USS tree must not act on a
 * path it has cut short.
 *
 * uss_recursive_delete() built each child path with snprintf() into a
 * 256-byte buffer and never looked at the result. From 256 characters on the
 * path was silently cut, and the walk went on with the shortened one: usually
 * a path that does not exist (a delete that fails and does not say why), but
 * when the cut path is the name of another entry of the directory, that entry
 * was removed or descended into instead of the one that had been listed.
 *
 *   1. A tree is removed whole, children before parents.
 *   2. A path that fits (255 characters) is walked; one of 256 is refused
 *      with the name-too-long code, before any delete step on that entry.
 *   3. Two directories of 128 characters, one in the other: refused, and the
 *      tree is intact.
 *   4. A sibling whose cut name is another entry's name: the other entry is
 *      not removed in its place.
 *   5. The deepest tree a path can hold (127 levels) is removed; one level
 *      more is refused.
 *   6. A failing UFSD call stops the walk, its return code is handed back,
 *      and no directory handle is left open.
 *
 * ====================================================================
 * This test drives the REAL walk: src/ussrdel.c is #included below.
 * ====================================================================
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/ussrdel.c"

#define RC_NOFILE    28
#define RC_ISDIR     40
#define RC_NOTEMPTY  60
#define RC_IO        52
#define RC_ROFS      68
#define RC_EACCES    72

#define MAXNODE   400
#define NAMEMAX   300
#define MAXHANDLE 200

/* The tree. Node 0 is the root; an entry is found by walking a path. */
struct node {
	int  parent;
	char name[NAMEMAX];
	int  is_dir;
	int  alive;
};

struct mdir {
	int used;
	int dir;   /* node index of the directory */
	int pos;   /* next node index to look at */
};

static struct node nodes[MAXNODE];
static int         nnodes;
static struct mdir handles[MAXHANDLE];
static int         open_now, open_max;
static int         removes, rmdirs, opens;
static int         fail_remove_rc, fail_remove_after;  /* the n-th remove fails */
static int         fail_open_rc,   fail_open_after;   /* the n-th open fails */

static void
reset(void)
{
	memset(nodes, 0, sizeof(nodes));
	memset(handles, 0, sizeof(handles));
	nnodes = 1;
	nodes[0].is_dir = 1;
	nodes[0].alive = 1;
	open_now = open_max = 0;
	removes = rmdirs = opens = 0;
	fail_remove_rc = fail_remove_after = 0;
	fail_open_rc = fail_open_after = 0;
}

static int
mk(int parent, const char *name, int is_dir)
{
	struct node *n = &nodes[nnodes];

	n->parent = parent;
	strncpy(n->name, name, NAMEMAX - 1);
	n->is_dir = is_dir;
	n->alive = 1;
	return nnodes++;
}

/* "ccc...c" + tail, n characters of c. */
static char *
rep(char *buf, char c, int n, const char *tail)
{
	memset(buf, c, (size_t)n);
	strcpy(buf + n, tail);
	return buf;
}

/* The node a path names, or -1. The path is whatever the walk built. */
static int
resolve(const char *path)
{
	char comp[NAMEMAX];
	int cur = 0;
	const char *p = path;

	while (*p == '/') p++;
	while (*p) {
		size_t n = strcspn(p, "/");
		int i, found = -1;

		if (n >= sizeof(comp)) return -1;
		memcpy(comp, p, n);
		comp[n] = '\0';
		for (i = 1; i < nnodes; i++) {
			if (nodes[i].alive && nodes[i].parent == cur &&
			    strcmp(nodes[i].name, comp) == 0) {
				found = i;
				break;
			}
		}
		if (found < 0) return -1;
		cur = found;
		p += n;
		while (*p == '/') p++;
	}
	return cur;
}

static int
has_children(int idx)
{
	int i;

	for (i = 1; i < nnodes; i++) {
		if (nodes[i].alive && nodes[i].parent == idx) return 1;
	}
	return 0;
}

static void *
op_open(void *ctx, const char *path, int *rc)
{
	int idx, h;

	(void)ctx;
	opens++;
	if (fail_open_rc && opens == fail_open_after) {
		*rc = fail_open_rc;
		return NULL;
	}
	idx = resolve(path);
	if (idx < 0) {
		*rc = RC_NOFILE;
		return NULL;
	}
	for (h = 0; h < MAXHANDLE; h++) {
		if (!handles[h].used) break;
	}
	if (h == MAXHANDLE) {
		*rc = RC_IO;
		return NULL;
	}
	handles[h].used = 1;
	handles[h].dir = idx;
	handles[h].pos = 1;
	open_now++;
	if (open_now > open_max) open_max = open_now;
	return &handles[h];
}

static const char *
op_next(void *dir, int *is_dir)
{
	struct mdir *d = (struct mdir *)dir;

	for (; d->pos < nnodes; d->pos++) {
		struct node *n = &nodes[d->pos];

		if (n->alive && n->parent == d->dir) {
			*is_dir = n->is_dir;
			d->pos++;
			return n->name;
		}
	}
	return NULL;
}

static void
op_close(void *dir)
{
	((struct mdir *)dir)->used = 0;
	open_now--;
}

static int
op_remove(void *ctx, const char *path)
{
	int idx;

	(void)ctx;
	removes++;
	if (fail_remove_rc && removes == fail_remove_after) return fail_remove_rc;
	idx = resolve(path);
	if (idx < 0) return RC_NOFILE;
	if (nodes[idx].is_dir) return RC_ISDIR;
	nodes[idx].alive = 0;
	return 0;
}

static int
op_rmdir(void *ctx, const char *path)
{
	int idx;

	(void)ctx;
	rmdirs++;
	idx = resolve(path);
	if (idx < 0) return RC_NOFILE;
	if (has_children(idx)) return RC_NOTEMPTY;
	nodes[idx].alive = 0;
	return 0;
}

static const USS_DEL_OPS ops = { op_open, op_next, op_close, op_remove, op_rmdir };

static int
alive_count(void)
{
	int i, n = 0;

	for (i = 1; i < nnodes; i++) {
		if (nodes[i].alive) n++;
	}
	return n;
}

int
main(void)
{
	char a[NAMEMAX], b[NAMEMAX], c[NAMEMAX], path[NAMEMAX + 2];
	int rc, d, i, top, x, ia, ic;

	printf("\n--- #549: a tree is removed whole, children first ---\n");
	reset();
	d = mk(0, "d", 1);
	mk(d, "f1", 0);
	x = mk(d, "sub", 1);
	mk(x, "f2", 0);
	mk(x, "f3", 0);
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, 0, "a tree that fits returns 0");
	CHECK_EQ(alive_count(), 0, "nothing is left");
	CHECK_EQ(removes, 3, "three files removed");
	CHECK_EQ(rmdirs, 2, "two directories removed");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- #549: 255 characters walk, 256 are refused ---\n");
	reset();
	d = mk(0, rep(a, 'd', 100, ""), 1);
	mk(d, rep(b, 'f', 154, ""), 0);   /* "/" + 100 + "/" + 154 = 256 */
	snprintf(path, sizeof(path), "/%s", a);
	rc = uss_delete_tree(NULL, &ops, path);
	CHECK_EQ(rc, USS_DEL_NAMETOOLONG, "a child path of 256 characters is refused");
	CHECK_EQ(removes, 0, "the entry was not touched");
	CHECK_EQ(rmdirs, 0, "nor was its directory");
	CHECK_EQ(alive_count(), 2, "the tree is intact");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	reset();
	d = mk(0, rep(a, 'd', 100, ""), 1);
	mk(d, rep(b, 'f', 153, ""), 0);   /* 255 characters: fits */
	snprintf(path, sizeof(path), "/%s", a);
	rc = uss_delete_tree(NULL, &ops, path);
	CHECK_EQ(rc, 0, "a child path of 255 characters is walked");
	CHECK_EQ(alive_count(), 0, "and removed");

	printf("\n--- #549: two directories of 128 characters, one in the other ---\n");
	reset();
	d = mk(0, rep(a, 'p', 128, ""), 1);
	x = mk(d, rep(b, 'q', 128, ""), 1);
	mk(x, "f", 0);
	snprintf(path, sizeof(path), "/%s", a);
	rc = uss_delete_tree(NULL, &ops, path);
	CHECK_EQ(rc, USS_DEL_NAMETOOLONG, "the walk stops with name-too-long");
	CHECK_EQ(removes, 0, "no file was removed");
	CHECK_EQ(rmdirs, 0, "no directory was removed");
	CHECK_EQ(alive_count(), 3, "the tree is intact");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- #549: a cut name must not remove another entry ---\n");
	/*
	 * "/x" + "/" + 252 characters is 255: fits, and is entry C. A and B are
	 * 255 characters long and differ only in the last one; cut to fit, both
	 * become C's name. Listed first, A is what the old walk removed -- as C.
	 */
	reset();
	d = mk(0, "x", 1);
	ia = mk(d, rep(a, 'n', 254, "1"), 0);
	mk(d, rep(b, 'n', 254, "2"), 0);
	ic = mk(d, rep(c, 'n', 252, ""), 0);
	rc = uss_delete_tree(NULL, &ops, "/x");
	CHECK_EQ(rc, USS_DEL_NAMETOOLONG, "the first long name stops the walk");
	CHECK_EQ(removes, 0, "nothing was removed on a cut path");
	CHECK(nodes[ic].alive, "the entry whose name the cut path matched is still there");
	CHECK(nodes[ia].alive, "so is the entry that was listed");
	CHECK_EQ(alive_count(), 4, "the tree is intact");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- #549: how deep a path can go ---\n");
	reset();
	top = 0;
	for (i = 0; i < 127; i++) top = mk(top, "a", 1);   /* "/a" * 127: 254 */
	mk(top, "f", 0);                                   /* 254 + "/f": 256 */
	rc = uss_delete_tree(NULL, &ops, "/a");
	CHECK_EQ(rc, USS_DEL_NAMETOOLONG, "a file whose path is 256 characters is refused");
	CHECK_EQ(alive_count(), 128, "the tree is intact");

	reset();
	top = 0;
	for (i = 0; i < 126; i++) top = mk(top, "a", 1);   /* 252 characters */
	mk(top, "f", 0);                                   /* 254: fits */
	rc = uss_delete_tree(NULL, &ops, "/a");
	CHECK_EQ(rc, 0, "126 levels and a file at 254 characters are removed");
	CHECK_EQ(alive_count(), 0, "nothing is left");
	CHECK_EQ(open_max, 126, "one handle per level was open at the deepest point");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	reset();
	top = 0;
	for (i = 0; i < 128; i++) top = mk(top, "a", 1);   /* "/a" * 128: 256 */
	rc = uss_delete_tree(NULL, &ops, "/a");
	CHECK_EQ(rc, USS_DEL_NAMETOOLONG, "a 128th level is refused");
	CHECK_EQ(rmdirs, 0, "nothing was removed");
	CHECK_EQ(alive_count(), 128, "the tree is intact");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- #549: a failing call stops the walk and its code comes back ---\n");
	reset();
	d = mk(0, "d", 1);
	mk(d, "f1", 0);
	mk(d, "f2", 0);
	mk(d, "f3", 0);
	fail_remove_rc = RC_ROFS;
	fail_remove_after = 2;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_ROFS, "the return code of the failed remove is handed back");
	CHECK_EQ(removes, 2, "no remove is attempted after it");
	CHECK_EQ(rmdirs, 0, "the directory is not removed");
	CHECK_EQ(alive_count(), 3, "what was removed before it stays removed");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	reset();
	d = mk(0, "d", 1);
	x = mk(d, "sub", 1);
	mk(x, "f", 0);
	fail_open_rc = RC_IO;
	fail_open_after = 2;   /* the subdirectory */
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_IO, "the return code of a directory that cannot be opened is handed back");
	CHECK_EQ(removes + rmdirs, 0, "nothing was removed");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	reset();
	rc = uss_delete_tree(NULL, &ops, "/missing");
	CHECK_EQ(rc, RC_NOFILE, "a directory that is not there is reported as such");


	printf("\n--- #607: an empty directory that cannot be read ---\n");
	reset();
	mk(0, "d", 1);
	fail_open_rc = RC_EACCES;
	fail_open_after = 1;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, 0, "it is removed, as without the recursive option");
	CHECK_EQ(alive_count(), 0, "and is gone");

	reset();
	d = mk(0, "d", 1);
	x = mk(d, "sub", 1);
	mk(d, "f", 0);
	fail_open_rc = RC_EACCES;
	fail_open_after = 2;   /* the empty subdirectory */
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, 0, "also inside a tree");
	CHECK_EQ(alive_count(), 0, "which is removed whole");

	reset();
	d = mk(0, "d", 1);
	mk(d, "f", 0);
	fail_open_rc = RC_EACCES;
	fail_open_after = 1;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_EACCES, "one with entries is refused, not reported as not empty");
	CHECK_EQ(alive_count(), 2, "and stays whole");

	reset();
	mk(0, "d", 1);
	fail_open_rc = RC_IO;
	fail_open_after = 1;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_IO, "any other failure to open is not followed by a remove");
	CHECK_EQ(rmdirs, 0, "no rmdir");

	return mbt_test_summary("TSTUSSDL");
}
