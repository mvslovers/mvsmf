/*
 * tstussdl.c - the recursive delete of a USS tree (#549).
 *
 *   1. A tree is removed whole, children before parents.
 *   2. No path is built below the target: paths longer than a request can
 *      hold are removed, names of 255 characters included.
 *   3. USS_DEL_MAX_DEPTH levels are removed; one more stops the walk.
 *   4. A failing UFSD call stops the walk, its return code is handed back,
 *      and no directory handle is left open.
 *   5. A server without the directory-relative calls: nothing is removed.
 *   6. An empty directory that cannot be read is removed (#607).
 *   7. A mounted file system below the target, or as the target: nothing at
 *      all is removed (#746). The same for a tree that is too deep.
 *   8. An entry that is no longer what the listing said it was fails, and is
 *      not looked at again.
 *   9. A directory that is renamed while the walk runs, with a link taking
 *      its name: the walk stays in the directories it opened.
 *  10. A target that ends in "." or "..".
 *
 * ====================================================================
 * This test drives the REAL walk: src/ussrdel.c is #included below.
 * ====================================================================
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/ussrdel.c"

#define RC_INVALID   20
#define RC_NOTIMPL   24
#define RC_NOFILE    28
#define RC_NOTDIR    36
#define RC_ISDIR     40
#define RC_IO        52
#define RC_NOTEMPTY  60
#define RC_ROFS      68
#define RC_EACCES    72
#define RC_XDEV      80

#define MAXNODE   128
#define NAMEMAX   256
#define MAXHANDLE 64    /* what UFSD allows one session */
#define MAXENTRY  16    /* entries of one directory, "." and ".." included */

/*
 * The tree. Node 0 is the root. A directory handle holds the node itself, as
 * UFSD's holds the inode, and the entries listed when it was opened, as libufs
 * reads them all at the open.
 */
struct node {
	int  parent;      /* -1: renamed away, out of the way of every path */
	char name[NAMEMAX];
	int  is_dir;
	int  alive;
	int  link;        /* 0: not a link, else the node the link leads to */
	int  mount;       /* a file system is mounted on this directory */
	int  open_rc;     /* every open of this directory fails with it */
};

struct mdir {
	int used;
	int dir;               /* node index of the directory */
	int count;
	int pos;
	int ids[MAXENTRY];     /* node of each entry */
	int dot[MAXENTRY];     /* 1: ".", 2: "..", 0: the node's name */
};

static struct node nodes[MAXNODE];
static int         nnodes;
static struct mdir handles[MAXHANDLE];
static int         open_now, open_max;
static int         removes, rmdirs, opens;
static int         fail_remove_rc, fail_remove_after;  /* the n-th remove fails */
static int         fail_open_rc,   fail_open_after;    /* the n-th open fails */
static int         swap_node, swap_to;     /* rename swap_node, link to swap_to */
static int         swap_at_remove, swap_at_open;       /* before which call */
static int         mount_node, mount_at_open;  /* a mount while the walk runs */
static int         fail_stat_rc;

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
	swap_node = swap_to = swap_at_remove = swap_at_open = 0;
	mount_node = mount_at_open = fail_stat_rc = 0;
}

/* What UFSD reports: 2 for the root of a file system, which covers a mount
** point; any other entry has an inode of its own. */
static unsigned
inode_of(int idx)
{
	return (idx == 0 || nodes[idx].mount) ? 2U : (unsigned)idx + 2U;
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

static int
mklink(int parent, const char *name, int target)
{
	int idx = mk(parent, name, 0);

	nodes[idx].link = target;
	return idx;
}

/* "ccc...c" + tail, n characters of c. */
static char *
rep(char *buf, char c, int n, const char *tail)
{
	memset(buf, c, (size_t)n);
	strcpy(buf + n, tail);
	return buf;
}

static int
child(int dir, const char *name)
{
	int i;

	for (i = 1; i < nnodes; i++) {
		if (nodes[i].alive && nodes[i].parent == dir &&
		    strcmp(nodes[i].name, name) == 0) {
			return i;
		}
	}
	return -1;
}

/*
 * The node a path names, or -1. Links in the directory part are followed; one
 * in the last component is not, as ufs_ldiropen() and ufs_rmdir() do it.
 */
static int
resolve(const char *path)
{
	char comp[NAMEMAX];
	int cur = 0;
	const char *p = path;

	while (*p == '/') p++;
	while (*p) {
		size_t n = strcspn(p, "/");

		if (n >= sizeof(comp)) return -1;
		memcpy(comp, p, n);
		comp[n] = '\0';
		if (nodes[cur].link) cur = nodes[cur].link;
		cur = child(cur, comp);
		if (cur < 0) return -1;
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

static void
swap(void)
{
	int parent = nodes[swap_node].parent;
	nodes[swap_node].parent = -1;
	mklink(parent, nodes[swap_node].name, swap_to);
	swap_node = 0;
}

static void *
make_handle(int idx, int *rc)
{
	struct mdir *d;
	int h, i;

	for (h = 0; h < MAXHANDLE; h++) {
		if (!handles[h].used) break;
	}
	if (h == MAXHANDLE) {
		*rc = RC_IO;
		return NULL;
	}
	d = &handles[h];
	d->used = 1;
	d->dir = idx;
	d->pos = 0;
	/* "." and ".." first, as libufs sorts a listing */
	memset(d->dot, 0, sizeof(d->dot));
	d->ids[0] = idx;
	d->dot[0] = 1;
	d->ids[1] = nodes[idx].parent < 0 ? 0 : nodes[idx].parent;
	d->dot[1] = 2;
	d->count = 2;
	for (i = 1; i < nnodes; i++) {
		if (nodes[i].alive && nodes[i].parent == idx &&
		    d->count < MAXENTRY) {
			d->ids[d->count++] = i;
		}
	}
	open_now++;
	if (open_now > open_max) open_max = open_now;
	return d;
}

/* The failure an open is told to have, or 0. */
static int
open_fails(void)
{
	opens++;
	if (swap_node && swap_at_open == opens) swap();
	if (mount_node && mount_at_open == opens) nodes[mount_node].mount = 1;
	return (fail_open_rc && opens == fail_open_after) ? fail_open_rc : 0;
}

static int
op_stat(void *ctx, const char *path, unsigned *inode)
{
	int idx;

	(void)ctx;
	if (fail_stat_rc) return fail_stat_rc;
	idx = resolve(path);
	if (idx < 0) return RC_NOFILE;
	*inode = inode_of(idx);
	return 0;
}

static void *
op_open(void *ctx, const char *path, int *rc)
{
	int idx;

	(void)ctx;
	if ((*rc = open_fails()) != 0) return NULL;
	idx = resolve(path);
	if (idx < 0) {
		*rc = RC_NOFILE;
		return NULL;
	}
	if (!nodes[idx].is_dir) {
		*rc = RC_NOTDIR;
		return NULL;
	}
	if (nodes[idx].open_rc) {
		*rc = nodes[idx].open_rc;
		return NULL;
	}
	return make_handle(idx, rc);
}

static void *
op_openat(void *ctx, const void *dir, const char *name, int *rc)
{
	int idx;

	(void)ctx;
	if ((*rc = open_fails()) != 0) return NULL;
	idx = child(((const struct mdir *)dir)->dir, name);
	if (idx < 0) {
		*rc = RC_NOFILE;
		return NULL;
	}
	if (!nodes[idx].is_dir) {
		*rc = RC_NOTDIR;
		return NULL;
	}
	/* UFSD refuses a mount point before it asks for the read right */
	if (nodes[idx].mount) {
		*rc = RC_XDEV;
		return NULL;
	}
	if (nodes[idx].open_rc) {
		*rc = nodes[idx].open_rc;
		return NULL;
	}
	return make_handle(idx, rc);
}

static const char *
op_next(void *dir, int *is_dir, unsigned *inode)
{
	struct mdir *d = (struct mdir *)dir;
	int dot, id;

	if (d->pos >= d->count) return NULL;
	id = d->ids[d->pos];
	dot = d->dot[d->pos++];
	*is_dir = nodes[id].is_dir;
	*inode = inode_of(id);
	return dot == 1 ? "." : dot == 2 ? ".." : nodes[id].name;
}

static void
op_close(void *dir)
{
	((struct mdir *)dir)->used = 0;
	open_now--;
}

static int
op_removeat(void *ctx, const void *dir, const char *name)
{
	int idx;

	(void)ctx;
	removes++;
	if (swap_node && swap_at_remove == removes) swap();
	if (fail_remove_rc && removes == fail_remove_after) return fail_remove_rc;
	idx = child(((const struct mdir *)dir)->dir, name);
	if (idx < 0) return RC_NOFILE;
	if (nodes[idx].is_dir) return RC_ISDIR;
	nodes[idx].alive = 0;
	return 0;
}

static int
rmdir_node(int idx)
{
	if (idx < 0) return RC_NOFILE;
	if (!nodes[idx].is_dir) return RC_NOTDIR;
	if (nodes[idx].mount) return RC_INVALID;
	if (has_children(idx)) return RC_NOTEMPTY;
	nodes[idx].alive = 0;
	return 0;
}

static int
op_rmdirat(void *ctx, const void *dir, const char *name)
{
	(void)ctx;
	rmdirs++;
	return rmdir_node(child(((const struct mdir *)dir)->dir, name));
}

static int
op_rmdir(void *ctx, const char *path)
{
	(void)ctx;
	rmdirs++;
	return rmdir_node(resolve(path));
}

static const USS_DEL_OPS ops = {
	op_stat, op_open, op_openat, op_next, op_close, op_removeat, op_rmdirat, op_rmdir
};

static int
alive_count(void)
{
	int i, n = 0;

	for (i = 1; i < nnodes; i++) {
		if (nodes[i].alive) n++;
	}
	return n;
}

/* "/a/a/.../a" with levels directories and one file in the last. */
static int
chain(int levels)
{
	int i, top = 0;

	for (i = 0; i < levels; i++) top = mk(top, "a", 1);
	return mk(top, "f", 0);
}

int
main(void)
{
	char a[NAMEMAX], b[NAMEMAX], c[NAMEMAX], path[NAMEMAX + 2];
	int rc, d, x, t, mid, sub, v, v1, v2, f;

	printf("\n--- a tree is removed whole, children first ---\n");
	reset();
	d = mk(0, "d", 1);
	mk(d, "f1", 0);
	x = mk(d, "sub", 1);
	mk(x, "f2", 0);
	mk(x, "f3", 0);
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, 0, "a tree returns 0");
	CHECK_EQ(alive_count(), 0, "nothing is left");
	CHECK_EQ(removes, 3, "three files removed");
	CHECK_EQ(rmdirs, 2, "two directories removed");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- paths longer than a request can hold ---\n");
	reset();
	d = mk(0, rep(a, 'p', 128, ""), 1);
	x = mk(d, rep(b, 'q', 128, ""), 1);
	mk(x, rep(c, 'n', 254, "1"), 0);
	mk(x, rep(c, 'n', 254, "2"), 0);
	snprintf(path, sizeof(path), "/%s", a);
	rc = uss_delete_tree(NULL, &ops, path);
	CHECK_EQ(rc, 0, "a tree with paths over 512 characters returns 0");
	CHECK_EQ(alive_count(), 0, "and is gone");

	printf("\n--- how deep a tree may be ---\n");
	reset();
	chain(USS_DEL_MAX_DEPTH);
	rc = uss_delete_tree(NULL, &ops, "/a");
	CHECK_EQ(rc, 0, "the deepest tree is removed");
	CHECK_EQ(alive_count(), 0, "nothing is left");
	CHECK_EQ(open_max, USS_DEL_MAX_DEPTH, "one handle per level");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	reset();
	chain(USS_DEL_MAX_DEPTH + 1);
	rc = uss_delete_tree(NULL, &ops, "/a");
	CHECK_EQ(rc, USS_DEL_TOODEEP, "one level more is refused");
	CHECK_EQ(open_max, USS_DEL_MAX_DEPTH, "and that level is not opened");
	CHECK_EQ(alive_count(), USS_DEL_MAX_DEPTH + 2, "the tree is intact");
	CHECK_EQ(removes + rmdirs, 0, "nothing was removed");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- a failing call stops the walk and its code comes back ---\n");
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
	nodes[x].open_rc = RC_IO;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_IO, "the return code of a directory that cannot be opened is handed back");
	CHECK_EQ(removes + rmdirs, 0, "nothing was removed");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	reset();
	rc = uss_delete_tree(NULL, &ops, "/missing");
	CHECK_EQ(rc, RC_NOFILE, "a directory that is not there is reported as such");

	reset();
	v = mk(0, "v", 1);
	mk(v, "f", 0);
	mklink(0, "l", v);
	rc = uss_delete_tree(NULL, &ops, "/l");
	CHECK_EQ(rc, RC_NOTDIR, "a link as the target is not followed");
	CHECK_EQ(alive_count(), 3, "nothing was removed");

	printf("\n--- a server without the directory-relative calls ---\n");
	reset();
	d = mk(0, "d", 1);
	x = mk(d, "sub", 1);
	mk(x, "f", 0);
	mk(d, "f", 0);
	fail_open_rc = RC_NOTIMPL;
	fail_open_after = 1;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_NOTIMPL, "the walk reports it");
	CHECK_EQ(removes + rmdirs, 0, "and removes nothing, by no other way either");
	CHECK_EQ(opens, 1, "nor tries to open anything else");
	CHECK_EQ(alive_count(), 4, "the tree is intact");

	printf("\n--- #607: an empty directory that cannot be read ---\n");
	reset();
	d = mk(0, "d", 1);
	nodes[d].open_rc = RC_EACCES;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, 0, "it is removed, as without the recursive option");
	CHECK_EQ(alive_count(), 0, "and is gone");

	reset();
	d = mk(0, "d", 1);
	x = mk(d, "sub", 1);
	mk(d, "f", 0);
	nodes[x].open_rc = RC_EACCES;   /* the empty subdirectory */
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, 0, "also inside a tree");
	CHECK_EQ(alive_count(), 0, "which is removed whole");

	reset();
	d = mk(0, "d", 1);
	mk(d, "f", 0);
	nodes[d].open_rc = RC_EACCES;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_EACCES, "one with entries is refused, not reported as not empty");
	CHECK_EQ(alive_count(), 2, "and stays whole");

	reset();
	d = mk(0, "d", 1);
	x = mk(d, "sub", 1);
	mk(x, "f", 0);
	nodes[x].open_rc = RC_EACCES;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_EACCES, "the same for a subdirectory with entries");
	CHECK_EQ(alive_count(), 3, "and the tree stays whole");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	reset();
	d = mk(0, "d", 1);
	nodes[d].open_rc = RC_IO;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_IO, "any other failure to open is not followed by a remove");
	CHECK_EQ(rmdirs, 0, "no rmdir");

	printf("\n--- #746: a mount point directly in the directory ---\n");
	reset();
	d = mk(0, "d", 1);
	mk(d, "a", 0);
	x = mk(d, "mnt", 1);
	nodes[x].mount = 1;
	f = mk(x, "f", 0);
	mk(d, "z", 0);
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_XDEV, "the delete is refused");
	CHECK(nodes[f].alive, "what is mounted there stays");
	CHECK_EQ(removes + rmdirs, 0, "nothing was removed, before or after it");
	CHECK_EQ(alive_count(), 5, "the tree is intact");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- #746: an empty one, deep below, behind files ---\n");
	reset();
	d = mk(0, "d", 1);
	mk(d, "f1", 0);
	x = mk(d, "before", 1);
	mk(x, "f2", 0);
	x = mk(d, "a", 1);
	mk(x, "f3", 0);
	x = mk(x, "b", 1);
	x = mk(x, "mnt", 1);
	nodes[x].mount = 1;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_XDEV, "the delete is refused");
	CHECK_EQ(removes + rmdirs, 0, "nothing listed before it was removed");
	CHECK_EQ(alive_count(), 8, "the tree is intact");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- #746: a mount point nobody may read ---\n");
	reset();
	d = mk(0, "d", 1);
	mk(d, "f", 0);
	x = mk(d, "mnt", 1);
	nodes[x].mount = 1;
	nodes[x].open_rc = RC_EACCES;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_XDEV, "it is still seen");
	CHECK_EQ(removes + rmdirs, 0, "nothing was removed");

	printf("\n--- #746: the mount point itself, and \"/\" ---\n");
	reset();
	d = mk(0, "d", 1);
	x = mk(d, "mnt", 1);
	nodes[x].mount = 1;
	mk(x, "f", 0);
	rc = uss_delete_tree(NULL, &ops, "/d/mnt");
	CHECK_EQ(rc, USS_DEL_MOUNTPOINT, "a mounted file system is not emptied");
	CHECK_EQ(removes + rmdirs, 0, "no delete step at all");
	rc = uss_delete_tree(NULL, &ops, "/");
	CHECK_EQ(rc, USS_DEL_MOUNTPOINT, "nor is the root");
	CHECK_EQ(removes + rmdirs, 0, "no delete step at all");
	CHECK_EQ(alive_count(), 3, "the tree is intact");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- #746: is the path a mount point ---\n");
	CHECK(uss_delete_is_mount(NULL, &ops, "/d/mnt"), "a mount point");
	CHECK(uss_delete_is_mount(NULL, &ops, "/"), "the root");
	CHECK(!uss_delete_is_mount(NULL, &ops, "/d"), "a directory");
	CHECK(!uss_delete_is_mount(NULL, &ops, "/d/missing"), "nothing");
	fail_stat_rc = RC_IO;
	CHECK(!uss_delete_is_mount(NULL, &ops, "/d/mnt"), "a stat that fails");

	printf("\n--- #746: mounted while the delete runs ---\n");
	reset();
	d = mk(0, "d", 1);
	x = mk(d, "sub", 1);
	f = mk(x, "f", 0);
	mount_node = x;
	mount_at_open = 4;   /* the removing pass opens sub */
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_XDEV, "the removing pass does not go in either");
	CHECK(nodes[f].alive, "what is mounted there stays");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- #746: a tree that is too deep behind a file ---\n");
	reset();
	d = mk(0, "d", 1);
	f = mk(d, "f", 0);
	x = d;
	for (t = 0; t < USS_DEL_MAX_DEPTH; t++) x = mk(x, "a", 1);
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, USS_DEL_TOODEEP, "refused");
	CHECK(nodes[f].alive, "the file listed before it is still there");
	CHECK_EQ(removes + rmdirs, 0, "nothing was removed");

	printf("\n--- an entry that changed after it was listed ---\n");
	reset();
	d = mk(0, "d", 1);
	mk(d, "f1", 0);
	f = mk(d, "f2", 0);
	fail_remove_rc = RC_NOFILE;   /* gone between the listing and the call */
	fail_remove_after = 1;
	rc = uss_delete_tree(NULL, &ops, "/d");
	CHECK_EQ(rc, RC_NOFILE, "an entry that is gone stops the walk");
	CHECK(nodes[f].alive, "and nothing after it is done");

	reset();
	t = mk(0, "t", 1);
	sub = mk(t, "sub", 1);
	v = mk(0, "v", 1);
	v1 = mk(v, "f1", 0);
	swap_node = sub;
	swap_to = v;
	swap_at_open = 2;             /* before sub is opened */
	rc = uss_delete_tree(NULL, &ops, "/t");
	CHECK_EQ(rc, RC_NOTDIR, "a listed directory that is a link by now is not opened");
	CHECK(nodes[v1].alive, "what the link names stays");
	CHECK_EQ(opens, 2, "and there is no second attempt");

	reset();
	t = mk(0, "t", 1);
	sub = mk(t, "sub", 1);
	v = mk(0, "v", 1);
	v1 = mk(v, "f1", 0);
	swap_node = sub;
	swap_to = v;
	swap_at_open = 4;             /* the removing pass opens sub */
	rc = uss_delete_tree(NULL, &ops, "/t");
	CHECK_EQ(rc, RC_NOTDIR, "the same while the entries are removed");
	CHECK(nodes[v1].alive, "what the link names stays");
	CHECK_EQ(opens, 4, "and there is no second attempt");

	printf("\n--- renamed while the walk runs: the directory itself ---\n");
	reset();
	t = mk(0, "t", 1);
	sub = mk(t, "sub", 1);
	f = mk(sub, "f1", 0);
	mk(sub, "f2", 0);
	v = mk(0, "v", 1);
	v1 = mk(v, "f1", 0);
	v2 = mk(v, "f2", 0);
	swap_node = sub;
	swap_to = v;
	swap_at_remove = 1;
	rc = uss_delete_tree(NULL, &ops, "/t");
	CHECK(nodes[v1].alive && nodes[v2].alive, "the other directory keeps its files");
	CHECK(!nodes[f].alive, "the walk went on in the directory it had opened");
	CHECK_EQ(rc, RC_NOTDIR, "and stops at the link that has the name now");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- renamed while the walk runs: one level higher ---\n");
	reset();
	t = mk(0, "t", 1);
	mid = mk(t, "mid", 1);
	sub = mk(mid, "sub", 1);
	f = mk(sub, "f1", 0);
	mk(sub, "f2", 0);
	v = mk(0, "v", 1);
	x = mk(v, "sub", 1);
	v1 = mk(x, "f1", 0);
	v2 = mk(x, "f2", 0);
	swap_node = mid;
	swap_to = v;
	swap_at_remove = 1;
	rc = uss_delete_tree(NULL, &ops, "/t");
	CHECK(nodes[v1].alive && nodes[v2].alive, "the other directory keeps its files");
	CHECK(nodes[x].alive, "and its subdirectory");
	CHECK(!nodes[f].alive && !nodes[sub].alive, "the walk finished the directories it had opened");
	CHECK_EQ(rc, RC_NOTDIR, "and stops at the link that has the name now");
	CHECK_EQ(open_now, 0, "no directory handle left open");

	printf("\n--- a target that ends in . or .. ---\n");
	CHECK(uss_del_dot_target("/a/."), "/a/.");
	CHECK(uss_del_dot_target("/a/.."), "/a/..");
	CHECK(uss_del_dot_target("/a/./"), "/a/./");
	CHECK(uss_del_dot_target("/a/..//"), "/a/..//");
	CHECK(uss_del_dot_target("/."), "/.");
	CHECK(uss_del_dot_target("/.."), "/..");
	CHECK(!uss_del_dot_target("/a"), "/a");
	CHECK(!uss_del_dot_target("/a/.b"), "/a/.b");
	CHECK(!uss_del_dot_target("/a/b."), "/a/b.");
	CHECK(!uss_del_dot_target("/a/..."), "/a/...");
	CHECK(!uss_del_dot_target("/a/..b"), "/a/..b");
	CHECK(!uss_del_dot_target("/a/./b"), "/a/./b");
	CHECK(!uss_del_dot_target("/a/../b"), "/a/../b");
	CHECK(!uss_del_dot_target("/"), "/");

	return mbt_test_summary("TSTUSSDL");
}
