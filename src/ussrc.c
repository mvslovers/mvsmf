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
// mount is read-only unless MODE=RW is given, and every write on it (mkdir,
// rmdir, remove, open for write, write) answers 68.
//
// A refused access (#607) is UFSD_RC_EACCES -- the permission bits of a file or
// directory, or a mount with OWNER() that belongs to somebody else -- or
// UFSD_RC_PERM, an operation only the owner or uid 0 may do. Both answer 500
// with category 4, what a data set the caller may not open answers: measured
// on the reference for data sets (#228, see CATEGORY_AUTHORIZATION), not for
// USS files. 403 is not a z/OSMF status (#250), and 401 would make a client ask
// for a password it already has right.
//
// The other codes of UFSD 2.0, most of which no request of mvsMF can provoke
// today:
//   BUSY        a mount point cannot be renamed or replaced: like NOTEMPTY,
//               400, conflict. mvsMF has no rename for USS files, and UFSD
//               answers a delete of a mount point with INVALID, not BUSY
//   LOOP        more than 8 symbolic links in one path: the path is at fault
//   XDEV        rename or link across two file systems: the request is at fault
//   MLINK       a file system limit, answered like NOINODES
//   WOULDBLOCK  a lock held by another: 503, the one status that says "later"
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
	case UFSD_RC_EACCES:      return 500;  /* not 403: not a z/OSMF status */
	case UFSD_RC_PERM:        return 500;  /* not 403: not a z/OSMF status */
	case UFSD_RC_BUSY:        return 400;  /* not 409: not a z/OSMF status */
	case UFSD_RC_LOOP:        return 400;
	case UFSD_RC_XDEV:        return 400;
	case UFSD_RC_MLINK:       return 500;
	case UFSD_RC_WOULDBLOCK:  return 503;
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
	case UFSD_RC_EACCES:      return 4;  /* authorization */
	case UFSD_RC_PERM:        return 4;  /* authorization */
	case UFSD_RC_BUSY:        return 4;  /* conflict  */
	case UFSD_RC_LOOP:        return 2;  /* bad request */
	case UFSD_RC_XDEV:        return 2;  /* bad request */
	case UFSD_RC_MLINK:       return 8;  /* resource  */
	case UFSD_RC_WOULDBLOCK:  return 8;  /* resource  */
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
	case UFSD_RC_EACCES:      return "Permission denied";
	case UFSD_RC_PERM:        return "Operation not permitted";
	case UFSD_RC_BUSY:        return "Resource is in use";
	case UFSD_RC_LOOP:        return "Too many levels of symbolic links";
	case UFSD_RC_XDEV:        return "Not the same file system";
	case UFSD_RC_MLINK:       return "Too many links";
	case UFSD_RC_WOULDBLOCK:  return "Resource is locked";
	default:                  return "Unknown UFSD error";
	}
}
