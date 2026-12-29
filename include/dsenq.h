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
 * @brief Release the write lock. Does nothing when none is held.
 *
 * @param session  Request session.
 */
void ds_write_unlock(Session *session) asm("DSE0002");

#endif /* DSENQ_H */
