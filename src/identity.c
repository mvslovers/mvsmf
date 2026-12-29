/*
 * identity.c - the user a data set is opened under.
 *
 * See include/identity.h for how the window works and the rules it needs.
 */

#include <errno.h>
#include <stdio.h>

#include <mvs/dynalloc.h>
#include <mvs/lock.h>
#include <mvs/racf.h>
#include <mvs/recovery.h>

#include "identity.h"
#include "mvsmfctx.h"

/* The ENQ is named by the address of this field, which is the same for every
   request of the address space. */
#define IDENTITY_LOCK(ctx)	(&(ctx)->server_acee)

__asm__("\n&FUNC    SETC 'identity_enter'");
int
identity_enter(Session *session)
{
	MVSMF_CTX *ctx = session->ctx;

	/* without a user or the context there is nothing to set or to go back to */
	if (!ctx || !session->acee) {
		errno = EACCES;
		return -1;
	}

	/* 8: this task holds it, which would be a window inside a window */
	if (lock(IDENTITY_LOCK(ctx), LOCK_EXC) != 0) {
		errno = EACCES;
		return -1;
	}

	/* Read once, before mvsMF changes the field for the first time. Every
	   window goes back to this value and not to what it found. */
	if (!ctx->server_acee_read) {
		ctx->server_acee = racf_get_acee();
		ctx->server_acee_read = 1;
	}

	racf_set_acee(session->acee);

	return 0;
}

/* The order of the two steps matters: released first, the next window would
   have its user overwritten by this one. */
__asm__("\n&FUNC    SETC 'identity_leave'");
void
identity_leave(Session *session)
{
	MVSMF_CTX *ctx = session->ctx;

	if (!ctx || testlock(IDENTITY_LOCK(ctx), LOCK_EXC) != 8) {
		return;
	}

	racf_set_acee(ctx->server_acee);
	unlock(IDENTITY_LOCK(ctx), LOCK_EXC);
}

__asm__("\n&FUNC    SETC 'identity_reset'");
static int
identity_reset(MVSMF_CTX *ctx)
{
	/* an abend of the first window can come before the value is read */
	if (ctx->server_acee_read) {
		racf_set_acee(ctx->server_acee);
	}
	return 0;
}

__asm__("\n&FUNC    SETC 'identity_release'");
static int
identity_release(MVSMF_CTX *ctx)
{
	unlock(IDENTITY_LOCK(ctx), LOCK_EXC);
	return 0;
}

__asm__("\n&FUNC    SETC 'identity_recover'");
void
identity_recover(Session *session)
{
	MVSMF_CTX *ctx = session->ctx;

	if (!ctx || testlock(IDENTITY_LOCK(ctx), LOCK_EXC) != 8) {
		return;
	}

	/* Two separate steps, so that the ENQ is released even if the first one
	   abends. There is nothing to report then: the next window sets its own
	   user and puts the server's back. */
	(void) try(identity_reset, ctx);
	(void) try(identity_release, ctx);
}

__asm__("\n&FUNC    SETC 'user_fopen'");
FILE *
user_fopen(Session *session, const char *name, const char *mode)
{
	FILE	*fp;
	int	err;

	if (identity_enter(session) != 0) {
		return NULL;
	}
	fp = fopen(name, mode);
	err = errno;
	identity_leave(session);
	errno = err;

	return fp;
}

__asm__("\n&FUNC    SETC 'user_fclose'");
int
user_fclose(Session *session, FILE *fp)
{
	int	window;
	int	rc;
	int	err;

	if (!(fp->flags & (_FILE_FLAG_WRITE | _FILE_FLAG_APPEND))) {
		return fclose(fp);
	}

	window = (identity_enter(session) == 0);
	rc = fclose(fp);
	err = errno;
	if (window) {
		identity_leave(session);
	}
	errno = err;

	return rc;
}

__asm__("\n&FUNC    SETC 'user_remove'");
int
user_remove(Session *session, const char *name)
{
	int rc;
	int err;

	if (identity_enter(session) != 0) {
		return -1;
	}
	rc = remove(name);
	err = errno;
	identity_leave(session);
	errno = err;

	return rc;
}

__asm__("\n&FUNC    SETC 'user_rename'");
int
user_rename(Session *session, const char *from, const char *to)
{
	int rc;
	int err;

	if (identity_enter(session) != 0) {
		return -1;
	}
	rc = rename(from, to);
	err = errno;
	identity_leave(session);
	errno = err;

	return rc;
}

__asm__("\n&FUNC    SETC 'user_renmem'");
int
user_renmem(Session *session, const char *dsn, const char *from,
	const char *to)
{
	int rc;
	int err;

	if (identity_enter(session) != 0) {
		return -1;
	}
	rc = __renmem(dsn, from, to);
	err = errno;
	identity_leave(session);
	errno = err;

	return rc;
}

__asm__("\n&FUNC    SETC 'user_dsalc'");
int
user_dsalc(Session *session, char *ddname, const char *opts)
{
	int rc;
	int err;

	if (identity_enter(session) != 0) {
		return -1;
	}
	rc = __dsalcf(ddname, "%s", opts);
	err = errno;
	identity_leave(session);
	errno = err;

	return rc;
}

__asm__("\n&FUNC    SETC 'user_listpd'");
PDSLIST **
user_listpd(Session *session, const char *dsn, const char *member)
{
	PDSLIST	**list;
	int	err;

	if (identity_enter(session) != 0) {
		return NULL;
	}
	list = __listpd(dsn, member);
	err = errno;
	identity_leave(session);
	errno = err;

	return list;
}

__asm__("\n&FUNC    SETC 'user_listds'");
DSLIST **
user_listds(Session *session, const char *level, const char *option,
	const char *filter)
{
	DSLIST	**list;
	int	err;

	if (identity_enter(session) != 0) {
		return NULL;
	}
	list = __listds(level, option, filter);
	err = errno;
	identity_leave(session);
	errno = err;

	return list;
}

__asm__("\n&FUNC    SETC 'user_idcams'");
int
user_idcams(Session *session, IDCAMS_SYSPRINT fn, void *arg,
	const char *command)
{
	int rc;
	int err;

	if (identity_enter(session) != 0) {
		return -1;
	}
	rc = idcams_sysprint(fn, arg, "%s", command);
	err = errno;
	identity_leave(session);
	errno = err;

	return rc;
}

__asm__("\n&FUNC    SETC 'user_jesopen'");
JES *
user_jesopen(Session *session)
{
	JES	*jes;
	int	err;

	if (identity_enter(session) != 0) {
		return NULL;
	}
	jes = jesopen();
	err = errno;
	identity_leave(session);
	errno = err;

	return jes;
}

__asm__("\n&FUNC    SETC 'user_jesiropn'");
int
user_jesiropn(Session *session, VSFILE **vsfile)
{
	int rc;
	int err;

	if (identity_enter(session) != 0) {
		return -1;
	}
	rc = jesiropn(vsfile);
	err = errno;
	identity_leave(session);
	errno = err;

	return rc;
}
