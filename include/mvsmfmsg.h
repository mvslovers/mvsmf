#ifndef MVSMFMSG_H
#define MVSMFMSG_H

/**
 * @file mvsmfmsg.h
 * @brief Operator message catalog (WTO)
 *
 * Every wtof() literal in mvsMF lives here, exactly once. Adding a message
 * means adding a line to this file, which is what makes an id collision or a
 * duplicated text visible -- inline literals hid both.
 *
 * Rules, in order of how often they are broken:
 *
 * 1. A WTO is written only for what an operator can act on or must know.
 *    Anything the client caused (a missing parameter, an unknown route, a
 *    data set that is not there) is reported in the HTTP response and
 *    nowhere else. The console line would help nobody, and consapi.c reads
 *    the Master Trace Table -- so every line written here comes back out of
 *    /zosmf/restconsoles/... and the hardcopy log.
 *
 * 2. One text per id. If two call sites need different wording they need
 *    different ids; if they say the same thing with a varying detail, the
 *    detail becomes an argument (see MSG_STORAGE_FAILED).
 *
 * 3. Literals are uppercase -- 3270 console convention. Substituted values
 *    are passed through unchanged: most are MVS names and already uppercase,
 *    but USS paths and free user text must not be folded.
 *
 * 4. Severity is I, W or E. No D, no T.
 *
 * Id ranges:
 *
 *   MVSMF0xx   router, CGI entry, shared request handling
 *   MVSMF1xx   data sets      (restfiles/ds)
 *   MVSMF2xx   jobs           (restjobs)
 *   MVSMF3xx   USS            (restfiles/fs)
 *   MVSMF4xx   consoles       (restconsoles)   -- none yet
 *   MVSMF9xx   abend recovery and diagnostics
 *
 * The catalog is documented for operators in docs/messages.md; keep the two
 * in step.
 */

/*
 * MVSMF0xx -- router, CGI entry, shared request handling
 */

/** MVSMF001E route table is full; routes after this one are not registered */
#define MSG_ROUTES_FULL		"MVSMF001E ROUTE TABLE FULL, LIMIT %d REACHED"

/** MVSMF002E add_route() called without a pattern or without a handler */
#define MSG_ROUTE_INVALID	"MVSMF002E INVALID ROUTE DEFINITION, PATTERN OR HANDLER MISSING"

/** MVSMF003E middleware table is full; later middlewares do not run */
#define MSG_MIDDLEWARES_FULL	"MVSMF003E MIDDLEWARE TABLE FULL, LIMIT %d REACHED"

/** MVSMF004E handle_request() reached with a null router or session */
#define MSG_ROUTER_NULL		"MVSMF004E ROUTER OR SESSION POINTER IS NULL"

/** MVSMF005E started outside httpd (TSO, batch); %s is the program name */
#define MSG_NOT_UNDER_HTTPD	"MVSMF005E %s MUST BE CALLED BY THE HTTPD SERVER"

/** MVSMF006E GETMAIN/malloc failed; %s names what was being allocated */
#define MSG_STORAGE_FAILED	"MVSMF006E STORAGE ALLOCATION FAILED FOR %s"

/** MVSMF007W the client stopped sending mid-body and the read gave up */
#define MSG_RECV_TIMEOUT	"MVSMF007W RECEIVE TIMED OUT AFTER %d RETRIES"

/** MVSMF008W the client stopped reading mid-response and the send gave up */
#define MSG_SEND_TIMEOUT	"MVSMF008W SEND TIMED OUT AFTER %d RETRIES"

/*
 * MVSMF1xx -- data sets (restfiles/ds)
 */

/** MVSMF101E fopen() for write failed; not a client error (enqueue, space, RACF) */
#define MSG_DS_OPEN_WRITE	"MVSMF101E OPEN FOR WRITE FAILED %s ERRNO=%d"

/* MVSMF102E retired in #317. It fired on every failed create, and both
 * reachable causes are the client's: a name they may not allocate under, or
 * space/DCB parameters that do not fit. Client-caused conditions are reported
 * in the HTTP response and nowhere else -- see the rules at the top of this
 * file. Nothing is lost on the security side: RAKF logs its own denial.
 * The id is burned, not reusable, so that an operator searching old logs for
 * MVSMF102E does not find a different message wearing it. */

/** MVSMF103E scratch/uncatalog failed; %s is the data set or DSN(MEMBER) */
#define MSG_DS_DELETE_FAILED	"MVSMF103E DELETE FAILED %s RC=%d ERRNO=%d"

/** MVSMF104E data set rename failed after the target was found free */
#define MSG_DS_RENAME_FAILED	"MVSMF104E RENAME %s TO %s FAILED RC=%d"

/** MVSMF105E member rename failed after the target was found free */
#define MSG_MBR_RENAME_FAILED	"MVSMF105E RENAME %s(%s) TO (%s) FAILED RC=%d"

/** MVSMF106E uncorrectable I/O error while reading; the reply is short (#362).
 * Since libc370 1.0.4 a media error is ferror()+EIO rather than ABEND S001, so
 * it no longer announces itself on the console by killing the request. This is
 * that announcement: an operator can act on a bad track, and nothing else in
 * the response can say so once the status is already on the wire. */
#define MSG_DS_READ_ERROR	"MVSMF106E I/O ERROR READING %s ERRNO=%d"

/** MVSMF107E the data set filled while a PUT was writing it, and records were
 * lost (#366). Since libc370 1.0.6 an out-of-space write is a return code
 * rather than ABEND SD37, so the request no longer dies into the router's
 * ESTAE and this is the only console record of it. The client is answered 500,
 * but the data set is left short and its previous content is already gone --
 * an operator can add space; nothing else can recover the records. */
#define MSG_DS_WRITE_NOSPACE	"MVSMF107E OUT OF SPACE WRITING %s - RECORDS LOST"

/** MVSMF108E a write was refused because the data set behind the name could
 * not be allocated (#674, #693): the name is cataloged and the allocation
 * failed -- typically another job holds it exclusively without the write lock.
 * Nothing was changed. */
#define MSG_DS_RESOLVE_FAILED	"MVSMF108E ALLOCATION OF %s FOR LOCKING FAILED RC=%d"

/** MVSMF109E ENQ refused the data set write lock with a return code other than
 * "in use" (#674). Nothing was written. */
#define MSG_DS_LOCK_FAILED	"MVSMF109E WRITE LOCK REQUEST FOR %s FAILED RC=%d"

/** MVSMF110E the DEQ of the data set write lock failed (#674): the lock stays
 * held, and later writes to that data set are refused. */
#define MSG_DS_UNLOCK_FAILED	"MVSMF110E RELEASE OF WRITE LOCK OF %.*s FAILED RC=%d"

/** MVSMF111W the allocation made to resolve the data set name could not be
 * freed (#674); the data set stays allocated to the server. */
#define MSG_DS_FREE_FAILED	"MVSMF111W FREE OF DD %s FOR %s FAILED RC=%d"

/** MVSMF112E a write was refused because the allocation made to resolve the
 * data set name succeeded but left no DD or no data set name to read (#693).
 * Nothing was changed. */
#define MSG_DS_NO_DD		"MVSMF112E NO DATA SET NAME IN THE ALLOCATION OF %s FOR LOCKING"

/** MVSMF113E a write was refused because the name stood for another data set
 * once the lock was granted than when it was requested (#693): a catalog alias
 * redefined in between. Nothing was changed. */
#define MSG_DS_NAME_CHANGED	"MVSMF113E %s NAMES ANOTHER DATA SET THAN WHEN ITS LOCK WAS REQUESTED"

/** MVSMF114E the data set could not be allocated for output although the write
 * lock was held (#693): somebody who takes no lock has it. Nothing was
 * written. */
#define MSG_DS_ALLOC_OUTPUT	"MVSMF114E ALLOCATION OF %s FOR WRITING FAILED RC=%d"

/*
 * MVSMF2xx -- jobs (restjobs)
 */

/** MVSMF201E JES2 is down, or its data sets cannot be opened */
#define MSG_JES_UNAVAILABLE	"MVSMF201E UNABLE TO OPEN THE JES2 CHECKPOINT AND SPOOL DATA SETS"

/** MVSMF202W spool output was already committed to the client when it broke */
#define MSG_SPOOL_WALK		"MVSMF202W SPOOL READ %-8.8s(%-8.8s) DSID %u: %s"

/** MVSMF203I a job entered the system through mvsMF */
#define MSG_JOB_SUBMITTED	"MVSMF203I JOB %s(%s) SUBMITTED"

/** MVSMF204E the JES2 internal reader could not be opened */
#define MSG_INTRDR_OPEN		"MVSMF204E UNABLE TO OPEN THE JES2 INTERNAL READER"

/** MVSMF205E a write to the internal reader failed; the job is incomplete */
#define MSG_INTRDR_WRITE	"MVSMF205E WRITE TO THE JES2 INTERNAL READER FAILED"

/** MVSMF206E the close failed, so the job may not have been queued */
#define MSG_INTRDR_CLOSE	"MVSMF206E CLOSE OF THE JES2 INTERNAL READER FAILED"

/** MVSMF207E JESCANJ returned a code this build does not know */
#define MSG_JESCANJ_RC		"MVSMF207E JESCANJ RETURNED RC=%d"

/*
 * MVSMF3xx -- USS (restfiles/fs)
 */

/** MVSMF301E a USS file read failed after the reply had started; the body is
 * short (#423). %s is the absolute path, %d the UFSD return code of the
 * failed read. The status and headers are already on the wire, so the client
 * is told by the connection dropping mid-body (abort_response()); this line
 * is the only thing that says why. */
#define MSG_USS_READ_ERROR	"MVSMF301E I/O ERROR READING %s RC=%d"

/** MVSMF302E the UFS session could not be set to the user of the request, so
 * the request was refused (#607). %s is the user ID, empty when the request
 * had none, %d the UFSD return code of ufs_setuser(), 0 when it was not
 * called. The client is told that the user could not be set, not why. */
#define MSG_USS_SETUSER_FAILED	"MVSMF302E UFS SETUSER FAILED FOR %s RC=%d"

/*
 * MVSMF9xx -- abend recovery and diagnostics
 */

/** MVSMF901E a handler abended and the router's ESTAE caught it */
#define MSG_HANDLER_ABEND	"MVSMF901E HANDLER ABEND S%03X U%04d FOR %s %s"

/** MVSMF902W the abend came too late to turn into an error response */
#define MSG_HEADERS_SENT	"MVSMF902W HEADERS ALREADY SENT, NO ERROR RESPONSE POSSIBLE"

/** MVSMF903W the session file table is full; this file is not closed on abend */
#define MSG_FILES_FULL		"MVSMF903W SESSION FILE TABLE FULL, FILE NOT TRACKED"

/** MVSMF904I recovery is closing a data set the abending handler left open */
#define MSG_RECOVERY_CLOSE	"MVSMF904I RECOVERY CLOSING %s (DD:%s)"

/** MVSMF905W the recovery fclose() abended in turn; storage stays held */
#define MSG_RECOVERY_ABEND	"MVSMF905W RECOVERY FCLOSE ABENDED FOR SLOT %d"

/** MVSMF906W /zosmf/test?fn=abend is about to abend the worker on purpose */
#define MSG_ABEND_TEST		"MVSMF906W FORCING S0C1 TO EXERCISE THE ESTAE RECOVERY"

/** MVSMF907I CGI environment dump; only written when logmw is registered */
#define MSG_ENV_DUMP		"MVSMF907I ENV[%u] \"%s\"=\"%s\""

/** MVSMF908I recovery is closing the JES spool handle a handler left open */
#define MSG_RECOVERY_JES	"MVSMF908I RECOVERY CLOSING THE JES SPOOL HANDLE"

/** MVSMF909W the recovery jesclose() abended in turn; the spool stays open */
#define MSG_RECOVERY_JES_ABEND	"MVSMF909W RECOVERY JESCLOSE ABENDED, SPOOL DATA SETS STAY OPEN"

/** MVSMF910W a second JES handle was opened while one was still held */
#define MSG_JES_TRACKED		"MVSMF910W SESSION ALREADY HOLDS A JES HANDLE, THIS ONE NOT TRACKED"

/** MVSMF911I recovery is releasing the console correlation lock (#214) */
#define MSG_RECOVERY_CONSLK	"MVSMF911I RECOVERY RELEASING THE CONSOLE CORRELATION LOCK"

/** MVSMF912W the recovery DEQ abended; console commands will 429 until restart */
#define MSG_RECOVERY_CONSLK_ABEND \
	"MVSMF912W RECOVERY DEQ ABENDED, CONSOLE COMMANDS WILL BE REFUSED"

/** MVSMF913I where the abend of the MVSMF901E before it happened (#425):
    the PSW, its ILC and interruption code, and the failing instruction and
    R14 as signed offsets from the module entry point; docs/messages.md says
    how to read them */
#define MSG_HANDLER_PSW \
	"MVSMF913I PSW %08X %08X ILC %u INTC %04X: INSTRUCTION AT EP%cX'%lX', R14 AT EP%cX'%lX'"

/** MVSMF914I the storage around the failing instruction of the MVSMF913I
    before it: 8 bytes before it, then (after the '*') 8 bytes from it.
    Code that was overwritten shows what overwrote it (#425) */
#define MSG_HANDLER_CODE \
	"MVSMF914I STORAGE AT INSTRUCTION-8: %08X %08X *%08X %08X"

/** MVSMF915I recovery is releasing the data set list lock (#436) */
#define MSG_RECOVERY_DSLSTLK	"MVSMF915I RECOVERY RELEASING THE DATA SET LIST LOCK"

/** MVSMF916W the recovery DEQ abended; data set lists will wait until restart */
#define MSG_RECOVERY_DSLSTLK_ABEND \
	"MVSMF916W RECOVERY DEQ ABENDED, DATA SET LISTS WILL WAIT"

/** MVSMF917I recovery is releasing the data set write lock (#674) */
#define MSG_RECOVERY_DSLOCK	"MVSMF917I RECOVERY RELEASING THE WRITE LOCK OF %s"

/** MVSMF918W the recovery DEQ abended; writes to that data set will be refused
    until restart */
#define MSG_RECOVERY_DSLOCK_ABEND \
	"MVSMF918W RECOVERY DEQ ABENDED, WRITES TO %s WILL BE REFUSED"

/*
 * Arguments for MSG_STORAGE_FAILED -- uppercase, since they are substituted
 * into an uppercase literal.
 */
#define ALLOC_REQUEST_BODY	"THE REQUEST BODY"
#define ALLOC_JCL_LINES		"THE JCL LINE TABLE"
#define ALLOC_SPOOL_BLOCK	"A SPOOL BLOCK"
#define ALLOC_MEMBER_LIST	"THE MEMBER LIST"
#define ALLOC_DATASET_LIST	"THE DATA SET LIST"
#define ALLOC_CONTEXT		"THE SERVER CONTEXT"

#endif /* MVSMFMSG_H */
