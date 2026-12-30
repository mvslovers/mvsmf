/*
 * dsenq.c - the data set write lock on MVS (#674).
 *
 * The name of the lock and the wait loop are portable and live in dslock.c;
 * here are the ENQ itself, the resolution of a catalog alias, the allocation
 * for output under the lock, and the answers to the client. See
 * include/dslock.h and include/dsenq.h.
 */

#include <errno.h>
#include <stdio.h>
#include <string.h>

#include <mvs/clock.h>
#include <mvs/dd.h>
#include <mvs/dynalloc.h>
#include <mvs/enq.h>
#include <mvs/idcams.h>
#include <mvs/lock.h>
#include <mvs/thread.h>
#include <mvs/wto.h>

#include "common.h"
#include "dsapi_err.h"
#include "dsenq.h"
#include "identity.h"
#include "dslock.h"
#include "mvsmfctx.h"
#include "mvsmfmsg.h"

/* .01s units, for cthread_timed_wait() */
#define DSLOCK_PAUSE_TIME   10

/* How often a refused allocation for output is asked, DSLOCK_PAUSE_TIME apart.
   The lock is held by then, so whoever has the data set takes no lock, or only
   looks up its name before asking for one, as a writer of another server does
   (mvslovers/ftpd#560). */
#define DSOUT_TRIES         10

/* ds_real_name() */
#define DSNAME_ALLOC_FAILED	(-1)
#define DSNAME_NO_DD		(-2)

/* TOD clock units: bit 51 is one microsecond */
#define TOD_PER_SECOND      (1000000ULL << 12)

typedef struct dsenq_wait {
	Session			*session;
	unsigned long long	deadline;	/* TOD value */
	DSLOCK_QUEUE		*queue;		/* NULL: no order kept */
	unsigned		ticket;		/* 0: no place in it */
} DSENQ_WAIT;

/*
 * The name of the data set OPEN will work with.
 *
 * A writer that came in through a catalog alias and one that used the real
 * name must meet on one lock, and __locate() answers a volume only. Allocation
 * is what knows: the JFCB of a DD allocated by an alias carries the name of
 * the data set behind it. Nothing is opened.
 *
 * Returns 0, DSNAME_ALLOC_FAILED with the allocation's return code in *rc --
 * another job may hold the data set, and the catalog can still be asked -- or
 * DSNAME_NO_DD when the allocation left nothing to read the name from. Without
 * a name the caller must not write, since a lock taken on the name as typed
 * protects nothing.
 */
__asm__("\n&FUNC    SETC 'ds_real_name'");
static int
ds_real_name(Session *session, const char *dsname,
	char real[DSLOCK_RNAME_SIZE], int *rc)
{
	char		ddname[12] = {0};
	char		opts[DSLOCK_RNAME_SIZE + 24];
	DSAB		*dsab;
	TIOTDD		*tiotdd = NULL;
	const JFCB	*jfcb;
	const unsigned char *addr;
	unsigned	swa;
	int		result = DSNAME_NO_DD;
	int		freerc;

	snprintf(opts, sizeof(opts), "DSN=%s;DISP=SHR", dsname);
	*rc = user_dsalc(session, ddname, opts);
	if (*rc != 0) {
		return DSNAME_ALLOC_FAILED;
	}

	dsab = get_dsab(0, ddname);
	if (dsab) {
		tiotdd = (TIOTDD *) dsab->dsabtiot;
	}
	if (tiotdd) {
		/* the three-byte SWA address points 16 bytes short of the block */
		addr = (const unsigned char *) tiotdd->TIOEJFCB;
		swa = (unsigned) addr[0] << 16 | (unsigned) addr[1] << 8 | addr[2];
		if (swa) {
			jfcb = (const JFCB *) (swa + 16);
			if (dslock_rname(real, jfcb->jfcbdsnm,
					sizeof(jfcb->jfcbdsnm)) == 0) {
				result = 0;
			}
		}
	}

	/* the library stays allocated to the server: a job that wants it
	   exclusively waits, with no other hint why */
	freerc = __dsfree(ddname);
	if (freerc != 0) {
		wtof(MSG_DS_FREE_FAILED, ddname, dsname, freerc);
	}

	return result;
}

/* Runs in IDCAMS's output exit, on a small stack. */
__asm__("\n&FUNC    SETC 'ds_listcat'");
static void
ds_listcat_line(void *arg, int msgno, const char *text, int len)
{
	dslock_listcat_line((DSLOCK_LISTCAT *) arg, msgno, text, len);
}

/*
 * The name of the data set behind a cataloged name, from the catalog alone:
 * for a data set another job holds, where there is no DD to ask. LISTCAT
 * allocates nothing of the data set.
 *
 * Returns 0, or -1 when the catalog does not say.
 */
__asm__("\n&FUNC    SETC 'ds_catalog_name'");
static int
ds_catalog_name(Session *session, const char *dsname,
	char real[DSLOCK_RNAME_SIZE])
{
	DSLOCK_LISTCAT listcat;
	char command[DSLOCK_RNAME_SIZE + 32];

	memset(&listcat, 0, sizeof(listcat));
	snprintf(command, sizeof(command), " LISTCAT ENTRIES(%s) ALL", dsname);
	(void) user_idcams(session, ds_listcat_line, &listcat, command);

	return dslock_listcat_name(real, &listcat, dsname);
}

__asm__("\n&FUNC    SETC 'ds_write_failed'");
void
ds_write_failed(Session *session)
{
	sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
		CATEGORY_SERVICE, RC_ERROR, REASON_DATASET_LOCK_FAILED,
		ERR_MSG_DATASET_LOCK_FAILED, NULL, 0);
}

__asm__("\n&FUNC    SETC 'dsenq_request'");
static int
dsenq_request(void *ctx, const char *rname)
{
	DSENQ_WAIT		*wait = (DSENQ_WAIT *) ctx;
	unsigned long long	now = 0;
	int			turn = 1;
	int			rc;

	/* an earlier writer waits for this data set: it asks, we do not */
	if (wait->ticket) {
		__getclk(&now);
		lock((void *) wait->queue, LOCK_EXC);
		turn = dslock_turn(wait->queue, wait->ticket, rname, now);
		unlock((void *) wait->queue, LOCK_EXC);
	}
	if (!turn) {
		return DSLOCK_ENQ_BUSY;
	}

	rc = __enqdeq(DSLOCK_QNAME, rname,
		ENQ_EXC | ENQ_SYSTEM | ENQ_USE, 0);
	if (rc == 0) {
		/* recorded at once: from here on only this name lets the
		   recovery of an abend release the ENQ */
		memcpy(wait->session->dslock_rname, rname, DSLOCK_RNAME_SIZE);
	}

	return rc;
}

__asm__("\n&FUNC    SETC 'dsenq_pause'");
static void
dsenq_pause(void *ctx)
{
	/* zeroed every time: a posted ECB would end every later wait at once */
	unsigned ecb = 0;

	(void) ctx;
	(void) cthread_timed_wait((void *) &ecb, DSLOCK_PAUSE_TIME, 0);
}

__asm__("\n&FUNC    SETC 'ds_server_stopping'");
static int
ds_server_stopping(Session *session)
{
	return (http_get_flag(session->httpd)
		& (HTTPD_FLAG_QUIESCE | HTTPD_FLAG_SHUTDOWN)) != 0;
}

__asm__("\n&FUNC    SETC 'dsenq_stopping'");
static int
dsenq_stopping(void *ctx)
{
	return ds_server_stopping(((DSENQ_WAIT *) ctx)->session);
}

__asm__("\n&FUNC    SETC 'dsenq_expired'");
static int
dsenq_expired(void *ctx)
{
	unsigned long long now = 0;

	__getclk(&now);

	return now >= ((DSENQ_WAIT *) ctx)->deadline;
}

__asm__("\n&FUNC    SETC 'ds_write_refused'");
int
ds_write_refused(Session *session, const char *dsname)
{
	char	real[DSLOCK_RNAME_SIZE];
	int	rc = 0;

	if (ds_real_name(session, dsname, real, &rc) != DSNAME_ALLOC_FAILED) {
		return 0;
	}
	wtof(MSG_DS_RESOLVE_FAILED, dsname, rc);
	ds_write_failed(session);

	return 1;
}

__asm__("\n&FUNC    SETC 'ds_free_output'");
void
ds_free_output(Session *session, const char *dsname)
{
	int rc;

	if (!session || session->write_dd[0] == '\0') {
		return;
	}

	/* a CLOSE has freed it already: then there is no DD left to complain
	   about */
	rc = __dsfree(session->write_dd);
	if (rc != 0 && get_dsab(0, session->write_dd)) {
		wtof(MSG_DS_FREE_FAILED, session->write_dd, dsname, rc);
	}
	session->write_dd[0] = '\0';
}

__asm__("\n&FUNC    SETC 'ds_open_output'");
FILE *
ds_open_output(Session *session, const char *target, const char *mode)
{
	const char	*member = strchr(target, '(');
	int		len = member ? (int) (member - target)
				     : (int) strlen(target);
	char		ddname[12] = {0};
	char		name[24];
	char		opts[80];
	FILE		*fp;
	int		tries;
	int		rc;

	(void) snprintf(opts, sizeof(opts), "DSN=%.*s;DISP=%s;FREE=CLOSE",
		len, target, member ? "SHR" : "OLD");

	/* each attempt has a window of its own, the pause is outside */
	for (tries = 1; ; tries++) {
		rc = user_dsalc(session, ddname, opts);
		if (rc == 0) {
			break;
		}
		if (tries >= DSOUT_TRIES || ds_server_stopping(session)) {
			wtof(MSG_DS_ALLOC_OUTPUT, target, rc);
			return NULL;
		}
		dsenq_pause(NULL);
	}

	/* recorded across the OPEN: an abend in it reaches the router's
	   recovery, and nothing else knows the DD */
	memcpy(session->write_dd, ddname, sizeof(session->write_dd) - 1);

	(void) snprintf(name, sizeof(name), "DD:%s%s", ddname,
		member ? member : "");
	fp = user_fopen(session, name, mode);
	if (!fp) {
		wtof(MSG_DS_OPEN_WRITE, target, errno);
		ds_free_output(session, target);
		return NULL;
	}
	session->write_dd[0] = '\0';	/* CLOSE frees it from here on */

	return fp;
}

/* RENT: read-only, so it may be static */
static const DSLOCK_OPS dsenq_ops = {
	dsenq_request,
	dsenq_pause,
	dsenq_stopping,
	dsenq_expired
};

__asm__("\n&FUNC    SETC 'ds_write_lock'");
int
ds_write_lock(Session *session, const char *dsname)
{
	char	real[DSLOCK_RNAME_SIZE];
	char	again[DSLOCK_RNAME_SIZE];
	char	message[DSLOCK_BUSY_MSG_SIZE];
	int	rc = 0;
	int	named;
	unsigned long long now = 0;
	DSLOCK_RESULT result;
	DSENQ_WAIT wait;

	/* Another job that holds the data set exclusively fails the allocation.
	   It may hold the lock as well, as a writer of another server does: then
	   this request waits for it, under the name the catalog gives. */
	named = ds_real_name(session, dsname, real, &rc);
	if (named == DSNAME_NO_DD) {
		wtof(MSG_DS_NO_DD, dsname);
		ds_write_failed(session);
		return -1;
	}
	if (named != 0 && ds_catalog_name(session, dsname, real) != 0) {
		wtof(MSG_DS_RESOLVE_FAILED, dsname, rc);
		ds_write_failed(session);
		return -1;
	}

	__getclk(&now);
	wait.session = session;
	wait.deadline = now + DSLOCK_WAIT_SECONDS * TOD_PER_SECOND;
	wait.queue = mvsmf_dsqueue(session->httpd);
	wait.ticket = 0;

	if (wait.queue) {
		/* the place runs out a second after the wait, so a request
		   that abends in the loop holds nobody up for good */
		lock((void *) wait.queue, LOCK_EXC);
		wait.ticket = dslock_join(wait.queue, real, now,
			wait.deadline + TOD_PER_SECOND);
		unlock((void *) wait.queue, LOCK_EXC);
	}

	result = dslock_wait(&wait, &dsenq_ops, real, &rc);

	if (wait.ticket) {
		lock((void *) wait.queue, LOCK_EXC);
		dslock_leave(wait.queue, wait.ticket);
		unlock((void *) wait.queue, LOCK_EXC);
	}

	switch (result) {
	case DSLOCK_HELD:	/* recorded by dsenq_request() */
		/* The lock is free and the data set was not to be had: whoever
		   holds it takes no lock, or has just given both up. Only an
		   allocation that works now, to the same data set, lets the
		   request write. */
		if (named == 0) {
			return 0;
		}
		named = ds_real_name(session, dsname, again, &rc);
		if (named == 0 && strcmp(again, real) == 0) {
			return 0;
		}
		ds_write_unlock(session);
		if (named == DSNAME_ALLOC_FAILED) {
			wtof(MSG_DS_RESOLVE_FAILED, dsname, rc);
		} else if (named == DSNAME_NO_DD) {
			wtof(MSG_DS_NO_DD, dsname);
		} else {
			wtof(MSG_DS_NAME_CHANGED, dsname);
		}
		ds_write_failed(session);
		return -1;

	case DSLOCK_BUSY:
	case DSLOCK_STOPPING:
		/* no WTO: a busy data set is nothing an operator acts on */
		dslock_busy_message(message, dsname);
		sendErrorResponse(session, HTTP_STATUS_SERVICE_UNAVAILABLE,
			CATEGORY_SERVICE, RC_ERROR, REASON_DATASET_BUSY,
			message, NULL, 0);
		return -1;

	default:
		wtof(MSG_DS_LOCK_FAILED, dsname, rc);
		ds_write_failed(session);
		return -1;
	}
}

__asm__("\n&FUNC    SETC 'ds_write_unlock'");
void
ds_write_unlock(Session *session)
{
	int rc;

	if (!session || session->dslock_rname[0] == '\0') {
		return;
	}

	/* SCOPE is part of the resource identity: the DEQ names it too */
	rc = __enqdeq(DSLOCK_QNAME, session->dslock_rname, ENQ_SYSTEM, 1);
	if (rc != 0) {
		/* every later writer of this data set is answered 503 */
		wtof(MSG_DS_UNLOCK_FAILED,
			dslock_name_len(session->dslock_rname),
			session->dslock_rname, rc);
	}
	session->dslock_rname[0] = '\0';
}
