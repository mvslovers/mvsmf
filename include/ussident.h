#ifndef USSIDENT_H
#define USSIDENT_H

/**
 * @file ussident.h
 * @brief The user a UFS session acts as (issue #607).
 *
 * mvsMF runs inside HTTPD, which is authorized: UFSD takes its word for who
 * the session is. Every USS request therefore sets the user of the session to
 * the user of the request, and a session whose user could not be set is not
 * used at all -- it would act as whoever it was before.
 *
 * The decision lives here, apart from ussapi.c, so the host test can drive
 * the real one. The one service it needs is injected through USS_IDENT_OPS;
 * ussapi.c supplies ufs_setuser(), the test a scripted one (see
 * test/host/tstussid.c).
 */

/** Room for a user ID or a group name, NUL included. */
#define USS_IDENT_NAME 9

/** The session acts as the request's user. */
#define USS_IDENT_OK      0

/** No UFSD could be reached: ufs_setuser() answered a negative value. */
#define USS_IDENT_NOUFSD  1

/** The user is not set: UFSD refused, or there is no user to set. */
#define USS_IDENT_FAILED  2

/**
 * @brief The service the decision needs.
 *
 * The instance is read-only -- keep it `static const` in the caller, since
 * MVSMF is link-edited RENT and a writable static would S0C4.
 */
typedef struct uss_ident_ops {
	/** ufs_setuser(): 0, a UFSD return code, or a negative value. */
	int (*setuser)(void *ctx, const char *userid, const char *group);
} USS_IDENT_OPS;

/**
 * @brief Set the user of a UFS session from the request's ACEE.
 *
 * @param ctx    Opaque context handed to the op.
 * @param ops    Service table.
 * @param user   The ACEE's user field of USS_IDENT_NAME bytes, a length byte
 *               and the characters; NULL when there is no ACEE.
 * @param group  The ACEE's group field, the same form; may be NULL.
 * @param userid Out, USS_IDENT_NAME bytes: the user ID, empty if none.
 * @param rc     Out: what ufs_setuser() answered, 0 if it was not asked.
 * @return one of the USS_IDENT_* codes above.
 */
int uss_set_identity(void *ctx, const USS_IDENT_OPS *ops,
	const unsigned char *user, const unsigned char *group,
	char *userid, int *rc) asm("UID0001");

#endif /* USSIDENT_H */
