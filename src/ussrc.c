/*
 * ussrc.c - what a UFSD return code is answered with (issue #607).
 *
 * See include/ussrc.h for why this is its own TU.
 *
 * Portable C on purpose: no httpd headers, no libufs, no statics. The host
 * test #includes it (test/host/tstussrc.c) so the table it drives is the one
 * that runs on MVS, not a copy of it.
 */

#include <ufsdrc.h>

#include "ussrc.h"

//
// UFSD RC → HTTP status mapping
//
// Several rows below answer with a status that is not the most precise one HTTP
// offers. That is deliberate and it is not an httpd limitation: httpd learned
// 409, 414 and 507 in httpd#28/PR#56, and a live probe confirmed a CGI-set 414
// reaches the client unchanged. The constraint is z/OSMF, which enumerates the
// status codes its API uses -- 200, 204, 206, 304, 400, 401, 404, 405, 412,
// 413, 429, 500, 503 -- and mvsMF is a clone of it. "Already exists" and "not
// empty" are therefore 400 rather than 409, "no space" and "no inodes" are 500
// rather than 507, and "name too long" is 400 rather than 414. Closed as
// won't-do in #102; do not re-open it from the httpd side alone.
//
// UFSD_RC_ROFS answers 400 for the same reason, decided in #250 together with
// the 410 that used to come back for purged spool output. It could not be
// settled by measurement -- a read-only file system is a UFSD condition, and
// the reference has no equivalent state to provoke -- so it followed the rule
// the other rows follow rather than becoming a second exception. Category 4
// still separates it from the other bad requests. The row is reachable: a UFSD
// mount is read-only unless MODE=RW is given (ufsd#cmd.c, ufsd#cfg.c), and every
// write on it (mkdir, rmdir, remove, open for write, write) answers 68 from
// ufsd_check_write() (ufsd#fil.c). The same function answers 72, an owner
// mismatch on a RW mount, which this table does not know: it takes the default
// row, 500.
//

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'ufsd_rc_to_http'");
#endif
int
ufsd_rc_to_http(int rc)
{
	switch (rc) {
	case UFSD_RC_OK:          return 200;
	case UFSD_RC_NOFILE:      return 404;
	case UFSD_RC_EXIST:       return 400;  /* not 409: not a z/OSMF status */
	case UFSD_RC_NOTDIR:      return 400;
	case UFSD_RC_ISDIR:       return 400;
	case UFSD_RC_NOSPACE:     return 500;  /* not 507: not a z/OSMF status */
	case UFSD_RC_NOINODES:    return 500;  /* not 507: not a z/OSMF status */
	case UFSD_RC_IO:          return 500;
	case UFSD_RC_BADFD:       return 500;
	case UFSD_RC_NOTEMPTY:    return 400;  /* not 409: not a z/OSMF status */
	case UFSD_RC_NAMETOOLONG: return 400;  /* not 414: not a z/OSMF status */
	case UFSD_RC_ROFS:        return 400;  /* not 403: not a z/OSMF status */
	default:                  return 500;
	}
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'ufsd_rc_to_category'");
#endif
int
ufsd_rc_to_category(int rc)
{
	switch (rc) {
	case UFSD_RC_NOFILE:      return 6;  /* not found */
	case UFSD_RC_EXIST:       return 4;  /* conflict  */
	case UFSD_RC_NOTDIR:      return 2;  /* bad request */
	case UFSD_RC_ISDIR:       return 2;  /* bad request */
	case UFSD_RC_NOSPACE:     return 8;  /* resource  */
	case UFSD_RC_NOINODES:    return 8;  /* resource  */
	case UFSD_RC_IO:          return 10; /* server    */
	case UFSD_RC_BADFD:       return 10; /* server    */
	case UFSD_RC_NOTEMPTY:    return 4;  /* conflict  */
	case UFSD_RC_NAMETOOLONG: return 2;  /* bad request */
	case UFSD_RC_ROFS:        return 4;  /* forbidden */
	default:                  return 10; /* server    */
	}
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'ufsd_rc_message'");
#endif
const char *
ufsd_rc_message(int rc)
{
	switch (rc) {
	case UFSD_RC_OK:          return "Success";
	case UFSD_RC_NOFILE:      return "File or directory not found";
	case UFSD_RC_EXIST:       return "File or directory already exists";
	case UFSD_RC_NOTDIR:      return "Not a directory";
	case UFSD_RC_ISDIR:       return "Is a directory";
	case UFSD_RC_NOSPACE:     return "No space left on device";
	case UFSD_RC_NOINODES:    return "No inodes available";
	case UFSD_RC_IO:          return "I/O error";
	case UFSD_RC_BADFD:       return "Bad file descriptor";
	case UFSD_RC_NOTEMPTY:    return "Directory not empty";
	case UFSD_RC_NAMETOOLONG: return "Path name too long";
	case UFSD_RC_ROFS:        return "Read-only file system";
	default:                  return "Unknown UFSD error";
	}
}
