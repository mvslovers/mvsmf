/*
 * tstdsnch.c - the character and qualifier check of dsnchk.h.
 *
 * normalize_dsn() (dsapi.c) and submit_dsname() (subdsn.c) checked length and
 * shape but never the alphabet, so a colon, a quote, a parenthesis or a
 * leading '*' passed through to fopen() unchanged -- the characters libc370's
 * __fpopn() reads itself, before it ever treats the text as a data set name.
 * dsname_chars_ok()/member_chars_ok() are the one place that now checks it,
 * so every one of the 256 byte values is driven through here, at the first
 * position (where the rule is narrower: no digit) and at a later one, plus
 * the qualifier and length boundaries.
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

	printf("--- the forms the vulnerability used ---\n");
	check_ds("DD:SYSIN", 0);		/* colon is not an MVS name character */
	check_ds("dd:SYSIN", 0);		/* checked after the fold, but on its own merit too */
	check_ds("*SYSIN", 0);			/* leading '*' is not a qualifier start */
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
	check_ds("A.B.C.D.E.F.G.H", 1);	/* 8 qualifiers */
	check_ds("A.B.C.D.E.F.G.H.I", 0);	/* 9 qualifiers */

	return mbt_test_summary("TSTDSNCH");
}
