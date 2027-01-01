/*
 * tstvolmt.c - #707: every volume of a catalog entry is asked for, and only
 * "not mounted" refuses.
 *
 * A data set on a volume that is not mounted stopped the whole server, because
 * the allocation waits for the operator. The handlers ask first. LOCWORK names
 * the first volume only, so the list is walked here.
 *
 * This test drives the REAL function: src/volmnt.c is #included below.
 *
 * Runs on host via `mbt test`.
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/volmnt.c"

#define AREA_LEN	268		/* sizeof(LOCWORK) */

/* A volume is "not mounted" when its serial starts with 'N', "in error" when
   it starts with 'E'. The serials asked for are collected. */
typedef struct {
	int	calls;
	char	seen[32][7];
} ASKED;

static int
fake_obtain(const char *volser, void *ctx)
{
	ASKED	*a = (ASKED *) ctx;

	if (a->calls < 32) {
		memcpy(a->seen[a->calls], volser, 6);
		a->seen[a->calls][6] = '\0';
	}
	a->calls++;
	if (volser[0] == 'N') return 4;
	if (volser[0] == 'E') return 12;
	return 0;
}

static void
build(unsigned char *area, unsigned count, const char *const *vols, int n)
{
	int	i;

	memset(area, 0, AREA_LEN);
	area[0] = (unsigned char) (count >> 8);
	area[1] = (unsigned char) count;
	for (i = 0; i < n; i++) {
		unsigned char	*e = area + 2 + i * 12;

		memset(e, 0x30, 4);		/* device type */
		memcpy(e + 4, vols[i], 6);
	}
}

static int
run(unsigned count, const char *const *vols, int n, size_t size, ASKED *a)
{
	unsigned char	area[AREA_LEN];

	build(area, count, vols, n);
	memset(a, 0, sizeof(*a));
	return volmnt_missing(area, size, fake_obtain, a);
}

int main(void)
{
	static const char *const one_ok[]  = { "PUB000" };
	static const char *const one_no[]  = { "NOVOL1" };
	static const char *const two[]     = { "PUB000", "NOVOL1" };
	static const char *const first[]   = { "NOVOL1", "PUB000" };
	static const char *const error[]   = { "ERRVOL", "PUB000" };
	const char	*many[22];
	ASKED		a;
	int		i;

	CHECK_EQ(run(1, one_ok, 1, AREA_LEN, &a), 0, "one mounted volume passes");
	CHECK_EQ(a.calls, 1, "and it was asked for once");
	CHECK(strcmp(a.seen[0], "PUB000") == 0, "with the serial of entry 1");

	CHECK_EQ(run(1, one_no, 1, AREA_LEN, &a), 1, "one unmounted volume refuses");

	CHECK_EQ(run(2, two, 2, AREA_LEN, &a), 1,
		"only the second volume missing still refuses");
	CHECK_EQ(a.calls, 2, "both were asked for");
	CHECK(strcmp(a.seen[1], "NOVOL1") == 0, "the second serial is at stride 12");

	CHECK_EQ(run(2, first, 2, AREA_LEN, &a), 1, "the first one missing refuses");
	CHECK_EQ(a.calls, 1, "and the walk stops there");

	CHECK_EQ(run(2, error, 2, AREA_LEN, &a), 0,
		"another OBTAIN return code does not refuse");
	CHECK_EQ(a.calls, 2, "and the walk goes on");

	CHECK_EQ(run(0, one_no, 1, AREA_LEN, &a), 0, "no volume, nothing to refuse");
	CHECK_EQ(a.calls, 0, "and nothing is asked");

	for (i = 0; i < 22; i++) {
		many[i] = "PUB000";
	}
	many[19] = "NOVOL1";
	CHECK_EQ(run(20, many, 22, AREA_LEN, &a), 1, "the 20th volume is read");
	many[19] = "PUB000";
	many[20] = "NOVOL1";
	CHECK_EQ(run(999, many, 22, AREA_LEN, &a), 0,
		"a wild count stops at 20 volumes");
	CHECK_EQ(a.calls, 20, "20 calls");

	CHECK_EQ(run(2, two, 2, 14, &a), 0,
		"an entry that does not fit the area is not read");
	CHECK_EQ(a.calls, 1, "only the first");
	CHECK_EQ(run(2, two, 2, 1, &a), 0, "an area without a count is empty");

	return mbt_test_summary("TSTVOLMT");
}
