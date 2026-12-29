/*
 * dslock.c - resource name, order of the waiting writers and wait loop of the
 * data set write lock (#674).
 *
 * See include/dslock.h. Portable C on purpose: no httpd headers, no MVS
 * services, no statics. The host test #includes it (test/host/tstdslk.c).
 */

#include <ctype.h>
#include <stdio.h>
#include <string.h>

#include "dslock.h"

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'dslock_rname'");
#endif
int
dslock_rname(char rname[DSLOCK_RNAME_SIZE], const char *dsn, size_t dsnlen)
{
	size_t len = 0;
	size_t i;

	rname[0] = '\0';
	if (!dsn) {
		return -1;
	}

	while (len < dsnlen && dsn[len] != '\0') {
		len++;
	}
	while (len > 0 && dsn[len - 1] == ' ') {
		len--;
	}
	if (len == 0 || len > DSLOCK_RNAME_LEN) {
		return -1;
	}

	for (i = 0; i < DSLOCK_RNAME_LEN; i++) {
		rname[i] = i < len
			? (char) toupper((unsigned char) dsn[i]) : ' ';
	}
	rname[DSLOCK_RNAME_LEN] = '\0';

	return 0;
}

/* An entry starts in the column after the carriage control, as
   "NONVSAM ------- name", and what belongs to it follows indented, an
   association as "NONVSAM--name". */
#define LISTCAT_HEADING		16
#define LISTCAT_ASSOC		"NONVSAM--"
#define LISTCAT_ASSOC_LEN	9

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'dslock_listcat_line'");
#endif
void
dslock_listcat_line(DSLOCK_LISTCAT *lc, int msgno, const char *text, int len)
{
	int i = 1;
	int end = len;

	if (msgno || len <= 1 + LISTCAT_HEADING) {
		return;
	}

	if (memcmp(text + 1, "ALIAS --------- ", LISTCAT_HEADING) == 0) {
		lc->kind = DSLOCK_CAT_ALIAS;
		return;
	}
	if (memcmp(text + 1, "NONVSAM ------- ", LISTCAT_HEADING) == 0
	    || memcmp(text + 1, "CLUSTER ------- ", LISTCAT_HEADING) == 0) {
		if (lc->kind == DSLOCK_CAT_UNKNOWN) {
			lc->kind = DSLOCK_CAT_DATASET;
		}
		return;
	}

	if (lc->kind != DSLOCK_CAT_ALIAS) {
		return;
	}
	while (i < len && text[i] == ' ') {
		i++;
	}
	if (i + LISTCAT_ASSOC_LEN >= len
	    || memcmp(text + i, LISTCAT_ASSOC, LISTCAT_ASSOC_LEN) != 0) {
		return;
	}
	i += LISTCAT_ASSOC_LEN;

	/* the whole rest of the line: a name cut off somewhere could be the name
	   of another data set, so one that is too long is no name */
	while (end > i && (text[end - 1] == ' ' || text[end - 1] == '\0')) {
		end--;
	}
	if (end - i > DSLOCK_RNAME_LEN) {
		return;
	}
	(void) dslock_rname(lc->real, text + i, (size_t) (end - i));
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'dslock_listcat_name'");
#endif
int
dslock_listcat_name(char rname[DSLOCK_RNAME_SIZE], const DSLOCK_LISTCAT *lc,
	const char *dsn)
{
	rname[0] = '\0';

	if (lc->kind == DSLOCK_CAT_DATASET) {
		return dslock_rname(rname, dsn, strlen(dsn));
	}
	if (lc->kind == DSLOCK_CAT_ALIAS && lc->real[0] != '\0') {
		memcpy(rname, lc->real, DSLOCK_RNAME_SIZE);
		return 0;
	}

	return -1;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'dslock_name_len'");
#endif
int
dslock_name_len(const char *rname)
{
	size_t len = strlen(rname);

	while (len > 0 && rname[len - 1] == ' ') {
		len--;
	}

	return (int) len;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'dslock_busy_message'");
#endif
void
dslock_busy_message(char message[DSLOCK_BUSY_MSG_SIZE], const char *dsn)
{
	(void) snprintf(message, DSLOCK_BUSY_MSG_SIZE,
		ERR_MSG_DATASET_BUSY, dsn);
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'dslock_join'");
#endif
unsigned
dslock_join(DSLOCK_QUEUE *q, const char *rname, unsigned long long now,
	unsigned long long expires)
{
	DSLOCK_WAITER *w;
	int i;

	for (i = 0; i < DSLOCK_QUEUE_SLOTS; i++) {
		w = &q->slot[i];
		if (w->ticket != 0 && w->expires > now) {
			continue;
		}
		/* 0 marks a free slot, so the counter steps over it */
		if (++q->last_ticket == 0) {
			q->last_ticket = 1;
		}
		w->ticket = q->last_ticket;
		w->expires = expires;
		memcpy(w->rname, rname, DSLOCK_RNAME_SIZE);
		return w->ticket;
	}

	return 0;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'dslock_turn'");
#endif
int
dslock_turn(const DSLOCK_QUEUE *q, unsigned ticket, const char *rname,
	unsigned long long now)
{
	const DSLOCK_WAITER *w;
	int i;

	if (ticket == 0) {
		return 1;
	}

	for (i = 0; i < DSLOCK_QUEUE_SLOTS; i++) {
		w = &q->slot[i];
		/* the signed difference keeps the order across a wrap */
		if (w->ticket != 0 && w->expires > now
		    && (int) (w->ticket - ticket) < 0
		    && strcmp(w->rname, rname) == 0) {
			return 0;
		}
	}

	return 1;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'dslock_leave'");
#endif
void
dslock_leave(DSLOCK_QUEUE *q, unsigned ticket)
{
	int i;

	if (ticket == 0) {
		return;
	}

	for (i = 0; i < DSLOCK_QUEUE_SLOTS; i++) {
		if (q->slot[i].ticket == ticket) {
			q->slot[i].ticket = 0;
			return;
		}
	}
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'dslock_wait'");
#endif
DSLOCK_RESULT
dslock_wait(void *ctx, const DSLOCK_OPS *ops, const char *rname, int *enqrc)
{
	int pauses = 0;
	int rc;

	for (;;) {
		rc = ops->request(ctx, rname);
		*enqrc = rc;

		if (rc == 0) {
			return DSLOCK_HELD;
		}
		if (rc != DSLOCK_ENQ_BUSY) {
			return DSLOCK_ERROR;
		}
		/* a stopping server waits for its workers: none may sit here */
		if (ops->stopping(ctx)) {
			return DSLOCK_STOPPING;
		}
		if (pauses++ >= DSLOCK_PAUSES || ops->expired(ctx)) {
			return DSLOCK_BUSY;
		}
		ops->pause(ctx);
	}
}
