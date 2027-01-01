#include <base64.h>
#include <mvs/thread.h>
#include <mvs/wto.h>
#include <sys/socket.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "common.h"
#include "httpcgi.h"
#include "json.h"
#include "mvsmfmsg.h"
#include "reqbody.h"
#include "sendall.h"
#include "zosmferr.h"


//
// private function prototypes
//

static int send_data(Session *session, char *buf);
static char *get_env_param(Session *session, const char *prefix, const char *name);

//
// public functions
//

char *
getQueryParam(Session *session, const char *name)
{
	return get_env_param(session, "QUERY_", name);
}

char *
getPathParam(Session *session, const char *name)
{
	return get_env_param(session, "HTTP_", name);
}

char *
getHeaderParam(Session *session, const char *name)
{
	return get_env_param(session, "HTTP_", name);
}

const char *
getRequestScheme(Session *session)
{
	const char *proto = getHeaderParam(session, "X-Forwarded-Proto");

	if (!proto) {
		return "http";
	}

	/* Chained proxies append their own value, so the header can be a list
	   ("https, http"); the leftmost entry is the one the client used. */
	if (http_cmpn((const UCHAR *)proto, (const UCHAR *)"https", 5) == 0 &&
		(proto[5] == '\0' || proto[5] == ',' || proto[5] == ' ')) {
		return "https";
	}

	return "http";
}

/* The headers every mvsMF response carries, in one place.
 *
 * Before #324 fourteen call sites across common.c, authapi.c, dsapi.c and
 * ussapi.c each wrote their own block, and they had drifted: two sites sent
 * Cache-Control: no-cache where the rest sent no-store, auth_send sent neither
 * Cache-Control nor the CORS header, and Content-Length: 0 for an empty body
 * had been fixed in auth_send only.
 *
 * FRAMING STAYS WITH THE CALLER and must not move in here: Content-Type,
 * Content-Length and Transfer-Encoding depend on the status. A 204 and a 304
 * carry no body and no Content-Length, so a shared block that emitted one
 * would break send_not_modified() and auth_send()'s 204 path.
 *
 * No Access-Control-Allow-Origin. The reference z/OSMF sends no CORS header at
 * all, the Desktop is served from this httpd and is same-origin, and the
 * wildcard could never have helped a cross-origin client anyway: browsers
 * reject "*" for a credentialed request, and every mvsMF route is
 * authenticated. It protected nothing and enabled nothing. If a cross-origin
 * browser client is ever wanted, it needs an origin allowlist and
 * Access-Control-Allow-Credentials, not a wildcard.
 */
/* Is this request a scripted request from inside a browser page?
 *
 * Only a browser fetch/XHR is withheld the WWW-Authenticate challenge below,
 * so this has to separate "a page's JavaScript asked" from everything else.
 * Two independent signals, either is enough:
 *
 *   X-MVSMF-Client   the Desktop sends it on every apiFetch (static/js/
 *                    systems.js). We control both ends, so it does not depend
 *                    on what httpd chooses to pass through.
 *   Sec-Fetch-Mode   set by the browser itself on subresource requests and by
 *                    no CLI. "navigate" is excluded deliberately: that is a
 *                    top-level navigation -- somebody typing the URL -- where
 *                    the browser's own credential prompt is the useful answer,
 *                    not an obstacle.
 *
 * X-CSRF-ZOSMF-HEADER is deliberately NOT used even though the Desktop sends
 * it: Zowe and the SDKs send it too, and they must keep getting exactly what
 * the reference sends.
 */
__asm__("\n&FUNC	SETC 'is_browser_fetch'");
static
int is_browser_fetch(Session *session)
{
	const char *mode;

	if (getHeaderParam(session, "X-MVSMF-Client")) {
		return 1;
	}

	mode = getHeaderParam(session, "Sec-Fetch-Mode");
	if (mode && strcmp(mode, "navigate") != 0) {
		return 1;
	}

	return 0;
}

/* RFC 9110 11.6.1: a 401 MUST carry a challenge, and the reference z/OSMF sends
 * one on every endpoint -- measured, including to a client identifying itself
 * with X-CSRF-ZOSMF-HEADER, so there is no "API client" exemption to copy.
 *
 * The single exception is a browser fetch, and it is not cosmetic. Measured
 * (tests/probe-401-dialog.py): a same-origin fetch or XHR receiving a 401 with
 * this header makes the browser open its native credential dialog AND WITHHOLD
 * THE RESPONSE until a human dismisses it -- 6080 ms and 4805 ms in the run
 * that settled this. The Desktop's own "session expired -> login" handling
 * (the mvsmf:session-expired event in systems.js) never gets to run, and once
 * the dialog is satisfied the browser caches those Basic credentials and
 * replays them on every same-origin request, outliving the token logout that
 * mvsmf#161 exists to make meaningful.
 *
 * The reference has no equivalent client: its REST API is consumed by CLIs and
 * SDKs, and its browser clients sit behind the API Mediation Layer, which
 * terminates authentication itself. So no client the reference serves sees a
 * difference here.
 *
 * No-op for every status but 401.
 */
/* The Basic realm comes from the server (http_realm, httpd#217): the Parmlib's
 * REALM value, or the SMF ID the server derives when none is configured
 * (httpd#191, #193).
 *
 * Matching httpd is not cosmetic. A browser caches Basic credentials under
 * (origin, realm), and httpd and this CGI answer on the SAME origin: two
 * different realms there are two protection spaces, so a user who satisfied
 * one dialog is asked again by the other. This CGI used to duplicate the
 * SMF-ID derivation instead (there was nothing to link against -- httprlm()
 * lives in the server binary), which held exactly until httpd#193 made the
 * realm configurable: the server then challenged with the configured name
 * while this CGI still named the SMF ID (#330). The vector export is the one
 * source both challenges draw from.
 *
 * The string is settled at server startup, never NULL or empty, and lives in
 * the server's static storage for the life of the address space -- so it is
 * printed directly: no copy, no length cap, no fallback. Called unguarded
 * like the other appended accessors (http_get_userid and friends): this
 * module requires an httpd whose vector carries http_realm.
 */
/* CREDTOK is 32 bytes; 64 leaves head-room without pulling in the
 * credentials layout. http_get_token() returns the actual byte count. */
#define SESSION_TOKEN_BUFSIZE 64

__asm__("\n&FUNC	SETC 'send_auth_challenge'");
int
send_auth_challenge(Session *session, int status)
{
	if (status != HTTP_STATUS_UNAUTHORIZED || is_browser_fetch(session)) {
		return 0;
	}

	return http_printf(session->httpc,
			"WWW-Authenticate: Basic realm=\"%s\"\r\n",
			http_realm(session->httpd));
}

/* Implicit login: hand back the session cookie when a caller authenticated
 * with Basic and does not have one yet.
 *
 * The reference z/OSMF establishes its session on ANY Basic-authenticated
 * request, not only at its login endpoint -- measured on a plain GET
 * /zosmf/info, which answers with Set-Cookie: LtpaToken2=...; and a follow-up
 * carrying only that cookie gets 200 and NO new Set-Cookie (#324 C1). So the
 * rule is "mint one for a caller who arrived with credentials", not "refresh
 * one on every response".
 *
 * The condition is the Authorization header, not the absence of a Cookie
 * header: httpd consumes Cookie for its own credential resolution and does not
 * pass it to the CGI (measured with fn=token -- Sec-Fetch-Mode arrives,
 * Cookie does not). Authorization does arrive, and it separates the three
 * cases exactly: Basic -> mint, cookie-only -> no Authorization, so nothing is
 * re-issued, no credential at all -> no token to hand out anyway.
 *
 * The token is httpd's opaque CREDTOK, minted during that resolution before
 * the CGI is dispatched, which is why http_get_token() has one here and not
 * only in authLoginHandler. Same base64 and same attributes as the login
 * endpoint's cookie -- see the comment there for why HttpOnly and SameSite are
 * on it and Secure is not.
 */
__asm__("\n&FUNC	SETC 'send_session_cookie'");
int
send_session_cookie(Session *session)
{
	UCHAR token[SESSION_TOKEN_BUFSIZE];
	unsigned char *b64 = NULL;
	size_t b64len = 0;
	int toklen;
	int rc = 0;

	if (!getHeaderParam(session, "Authorization")) {
		return 0;
	}

	toklen = http_get_token(session->httpc, token, sizeof(token));
	if (toklen <= 0) {
		return 0;
	}

	b64 = base64_encode(token, (size_t)toklen, &b64len);
	if (!b64) {
		return 0;   /* no cookie is a degraded session, not a failed request */
	}

	rc = http_printf(session->httpc,
			"Set-Cookie: LtpaToken2=%s; Path=/; HttpOnly; SameSite=Strict\r\n",
			(char *)b64);

	free(b64);

	return rc;
}

__asm__("\n&FUNC	SETC 'send_plain_headers'");
int
send_plain_headers(Session *session)
{
	int rc;

	if ((rc = http_printf(session->httpc,
			"Cache-Control: no-store\r\n")) < 0) return rc;
	if ((rc = http_printf(session->httpc,
			"Pragma: no-cache\r\n")) < 0) return rc;
	if ((rc = http_printf(session->httpc,
			"X-Content-Type-Options: nosniff\r\n")) < 0) return rc;
	if ((rc = http_printf(session->httpc,
			"Content-Language: en\r\n")) < 0) return rc;

	return rc;
}

__asm__("\n&FUNC	SETC 'send_common_headers'");
int
send_common_headers(Session *session)
{
	int rc;

	if ((rc = send_plain_headers(session)) < 0) return rc;

	/* Here rather than in sendDefaultHeaders(): the streaming handlers in
	   dsapi.c and ussapi.c write their headers through this function and
	   never through that one, so anchoring the cookie there would hand it to
	   a JSON reply and withhold it from a data set read in the same session. */
	if ((rc = send_session_cookie(session)) < 0) return rc;

	return rc;
}

int
sendDefaultHeaders(Session *session, int status, const char *content_type,
					   size_t content_length)
{
	int irc = 0;

	session->headers_sent = 1;

	irc = http_resp(session->httpc, status);
	if (irc < 0) {
		goto quit;
	}

	if (content_type && (strcmp(HTTP_CONTENT_TYPE_NONE, content_type) != 0)) {
		irc = http_printf(session->httpc, "Content-Type: %s\r\n", content_type);
		if (irc < 0) {
			goto quit;
		}
	}

	if (content_length > 0) {
		irc = http_printf(session->httpc, "Content-Length: %d\r\n", content_length);
		if (irc < 0) {
			goto quit;
		}
	} else if (!content_type || strcmp(HTTP_CONTENT_TYPE_NONE, content_type) == 0) {
		/* Content-Length: 0 for a body-less reply, not silence -- omitting it
		   made httpd fall back to Transfer-Encoding: chunked on a bodiless
		   401, where the reference sends Content-Length: 0 (#324).

		   The test is the content type, NOT content_length == 0: a zero length
		   also means "streaming, length not known yet", which is how
		   jobsapi.c:704 and :860 read spool records -- they declare
		   text/plain with length 0 and write the body afterwards. Announcing
		   Content-Length: 0 there would truncate the response to nothing.
		   HTTP_CONTENT_TYPE_NONE is the unambiguous "there is no body". */
		irc = http_printf(session->httpc, "Content-Length: 0\r\n");
		if (irc < 0) {
			goto quit;
		}
	}

	irc = send_auth_challenge(session, status);
	if (irc < 0) {
		goto quit;
	}

	irc = send_common_headers(session);
	if (irc < 0) {
		goto quit;
	}

  	irc = http_printf(session->httpc, "\r\n");
  	if (irc < 0) {
		goto quit;
  	}

quit:
	return irc;
}

__asm__("\n&FUNC    SETC 'response_etoa'");
void
response_etoa(Session *session, unsigned char etoa[256])
{
	HTTPX *x = http_get_httpx(session->httpd);

	for (int i = 0; i < 256; i++) {
		etoa[i] = (unsigned char) i;
	}
	(x->http_etoa)(etoa, 256);
}

__asm__("\n&FUNC    SETC 'createResponseBuilder'");
JsonBuilder *
createResponseBuilder(Session *session)
{
	unsigned char etoa[256];

	response_etoa(session, etoa);
	return createJsonBuilder(etoa);
}

int 
sendJSONResponse(Session *session, int status, JsonBuilder *builder)
{
  	int irc = 0;
  	char *json_str = NULL;

	if (!builder) {
		irc = -1;
		goto quit;
	}

	json_str = getJsonString(builder);
	if (!json_str) {
		irc = -1;
		goto quit;
	}

	irc = sendDefaultHeaders(session, status, HTTP_CONTENT_TYPE_JSON,
							strlen(json_str));
	if (irc < 0) {
		goto quit;
	}

	irc = send_data(session, json_str);

quit:
	if (json_str) {
		free(json_str);
	}

  	return irc;
}

int 
sendErrorResponse(Session *session, int status, int category, int rc,
					  int reason, const char *message, const char **details,
					  int details_count)
{
	int irc = RC_SUCCESS;  

	JsonBuilder *builder = createResponseBuilder(session);
	if (!builder) {
		goto quit;
	}

	irc = startJsonObject(builder);
	if (irc < 0) {
		goto quit;
	}

	irc = addJsonNumber(builder, "rc", rc);
	if (irc < 0) {
		goto quit;
	}

	irc = addJsonNumber(builder, "category", category);
	if (irc < 0) {
		goto quit;
	}

	irc = addJsonNumber(builder, "reason", reason);
	if (irc < 0) {
		goto quit;
	}

	if (message) {
		irc = addJsonString(builder, "message", message);
		if (irc < 0) {
			goto quit;
		}
	}

	/* "details" is an ARRAY of sentences, which is what z/OSMF sends and what
	 * a client parses. It used to be emitted as a bare string, and only
	 * because no caller had ever passed one -- the parameter had zero users
	 * until #228. Emitting details[0] as a string would have shipped a shape
	 * no reference response has. */
	if (details && details_count > 0) {
		int i;

		irc = startJsonArrayKey(builder, "details");
		if (irc < 0) {
			goto quit;
		}

		for (i = 0; i < details_count; i++) {
			irc = addJsonArrayString(builder, details[i]);
			if (irc < 0) {
				goto quit;
			}
		}

		irc = endArray(builder);
		if (irc < 0) {
			goto quit;
		}
	}

	irc = endJsonObject(builder);
	if (irc < 0) {
		goto quit;
	}

	irc = sendJSONResponse(session, status, builder);

quit:
	if (builder) {
		freeJsonBuilder(builder);
	}

	return irc;
}

int
send_not_modified(Session *session, const char *etag)
{
	int rc;

	session->headers_sent = 1;
	if ((rc = http_resp(session->httpc,
			HTTP_STATUS_NOT_MODIFIED)) < 0) return rc;
	if ((rc = send_common_headers(session)) < 0) return rc;
	if ((rc = http_printf(session->httpc, "ETag: %s\r\n", etag)) < 0) return rc;
	if ((rc = http_printf(session->httpc, "\r\n")) < 0) return rc;

	return rc;
}

/* The z/OSMF error report for an authorization refusal (issue #228).
 *
 * The shape is measured, not designed -- see CATEGORY_AUTHORIZATION in
 * common.h. The one field mvsMF already had right is the status: 500 is what
 * the reference answers, because the reference takes the same S913 OPEN abend
 * and says so in its own details[] text.
 *
 * `detail` is the caller's, because the two producers of this body cannot claim
 * the same thing. The reference always reaches the abend; a pre-check that
 * refuses before the fopen() has not abended, and must not say it did.
 */
__asm__("\n&FUNC    SETC 'send_not_authorized'");
int
send_not_authorized(Session *session, const char *detail)
{
	const char *details[1];

	details[0] = detail ? detail : ERR_MSG_DENIED_DETAIL;

	return sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
			CATEGORY_AUTHORIZATION, RC_ERROR, REASON_NOT_AUTHORIZED,
			ERR_MSG_NOT_AUTHORIZED, details, 1);
}

/* Authorization gate for a data set or member operation (issue #228; shared
 * with jobsapi.c's submit-from-dataset path, #541).
 *
 * Every operation in dsapi.c used to authorize by accident: it ends in an
 * fopen()/remove()/rename(), and OPEN performs a RACF check under whatever ACEE
 * sits in ASXBSENV. That gate is real -- measured, RAKF refuses with RAKF0005
 * and an S913 -- but the field is address-space-wide, so the identity it runs
 * under is shared between httpd's workers and outlives an abend
 * (mvslovers/httpd#176). http_check_auth() passes the caller's own ACEE in the
 * parameter list to racf_auth(), which serializes set/RACHECK/restore under
 * lock(asxb), so the decision here is race-free whatever another worker is
 * doing to ASXBSENV.
 *
 * It closes ONE direction, and knowing which matters when reading this. If
 * ASXBSENV holds a MORE privileged identity, OPEN permits what the caller may
 * not have -- nothing catches that today, and this does. If it holds a LESS
 * privileged one, OPEN refuses an entitled caller and the request abends; this
 * said yes, so that case is unchanged. And because a denial leaves the client's
 * ACEE behind (httpd#176), every denial today seeds the first case -- which is
 * why refusing before the abend is worth more than the wire-level tidiness.
 *
 * The resource is the DATASET profile name. For a member operation that is the
 * PDS, never dsname(member): RACF profiles cover data sets, and there is no
 * member granularity to ask for. A job submitted from a data set is a read of
 * that data set in every sense that matters here, so `attr` is RACF_ATTR_READ
 * there too.
 *
 * Returns 0 when permitted. On refusal the response has already been sent and
 * the caller must return without touching the data set.
 */
__asm__("\n&FUNC    SETC 'require_access'");
int
require_access(Session *session, const char *dsname, int attr)
{
	int rc = http_check_auth(session->httpc, "DATASET", dsname, attr);

	/* The contract is 0 = permitted, 8 and up = refused, -1 = unauthenticated,
	 * with SAF rc 4 ("no profile covers the resource") normalized to 0 by
	 * httpd. Both non-zero cases are spelled out on purpose: `rc != 0` would
	 * report an unauthenticated request as a permission problem, and the
	 * natural widened idiom `rc <= 4` would read -1 as ALLOWED. */
	if (rc == 0) {
		return 0;
	}

	if (rc < 0) {
		/* Unreachable by construction -- identity_middleware answers 401 for a
		 * request with no resolved ACEE before any handler runs. Handled anyway
		 * so a future change to that gate cannot turn "no identity" into
		 * "identity refused". */
		sendErrorResponse(session, HTTP_STATUS_UNAUTHORIZED,
			CATEGORY_AUTHORIZATION, RC_ERROR, REASON_NOT_AUTHORIZED,
			ERR_MSG_NOT_AUTHORIZED, NULL, 0);
	} else {
		send_not_authorized(session, NULL);
	}

	/* -1, NOT the send's return code. Both senders answer 0 when the response
	 * went out fine, so returning theirs would tell the caller "permitted" for
	 * every refusal that was successfully delivered -- the handler sends the
	 * refusal and then does the thing anyway. The client sees a correct 500,
	 * the data set is opened regardless, and the only trace is the S913 on the
	 * console. Measured exactly that way before this line existed. */
	return -1;
}

/* An X-IBM-Data-Type fileEncoding this server has no table for (issue #391).
   The shape is the reference's -- see CATEGORY_ENCODING in common.h. */
__asm__("\n&FUNC    SETC 'send_bad_encoding'");
int
send_bad_encoding(Session *session, const char *value)
{
	char detail[160];
	const char *details[1];

	/* The value is client-supplied and unbounded; %.64s keeps the sentence
	   inside the buffer whatever arrives. */
	snprintf(detail, sizeof(detail),
		"Unsupported encoding in X-IBM-Data-Type '%.64s': "
		"IBM-037 and IBM-1047 are supported.", value ? value : "");
	details[0] = detail;

	return sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
			CATEGORY_ENCODING, RC_ENCODING, REASON_ENCODING,
			ERR_MSG_ENCODING, details, 1);
}

//
// Send a whole buffer to the client (issue #298).
//
// Every raw send in mvsMF goes through here. The loop itself is in
// src/sendall.c so the host test can drive the real one; what stays here are
// the four services it needs, bound to this session. See include/sendall.h.
//
// Returns 0 when everything was sent, -1 otherwise.
//

__asm__("\n&FUNC    SETC 'send_op_send'");
static int
send_op_send(void *ctx, const unsigned char *buf, int len)
{
	Session *session = (Session *)ctx;

	return http_send(session->httpc, (const UCHAR *)buf, len);
}

__asm__("\n&FUNC    SETC 'send_op_pause'");
static void
send_op_pause(void *ctx)
{
	unsigned ecb = 0;

	(void)ctx;

	// The ECB is zeroed here, on this frame, every single time. A posted
	// ECB that outlives one wait makes every later wait return at once --
	// the 100% CPU spin this whole file exists to remove, back again and
	// invisible. receive_raw_data() re-zeros for the same reason.
	(void)cthread_timed_wait((void *)&ecb, SEND_STALL_PAUSE, 0);
}

__asm__("\n&FUNC    SETC 'send_op_dead'");
static int
send_op_dead(void *ctx)
{
	Session *session = (Session *)ctx;

	// The client is finished or a failed send already marked it dead:
	// nothing more can go out, so do not wait for it.
	return session->httpc->state >= CSTATE_DONE;
}

__asm__("\n&FUNC    SETC 'send_op_stop'");
static int
send_op_stopping(void *ctx)
{
	Session *session = (Session *)ctx;
	unsigned char flag;

	// A stopping server must not sit out the stall budget -- shutdown waits
	// for the workers, so every worker wait has to honor quiesce
	// (httpd#122, #205). The macro is a volatile read and this function runs
	// once per poll, so the byte the operator-command thread sets is picked
	// up on the next turn -- never hoisted out of the send loop.
	//
	// Asked on a stalled send only (send_bytes()). Asked on entry as well,
	// it refused every response of a quiescing server, including the error
	// report a console `P HTTPD` answers itself with: the headers had gone
	// out, the body never did (#398).
	flag = http_get_flag(session->httpd);
	return (flag & (HTTPD_FLAG_QUIESCE | HTTPD_FLAG_SHUTDOWN)) != 0;
}

__asm__("\n&FUNC    SETC 'send_op_gvup'");
static void
send_op_giveup(void *ctx, int stall)
{
	(void)ctx;

	wtof(MSG_SEND_TIMEOUT, stall);
}

// RENT: read-only, so it may be static. A writable static would S0C4.
static const SEND_OPS send_ops = {
	send_op_send,
	send_op_pause,
	send_op_dead,
	send_op_stopping,
	send_op_giveup
};

__asm__("\n&FUNC    SETC 'send_all'");
int
send_all(Session *session, const UCHAR *buf, int len)
{
	int rc;

	if (!session || !session->httpc) {
		return -1;
	}

	rc = send_bytes(session, &send_ops, (const unsigned char *)buf, len);

	if (rc < 0) {
		abort_response(session);
	}

	return rc;
}

//
// abort_response -- give up on a response whose status is already on the wire.
//
// Drop the connection, both halves of it.
//
// CSTATE_DONE stops the handler's remaining output -- http_printf() and the
// entry guard in send_bytes() both refuse a client at CSTATE_DONE -- instead
// of every later call paying its own 10 second budget for a peer that is gone
// (httpd#203).
//
// DONE alone does not say "broken", though: it is the normal completion state,
// and httpd treats it as one. Two flags decide what the client sees, and both
// must go -- httpd's own chunked send path clears the same two on a short
// send, for the same reasons:
//
// - chunked: at DONE, httpdone() ends a chunked body with "0\r\n\r\n",
//   the terminator that tells the client the body is complete. Left set, a
//   read error mid-body reached the client as a clean 200 with a truncated
//   body -- measured on mvsdev, a data set that was never opened came back as
//   200 with an empty body, curl exit 0, and MVSMF106E only on the console
//   (#421). The data set GET is always chunked, so both read-error sites in
//   dsapi.c were affected. send_all() was not: httpd had already cleared
//   chunked itself when the send failed.
// - keepalive: httpd then walks DONE -> REPORT -> RESET, where httprese()
//   keeps the connection open if keepalive is still set, and the next
//   response on the socket would be appended to the truncated one. Clearing
//   it sends httprese() down its CSTATE_CLOSE branch.
//
// With both cleared the connection closes mid-body: short of the
// Content-Length it announced, or without the terminating chunk -- both of
// which a client can tell from a complete body.
//
// Two callers, and they are the same situation from opposite ends: send_all()
// when the bytes cannot be delivered, and a streaming handler when the bytes
// cannot be read (#362). A short body that ends cleanly is the one outcome
// neither may produce -- the client cannot tell it from a complete one.
//
__asm__("\n&FUNC    SETC 'abort_resp'");
void
abort_response(Session *session)
{
	if (!session || !session->httpc) {
		return;
	}

	if (session->httpc->state < CSTATE_DONE) {
		session->httpc->state = CSTATE_DONE;
	}
	session->httpc->chunked = 0;
	session->httpc->keepalive = 0;
}

//
// Read raw data from socket, one byte at a time.
// Works around the MVS 3.8j TCP/IP ring buffer bug that corrupts data
// when a multi-byte recv() spans the internal buffer wrap-around point.
// DO NOT change to multi-byte recv().
//
// The EWOULDBLOCK arm below is not a nicety, it is what makes a slow client
// work at all. httpd puts every accepted socket in non-blocking mode
// (FIONBIO, httpd.c), so a recv() that finds the receive buffer empty
// returns -1/EWOULDBLOCK immediately -- and an empty buffer mid-body means
// "the client has not sent the next byte yet", not "the client is gone".
// mvsMF consumes a text body at roughly 130 KB/s, so ANY client sending
// slower than that drains the buffer within the first second; measured on
// mvsdev, a 240 KB PUT throttled to 100 KB/s ran the buffer dry after
// 0.6 s. A bare recv() there fails a perfectly healthy upload -- and, with
// the target already open for output, replaces the resource with whatever
// arrived first (#247, and the destruction half of #246).
//
// A client sending `Expect: 100-continue` is the same failure at byte zero:
// it holds the body back until an interim response arrives, so the very
// first read finds nothing. Answering that expectation is httpd's job
// (httpd#207) -- but even once it does, the interim response and the
// client's first data segment are a round trip apart, so waiting here is
// still what carries the read across the gap.
//
// 200 retries x 50 ms = 10 s without a single byte before giving up, the
// same budget send_all() spends on a stalled send. Note the shape: retries
// resets on every byte received, so the budget is per stall, not per
// request. A client dribbling one byte every 9 s holds its worker -- and,
// mid-body, an open DCB on the target -- for as long as it keeps dribbling.
// That is the unavoidable price of waiting for slow clients; the guard
// against it is httpd's client timeout, not this loop.
//
// MSG_RECV_TIMEOUT stays even though #247 widened its reach from the four
// read_request_content() callers to every data set PUT. A ten second silence
// mid-request is an operator-visible symptom -- a held worker is precisely
// what #217 taught us to look for -- and it cannot flood the console the way
// a client-caused 404 can, because one stuck request emits at most one WTO
// per 10 s. MSG_SEND_TIMEOUT is the same policy on the send side; having one
// direction report a stall and the other stay silent would be worse than
// either choice made consistently.
//

#define RAW_RECV_MAX_RETRIES 200

__asm__("\n&FUNC    SETC 'recv_raw_data'");
int
receive_raw_data(HTTPC *httpc, char *buf, int len)
{
	int total = 0;
	int n = 0;
	int retries = 0;
	unsigned ecb = 0;
	int sockfd = httpc->socket;

	while (total < len) {
		n = recv(sockfd, buf + total, 1, 0);
		if (n < 0) {
			if (errno == EINTR) continue;
			if (errno == EWOULDBLOCK) {
				if (++retries > RAW_RECV_MAX_RETRIES) {
					wtof(MSG_RECV_TIMEOUT, retries);
					return -1;
				}
				ecb = 0;
				cthread_timed_wait((void *)&ecb, 5, 0);
				continue;
			}
			return -1;
		}
		if (n == 0) break;
		retries = 0;
		total += n;
	}

	return total;
}

//
// The bulk counterpart: one recv() of up to len bytes, retried on
// EWOULDBLOCK against the same budget.
//
// Read granularity is deliberately left alone. The binary record paths in
// dsapi.c have always read up to one LRECL per call, and turning them into
// byte-at-a-time reads would be a throughput change dressed up as a bug fix.
// What they were missing is only the wait -- so that is all this adds. The
// caller already handles a short read; every one of them loops until the
// declared length is in.
//

__asm__("\n&FUNC    SETC 'recv_raw_some'");
int
receive_raw_some(HTTPC *httpc, char *buf, int len)
{
	int n = 0;
	int retries = 0;
	unsigned ecb = 0;
	int sockfd = httpc->socket;

	while (1) {
		n = recv(sockfd, buf, len, 0);
		if (n >= 0) {
			return n;
		}
		if (errno == EINTR) continue;
		if (errno != EWOULDBLOCK) {
			return -1;
		}
		if (++retries > RAW_RECV_MAX_RETRIES) {
			wtof(MSG_RECV_TIMEOUT, retries);
			return -1;
		}
		// Zeroed on this frame every time -- an ECB that outlives one
		// wait returns instantly from every later one, which is the busy
		// spin this wait exists to avoid. Same reason as send_op_pause().
		ecb = 0;
		cthread_timed_wait((void *)&ecb, 5, 0);
	}
}

//
// The request body reader's services, bound to this session. The reader
// itself is src/reqbody.c, apart from this file so the host test drives the
// real one (#412); see include/reqbody.h.
//

__asm__("\n&FUNC    SETC 'body_op_recv'");
static int
body_op_recv(void *ctx, char *buf, int len)
{
	Session *session = (Session *)ctx;

	return receive_raw_data(session->httpc, buf, len);
}

__asm__("\n&FUNC    SETC 'body_op_alloc'");
static void *
body_op_alloc(void *ctx, size_t size)
{
	(void)ctx;

	return malloc(size);
}

__asm__("\n&FUNC    SETC 'body_op_resize'");
static void *
body_op_resize(void *ctx, void *ptr, size_t size)
{
	(void)ctx;

	return realloc(ptr, size);
}

__asm__("\n&FUNC    SETC 'body_op_release'");
static void
body_op_release(void *ctx, void *ptr)
{
	(void)ctx;

	free(ptr);
}

__asm__("\n&FUNC    SETC 'body_op_nomem'");
static void
body_op_nomem(void *ctx)
{
	(void)ctx;

	wtof(MSG_STORAGE_FAILED, ALLOC_REQUEST_BODY);
}

__asm__("\n&FUNC    SETC 'body_op_atoe'");
static void
body_op_atoe(void *ctx, char *buf, int len)
{
	Session *session = (Session *)ctx;

	http_atoe((UCHAR *)buf, len);
}

// RENT: read-only, so it may be static. A writable static would S0C4.
static const BODY_OPS body_ops = {
	body_op_recv,
	body_op_alloc,
	body_op_resize,
	body_op_release,
	body_op_nomem,
	body_op_atoe
};

//
// Read the full request body into a malloc'd buffer.
// Supports both Content-Length and Transfer-Encoding: chunked.
// Caller must free the returned buffer via free().
//
// Any failure clears keepalive. A storage failure drains the body, and a body
// past max_len is drained up to REQBODY_DRAIN_MAX; every other failure may
// leave bytes of it on the socket, and the next request read from that socket
// would start inside them.
//

int
read_request_content(Session *session, size_t max_len, char **content,
	size_t *content_size)
{
	const char *te = getHeaderParam(session, "Transfer-Encoding");
	int chunked = te != NULL && strstr(te, "chunked") != NULL;
	int rc;

	rc = read_body(session, &body_ops,
		getHeaderParam(session, "Content-Length"), chunked,
		max_len, content, content_size);

	if (rc != REQBODY_OK && session->httpc) {
		session->httpc->keepalive = 0;
	}

	return rc;
}

//
// HTTPD fills POST_STRING from one recv(), so it can be the first piece of a
// body only (#738). See check_held_body() in include/reqbody.h.
//

__asm__("\n&FUNC    SETC 'check_postst'");
int
check_post_string(Session *session, const char *body)
{
	return check_held_body(session, &body_ops, strlen(body),
		getHeaderParam(session, "Content-Length"));
}

//
// Answer a body the server could not hold (#412). Neither is the request's
// fault, so neither is the caller's 400: no storage is the 500 server-error
// report, and a body longer than the endpoint accepts is 413, which the
// z/OSMF status list has for exactly that.
//

__asm__("\n&FUNC    SETC 'send_body_error'");
int
send_body_error(Session *session, int rc)
{
	if (rc == REQBODY_TOO_LARGE) {
		return sendErrorResponse(session, HTTP_STATUS_PAYLOAD_TOO_LARGE,
			CATEGORY_SERVICE, RC_ERROR, REASON_SERVER_ERROR,
			ERR_MSG_BODY_TOO_LARGE, NULL, 0);
	}

	return sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
		CATEGORY_UNEXPECTED, RC_SEVERE, REASON_SERVER_ERROR,
		ERR_MSG_BODY_NOMEM, NULL, 0);
}

//
// private functions
//

/**
 * Extracts a parameter from environment variables
 *
 * @param session Current session context
 * @param prefix Prefix for the environment variable name (e.g. "HTTP_" or "QUERY_")
 * @param name Name of the parameter
 * @return Value of the parameter or NULL if not found
 */
__asm__("\n&FUNC    SETC 'get_env_param'");
static char *
get_env_param(Session *session, const char *prefix, const char *name)
{
	char env_name[ENV_NAME_SIZE];

	if (!session || !prefix || !name) {
		return NULL;
	}

	(void)snprintf(env_name, sizeof(env_name), "%s%s", prefix, name);
	return (char *)http_get_env(session->httpc, (const UCHAR *)env_name);
}

/**
 * Sends data to the client
 *
 * @param session Current session context
 * @param buf Buffer containing the data to send
 * @return 0 on success, negative value on error
 */
__asm__("\n&FUNC	SETC 'send_data'");
static int 
send_data(Session *session, char *buf) 
{
	size_t len = strlen(buf);

	http_etoa((unsigned char *)buf, len);

	/* sendJSONResponse() sets Content-Length before this, so the response is
	   NOT chunked -- which is precisely the mode where http_send() reports 0
	   for a full send buffer. Every JSON response mvsMF produces lands here,
	   so this is the normal path, not an edge case (issue #298). */
	return send_all(session, (const UCHAR *)buf, (int)len);
}
