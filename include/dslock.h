#ifndef DSLOCK_H
#define DSLOCK_H

/**
 * @file dslock.h
 * @brief The data set write lock: its resource name and how it is waited for
 *        (issue #674).
 *
 * Writers of one data set take turns through an ENQ that mvsMF shares with
 * FTPD (mvslovers/ftpd#520), so the name below is an interface between two
 * products and must not change on one side alone:
 *
 *   QNAME   "MVSLDSW " (8 characters)
 *   RNAME   44 characters: the real data set name (a catalog alias resolved),
 *           upper case, padded with blanks; no member, no volume
 *   exclusive, SCOPE=SYSTEM, requested only with RET=USE every 100 ms,
 *   given up after 10 seconds
 *
 * Neither side queues on the ENQ: a requester that waits in the queue would
 * overtake one that only asks, for as long as there is load.
 *
 * Asking every 100 ms promises no order: a writer that arrives just after a
 * release overtakes one that has waited for seconds. mvsMF's own writers
 * therefore take a place in a table first, and only the one that has waited
 * longest for a data set asks for its ENQ (DSLOCK_QUEUE). That is internal to
 * mvsMF and changes nothing of the interface above.
 *
 * Portable C, with the MVS services injected through DSLOCK_OPS, so the host
 * test drives the real loop. The MVS side is src/dsenq.c.
 */

#include <stddef.h>

#include "dsapi_err.h"

#define DSLOCK_QNAME        "MVSLDSW "
#define DSLOCK_RNAME_LEN    44
#define DSLOCK_RNAME_SIZE   (DSLOCK_RNAME_LEN + 1)

/** @brief Room for ERR_MSG_DATASET_BUSY with the longest data set name. */
#define DSLOCK_BUSY_MSG_SIZE \
	(sizeof(ERR_MSG_DATASET_BUSY) - sizeof("%s") + 1 + DSLOCK_RNAME_LEN)

/** @brief How long a request waits for another writer. */
#define DSLOCK_WAIT_SECONDS 10

/**
 * @brief The most pauses a request makes: 100 x 100 ms = 10 s.
 *
 * On a loaded system a pause and the request behind it take longer than
 * 100 ms, so the loop also asks the clock (DSLOCK_OPS.expired) and stops at
 * whichever comes first. The count is what ends the wait if the clock is set
 * back underneath it.
 */
#define DSLOCK_PAUSES       100

/** @brief Return code of ENQ RET=USE when another task holds the resource. */
#define DSLOCK_ENQ_BUSY     4

/** @brief Writers that can wait in order, over all data sets. */
#define DSLOCK_QUEUE_SLOTS  32

typedef struct dslock_waiter {
	unsigned		ticket;		/**< 0: the slot is free */
	unsigned long long	expires;	/**< TOD, not counted afterwards */
	char			rname[DSLOCK_RNAME_SIZE];
} DSLOCK_WAITER;

/** The waiting writers of this server. All zero is the empty table. */
typedef struct dslock_queue {
	unsigned		last_ticket;
	DSLOCK_WAITER		slot[DSLOCK_QUEUE_SLOTS];
} DSLOCK_QUEUE;

/** @brief What LISTCAT ENTRIES(name) ALL said about one name. */
typedef enum {
	DSLOCK_CAT_UNKNOWN = 0,	/**< no entry was listed */
	DSLOCK_CAT_DATASET,	/**< a data set: the name is its own */
	DSLOCK_CAT_ALIAS	/**< an alias: the name behind it is in 'real' */
} DSLOCK_CAT_KIND;

typedef struct dslock_listcat {
	DSLOCK_CAT_KIND		kind;
	char			real[DSLOCK_RNAME_SIZE]; /**< blank padded */
} DSLOCK_LISTCAT;

typedef enum {
	DSLOCK_HELD = 0,	/**< the lock is this request's */
	DSLOCK_BUSY,		/**< another writer kept it for the whole budget */
	DSLOCK_STOPPING,	/**< the server is stopping, the wait was given up */
	DSLOCK_ERROR		/**< ENQ refused the request: never write */
} DSLOCK_RESULT;

typedef struct dslock_ops {
	/** ENQ RET=USE: 0 granted, DSLOCK_ENQ_BUSY held elsewhere, else error. */
	int  (*request)(void *ctx, const char *rname);

	/** Pause 100 ms. */
	void (*pause)(void *ctx);

	/** Non-zero when the server is quiescing or shutting down. */
	int  (*stopping)(void *ctx);

	/** Non-zero once DSLOCK_WAIT_SECONDS have passed since the wait began. */
	int  (*expired)(void *ctx);
} DSLOCK_OPS;

/**
 * @brief Build the RNAME of the lock for one data set.
 *
 * @param rname  Receives exactly DSLOCK_RNAME_LEN characters and a NUL. The
 *               ENQ takes its length from the NUL.
 * @param dsn    The real data set name: NUL-terminated, or a blank-padded
 *               field without a terminator (JFCBDSNM).
 * @param dsnlen Size of that field, or the length of the string.
 * @return 0, or -1 when there is no name or it is longer than 44 characters
 *         (rname is then empty).
 */
int dslock_rname(char rname[DSLOCK_RNAME_SIZE], const char *dsn,
	size_t dsnlen) asm("DSL0001");

/**
 * @brief Read one line of LISTCAT ENTRIES(name) ALL.
 *
 * Only copies, so it can run in IDCAMS's output exit.
 *
 * @param lc     All zero before the first line.
 * @param msgno  Message number of the line, 0 for listing text.
 * @param text   The record: a carriage control byte, then the text. Not
 *               NUL-terminated.
 * @param len    Its length.
 */
void dslock_listcat_line(DSLOCK_LISTCAT *lc, int msgno, const char *text,
	int len) asm("DSL0008");

/**
 * @brief The RNAME for a name, from what LISTCAT listed about it.
 *
 * @param rname  As dslock_rname(); empty when there is none.
 * @param lc     Filled by dslock_listcat_line().
 * @param dsn    The name that was listed.
 * @return 0, or -1 when the listing does not say which data set the name
 *         stands for. The name as typed must then not be used: it might lock
 *         nothing.
 */
int dslock_listcat_name(char rname[DSLOCK_RNAME_SIZE],
	const DSLOCK_LISTCAT *lc, const char *dsn) asm("DSL0009");

/** @brief Length of the data set name in an RNAME, without the padding. */
int dslock_name_len(const char *rname) asm("DSL0006");

/** @brief The text of the 503 answer for a data set that stayed busy. */
void dslock_busy_message(char message[DSLOCK_BUSY_MSG_SIZE],
	const char *dsn) asm("DSL0007");

/**
 * @brief Take a place behind everybody who already waits.
 *
 * The caller serializes the calls on one table (join, turn, leave).
 *
 * @param q        The table.
 * @param rname    Built by dslock_rname().
 * @param now      TOD value.
 * @param expires  TOD value from which on the place is not counted any more,
 *                 so that a request that never comes back holds nobody up.
 * @return The ticket, or 0 when the table is full.
 */
unsigned dslock_join(DSLOCK_QUEUE *q, const char *rname,
	unsigned long long now, unsigned long long expires) asm("DSL0003");

/**
 * @brief Whether it is this ticket's turn to ask for the lock.
 *
 * @return 0 while somebody with an earlier ticket waits for the same data set,
 *         else 1. Ticket 0 (no place in the table) is always 1: the ENQ still
 *         protects the data set, only the order is lost.
 */
int dslock_turn(const DSLOCK_QUEUE *q, unsigned ticket, const char *rname,
	unsigned long long now) asm("DSL0004");

/** @brief Give the place up. Does nothing for ticket 0. */
void dslock_leave(DSLOCK_QUEUE *q, unsigned ticket) asm("DSL0005");

/**
 * @brief Request the lock until it is granted or the budget is spent.
 *
 * @param ctx    Handed to every op.
 * @param ops    Service table; fully populated.
 * @param rname  Built by dslock_rname().
 * @param enqrc  Receives the last ENQ return code.
 */
DSLOCK_RESULT dslock_wait(void *ctx, const DSLOCK_OPS *ops, const char *rname,
	int *enqrc) asm("DSL0002");

#endif /* DSLOCK_H */
