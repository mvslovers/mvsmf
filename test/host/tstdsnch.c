/*
 * tstdsnch.c - the character and qualifier check of dsnchk.h.
 *
 * dsname_chars_ok()/member_chars_ok() decide whether a name taken from a
 * request is a well-formed MVS name; dslevel_chars_ok() checks the characters
 * of a data set list level. Every one of the 256 byte values is
 * driven through here, at the first position (where the rule is narrower: no
 * digit) and at a later one, plus the qualifier and length boundaries.
 *
 * This test drives the REAL functions: src/dsnchk.c is #included below.
 *
 * Runs on host via `mbt test`.
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/dsnchk.c"

static char msg[200];

static void
check_ds(const char *name, int want)
{
	snprintf(msg, sizeof(msg), "dsname_chars_ok(\"%s\") is %d",
		name ? name : "NULL", want);
	CHECK_EQ(dsname_chars_ok(name), want, msg);
}

static void
check_mbr(const char *name, int want)
{
	snprintf(msg, sizeof(msg), "member_chars_ok(\"%s\") is %d",
		name ? name : "NULL", want);
	CHECK_EQ(member_chars_ok(name), want, msg);
}

/* one character, at a given position of an otherwise well-formed name */
static int
first_ok(unsigned char c)
{
	return strchr(DSNCHK_FIRST, (char) c) != NULL;
}

static int
rest_ds_ok(unsigned char c)
{
	return strchr(DSNCHK_REST_DS, (char) c) != NULL;
}

static int
rest_mbr_ok(unsigned char c)
{
	return strchr(DSNCHK_REST_MBR, (char) c) != NULL;
}

int
main(void)
{
	int	c;
	char	one[2];
	char	two[3];

	printf("--- every byte value, first position ---\n");
	one[1] = '\0';
	for (c = 0; c < 256; c++) {
		/* \0 is "no character at all", not "the byte 0x00 at this
		   position" -- covered separately below. */
		if (c == 0) continue;
		one[0] = (char) c;
		snprintf(msg, sizeof(msg),
			"dsname_chars_ok(one byte 0x%02X) is %d", c, first_ok((unsigned char) c));
		CHECK_EQ(dsname_chars_ok(one), first_ok((unsigned char) c), msg);
		snprintf(msg, sizeof(msg),
			"member_chars_ok(one byte 0x%02X) is %d", c, first_ok((unsigned char) c));
		CHECK_EQ(member_chars_ok(one), first_ok((unsigned char) c), msg);
	}

	printf("--- every byte value, second position (dataset) ---\n");
	two[0] = 'A';
	two[2] = '\0';
	for (c = 1; c < 256; c++) {
		int want;

		two[1] = (char) c;
		want = rest_ds_ok((unsigned char) c);
		snprintf(msg, sizeof(msg),
			"dsname_chars_ok(\"A\" + 0x%02X) is %d", c, want);
		CHECK_EQ(dsname_chars_ok(two), want, msg);
	}

	printf("--- every byte value, second position (member) ---\n");
	for (c = 1; c < 256; c++) {
		int want;

		two[1] = (char) c;
		want = rest_mbr_ok((unsigned char) c);
		snprintf(msg, sizeof(msg),
			"member_chars_ok(\"A\" + 0x%02X) is %d", c, want);
		CHECK_EQ(member_chars_ok(two), want, msg);
	}

	printf("--- a literal NUL inside the name ends it, not a character ---\n");
	/* the string "A\0B" is, to every C string function, just "A" -- there is
	   no way to pass an embedded NUL through a NUL-terminated argument, and
	   this says so rather than leaving it untested. */
	{
		char embedded[4] = { 'A', '\0', 'B', '\0' };
		check_ds(embedded, 1);
	}

	printf("--- the usual shapes ---\n");
	check_ds("SYS1.PROCLIB", 1);
	check_ds("IBMUSER.SVEN541.JCL", 1);
	check_ds("A", 1);
	check_ds("$MASTER", 1);
	check_ds("#TEMP", 1);
	check_ds("@PROD", 1);
	check_ds("MY-DATA.SET-1", 1);
	check_ds("A1.B2.C3.D4.E5.F6.G7.H8", 1);	/* 8 one-char-plus-digit quals */

	check_mbr("MEMBER1", 1);
	check_mbr("$INDEX", 1);
	check_mbr("IEFBR14", 1);

	printf("--- the LPALIB exception: '{' in a member, never first ---\n");
	check_mbr("IGC0002{", 1);		/* measured in SYS1.LPALIB */
	check_mbr("{IGC0002", 0);		/* '{' is never the first character */
	check_ds("SYS1.LPALIB", 1);
	check_ds("A{B", 0);			/* a data set qualifier never takes it */

	printf("--- characters a name may not hold ---\n");
	check_ds("MY:NAME", 0);			/* colon */
	check_ds("my.name", 0);			/* checked after the fold only */
	check_ds("'MY.DSN'", 0);		/* quote */
	check_ds("MY.DSN(MEM)", 0);		/* parenthesis is not part of a qualifier */
	check_ds("MY DSN", 0);			/* blank */
	check_ds("", 0);
	check_ds(NULL, 0);

	check_mbr("MEM(1)", 0);
	check_mbr("MEM.1", 0);			/* member: no dot */
	check_mbr("MEM-1", 0);			/* member: no hyphen */
	check_mbr("", 0);
	check_mbr(NULL, 0);

	printf("--- qualifier shape ---\n");
	check_ds(".PROCLIB", 0);		/* leading dot: an empty qualifier */
	check_ds("PROCLIB.", 0);		/* trailing dot */
	check_ds("SYS1..PROCLIB", 0);		/* two dots: an empty qualifier */
	check_ds("1SYS.PROCLIB", 0);		/* qualifier starting with a digit */
	check_ds("-SYS.PROCLIB", 0);		/* qualifier starting with a hyphen */
	check_ds("SYS12345.PROCLIB", 1);	/* 8-character qualifier: fine */
	check_ds("SYS123456.PROCLIB", 0);	/* 9-character qualifier: too long */
	check_mbr("MEMBER12", 1);		/* 8 is fine... */
	check_mbr("MEMBER123", 0);		/* ...9 is not */

	printf("--- qualifier count ---\n");
	/* No limit of its own: the 44 characters the callers enforce bound the
	   count, at 22. */
	check_ds("A.B.C.D.E.F.G.H", 1);		/* 8 qualifiers */
	check_ds("A.B.C.D.E.F.G.H.I", 1);	/* 9 qualifiers */
	check_ds("A.B.C.D.E.F.G.H.I.J.K.L.M.N.O.P.Q.R.S.T.U.V", 1); /* 22 */

	printf("--- list level: every byte value ---\n");
	{
		static const char allowed[] =
			"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789$#@-.*?%";

		one[1] = '\0';
		two[0] = 'A';
		for (c = 1; c < 256; c++) {
			int want = strchr(allowed, (char) c) != NULL;

			one[0] = (char) c;
			snprintf(msg, sizeof(msg),
				"dslevel_chars_ok(one byte 0x%02X) is %d", c, want);
			CHECK_EQ(dslevel_chars_ok(one), want, msg);
			two[1] = (char) c;
			snprintf(msg, sizeof(msg),
				"dslevel_chars_ok(\"A\" + 0x%02X) is %d", c, want);
			CHECK_EQ(dslevel_chars_ok(two), want, msg);
		}
	}

	printf("--- list level: patterns ---\n");
	{
		static const char *const good[] = {
			"SYS1", "A.B.*", "**", "CURL*", "A?B", "A%B", "SYS1.",
			"$MASTER.#A.@B-C"
		};
		size_t	i;

		for (i = 0; i < sizeof(good) / sizeof(good[0]); i++) {
			snprintf(msg, sizeof(msg),
				"dslevel_chars_ok(\"%s\") is 1", good[i]);
			CHECK_EQ(dslevel_chars_ok(good[i]), 1, msg);
		}
		CHECK_EQ(dslevel_chars_ok(""), 0, "an empty level is not asked");
		CHECK_EQ(dslevel_chars_ok(NULL), 0, "no level");
		CHECK_EQ(dslevel_chars_ok("sys1"), 0, "checked after the fold only");
	}

	return mbt_test_summary("TSTDSNCH");
}
