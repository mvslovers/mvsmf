/*
 * tstsubds.c - #477: the data set name of a job submit "file" member.
 *
 * submit_file() copied the quoted text into dsname[45] with a length taken
 * from the request, so a 45-character name wrote past the buffer on the
 * stack. The caller's buffer here is followed by a canary, and an over-long
 * name must be refused without touching a byte of it. The limits are those of
 * the parts: 44 for the data set name, 8 for the member, so DSN(MEMBER) is
 * accepted up to 54 characters and refused when either part is too long.
 *
 * submit_dsname() checks the shape (quotes, parentheses, length) only, never
 * the alphabet (MVS-526): a `DD:`, a `*` or a colon is, to this function, just
 * a character in a data set name. submit_file() (jobsapi.c) now runs the
 * output of this function through dsname_chars_ok()/member_chars_ok()
 * (dsnchk.h) before require_access() and fopen() -- the second half of this
 * file drives that same composition, so the forms the vulnerability used are
 * covered at the boundary they actually fail at.
 *
 * This test drives the REAL functions: src/subdsn.c and src/dsnchk.c are
 * #included below.
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/subdsn.c"
#include "../../src/dsnchk.c"

#define CANARY	0x5A
#define NCANARY	24

struct slot {
	char	dsname[SUBDSN_SIZE];
	char	canary[NCANARY];
};

static int
canary_intact(const struct slot *s)
{
	for (int ii = 0; ii < NCANARY; ii++) {
		if ((unsigned char)s->canary[ii] != CANARY) return 0;
	}
	return 1;
}

/* two slashes, a quote, the text, a quote */
static void
quoted(char *out, const char *text)
{
	strcpy(out, "//'");
	strcat(out, text);
	strcat(out, "'");
}

/* n times 'A' */
static void
fill(char *out, size_t n)
{
	memset(out, 'A', n);
	out[n] = '\0';
}

/* the whole request value is given; the name comes out without any quote */
static void
check_file(const char *what, const char *file, const char *text, int want_rc)
{
	struct slot s;
	char msg[120];
	int rc;

	memset(s.dsname, '#', sizeof(s.dsname));
	memset(s.canary, CANARY, sizeof(s.canary));

	rc = submit_dsname(file, s.dsname, sizeof(s.dsname));

	snprintf(msg, sizeof(msg), "%s: rc", what);
	CHECK_EQ(rc, want_rc, msg);
	snprintf(msg, sizeof(msg), "%s: nothing written past the buffer", what);
	CHECK(canary_intact(&s), msg);
	if (want_rc == 0) {
		snprintf(msg, sizeof(msg), "%s: name", what);
		CHECK(strcmp(s.dsname, text) == 0, msg);
	} else {
		snprintf(msg, sizeof(msg), "%s: buffer untouched", what);
		CHECK(s.dsname[0] == '#', msg);
	}
}

static void
check_name(const char *what, const char *text, int want_rc)
{
	char file[160];

	quoted(file, text);
	check_file(what, file, text, want_rc);
}

/* #493: Zowe CLI wraps an already quoted name once more: //''DSN(MEMBER)'' */
static void
check_double_quoted(const char *what, const char *text, int want_rc)
{
	char file[160];

	strcpy(file, "//''");
	strcat(file, text);
	strcat(file, "''");
	check_file(what, file, text, want_rc);
}

/* The split + alphabet check submit_file() runs on submit_dsname()'s output,
   before require_access() and fopen() -- mirrored here rather than driven
   through submit_file() itself, which needs httpx and a live session. */
static int
submit_name_ok(const char *dsname)
{
	const char	*paren = strchr(dsname, '(');
	char		base[DSNAME_MAX + 1];
	char		member[MEMBER_MAX + 1];
	size_t		baselen = paren ? (size_t)(paren - dsname) : strlen(dsname);

	if (baselen >= sizeof(base)) baselen = sizeof(base) - 1;
	memcpy(base, dsname, baselen);
	base[baselen] = '\0';

	member[0] = '\0';
	if (paren) {
		const char	*mstart = paren + 1;
		size_t		mlen = strlen(mstart);

		if (mlen > 0) mlen--;	/* the closing ')' */
		if (mlen >= sizeof(member)) mlen = sizeof(member) - 1;
		memcpy(member, mstart, mlen);
		member[mlen] = '\0';
	}

	return dsname_chars_ok(base) && (!paren || member_chars_ok(member));
}

/* submit_dsname() output, then the same alphabet check submit_file() runs. */
static void
check_submit_ok(const char *what, const char *file, int want_ok)
{
	char	dsname[SUBDSN_SIZE];
	char	msg[160];

	CHECK_EQ(submit_dsname(file, dsname, sizeof(dsname)), 0, what);
	snprintf(msg, sizeof(msg), "%s: alphabet", what);
	CHECK_EQ(submit_name_ok(dsname), want_ok, msg);
}

int
main(void)
{
	char dsn[128];
	char text[160];

	CHECK_EQ(SUBDSN_SIZE, 55, "buffer holds 44 + ( + 8 + ) + NUL");

	check_name("plain name", "SYS1.PROCLIB(X)", 0);
	check_name("one character", "A", 0);

	fill(dsn, DSNAME_MAX);
	check_name("44 characters", dsn, 0);

	strcpy(text, dsn);
	strcat(text, "(MEMBER01)");
	check_name("44-character name with an 8-character member", text, 0);

	check_name("36-character name with a member",
		   "PROD.PAYROLL.MONTHLY.RUN.JCL.LIBRARY(MONTHEND)", 0);

	fill(dsn, DSNAME_MAX + 1);
	check_name("45 characters", dsn, -1);
	fill(dsn, 100);
	check_name("100 characters", dsn, -1);

	fill(dsn, DSNAME_MAX + 1);
	strcpy(text, dsn);
	strcat(text, "(MEMBER)");
	check_name("45-character name with a member", text, -1);

	fill(dsn, DSNAME_MAX);
	strcpy(text, dsn);
	strcat(text, "(MEMBER012)");
	check_name("9-character member", text, -1);

	check_name("member without closing parenthesis", "MY.PDS(MEMBER", -1);
	check_name("empty member", "MY.PDS()", -1);
	check_name("empty name before the member", "(MEMBER)", -1);
	check_name("text after the closing parenthesis", "MY.PDS(MEM)X", -1);

	/* #493: the doubly quoted form, //''DSN(MEMBER)'' */
	check_double_quoted("double quotes: member", "IBMUSER.MVSMF.TESTJCL(IEFBR14)", 0);
	check_double_quoted("double quotes: sequential", "MY.JCL", 0);
	check_double_quoted("double quotes: one character", "A", 0);

	fill(dsn, DSNAME_MAX);
	check_double_quoted("double quotes: 44 characters", dsn, 0);
	strcpy(text, dsn);
	strcat(text, "(MEMBER01)");
	check_double_quoted("double quotes: 44 + 8", text, 0);

	fill(dsn, DSNAME_MAX + 1);
	check_double_quoted("double quotes: 45 characters", dsn, -1);
	strcpy(text, dsn);
	strcat(text, "(MEMBER)");
	check_double_quoted("double quotes: 45 + member", text, -1);
	fill(dsn, DSNAME_MAX);
	strcpy(text, dsn);
	strcat(text, "(MEMBER012)");
	check_double_quoted("double quotes: 9-character member", text, -1);

	check_double_quoted("double quotes: no closing parenthesis", "MY.PDS(MEMBER", -1);
	check_double_quoted("double quotes: empty member", "MY.PDS()", -1);
	check_double_quoted("double quotes: empty name", "", -1);

	/* quotes that do not pair up are refused */
	check_file("opening pair only", "//''MY.PDS(MEM)'", "", -1);
	check_file("closing pair only", "//'MY.PDS(MEM)''", "", -1);
	check_file("three quotes each side", "//'''MY.JCL'''", "", -1);

	/* shapes of the whole request value */
	{
		struct slot s;

		memset(s.canary, CANARY, sizeof(s.canary));
		CHECK_EQ(submit_dsname("MY.JCL", s.dsname, sizeof(s.dsname)), -1,
			 "no quotes");
		CHECK_EQ(submit_dsname("'MY.JCL'", s.dsname, sizeof(s.dsname)), -1,
			 "no leading slashes");
		CHECK_EQ(submit_dsname("//'MY.JCL", s.dsname, sizeof(s.dsname)), -1,
			 "no closing quote");
		CHECK_EQ(submit_dsname("//''", s.dsname, sizeof(s.dsname)), -1,
			 "empty name");
		CHECK_EQ(submit_dsname("", s.dsname, sizeof(s.dsname)), -1,
			 "empty text");
		CHECK_EQ(submit_dsname("//'ABCDEF'", s.dsname, 6), -1,
			 "caller buffer too small for the name");
		CHECK(canary_intact(&s), "shapes: canary intact");
	}

	/* MVS-526: submit_dsname() parses these shapes fine -- the alphabet is
	   the only thing that is wrong with them, and that is checked
	   separately, by the same composition submit_file() runs. */
	check_submit_ok("usual sequential name", "//'SYS1.PROCLIB'", 1);
	check_submit_ok("usual qualified member", "//'SYS1.PROCLIB(IEFBR14)'", 1);
	check_submit_ok("a colon in the name", "//'DD:SYSIN'", 0);
	check_submit_ok("a colon, already lower case", "//'dd:sysin'", 0);
	check_submit_ok("a leading asterisk", "//'*SYSIN'", 0);
	check_submit_ok("a hyphen in a member", "//'MY.PDS(MEM-1)'", 0);
	check_submit_ok("a dot in a member", "//'MY.PDS(MEM.1)'", 0);
	check_submit_ok("a hyphen in the data set name is fine",
		"//'MY-DATA.SET-1'", 1);

	return mbt_test_summary("TSTSUBDS");
}
