#ifndef DSENQ_H
#define DSENQ_H

/**
 * @file dsenq.h
 * @brief Taking and releasing the data set write lock of one request (#674).
 *
 * The lock is described in dslock.h. A request holds at most one, and the
 * Session records it: the router's recovery ends the abend and keeps the
 * worker task alive, so an ENQ held at that moment is released by
 * session_cleanup() and by nothing else.
 */

#include "router.h"

/**
 * @brief Take the write lock of a cataloged data set.
 *
 * Call it after the authorization, volume and catalog checks, and before
 * anything of the data set is opened. A catalog alias is resolved to the data
 * set behind it, so both names mean one lock. A data set another job holds
 * exclusively is named from the catalog; the lock is then waited for as usual,
 * and kept only if the data set can be allocated once it is granted.
 *
 * Waits up to 10 seconds for another writer.
 *
 * @param session  Request session.
 * @param dsname   The data set name as folded from the request.
 * @return 0 when the lock is held. -1 when it is not: the response (503 for a
 *         busy data set, 500 when the lock cannot be taken at all) has been
 *         sent, and the caller must not write.
 */
int ds_write_lock(Session *session, const char *dsname) asm("DSE0001");

/**
 * @brief Answer a request that cannot have a data set whose write lock it asked
 *        for, when that is because the data set cannot be allocated.
 *
 * A job that takes no lock can take the data set while a request waits for
 * another writer: an open that fails then does not mean "not there".
 *
 * @param session  Request session.
 * @param dsname   The data set name as folded from the request.
 * @return 1 when the data set cannot be allocated and the 500 has been sent, 0
 *         when it can, and nothing has been sent.
 */
int ds_write_refused(Session *session, const char *dsname) asm("DSE0003");

/**
 * @brief Send the 500 of a data set that could not be had for writing.
 *
 * @param session  Request session.
 */
void ds_write_failed(Session *session) asm("DSE0004");

/**
 * @brief Open a data set or a member for output, under the write lock.
 *
 * The data set is allocated here, DISP=OLD for a data set and DISP=SHR for a
 * member of a library, and opened by the DD name. fopen() on a data set name
 * would go on to DISP=(NEW,CATLG) when the allocation is refused; a refusal is
 * instead asked again for about a second. The DD goes with the CLOSE.
 *
 * @param session  Request session.
 * @param target   "DSN" or "DSN(MEMBER)".
 * @param mode     fopen() mode, "w" or "wb".
 * @return The stream, or NULL after a console message.
 */
FILE *ds_open_output(Session *session, const char *target, const char *mode)
	asm("DSE0005");

/**
 * @brief Free the DD of an output open that did not come back: an abend inside
 *        OPEN. Does nothing otherwise.
 *
 * @param session  Request session.
 * @param dsname   For the console message if the DD cannot be freed.
 */
void ds_free_output(Session *session, const char *dsname) asm("DSE0006");

/**
 * @brief Release the write lock. Does nothing when none is held.
 *
 * @param session  Request session.
 */
void ds_write_unlock(Session *session) asm("DSE0002");

#endif /* DSENQ_H */
