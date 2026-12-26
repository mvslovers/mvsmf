/*
 * tstalcvl.c - the accepted values of dsorg, recfm and alcunit (allocval.h).
 *
 * The accepted sets are written out here as the test's own expectation, and
 * the checks are driven with them, with the values one byte longer for every
 * one of the 255 byte values, and with every record format of up to four
 * letters over the alphabet.
 *
 * This test drives the REAL functions: src/allocval.c is #included below.
 *
 * Runs on host via `mbt test`.
 */
#include <ctype.h>
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/allocval.c"

static const char *dsorgs[] = { "PS", "PSU", "PO", "POU", "DA", "DAU" };
static const char *units[] = { "TRK", "CYL" };

#define COUNT(a)	(sizeof(a) / sizeof((a)[0]))

static char msg[200];

static void
check(int (*ok)(const char *), const char *fn, const char *value, int want)
{
	snprintf(msg, sizeof(msg), "%s(\"%s\") is %d",
		fn, value ? value : "NULL", want);
	CHECK_EQ(ok(value), want, msg);
}

#define DSORG(v, want)		check(dsorg_value_ok, "dsorg", v, want)
#define RECFM(v, want)		check(recfm_value_ok, "recfm", v, want)
#define ALCUNIT(v, want)	check(alcunit_value_ok, "alcunit", v, want)

static int
listed(const char *value, const char **list, size_t n)
{
	char	up[16];
	size_t	i;

	for (i = 0; value[i] && i < sizeof(up) - 1; i++) {
		up[i] = (char) toupper((unsigned char) value[i]);
	}
	up[i] = '\0';

	for (i = 0; i < n; i++) {
		if (strcmp(up, list[i]) == 0) {
			return 1;
		}
	}
	return 0;
}

/* The rule for recfm, stated independently of the implementation: count. */
static int
recfm_expected(const char *value)
{
	int	seen[256] = {0};
	size_t	i;

	if (!value[0] || !strchr("FVU", toupper((unsigned char) value[0]))) {
		return 0;
	}
	for (i = 1; value[i]; i++) {
		int c = toupper((unsigned char) value[i]);

		if (!strchr("BSTAM", c) || seen[c]++) {
			return 0;
		}
	}
	return !(seen['A'] && seen['M']);
}

/* every value with one more byte behind it */
static void
check_appended(int (*ok)(const char *), const char *fn, const char *value,
	       const char **list, size_t n)
{
	char	longer[16];
	int	c;

	for (c = 1; c < 256; c++) {
		snprintf(longer, sizeof(longer), "%s%c", value, c);
		check(ok, fn, longer, listed(longer, list, n));
	}
}

int
main(void)
{
	static const char	alphabet[] = "FVUBSTAMfvubstamX";
	char			value[8];
	size_t			i;
	int			len, total, k;

	for (i = 0; i < COUNT(dsorgs); i++) {
		DSORG(dsorgs[i], 1);
		check_appended(dsorg_value_ok, "dsorg", dsorgs[i],
			dsorgs, COUNT(dsorgs));
	}
	for (i = 0; i < COUNT(units); i++) {
		ALCUNIT(units[i], 1);
		check_appended(alcunit_value_ok, "alcunit", units[i],
			units, COUNT(units));
	}

	/* lower and mixed case */
	DSORG("ps", 1);
	DSORG("Pou", 1);
	ALCUNIT("trk", 1);
	ALCUNIT("Cyl", 1);
	RECFM("fb", 1);
	RECFM("vBa", 1);

	/* nothing */
	DSORG(NULL, 0);
	DSORG("", 0);
	RECFM(NULL, 0);
	RECFM("", 0);
	ALCUNIT(NULL, 0);
	ALCUNIT("", 0);

	/* other values */
	DSORG("P", 0);
	DSORG("XS", 0);
	DSORG("VSAM", 0);
	DSORG(" PS", 0);
	DSORG("PS ", 0);
	ALCUNIT("TR", 0);
	ALCUNIT("BLK", 0);
	ALCUNIT("800", 0);
	ALCUNIT(" TRK", 0);

	/* typical and longest record formats */
	RECFM("F", 1);
	RECFM("V", 1);
	RECFM("U", 1);
	RECFM("FB", 1);
	RECFM("VB", 1);
	RECFM("FBA", 1);
	RECFM("VBM", 1);
	RECFM("VBS", 1);
	RECFM("FBSTA", 1);
	RECFM("VBSTM", 1);

	/* refused record formats */
	RECFM("FBB", 0);	/* a letter twice */
	RECFM("FAM", 0);	/* A and M */
	RECFM("VMBA", 0);
	RECFM("BF", 0);		/* wrong first letter */
	RECFM("FF", 0);
	RECFM("FV", 0);
	RECFM("FR", 0);
	RECFM("FD", 0);
	RECFM("FB ", 0);
	RECFM("FBSTAM", 0);

	/* a value cut to the seven characters of the handler's buffer */
	DSORG("PSUXXXX", 0);
	RECFM("FBSTAXX", 0);
	RECFM("FBSTABS", 0);
	ALCUNIT("TRKXXXX", 0);

	/* every record format of up to four letters */
	for (len = 1, total = 1; len <= 4; len++) {
		total *= (int) (sizeof(alphabet) - 1);
		for (k = 0; k < total; k++) {
			int	rest = k;

			for (i = 0; i < (size_t) len; i++) {
				value[i] = alphabet[rest % (sizeof(alphabet) - 1)];
				rest /= (int) (sizeof(alphabet) - 1);
			}
			value[len] = '\0';
			if (recfm_value_ok(value) != recfm_expected(value)) {
				RECFM(value, recfm_expected(value));
			}
		}
	}

	return mbt_test_summary("TSTALCVL");
}
