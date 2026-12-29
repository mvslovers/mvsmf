#ifndef IDENTITY_H
#define IDENTITY_H

/**
 * @file identity.h
 * @brief The user a data set is opened under.
 *
 * The security product authorizes OPEN, allocation, catalog updates, STOW and
 * the CLOSE of a data set open for output against the user in ASXBSENV, and
 * that is one field for the whole address space: httpd's workers share it. A
 * request therefore sets its user only around the single service call that
 * needs it, under an ENQ that lets one request at a time do so, and puts the
 * server's own user back before it releases the ENQ. Between these windows the
 * field holds the server's user.
 *
 * Rules:
 *  - A service that checks authority is called through a function below, never
 *    directly.
 *  - Order: the data set write lock, the data set list lock or the console lock
 *    first, then the window.
 *  - Windows do not nest, and nothing is waited for inside one: no data
 *    transfer, no response, no other lock of mvsMF.
 */

#include <stdio.h>
#include <mvs/dslist.h>
#include <mvs/idcams.h>
#include <mvs/jes2.h>
#include <mvs/pds.h>

#include "router.h"

/**
 * @brief Open the window: take the ENQ and set the request's user.
 *
 * For a call that has no function here. Every return of 0 needs one
 * identity_leave().
 *
 * @return 0 when the window is open. -1 when it is not: the caller must not
 *         make the call.
 */
int identity_enter(Session *session)                          asm("IDT0001");

/** Close the window: put the server's user back, then release the ENQ. */
void identity_leave(Session *session)                         asm("IDT0002");

/**
 * @brief identity_leave() for the recovery of an abend.
 *
 * Does nothing unless this task holds the window.
 */
void identity_recover(Session *session)                       asm("IDT0003");

/**
 * @brief fclose(), in a window when the data set is open for output.
 *
 * The stream is closed in any case, also when the window cannot be opened.
 */
int user_fclose(Session *session, FILE *fp)                   asm("IDT0020");

/* The services, each in a window of its own. errno is that of the service.
   When the window cannot be opened the service is not called and the function
   answers as a failed one. */
FILE *user_fopen(Session *session, const char *name,
	const char *mode)                                     asm("IDT0010");
int user_remove(Session *session, const char *name)           asm("IDT0011");
int user_rename(Session *session, const char *from,
	const char *to)                                       asm("IDT0012");
int user_renmem(Session *session, const char *dsn, const char *from,
	const char *to)                                       asm("IDT0013");
int user_dsalc(Session *session, char *ddname,
	const char *opts)                                     asm("IDT0014");
PDSLIST **user_listpd(Session *session, const char *dsn,
	const char *member)                                   asm("IDT0015");
DSLIST **user_listds(Session *session, const char *level, const char *option,
	const char *filter)                                   asm("IDT0016");
int user_idcams(Session *session, IDCAMS_SYSPRINT fn, void *arg,
	const char *command)                                  asm("IDT0017");
JES *user_jesopen(Session *session)                           asm("IDT0018");
int user_jesiropn(Session *session, VSFILE **vsfile)          asm("IDT0019");

#endif /* IDENTITY_H */
