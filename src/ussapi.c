#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <time.h>
#include <mvs/wto.h>
#include <libufs.h>
#include <ext/time64.h>

#include "ussapi.h"
#include "common.h"
#include "datatype.h"
#include "etag.h"
#include "mvsmfmsg.h"
#include "ussread.h"
#include "ussstat.h"
#include "ussrdel.h"
#include "ussmkfil.h"
#include "ussmode.h"
#include "ussrc.h"
#include "ussident.h"
#include "httpcgi.h"

/* The reference refuses X-IBM-Data-Type: record on /restfiles/fs (measured,
   issue #393, any case, with or without parameters):

     400 {"category":1,"rc":4,"reason":12,"message":"X-IBM-Data-Type",
          "details":["record"]}

   mvsMF used to fall back to text for it. Reproduced verbatim. */
#define CATEGORY_DATA_TYPE    1
#define REASON_DATA_TYPE      12
#define ERR_MSG_DATA_TYPE     "X-IBM-Data-Type"

// Wording deliberately identical to the data set path (ERR_MSG_ETAG_MISMATCH
// in dsapi_err.h): one condition, one message, whichever resource it is about.
#define USS_MSG_ETAG_MISMATCH \
	"The resource was modified since the supplied ETag was created"

// The answer when no UFSD can be reached, see uss_get_ufs().
#define USS_MSG_NO_UFSD "UFSD not reachable or a different level"

// The answer when the session cannot be set to the request's user.
#define USS_MSG_NO_USER "The UFS user of the request could not be set"

// Forward declarations
static int uss_extract_json_string(const char *json, const char *key,
                                   char *out, size_t outlen);

//
// uss_open_rc — the diagnosis for a ufs_fopen() that returned NULL (issue #269)
//
// A failed open reports through the UFS session, not through the file handle:
// libufs stores the server's rc in the UFS handle and returns NULL, so the
// `fp->error` check that follows every open in this file only ever sees an
// error on a handle that was opened successfully — which is none.
//
// A directory is the case that made this visible. UFSD answers ISDIR for an
// open of one in either mode (ufsd#fil.c, read and write alike), so the whole
// mapping table above was unreachable from an open and every failure came back
// as 404 "not found" — including ROFS, NOSPACE and NOINODES.
//
// ufs_fopen() has NULL returns that store nothing and so leave last_rc at
// whatever an earlier call put there: a path of 256 characters or more, which
// is not sent (uss_build_path() lets none through), and a reply too short to
// hold a descriptor. Neither is distinguishable from here. Only the "nothing
// was recorded" case is caught -- it keeps the 404 this code answered before
// -- so a stale value can still name the wrong error on a request that was
// failing either way.
//

__asm__("\n&FUNC    SETC 'uss_open_rc'");
static int
uss_open_rc(UFS *ufs)
{
	int urc = ufs_last_rc(ufs);

	return (urc == UFSD_RC_OK) ? UFSD_RC_NOFILE : urc;
}

//
// UFS session helper — uses HTTPD-managed session via http_get_ufs()
//
// Two answers mean there is no server this module can talk to, and both get
// the same 503: UFSD not running and a UFSD of the other line look alike from
// here, so the message names neither. A NULL handle is HTTPD finding none (or
// HTTPD unable to set the user of the session, which it reports itself,
// HTTPD046E). A negative return of ufs_setuser() is libufs finding none: an
// HTTPD older than 4.7.0 hands out a handle of libufs 1.x, which this module
// cannot use although the handle itself looks good.
//
// Any other failure to set the user of the request ends the request: a
// session handed on would act as whoever it was before (#607). The decision
// is uss_set_identity() (src/ussident.c).
//

__asm__("\n&FUNC    SETC 'uss_set_user'");
static int
uss_set_user(void *ctx, const char *userid, const char *group)
{
	return ufs_setuser((UFS *)ctx, userid, group);
}

// RENT: read-only, so it may be static. A writable static would S0C4.
static const USS_IDENT_OPS uss_ident_ops = {
	uss_set_user
};

__asm__("\n&FUNC    SETC 'uss_get_ufs'");
static UFS *
uss_get_ufs(Session *session)
{
	ACEE *acee = session->acee;
	char userid[USS_IDENT_NAME];
	int urc = 0;
	UFS *ufs = http_get_ufs(session->httpc);

	if (!ufs) {
		sendErrorResponse(session, 503, 1, 8, 1,
			USS_MSG_NO_UFSD, NULL, 0);
		return NULL;
	}

	switch (uss_set_identity(ufs, &uss_ident_ops,
		acee ? (const unsigned char *)acee->aceeuser : NULL,
		acee ? (const unsigned char *)acee->aceegrp : NULL,
		userid, &urc)) {
	case USS_IDENT_OK:
		return ufs;
	case USS_IDENT_NOUFSD:
		sendErrorResponse(session, 503, 1, 8, 1,
			USS_MSG_NO_UFSD, NULL, 0);
		return NULL;
	default:
		wtof(MSG_USS_SETUSER_FAILED, userid, urc);
		sendErrorResponse(session, 500, 10, 8, 1,
			USS_MSG_NO_USER, NULL, 0);
		return NULL;
	}
}

//
// ussTestIdentity — GET /zosmf/test?fn=ufsuser (development builds)
//
// Asks UFSD with ufs_getuser() who the session of uss_get_ufs() is. Only a
// running UFSD can answer that, so no host test can.
//

__asm__("\n&FUNC    SETC 'ussTestIdentity'");
int
ussTestIdentity(Session *session)
{
	UFS_USER who;
	UFS *ufs;
	int urc;
	int rc;

	ufs = uss_get_ufs(session);
	if (!ufs) {
		return -1;
	}

	memset(&who, 0, sizeof(who));
	urc = ufs_getuser(ufs, &who);
	if (urc != UFSD_RC_OK) {
		return sendErrorResponse(session,
			ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
			ufsd_rc_message(urc), NULL, 0);
	}

	session->headers_sent = 1;
	if ((rc = http_resp(session->httpc, 200)) < 0) return rc;
	if ((rc = send_common_headers(session)) < 0) return rc;
	if ((rc = http_printf(session->httpc,
		"Content-Type: application/json\r\n")) < 0) return rc;
	if ((rc = http_printf(session->httpc, "\r\n")) < 0) return rc;

	return http_printf(session->httpc,
		"{ \"fn\": \"ufsuser\", \"owner\": \"%s\", \"group\": \"%s\","
		" \"uid\": %u, \"gid\": %u, \"source\": %u }\n",
		who.owner, who.group, who.uid, who.gid, who.source);
}

//
// Data type and code page of a file transfer (issue #393)
//
// The header is parsed by parse_data_type() (src/datatype.c), the same rules
// as on data sets -- measured on /restfiles/fs as well. What differs is the
// default: USS files are IBM-1047, and fileEncoding=IBM-037 selects CP037.
//
// Returns 0 when the handler should go on. Otherwise the request has been
// answered -- an unsupported encoding, or `record`, which the service does
// not offer -- and the handler returns: 1 means the error went out, a
// negative value that sending it failed. Callers must not have touched the
// file yet: on a PUT this runs before the truncating "w" open.
//

__asm__("\n&FUNC    SETC 'uss_data_type'");
static int
uss_data_type(Session *session, int *data_type, const HTTPCP **cp)
{
	const char *dt = (const char *) http_get_env(session->httpc,
		(const UCHAR *) "HTTP_X-IBM-Data-Type");
	const char *details[1];
	int encoding;
	int rc;

	if (parse_data_type(dt, data_type, &encoding) < 0) {
		rc = send_bad_encoding(session, dt);
		return rc < 0 ? rc : 1;
	}

	if (*data_type == DATA_TYPE_RECORD) {
		details[0] = "record";
		rc = sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
			CATEGORY_DATA_TYPE, RC_WARNING, REASON_DATA_TYPE,
			ERR_MSG_DATA_TYPE, details, 1);
		return rc < 0 ? rc : 1;
	}

	*cp = (encoding == FILE_ENC_IBM037) ? httpx->xlate_cp037
	                                    : httpx->xlate_1047;
	return 0;
}

//
// Build absolute path from {*filepath} capture.
// The route pattern "/zosmf/restfiles/fs/{*filepath}" consumes the
// slash before the wildcard, so the captured value lacks a leading "/".
// This helper prepends it into a caller-supplied buffer.
// Returns the buffer pointer, or NULL if the path would overflow.
//

__asm__("\n&FUNC    SETC 'uss_build_path'");
static char *
uss_build_path(char *buf, size_t bufsz, const char *captured)
{
	size_t len = strlen(captured);
	if (len + 2 > bufsz) return NULL;  // +2 for '/' prefix and NUL
	buf[0] = '/';
	memcpy(buf + 1, captured, len + 1);  // includes NUL
	return buf;
}


//
// uss_etag — compute the ETag of a USS file (issue #264)
//
// One extra read pass, opened and closed here. Both callers go through this
// function -- the GET before it sends its headers, the PUT before it opens for
// output and again after the file is closed -- so there is one definition of
// the stamp and no way for the read side and the write side to drift apart.
//
// Three properties this depends on:
//
//   - The bytes are hashed exactly as stored. No translation: the payload the
//     GET sends is IBM-1047-translated in text mode and raw in binary mode, so
//     stamping what goes on the wire would give one file two stamps. The same
//     reason the PUT stamps by re-reading the closed file rather than by
//     hashing the request body it has just translated.
//
//   - etag_update_raw(), not etag_update(). A USS file is a byte stream; the
//     chunking below is the reader's business and must not reach the value.
//     See etag.h.
//
//   - It never runs while the same file is open elsewhere in the handler.
//     Open-hash-close, then open for the body.
//
// Returns 0 with out filled. On failure returns -1 and sets *ufs_rc to the
// UFSD diagnosis, which the caller needs: a path that is a directory is a
// different answer from a path that is not there (see uss_check_if_match).
//

#define USS_ETAG_BUFSZ 1024

__asm__("\n&FUNC    SETC 'uss_etag'");
static int
uss_etag(UFS *ufs, const char *path, char *out, size_t outlen, int *ufs_rc)
{
	ETAGCTX  ctx;
	UFSFILE *fp;
	char     buf[USS_ETAG_BUFSZ];
	UINT32   n;

	*ufs_rc = UFSD_RC_NOFILE;

	fp = ufs_fopen(ufs, path, "r");
	if (!fp) {
		return -1;
	}

	if (fp->error != UFSD_RC_OK) {
		*ufs_rc = fp->error;
		ufs_fclose(&fp);
		return -1;
	}

	etag_init(&ctx);
	while ((n = ufs_fread(buf, 1, sizeof(buf), fp)) > 0) {
		etag_update_raw(&ctx, buf, n);
	}

	// A read that stopped short leaves a stamp over a prefix of the file,
	// which would compare unequal to itself on the next attempt. Fail
	// instead: no stamp is better than an unstable one.
	if (ufs_ferror(fp)) {
		*ufs_rc = (fp->error != UFSD_RC_OK) ? fp->error : UFSD_RC_IO;
		ufs_fclose(&fp);
		return -1;
	}

	*ufs_rc = UFSD_RC_OK;
	ufs_fclose(&fp);

	return etag_final(&ctx, out, outlen);
}

//
// uss_check_if_match — enforce an If-Match precondition before a write (#264)
//
// Returns 0 when the write may proceed -- either no If-Match was sent, or it
// still matches. Returns -1 when an error response has already been sent, in
// which case the caller must return without writing anything.
//
// A file that cannot be read fails the precondition rather than falling
// through to the write: the client is asserting "the state I read is still
// there", and a file since deleted is exactly the case that assertion exists
// to catch. That covers "If-Match: *" too -- the wildcard asserts existence.
//
// A directory is the exception, and it falls through instead. Adding If-Match
// to a request must not change how a path that is not a file is answered, and
// this check runs before the open that answers it. That answer is 400 ISDIR
// since #269; whatever it becomes, it is the write path's to give.
//
// The probe is ufs_stat(), which reads metadata without an open. Deliberately
// not ufs_last_rc(): the open here failed for its own reasons, and a stale rc
// would silently skip a precondition rather than merely misname an error. If
// the probe cannot answer, the precondition fails: 412 and no write is the
// safe direction.
//

__asm__("\n&FUNC    SETC 'uss_ck_ifmatch'");
static int
uss_check_if_match(Session *session, UFS *ufs, const char *path)
{
	const char *if_match;
	char        current[ETAG_SIZE];
	int         urc = UFSD_RC_OK;

	if_match = getHeaderParam(session, "If-Match");
	if (!if_match) {
		return 0;
	}

	if (uss_etag(ufs, path, current, sizeof(current), &urc) < 0) {
		UFSDLIST st;

		memset(&st, 0, sizeof(st));
		if (ufs_stat(ufs, path, &st) == UFSD_RC_OK && st.attr[0] == 'd') {
			return 0;  /* let the write path answer it */
		}

		sendErrorResponse(session, 412, 4, 8, 1,
			USS_MSG_ETAG_MISMATCH, NULL, 0);
		return -1;
	}

	if (!etag_matches(if_match, current)) {
		sendErrorResponse(session, 412, 4, 8, 1,
			USS_MSG_ETAG_MISMATCH, NULL, 0);
		return -1;
	}

	return 0;
}

//
// Default max items for directory listing
//

#define USS_LIST_DEFAULT_MAX_ITEMS 1000

//
// uss_stat_file — stat a single file by its full path
//
// When path points to a file, asks UFSD for the entry with one ufs_stat()
// and returns a single-item JSON list with the full path in the name field.
// There is no scan of the parent directory and no buffer for the name, so a
// name is limited by the path only (issue #596). The decisions are in
// uss_stat_path() (src/ussstat.c). Returns 0 on success, -1 on error (with
// HTTP error response already sent).
//

__asm__("\n&FUNC    SETC 'uss_stat_op'");
static int
uss_stat_op(void *ctx, const char *path, void *entry)
{
	return ufs_stat((UFS *)ctx, path, (UFSDLIST *)entry);
}

// RENT: read-only, so it may be static. A writable static would S0C4.
static const USS_STAT_OPS uss_stat_ops = {
	uss_stat_op
};

__asm__("\n&FUNC    SETC 'uss_stat_file'");
static int
uss_stat_file(Session *session, UFS *ufs, const char *path)
{
	UFSDLIST st;
	UFSDLIST *entry = &st;
	struct tm *tm_info;
	char mtime_buf[32];
	int urc = 0;
	int rc;

	memset(&st, 0, sizeof(st));

	switch (uss_stat_path(ufs, &uss_stat_ops, path, &st, &urc)) {
	case USS_STAT_OK:
		break;
	case USS_STAT_NOPATH:
		return sendErrorResponse(session, 404, 6, 8, 1,
			"Path not found", NULL, 0);
	case USS_STAT_NOFILE:
		return sendErrorResponse(session, 404, 6, 8, 1,
			"File not found", NULL, 0);
	case USS_STAT_TOOLONG:
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Path too long", NULL, 0);
	default:
		return sendErrorResponse(session,
			ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
			ufsd_rc_message(urc), NULL, 0);
	}

	// Format mtime
	tm_info = mgmtime64(&entry->mtime);
	if (tm_info) {
		snprintf(mtime_buf, sizeof(mtime_buf),
			"%04d-%02d-%02dT%02d:%02d:%02dZ",
			tm_info->tm_year + 1900, tm_info->tm_mon + 1,
			tm_info->tm_mday, tm_info->tm_hour,
			tm_info->tm_min, tm_info->tm_sec);
	} else {
		snprintf(mtime_buf, sizeof(mtime_buf), "1970-01-01T00:00:00Z");
	}

	// Send single-item response with full path in name
	session->headers_sent = 1;
	if ((rc = http_resp(session->httpc, 200)) < 0) goto quit;
	if ((rc = send_common_headers(session)) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "Content-Type: %s\r\n", "application/json")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "\r\n")) < 0) goto quit;

	rc = http_printf(session->httpc,
		"{\n"
		"  \"items\": [\n"
		"    {\n"
		"      \"name\": \"%s\",\n"
		"      \"mode\": \"%s\",\n"
		"      \"size\": %u,\n"
		"      \"user\": \"%s\",\n"
		"      \"group\": \"%s\",\n"
		"      \"links\": %u,\n"
		"      \"mtime\": \"%s\",\n"
		"      \"inode\": %u\n"
		"    }\n"
		"  ],\n"
		"  \"returnedRows\": 1,\n"
		"  \"totalRows\": 1,\n"
		/* no moreRows: a stat reply is one row and complete by
		   construction, and the key is emitted only when true (#279) */
		"  \"JSONversion\": 1\n"
		"}\n",
		path, entry->attr, entry->filesize,
		entry->owner, entry->group,
		(unsigned) entry->nlink,
		mtime_buf, entry->inode_number);

quit:
	return rc;
}

//
// ussListHandler — GET /zosmf/restfiles/fs?path=<filepath>
//
// Lists files and directories at the given path, returning
// z/OSMF-compatible JSON with file metadata from UFSDLIST entries.
// When path points to a file, delegates to uss_stat_file() for a
// single-item stat response.
//

int ussListHandler(Session *session)
{
	int rc = 0;
	int first = 1;
	unsigned maxitems = USS_LIST_DEFAULT_MAX_ITEMS;
	unsigned emitted = 0;
	unsigned total = 0;
	int more = 0;
	char *path = NULL;
	char *maxitems_str = NULL;
	UFS *ufs = NULL;
	UFSDDESC *dd = NULL;
	UFSDLIST *entry = NULL;

	// Get required path query parameter
	path = getQueryParam(session, "path");
	if (!path || path[0] == '\0') {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Missing required query parameter 'path'", NULL, 0);
	}

	// Parse optional X-IBM-Max-Items header (0 = unlimited)
	maxitems_str = getHeaderParam(session, "X-IBM-Max-Items");
	if (maxitems_str) {
		maxitems = (unsigned) atoi(maxitems_str);
	}

	// Open UFS session
	ufs = uss_get_ufs(session);
	if (!ufs) {
		return -1;
	}

	// Open directory — if this fails, path may be a file (stat query). Only
	// "not a directory" and "not there" lead on to that; a directory the
	// caller may not read is refused, not answered as a file (#607).
	dd = ufs_diropen(ufs, path, NULL);
	if (!dd) {
		int urc = ufs_last_rc(ufs);

		if (uss_list_as_file(urc)) {
			return uss_stat_file(session, ufs, path);
		}
		return sendErrorResponse(session,
			ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
			ufsd_rc_message(urc), NULL, 0);
	}

	/* Directory listing -- send response headers (streaming JSON).

	   A listing cut short by X-IBM-Max-Items stays 200 and carries the fact in
	   moreRows below -- measured against z/OSMF 29, which answers 200 for every
	   truncation and emits no 206 on the files service at all (#274).  Nothing
	   here therefore depends on knowing the size of the directory before the
	   status line goes out, and the single walk below is the whole listing:
	   there is no ufs_dirrewind(), so measuring up front would cost a close and
	   a second open of every directory the client puts a limit on. */
	session->headers_sent = 1;
	if ((rc = http_resp(session->httpc, 200)) < 0) goto quit;
	if ((rc = send_common_headers(session)) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "Content-Type: %s\r\n", "application/json")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "\r\n")) < 0) goto quit;

	if ((rc = http_printf(session->httpc, "{\n")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "  \"items\": [\n")) < 0) goto quit;

	// Read directory entries
	while ((entry = ufs_dirread(dd)) != NULL) {
		struct tm *tm_info;
		char mtime_buf[32];

		// Skip . and ..
		if (strcmp(entry->name, ".") == 0 ||
			strcmp(entry->name, "..") == 0) {
			continue;
		}

		total++;

		// Enforce max items limit (0 = unlimited)
		if (maxitems > 0 && emitted >= maxitems) {
			continue;  // keep counting total
		}

		// Emit JSON object separator
		if (first) {
			if ((rc = http_printf(session->httpc, "    {\n")) < 0) goto quit;
			first = 0;
		} else {
			if ((rc = http_printf(session->httpc, "   ,{\n")) < 0) goto quit;
		}

		// Format mtime as ISO 8601 (mtime is milliseconds since epoch)
		tm_info = mgmtime64(&entry->mtime);
		if (tm_info) {
			snprintf(mtime_buf, sizeof(mtime_buf),
				"%04d-%02d-%02dT%02d:%02d:%02dZ",
				tm_info->tm_year + 1900, tm_info->tm_mon + 1,
				tm_info->tm_mday, tm_info->tm_hour,
				tm_info->tm_min, tm_info->tm_sec);
		} else {
			snprintf(mtime_buf, sizeof(mtime_buf), "1970-01-01T00:00:00Z");
		}

		// Emit fields matching UFSDLIST → JSON mapping from issue spec
		if ((rc = http_printf(session->httpc, "      \"name\": \"%s\",\n", entry->name)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"mode\": \"%s\",\n", entry->attr)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"size\": %u,\n", entry->filesize)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"user\": \"%s\",\n", entry->owner)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"group\": \"%s\",\n", entry->group)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"links\": %u,\n", (unsigned) entry->nlink)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"mtime\": \"%s\",\n", mtime_buf)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"inode\": %u\n", entry->inode_number)) < 0) goto quit;

		if ((rc = http_printf(session->httpc, "    }\n")) < 0) goto quit;

		emitted++;
	}

	// Close JSON array and add metadata
	if ((rc = http_printf(session->httpc, "  ],\n")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "  \"returnedRows\": %u,\n", emitted)) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "  \"totalRows\": %u,\n", total)) < 0) goto quit;
	/* The emit loop keeps counting after the page is full, so total is the
	   whole directory and this is exact -- for the client's limit and for
	   USS_LIST_DEFAULT_MAX_ITEMS alike, which truncates the same way. */
	more = (maxitems > 0 && emitted < total);
	/* only when true -- see the note in datasetListHandler() (#279) */
	if (more) {
		if ((rc = http_printf(session->httpc, "  \"moreRows\": true,\n")) < 0) goto quit;
	}
	if ((rc = http_printf(session->httpc, "  \"JSONversion\": 1\n")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "}\n")) < 0) goto quit;

quit:
	if (dd) {
		ufs_dirclose(&dd);
	}

	return rc;
}

//
// The services uss_stream_file() (src/ussread.c) runs on. The context lives on
// ussGetHandler's stack: MVSMF is RENT, so only the ops table may be static.
//
typedef struct uss_get_ctx {
	Session      *session;
	UFSFILE      *fp;
	const HTTPCP *cp;
} USS_GET_CTX;

__asm__("\n&FUNC    SETC 'uget_read'");
static unsigned
uss_get_read(void *ctx, void *buf, unsigned len)
{
	return ufs_fread(buf, 1, len, ((USS_GET_CTX *)ctx)->fp);
}

__asm__("\n&FUNC    SETC 'uget_send'");
static int
uss_get_send(void *ctx, const unsigned char *buf, int len)
{
	return send_all(((USS_GET_CTX *)ctx)->session, buf, len);
}

__asm__("\n&FUNC    SETC 'uget_xlat'");
static void
uss_get_xlate(void *ctx, unsigned char *buf, unsigned len)
{
	USS_GET_CTX *c = (USS_GET_CTX *)ctx;
	Session *session = c->session;   // the httpx macro reaches httpd through it

	http_xlate(buf, len, c->cp->etoa);
}

__asm__("\n&FUNC    SETC 'uget_fail'");
static int
uss_get_failed(void *ctx)
{
	UFSFILE *fp = ((USS_GET_CTX *)ctx)->fp;

	// A read that ends the loop is the end of the file only when libufs says
	// so. ufs_ferror() returns the rc the failed request left on the handle,
	// so a flag set with rc 0 would read as "no error"; a loop that ended
	// anywhere but at the end of the file is a failure whatever the rc says.
	if (!ufs_ferror(fp) && ufs_feof(fp)) {
		return UFSD_RC_OK;
	}

	return (fp->error != UFSD_RC_OK) ? fp->error : UFSD_RC_IO;
}

// RENT: read-only, so it may be static. A writable static would S0C4.
static const USS_READ_OPS uss_get_ops = {
	uss_get_read,
	uss_get_send,
	uss_get_xlate,
	uss_get_failed
};

// Binary mode: the same table without the translation.
static const USS_READ_OPS uss_get_ops_binary = {
	uss_get_read,
	uss_get_send,
	NULL,
	uss_get_failed
};

//
// ussGetHandler — GET /zosmf/restfiles/fs/{*filepath}
//
// Reads file content via ufs_fopen/ufs_fread in 4K chunks.
// Text mode (default): EBCDIC→ASCII conversion after each chunk.
// Binary mode: raw bytes, no conversion.
//

#define USS_READ_BUFSZ 4096

int ussGetHandler(Session *session)
{
	int rc = 0;
	int data_type;
	const HTTPCP *cp = NULL;
	char *raw_path = NULL;
	char abspath[UFS_PATH_MAX];
	const char *content_type;
	UFS *ufs = NULL;
	UFSFILE *fp = NULL;
	char buf[USS_READ_BUFSZ];
	USS_GET_CTX ctx;
	int read_rc = 0;
	char etag[ETAG_SIZE] = {0};
	const char *etag_hdr = NULL;
	const char *if_none_match;
	int want_etag;

	// Get filepath from path variable and build absolute path
	raw_path = getPathParam(session, "filepath");
	if (!raw_path || raw_path[0] == '\0') {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Missing file path", NULL, 0);
	}

	if (!uss_build_path(abspath, sizeof(abspath), raw_path)) {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Path name too long", NULL, 0);
	}

	// Data type and code page from X-IBM-Data-Type (issue #393)
	if ((rc = uss_data_type(session, &data_type, &cp)) != 0) {
		return rc < 0 ? rc : 0;
	}

	// Open UFS session
	ufs = uss_get_ufs(session);
	if (!ufs) {
		return -1;
	}

	// ETag, if asked for (issue #264). Before the file is opened for the
	// body: one handle on a path at a time, and the value has to be known
	// before the first response byte goes out anyway. That costs a second
	// read pass over the file, which is why it is opt-in.
	//
	// One pass serves both halves of the protocol -- the value returned for
	// X-IBM-Return-Etag and the comparison for If-None-Match (issue #271).
	// Hashing twice would be two chances for the two answers to disagree.
	//
	// A file that cannot be hashed simply gets no ETag here; the open below
	// then produces the real diagnosis rather than this pass guessing at one.
	// That is what keeps a directory answering 400 ISDIR instead of taking the
	// 304 branch on "If-None-Match: *" -- uss_etag() fails on it, so there is
	// no stamp to match. Deliberately no ufs_stat() probe like the write side
	// has (uss_check_if_match): there a failed hash means 412, so the probe is
	// load-bearing; here it already means "no ETag, let the open diagnose it".
	if_none_match = getHeaderParam(session, "If-None-Match");
	want_etag = etag_requested(getHeaderParam(session, "X-IBM-Return-Etag"));

	if (if_none_match || want_etag) {
		int urc = UFSD_RC_OK;

		if (uss_etag(ufs, abspath, etag, sizeof(etag), &urc) == 0) {
			if (if_none_match && etag_matches(if_none_match, etag)) {
				return send_not_modified(session, etag);
			}
			// Either header means the client wants the validator, and this
			// branch is only reached when one of them was sent -- so the
			// stamp goes out on the miss too. Without it a reader polling on
			// If-None-Match alone would get the changed content and no way to
			// ask about the next change.
			etag_hdr = etag;
		}
	}

	// Open file for reading. A NULL handle carries no error of its own —
	// the diagnosis is on the session (issue #269).
	fp = ufs_fopen(ufs, abspath, "r");
	if (!fp) {
		int urc = uss_open_rc(ufs);
		rc = sendErrorResponse(session,
			ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
			ufsd_rc_message(urc), NULL, 0);
		return rc;
	}

	// Check for error after open (e.g. ISDIR)
	if (fp->error != UFSD_RC_OK) {
		int urc = fp->error;
		ufs_fclose(&fp);
		rc = sendErrorResponse(session,
			ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
			ufsd_rc_message(urc), NULL, 0);
		return rc;
	}

	// Send response headers
	content_type = (data_type == DATA_TYPE_BINARY)
		? "application/octet-stream"
		: "text/plain";

	session->headers_sent = 1;
	if ((rc = http_resp(session->httpc, 200)) < 0) goto quit;
	if ((rc = send_common_headers(session)) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "Content-Type: %s\r\n", content_type)) < 0) goto quit;
	if (etag_hdr) {
		if ((rc = http_printf(session->httpc, "ETag: %s\r\n", etag_hdr)) < 0) goto quit;
	}
	if ((rc = http_printf(session->httpc, "\r\n")) < 0) goto quit;

	// Stream file content in chunks
	ctx.session = session;
	ctx.fp = fp;
	ctx.cp = cp;
	rc = uss_stream_file(&ctx,
		(data_type == DATA_TYPE_TEXT) ? &uss_get_ops : &uss_get_ops_binary,
		(unsigned char *)buf, sizeof(buf), &read_rc);

	// A read that failed ends the loop exactly as the end of the file does,
	// and the 200 and the headers are long gone. The connection is all that
	// is left to say the body is short: abort_response() clears chunked so
	// httpd does not close it with a clean terminator (#423, as #421 for data
	// sets). A failed send has already been through abort_response().
	if (read_rc != 0) {
		wtof(MSG_USS_READ_ERROR, abspath, read_rc);
		abort_response(session);
		rc = -1;
	}

quit:
	if (fp) {
		ufs_fclose(&fp);
	}

	return rc;
}

//
// chtag handler — responds to chtag list/set/remove requests.
// UFSD has no file tagging, so list returns "untagged" and
// set/remove are accepted as no-ops.
//

__asm__("\n&FUNC    SETC 'uss_chtag'");
static int
uss_handle_chtag(Session *session, const char *filepath, const char *body)
{
	char action[16] = {0};

	if (uss_extract_json_string(body, "action", action, sizeof(action)) < 0) {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Missing or invalid 'action' in chtag request", NULL, 0);
	}

	if (strcmp(action, "list") == 0) {
		// Return untagged default — UFSD has no file tagging.
		// Format matches z/OSMF: {"stdout":["- untagged    T=off <path>"]}
		char tagline[300];

		snprintf(tagline, sizeof(tagline),
			"- untagged    T=off %s", filepath);

		session->headers_sent = 1;
		if (http_resp(session->httpc, 200) < 0) return -1;
		if (http_printf(session->httpc,
			"Content-Type: application/json\r\n") < 0) return -1;
		if (send_common_headers(session) < 0) return -1;
		if (http_printf(session->httpc, "\r\n") < 0) return -1;

		if (http_printf(session->httpc,
			"{\"stdout\":[\"%s\"]}\n", tagline) < 0) return -1;

		return 0;
	}

	if (strcmp(action, "set") == 0 || strcmp(action, "remove") == 0) {
		// Accept but no-op — UFSD doesn't support file tags
		return sendDefaultHeaders(session, 200, HTTP_CONTENT_TYPE_NONE, 0);
	}

	return sendErrorResponse(session, 400, 2, 8, 1,
		"Invalid chtag action", NULL, 0);
}

//
// USS utilities dispatcher — called when PUT has Content-Type: application/json.
// Dispatches by the "request" field in the JSON body.
// Currently only "chtag" is implemented; any other utility is a 400.
//

__asm__("\n&FUNC    SETC 'uss_utilities'");
static int
uss_handle_utilities(Session *session, const char *filepath)
{
	int rc = 0;
	int free_body = 0;
	char *body = NULL;
	size_t body_len = 0;
	char request[32] = {0};

	// Read request body — try POST_STRING first (HTTPD pre-reads when
	// Content-Type is set), fall back to socket read otherwise.
	body = (char *)http_get_env(session->httpc,
		(const UCHAR *)"POST_STRING");

	if (body && *body) {
		body_len = strlen(body);
	} else {
		rc = read_request_content(session, REQBODY_CONTROL_MAX, &body, &body_len);
		if (rc != REQBODY_OK && rc != REQBODY_BAD) {
			return send_body_error(session, rc);
		}
		if (rc != REQBODY_OK || body_len == 0) {
			if (body) free(body);
			return sendErrorResponse(session, 400, 2, 8, 1,
				"Failed to read request body", NULL, 0);
		}
		free_body = 1;

		// Convert from ASCII to EBCDIC (IBM-1047) for JSON parsing
		http_xlate((unsigned char *)body, (int)body_len, httpx->xlate_1047->atoe);
	}

	// Extract "request" field to determine which utility
	if (uss_extract_json_string(body, "request", request, sizeof(request)) < 0) {
		if (free_body) free(body);
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Missing or invalid 'request' in JSON body", NULL, 0);
	}

	if (strcmp(request, "chtag") == 0) {
		rc = uss_handle_chtag(session, filepath, body);
		if (free_body) free(body);
		return rc;
	}

	// Any other utility: 400, not 501. The service offers exactly one utility,
	// so a request naming another one is an incorrect parameter -- and 501 is
	// not a z/OSMF status in any case (see ufsd_rc_to_http above). Category 2
	// for the same reason the other bad requests in this function use it.
	if (free_body) free(body);
	return sendErrorResponse(session, 400, 2, 8, 1,
		"Unsupported utility request", NULL, 0);
}

//
// ussPutHandler — PUT /zosmf/restfiles/fs/{*filepath}
//
// Writes data to a file via ufs_fopen("w") + ufs_fwrite().
// Creates the file if it does not exist.
// Content-Type application/json dispatches to utilities handler.
// Text mode (default): ASCII→EBCDIC before write.
// Binary mode: raw bytes, no conversion.
//

int ussPutHandler(Session *session)
{
	int rc = 0;
	int data_type;
	const HTTPCP *cp = NULL;
	char *raw_path = NULL;
	char abspath[UFS_PATH_MAX];
	char *body = NULL;
	size_t body_len = 0;
	const char *content_type = NULL;
	UFS *ufs = NULL;
	UFSFILE *fp = NULL;
	UINT32 written;
	char etag[ETAG_SIZE] = {0};
	const char *etag_hdr = NULL;

	// Get filepath from path variable and build absolute path
	raw_path = getPathParam(session, "filepath");
	if (!raw_path || raw_path[0] == '\0') {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Missing file path", NULL, 0);
	}

	if (!uss_build_path(abspath, sizeof(abspath), raw_path)) {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Path name too long", NULL, 0);
	}

	// Check Content-Type: application/json → dispatch to utilities handler
	content_type = getHeaderParam(session, "Content-Type");
	if (content_type && strstr(content_type, "application/json") != NULL) {
		return uss_handle_utilities(session, abspath);
	}

	// Data type and code page from X-IBM-Data-Type (issue #393). Before the
	// body is read and long before the truncating "w" open, so a refused
	// request leaves the file as it was.
	if ((rc = uss_data_type(session, &data_type, &cp)) != 0) {
		return rc < 0 ? rc : 0;
	}

	// Read request body (supports Content-Length and chunked encoding)
	rc = read_request_content(session, REQBODY_DATA_MAX, &body, &body_len);
	if (rc != REQBODY_OK && rc != REQBODY_BAD) {
		send_body_error(session, rc);
		return -1;
	}
	if (rc != REQBODY_OK) {
		sendErrorResponse(session, 400, 2, 8, 1,
			"Failed to read request body", NULL, 0);
		return -1;
	}
	// An empty body is valid: it truncates the file to zero length (e.g. Zowe
	// saving an emptied file, or uploading a touch'd file). The dataset PUT
	// handler allows this too, so do not reject body_len == 0 here.

	// Text mode: ASCII→EBCDIC (IBM-1047 unless fileEncoding says CP037)
	if (data_type == DATA_TYPE_TEXT) {
		http_xlate((unsigned char *)body, (int)body_len, cp->atoe);
	}

	// Open UFS session
	ufs = uss_get_ufs(session);
	if (!ufs) {
		free(body);
		return -1;
	}

	// If-Match, before the file is opened for output (issue #264). The "w"
	// open truncates, so a precondition checked after it would already have
	// destroyed the content it exists to protect. The body is read first
	// regardless -- leaving it in the socket would break the connection for
	// the next request on it.
	if (uss_check_if_match(session, ufs, abspath) < 0) {
		free(body);
		return 0;
	}

	// Open file for writing (creates if not exists). A NULL handle carries no
	// error of its own — the diagnosis is on the session (issue #269).
	fp = ufs_fopen(ufs, abspath, "w");
	if (!fp) {
		int urc = uss_open_rc(ufs);
		rc = sendErrorResponse(session,
			ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
			ufsd_rc_message(urc), NULL, 0);
		goto quit;
	}

	// Check for error after open
	if (fp->error != UFSD_RC_OK) {
		int urc = fp->error;
		ufs_fclose(&fp);
		fp = NULL;
		rc = sendErrorResponse(session,
			ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
			ufsd_rc_message(urc), NULL, 0);
		goto quit;
	}

	// Write body to file (an empty body just truncates: the "w" open above
	// already set the file to zero length, so skip the zero-length write)
	written = body_len ? ufs_fwrite(body, 1, (UINT32)body_len, fp) : 0;
	if (written != (UINT32)body_len) {
		int urc = fp->error;
		ufs_fclose(&fp);
		fp = NULL;
		if (urc != UFSD_RC_OK) {
			rc = sendErrorResponse(session,
				ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
				ufsd_rc_message(urc), NULL, 0);
		} else {
			rc = sendErrorResponse(session, 500, 10, 8, 1,
				"Incomplete write to file", NULL, 0);
		}
		goto quit;
	}

	// Close before stamping: the write-behind buffer is only flushed here,
	// so a stamp taken with the file still open would hash a stale tail.
	ufs_fclose(&fp);
	fp = NULL;

	// ETag of the state just written (issue #264), from re-reading the closed
	// file -- never from hashing the request body. The body has been
	// translated in place by now, and one definition of the stamp is what
	// makes the value a PUT returns usable as the next If-Match.
	if (etag_requested(getHeaderParam(session, "X-IBM-Return-Etag"))) {
		int urc = UFSD_RC_OK;

		if (uss_etag(ufs, abspath, etag, sizeof(etag), &urc) == 0) {
			etag_hdr = etag;
		}
	}

	// Success — 204 No Content. Hand-rolled rather than via
	// sendDefaultHeaders(), which has nowhere to put the ETag.
	session->headers_sent = 1;
	if ((rc = http_resp(session->httpc, 204)) < 0) goto quit;
	if ((rc = send_common_headers(session)) < 0) goto quit;
	if (etag_hdr) {
		if ((rc = http_printf(session->httpc, "ETag: %s\r\n", etag_hdr)) < 0) goto quit;
	}
	if ((rc = http_printf(session->httpc, "\r\n")) < 0) goto quit;

quit:
	if (fp) {
		ufs_fclose(&fp);
	}
	free(body);

	return rc;
}

//
// Simple JSON string extraction for ussCreateHandler.
// Operates on EBCDIC string (body already converted).
// Returns 0 on success, -1 if key not found.
//

__asm__("\n&FUNC    SETC 'uss_json_str'");
static int
uss_extract_json_string(const char *json, const char *key,
                        char *out, size_t outlen)
{
	char search[64];
	char *pos, *val_start, *val_end;
	size_t len;

	snprintf(search, sizeof(search), "\"%s\"", key);
	pos = strstr(json, search);
	if (!pos) return -1;

	pos += strlen(search);
	while (*pos == ' ' || *pos == '\t') pos++;
	if (*pos != ':') return -1;
	pos++;
	while (*pos == ' ' || *pos == '\t') pos++;
	if (*pos != '"') return -1;
	pos++;
	val_start = pos;

	val_end = strchr(val_start, '"');
	if (!val_end) return -1;

	len = val_end - val_start;
	if (len >= outlen) len = outlen - 1;
	memcpy(out, val_start, len);
	out[len] = '\0';
	return 0;
}

//
// The libufs calls uss_create_file() (src/ussmkfil.c) makes. The decision
// what their answers mean is there, so the host test drives it (issue #599).
//

__asm__("\n&FUNC    SETC 'uss_mk_open'");
static void *
uss_mk_open(void *ctx, const char *path, const char *mode)
{
	return ufs_fopen((UFS *)ctx, path, mode);
}

__asm__("\n&FUNC    SETC 'uss_mk_fper'");
static int
uss_mk_fp_error(void *ctx, void *fp)
{
	(void)ctx;
	return ((UFSFILE *)fp)->error;
}

__asm__("\n&FUNC    SETC 'uss_mk_clos'");
static void
uss_mk_close(void *ctx, void *fp)
{
	UFSFILE *f = (UFSFILE *)fp;

	(void)ctx;
	ufs_fclose(&f);
}

__asm__("\n&FUNC    SETC 'uss_mk_lrc'");
static int
uss_mk_last_rc(void *ctx)
{
	return ufs_last_rc((UFS *)ctx);
}

__asm__("\n&FUNC    SETC 'uss_mk_stat'");
static int
uss_mk_stat(void *ctx, const char *path)
{
	UFSDLIST st;

	return ufs_stat((UFS *)ctx, path, &st);
}

// RENT: read-only, so it may be static. A writable static would S0C4.
static const USS_MKFIL_OPS uss_mkfil_ops = {
	uss_mk_open, uss_mk_fp_error, uss_mk_close, uss_mk_last_rc, uss_mk_stat
};

//
// ussCreateHandler — POST /zosmf/restfiles/fs/{*filepath}
//
// Creates a file or directory from JSON body:
//   {"type":"file|directory|dir","mode":"rwxr-xr-x"}
//
// - type "directory" or "dir" → ufs_mkdir()
// - type "file" → uss_create_file(): ufs_fopen("w") + ufs_fclose()
// - mode is optional; without it UFSD gives a file rw-r--r--, a directory
//   rwxr-xr-x
// - A "mode" that cannot be read is refused (400) before anything is created,
//   see uss_body_mode()
// - A "mode" sent is set with ufs_set_create_perm() before the create
// - A "mode" with a path longer than 251 characters is refused (400): libufs
//   has no room for it there, see uss_mode_fits()
//

__asm__("\n&FUNC    SETC 'UAPI0004'");
int ussCreateHandler(Session *session)
{
	int rc = 0;
	int free_body = 0;
	int urc = 0;
	char *raw_path = NULL;
	char abspath[UFS_PATH_MAX];
	char *body = NULL;
	size_t body_len = 0;
	char type_str[16] = {0};
	unsigned int perm = 0;
	int mode_rc = USS_MODE_NONE;
	int has_mode = 0;
	UFS *ufs = NULL;
	UFSDDESC *dd = NULL;

	// Get filepath from path variable and build absolute path
	raw_path = getPathParam(session, "filepath");
	if (!raw_path || raw_path[0] == '\0') {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Missing file path", NULL, 0);
	}

	if (!uss_build_path(abspath, sizeof(abspath), raw_path)) {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Path name too long", NULL, 0);
	}

	// Read request body — try POST_STRING first (HTTPD pre-reads when
	// Content-Type is set), fall back to socket read otherwise.
	// POST_STRING is already in EBCDIC; socket data needs conversion.
	body = (char *)http_get_env(session->httpc,
		(const UCHAR *)"POST_STRING");

	// HTTPD fills POST_STRING from one recv(). A body that arrived in pieces
	// is cut there, and without its "mode" a private file would be created
	// with the default permissions (issue #738).
	if (body && check_post_string(session, body) != REQBODY_OK) {
		return sendErrorResponse(session, 400, 2, 8, 1,
			ERR_MSG_BODY_SHORT, NULL, 0);
	}

	if (body && *body) {
		body_len = strlen(body);
	} else {
		rc = read_request_content(session, REQBODY_CONTROL_MAX, &body, &body_len);
		if (rc != REQBODY_OK && rc != REQBODY_BAD) {
			return send_body_error(session, rc);
		}
		if (rc != REQBODY_OK || body_len == 0) {
			if (body) free(body);
			return sendErrorResponse(session, 400, 2, 8, 1,
				"Failed to read request body", NULL, 0);
		}
		free_body = 1;

		// Convert from ASCII to EBCDIC (IBM-1047) for JSON parsing
		http_xlate((unsigned char *)body, (int)body_len, httpx->xlate_1047->atoe);
	}

	// Parse required "type" field
	if (uss_extract_json_string(body, "type", type_str, sizeof(type_str)) < 0) {
		if (free_body) free(body);
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Missing or invalid 'type' in request body", NULL, 0);
	}

	// Validate type
	if (strcmp(type_str, "file") != 0 &&
	    strcmp(type_str, "directory") != 0 &&
	    strcmp(type_str, "dir") != 0) {
		if (free_body) free(body);
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Invalid 'type': must be 'file', 'directory', or 'dir'",
			NULL, 0);
	}

	// Parse optional "mode" field
	mode_rc = uss_body_mode(body, &perm);
	has_mode = (mode_rc == USS_MODE_SET);

	if (free_body) free(body);
	body = NULL;

	// Before anything is created: never answer 201 with a mode that was
	// not applied.
	if (mode_rc == USS_MODE_BAD) {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Invalid 'mode': must be a permission string like 'rwxr-xr-x'",
			NULL, 0);
	}

	if (!uss_mode_fits(abspath, has_mode)) {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Path name too long to set a mode", NULL, 0);
	}

	// Open UFS session
	ufs = uss_get_ufs(session);
	if (!ufs) {
		return -1;
	}

	// Only a mode the client sent is passed on. Without the call UFSD
	// creates a file rw-r--r-- and a directory rwxr-xr-x; any value set here,
	// 0755 included, would apply to files as well. Nothing to restore: the
	// session ends with the request.
	if (has_mode) {
		ufs_set_create_perm(ufs, perm);
	}

	if (strcmp(type_str, "file") == 0) {
		// Create the file. What the answers of libufs mean is decided in
		// uss_create_file(): a path that does not fit one request must
		// never come back as success (issue #599).
		switch (uss_create_file(ufs, &uss_mkfil_ops, abspath, &urc)) {
		case USS_MKFIL_CREATED:
			break;
		case USS_MKFIL_EXISTS:
			rc = sendErrorResponse(session, 400, 4, 8, 1,
				"File or directory already exists", NULL, 0);
			goto quit;
		case USS_MKFIL_TOOLONG:
			rc = sendErrorResponse(session, 400, 2, 8, 1,
				"Path name too long", NULL, 0);
			goto quit;
		default:
			rc = sendErrorResponse(session,
				ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
				ufsd_rc_message(urc), NULL, 0);
			goto quit;
		}
	} else {
		// Check if directory already exists via diropen
		dd = ufs_diropen(ufs, abspath, NULL);
		if (dd) {
			ufs_dirclose(&dd);
			dd = NULL;
			rc = sendErrorResponse(session, 400, 4, 8, 1,
				"File or directory already exists", NULL, 0);
			goto quit;
		}

		// Create directory
		rc = ufs_mkdir(ufs, abspath);
		if (rc != 0) {
			urc = ufs_last_rc(ufs);
			if (urc == 0) urc = UFSD_RC_NOFILE;
			rc = sendErrorResponse(session,
				ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
				ufsd_rc_message(urc), NULL, 0);
			goto quit;
		}
	}

	// Success — 201 Created
	rc = sendDefaultHeaders(session, 201, HTTP_CONTENT_TYPE_NONE, 0);

quit:
	return rc;
}

//
// Recursively delete a directory and all its contents (the walk is
// uss_delete_tree() in src/ussrdel.c, host-tested as TSTUSSDL).
//
// The services it runs on are below. Each one turns a libufs failure into the
// UFSD return code the walk hands back -- ufs_last_rc() names it, and a failure
// that left none behind is an I/O error rather than a success.
//
// The walk reads the whole tree before it removes anything, so a mount point
// or a tree that is too deep refuses the delete as a whole (#746).
//
// They need libufs 2.1.0 and a UFSD of that level. An older UFSD answers the
// first of them, the open of the target, with UFSD_RC_NOTIMPL: nothing is
// removed, and there is no second way to do it.
//

typedef char uss_del_io_matches[(USS_DEL_IO == UFSD_RC_IO) ? 1 : -1];
typedef char uss_del_eacces_matches[
	(USS_DEL_EACCES == UFSD_RC_EACCES) ? 1 : -1];

__asm__("\n&FUNC    SETC 'uss_del_rc'");
static int
uss_del_rc(UFS *ufs)
{
	int urc = ufs_last_rc(ufs);

	return (urc == UFSD_RC_OK) ? UFSD_RC_IO : urc;
}

__asm__("\n&FUNC    SETC 'uss_del_stat'");
static int
uss_del_stat(void *ctx, const char *path, unsigned *inode)
{
	UFSDLIST st;
	int urc;

	memset(&st, 0, sizeof(st));
	urc = ufs_stat((UFS *) ctx, path, &st);
	if (urc == UFSD_RC_OK) {
		*inode = st.inode_number;
	}
	return urc;
}

__asm__("\n&FUNC    SETC 'uss_del_open'");
static void *
uss_del_open(void *ctx, const char *path, int *rc)
{
	UFSDDESC *dd = ufs_ldiropen((UFS *) ctx, path);

	if (!dd) {
		*rc = uss_del_rc((UFS *) ctx);
	}
	return dd;
}

__asm__("\n&FUNC    SETC 'uss_del_openat'");
static void *
uss_del_openat(void *ctx, const void *dir, const char *name, int *rc)
{
	UFSDDESC *dd = ufs_diropenat((UFS *) ctx, (const UFSDDESC *) dir, name);

	if (!dd) {
		*rc = uss_del_rc((UFS *) ctx);
	}
	return dd;
}

// ufs_dirread() has no failure of its own: libufs reads the whole directory
// when it is opened, and a read that fails then fails the open.
__asm__("\n&FUNC    SETC 'uss_del_next'");
static const char *
uss_del_next(void *dir, int *is_dir, unsigned *inode)
{
	UFSDLIST *entry = ufs_dirread((UFSDDESC *) dir);

	if (!entry) return NULL;
	*is_dir = (entry->attr[0] == 'd');
	*inode = entry->inode_number;
	return entry->name;
}

__asm__("\n&FUNC    SETC 'uss_del_close'");
static void
uss_del_close(void *dir)
{
	UFSDDESC *dd = (UFSDDESC *) dir;

	ufs_dirclose(&dd);
}

__asm__("\n&FUNC    SETC 'uss_del_removeat'");
static int
uss_del_removeat(void *ctx, const void *dir, const char *name)
{
	return ufs_removeat((UFS *) ctx, (const UFSDDESC *) dir, name) == 0
		? 0 : uss_del_rc((UFS *) ctx);
}

__asm__("\n&FUNC    SETC 'uss_del_rmdirat'");
static int
uss_del_rmdirat(void *ctx, const void *dir, const char *name)
{
	return ufs_rmdirat((UFS *) ctx, (const UFSDDESC *) dir, name) == 0
		? 0 : uss_del_rc((UFS *) ctx);
}

__asm__("\n&FUNC    SETC 'uss_del_rmdir'");
static int
uss_del_rmdir(void *ctx, const char *path)
{
	return ufs_rmdir((UFS *) ctx, path) == 0 ? 0 : uss_del_rc((UFS *) ctx);
}

static const USS_DEL_OPS uss_del_ops = {
	uss_del_stat, uss_del_open, uss_del_openat, uss_del_next,
	uss_del_close, uss_del_removeat, uss_del_rmdirat, uss_del_rmdir
};

// The answer to a walk that stopped. Four of its failures need words of
// their own; the others are the ones of any USS request.
__asm__("\n&FUNC    SETC 'uss_del_failed'");
static int
uss_del_failed(Session *session, int urc)
{
	switch (urc) {
	case USS_DEL_TOODEEP:
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Directory tree is too deep for a recursive delete",
			NULL, 0);
	case USS_DEL_MOUNTPOINT:
		return sendErrorResponse(session, 400, 2, 8, 1,
			"The directory is a mount point", NULL, 0);
	case UFSD_RC_NOTIMPL:
		return sendErrorResponse(session, 500, 10, 8, 1,
			"Recursive delete needs UFSD 2.1.0 or later", NULL, 0);
	case UFSD_RC_XDEV:
		return sendErrorResponse(session,
			ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
			"A file system is mounted below the directory", NULL, 0);
	default:
		return sendErrorResponse(session,
			ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
			ufsd_rc_message(urc), NULL, 0);
	}
}

//
// ussDeleteHandler — DELETE /zosmf/restfiles/fs/{*filepath}
//
// Deletes a file or directory. A path that ends in "." or ".." is refused
// before anything is done. Strategy:
// 1. Try ufs_remove() first (works for regular files)
// 2. If ISDIR (RC 40): use ufs_rmdir() or uss_delete_tree()
//    depending on X-IBM-Option: recursive header
// 3. Any other non-zero rc is reported from ufs_last_rc() — NOFILE (28)
//    for a path that is not there, so no existence probe is needed.
//
// Response: 204 No Content on success
//

__asm__("\n&FUNC    SETC 'UAPI0005'");
int ussDeleteHandler(Session *session)
{
	int rc = 0;
	int urc;
	int is_recursive = 0;
	char *raw_path = NULL;
	char abspath[UFS_PATH_MAX];
	char *option = NULL;
	UFS *ufs = NULL;

	// Get filepath from path variable and build absolute path
	raw_path = getPathParam(session, "filepath");
	if (!raw_path || raw_path[0] == '\0') {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Missing file path", NULL, 0);
	}

	if (!uss_build_path(abspath, sizeof(abspath), raw_path)) {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Path name too long", NULL, 0);
	}

	if (uss_del_dot_target(abspath)) {
		return sendErrorResponse(session, 400, 2, 8, 1,
			"Path must not end in '.' or '..'", NULL, 0);
	}

	// Check X-IBM-Option header for recursive delete
	option = getHeaderParam(session, "X-IBM-Option");
	if (option && strcmp(option, "recursive") == 0) {
		is_recursive = 1;
	}

	// Open UFS session
	ufs = uss_get_ufs(session);
	if (!ufs) {
		return -1;
	}

	// Regular file — one round trip. ufs_remove() reports ISDIR for a
	// directory and NOFILE for a path that does not exist (ufsd#9).
	rc = ufs_remove(ufs, abspath);
	if (rc == 0) {
		return sendDefaultHeaders(session, 204, HTTP_CONTENT_TYPE_NONE, 0);
	}

	urc = ufs_last_rc(ufs);
	if (urc != UFSD_RC_ISDIR) {
		// A mount point or "/" is the root of a file system: UFSD refuses
		// its remove as invalid, so the walk below is not reached (#746).
		if (is_recursive &&
		    uss_delete_is_mount(ufs, &uss_del_ops, abspath)) {
			return uss_del_failed(session, USS_DEL_MOUNTPOINT);
		}
		return sendErrorResponse(session,
			ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
			ufsd_rc_message(urc), NULL, 0);
	}

	// Path is a directory — use rmdir or recursive delete
	if (is_recursive) {
		urc = uss_delete_tree(ufs, &uss_del_ops, abspath);
		if (urc != UFSD_RC_OK) {
			return uss_del_failed(session, urc);
		}
	} else {
		urc = ufs_rmdir(ufs, abspath) == 0 ? UFSD_RC_OK : uss_del_rc(ufs);
	}

	if (urc == UFSD_RC_OK) {
		return sendDefaultHeaders(session, 204, HTTP_CONTENT_TYPE_NONE, 0);
	}

	return sendErrorResponse(session,
		ufsd_rc_to_http(urc), ufsd_rc_to_category(urc), 8, 1,
		ufsd_rc_message(urc), NULL, 0);
}
