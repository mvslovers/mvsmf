/*
 * ussident.c - the user a UFS session acts as (issue #607).
 *
 * See include/ussident.h for why this is its own TU.
 *
 * Portable C on purpose: no httpd headers, no libufs, no statics. The host
 * test #includes it (test/host/tstussid.c) so the decision it drives is the
 * one that runs on MVS, not a copy of it.
 */

#include <string.h>

#include "ussident.h"

// A length-prefixed name of the ACEE as a string of at most 8 characters.
static void
acee_name(char *out, const unsigned char *field)
{
	unsigned len = field ? field[0] : 0;

	if (len > USS_IDENT_NAME - 1) len = USS_IDENT_NAME - 1;
	if (len) memcpy(out, field + 1, len);
	out[len] = '\0';
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_set_identity'");
#endif
int
uss_set_identity(void *ctx, const USS_IDENT_OPS *ops,
	const unsigned char *user, const unsigned char *group,
	char *userid, int *rc)
{
	char grpname[USS_IDENT_NAME];
	int urc;

	acee_name(userid, user);
	acee_name(grpname, group);
	*rc = 0;

	if (userid[0] == '\0') {
		return USS_IDENT_FAILED;
	}

	urc = ops->setuser(ctx, userid, grpname);
	*rc = urc;

	if (urc == 0) {
		return USS_IDENT_OK;
	}
	return (urc < 0) ? USS_IDENT_NOUFSD : USS_IDENT_FAILED;
}
