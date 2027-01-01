/*
 * tstussid.c - #607: a UFS session whose user could not be set is not used.
 *
 * uss_get_ufs() ignored every positive return code of ufs_setuser(), so a
 * refused call left the request on whatever user the session had.
 *
 * ====================================================================
 * This test drives the REAL decision: src/ussident.c is #included below.
 * ====================================================================
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/ussident.c"

static int  answer_rc;
static int  calls;
static char got_user[32];
static char got_group[32];

static int
op_setuser(void *ctx, const char *userid, const char *group)
{
	(void)ctx;
	calls++;
	strcpy(got_user, userid);
	strcpy(got_group, group);
	return answer_rc;
}

static const USS_IDENT_OPS ops = { op_setuser };

// A name field as the ACEE has it: 9 bytes, the length and the characters.
static const unsigned char *
field(unsigned char *out, const char *text)
{
	unsigned i;

	if (!text) return NULL;
	memset(out, 0, USS_IDENT_NAME);
	for (i = 0; i < USS_IDENT_NAME && text[i] != '\0'; i++) {
		out[i] = (unsigned char)text[i];
	}
	return out;
}

static int
set(int setuser_rc, const char *user, const char *group, char *userid,
	int *rc)
{
	unsigned char u[USS_IDENT_NAME];
	unsigned char g[USS_IDENT_NAME];

	answer_rc = setuser_rc;
	calls = 0;
	got_user[0] = '\0';
	got_group[0] = '\0';
	return uss_set_identity(NULL, &ops, field(u, user), field(g, group),
		userid, rc);
}

int
main(void)
{
	char userid[USS_IDENT_NAME];
	int rc;

	/* A length byte, then the name; what follows it is not part of it. */
	CHECK_EQ(set(0, "\006IBMUSERxx", "\004SYS1xx", userid, &rc),
		USS_IDENT_OK, "the user is set");
	CHECK_EQ(rc, 0, "without a code");
	CHECK_EQ(calls, 1, "with one call");
	CHECK_EQ(strcmp(got_user, "IBMUSE"), 0, "the length counts");
	CHECK_EQ(strcmp(got_group, "SYS1"), 0, "for the group too");
	CHECK_EQ(strcmp(userid, got_user), 0, "the caller gets the user ID");

	CHECK_EQ(set(0, "\011ABCDEFGHI", NULL, userid, &rc), USS_IDENT_OK,
		"a length over 8 is cut");
	CHECK_EQ(strcmp(got_user, "ABCDEFGH"), 0, "to 8 characters");
	CHECK_EQ(strcmp(got_group, ""), 0, "no group is an empty one");

	/* Every refusal UFSD has for SETUSER. */
	CHECK_EQ(set(84, "\004USER", "\004SYS1", userid, &rc),
		USS_IDENT_FAILED, "UFSD_RC_PERM fails");
	CHECK_EQ(rc, 84, "with its code");
	CHECK_EQ(set(20, "\004USER", "\004SYS1", userid, &rc),
		USS_IDENT_FAILED, "UFSD_RC_INVALID fails");
	CHECK_EQ(rc, 20, "with its code");
	CHECK_EQ(set(16, "\004USER", "\004SYS1", userid, &rc),
		USS_IDENT_FAILED, "UFSD_RC_BADSESS fails");
	CHECK_EQ(rc, 16, "with its code");

	CHECK_EQ(set(-1, "\004USER", "\004SYS1", userid, &rc),
		USS_IDENT_NOUFSD, "a request that never went out is no UFSD");

	/* No user to set: UFSD is not asked, and the session is not used. */
	CHECK_EQ(set(0, NULL, NULL, userid, &rc), USS_IDENT_FAILED,
		"no ACEE fails");
	CHECK_EQ(calls, 0, "without a call");
	CHECK_EQ(set(0, "\000", "\004SYS1", userid, &rc), USS_IDENT_FAILED,
		"an empty user ID fails");
	CHECK_EQ(calls, 0, "without a call");

	return mbt_test_summary("TSTUSSID");
}
