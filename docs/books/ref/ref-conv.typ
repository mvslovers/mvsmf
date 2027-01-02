#import "../bookmaster/bookmaster.typ": *

= Conventions <ref-conv>

#idx("conventions")
This chapter describes what holds for every request that mvsMF answers: how
a URL is built, which methods and headers mean something, which status codes
appear, what an error report looks like, which codepage is used, and where the
limits are. The chapters for the single areas refer to it and do not repeat it.

mvsMF is a clone of the z/OSMF REST interface. It follows the z/OSMF shape of
requests, responses and error reports where the code does, and this chapter
says where it does not. "The server" in this chapter means HTTPD (httpd)
together with the mvsMF module that it starts for each request.

== URL Structure <ref-conv-url>

#idx("URL")
#idx("route")
Every URL has the form

#screen(raw("scheme://host:port/zosmf/area/...?query"))

The path always starts with #cmd("/zosmf/"). The next part names the area.
@ref-conv-routes lists every route that mvsMF registers, with the methods that
it accepts. The last column names the chapter that describes the route.

#tab(caption: [Routes of mvsMF])[
  #table(columns: (0.95in, 1fr, 1.3in),
    [Method], [Path], [Chapter],
    [GET], [#cmd("/zosmf/info")], [@ref-auth],
    [POST, DELETE], [#cmd("/zosmf/services/authenticate")], [@ref-auth],
    [GET], [#cmd("/zosmf/test")], [@ref-test],
    [GET], [#cmd("/zosmf/test/wildcard/{*filepath}")], [@ref-test],
    [GET], [#cmd("/zosmf/restfiles/ds")], [@ref-ds],
    [GET, PUT, POST, DELETE], [#cmd("/zosmf/restfiles/ds/{dataset-name}")], [@ref-ds],
    [GET], [#cmd("/zosmf/restfiles/ds/{dataset-name}/member")], [@ref-ds],
    [GET, PUT, DELETE], [#cmd("/zosmf/restfiles/ds/{dataset-name}({member-name})")], [@ref-ds],
    [GET, PUT, DELETE], [#cmd("/zosmf/restfiles/ds/-({volume-serial})/{dataset-name}")], [@ref-ds-volume],
    [GET], [#cmd("/zosmf/restfiles/ds/-({volume-serial})/{dataset-name}/member")], [@ref-ds-volume],
    [GET, PUT, DELETE], [#cmd("/zosmf/restfiles/ds/-({volume-serial})/{dataset-name}({member-name})")], [@ref-ds-volume],
    [GET], [#cmd("/zosmf/restfiles/fs")], [@ref-uss],
    [GET, PUT, POST, DELETE], [#cmd("/zosmf/restfiles/fs/{*filepath}")], [@ref-uss],
    [GET, PUT], [#cmd("/zosmf/restjobs/jobs")], [@ref-jobs],
    [GET, PUT, DELETE], [#cmd("/zosmf/restjobs/jobs/{job-name}/{jobid}")], [@ref-jobs],
    [GET], [#cmd("/zosmf/restjobs/jobs/{job-name}/{jobid}/files")], [@ref-jobs],
    [GET], [#cmd("/zosmf/restjobs/jobs/{job-name}/{jobid}/files/{ddid}/records")], [@ref-jobs],
    [PUT], [#cmd("/zosmf/restconsoles/consoles/{console-name}")], [@ref-cons],
    [GET], [#cmd("/zosmf/restconsoles/consoles/{console-name}/solmsgs/{cmd-response-key}")], [@ref-cons],
    [GET], [#cmd("/zosmf/restconsoles/consoles/{console-name}/detections/{detection-key}")], [@ref-cons],
    [GET], [#cmd("/zosmf/restconsoles/v1/log")], [@ref-cons],
  )
] <ref-conv-routes>

The table has 36 routes, counting each method. The two routes under
#cmd("/zosmf/test") exist only in a development build, whose version ends in
#cmd("-dev"), and not in a build with #cmd("-DMVSMF_NO_TEST_ENDPOINT")
(@ref-test-build). A release does not register them. The HTTPD route lines that
decide who may reach the routes are in @ref-httpd.

A part of the path in braces is a variable. #cmd("{name}") takes the text up to
the next #cmd("/"), #cmd("(") or #cmd(")"). #cmd("{*name}") takes the rest of
the path, slashes included. Trailing blanks are cut from the value of a
variable.

The seven routes with a volume serial are registered. A method that one of them
does not offer, such as a POST, gets the 405 of every other route
(@ref-conv-methods).

=== Path decoding <ref-conv-path>

#idx("percent escape")
HTTPD decodes the path of the request once, before it starts mvsMF. It turns
each percent escape into the byte that the escape names, translated from ASCII
to EBCDIC, and it turns a plus sign into a blank. The router does not decode
again: it copies the path into a buffer of 1024 bytes, so it keeps at most 1023
characters, and it matches the route, fills the path variables and hands the
name to the handler from that copy. A path variable can hold up to 1023
characters. The router does not look at the query string. Each handler reads
the parameters that it knows. HTTPD decodes the values of the query parameters
once too.

A client therefore sends the name that it means, percent-encoded once:

- A name with a literal percent sign is sent as #cmd("%25"). The file
  #cmd("a%41") is addressed as #cmd("/zosmf/restfiles/fs/tmp/a%2541"). The URL
  #cmd("/zosmf/restfiles/fs/tmp/a%41") names the file #cmd("aA").
- A name with a literal plus sign is sent as #cmd("%2B"), because a plus sign in
  the path is read as a blank.
- A name that a client encodes twice is not found under that name.

A name of a data set, a member, a job contains none of these
characters, so the rule matters for the paths of files in UFS.

#note[*Change from mvsMF 1.3.0.* Version 1.3.0 decoded the path a second time in
the router. A percent sign in a name was read as the start of an escape, and a
path that a client had encoded twice was decoded twice, so it gave the name that
the client meant. In 1.4.0 the path is decoded once. A client that encodes every
name twice has to send the name encoded once.]

=== Query parameters <ref-conv-query>

#idx("query parameter")
A handler ignores a query parameter that it does not know. Each area chapter
lists the parameters of its routes.

== Methods <ref-conv-methods>

#idx("method")
mvsMF knows four methods: GET, POST, PUT and DELETE. A route has one method
(@ref-conv-routes). Two rules follow from the router:

- A request for a path that a route serves, with a method that the route does
  not offer, such as a PUT to #cmd("/zosmf/restfiles/ds") or a DELETE to
  #cmd("/zosmf/info"), gets status 405 and the error report with #cmd("rc") 4,
  #cmd("category") 6 and #cmd("reason") 7. The message names the method of the
  request: #cmd("Http method DELETE is not supported by this URL"). There is no
  #cmd("Allow") header, as in z/OSMF. A path that no route serves gets 404 and
  the report of an unknown route (@ref-conv-fixed). The credential comes first:
  a request without one gets the 401 and not the 405.
- A request whose method mvsMF cannot parse, such as HEAD, gets status 405 and
  no body. The router answers it before it looks at the credential, so a client
  that sent no credential gets the 405 and not a 401. HTTPD answers the methods
  PATCH, OPTIONS and TRACE itself, before mvsMF runs: the status is 405, the
  body is the plain text #cmd("405 Method Not Allowed"), and the connection is
  closed.

== Request Headers <ref-conv-headers>

#idx("request header")
HTTPD reads the headers of the request and passes them to mvsMF. mvsMF
evaluates the headers in @ref-conv-reqhdr. A header that is not in the table
has no effect, and the server does not reject a request for it. In particular
#cmd("X-CSRF-ZOSMF-HEADER") is accepted and ignored: mvsMF does not require it
and does not check its value.

#tab(caption: [Request headers that mvsMF evaluates])[
  #table(columns: (1.65in, 1fr),
    [Header], [Meaning],
    [#cmd("Authorization")], [#cmd("Basic") with a user ID and password, or
      #cmd("Bearer") with a token. HTTPD evaluates it before mvsMF runs
      (@ref-auth-cred). mvsMF reads the header to decide whether to set the
      session cookie (@ref-conv-resphdr).],
    [#cmd("Content-Type")], [Read by the routes that take a body: the console
      command, the job submit and the writes of data sets and files. The chapter
      of the area says what it must be.],
    [#cmd("Content-Length"), #cmd("Transfer-Encoding")], [Describe the request
      body. mvsMF reads a body with a length and a body with
      #cmd("Transfer-Encoding: chunked") (@ref-conv-limits).],
    [#cmd("Host")], [Read by #cmd("/zosmf/info") for the fields
      #cmd("zosmf_hostname") and #cmd("zosmf_port") (@ref-auth-info).],
    [#cmd("X-Forwarded-Proto"), #cmd("X-Forwarded-Port")], [Read by
      #cmd("/zosmf/info") when the #cmd("Host") header has no usable port
      (@ref-auth-info).],
    [#cmd("X-IBM-Data-Type")], [Data sets and UFS files: text or binary, and
      the encoding (@ref-conv-codepage).],
    [#cmd("X-IBM-Max-Items")], [Data set and UFS lists: the maximum number of
      items returned.],
    [#cmd("X-IBM-Return-Etag")], [Data sets, members and UFS files: ask for the
      ETag in the answer.],
    [#cmd("If-Match"), #cmd("If-None-Match")], [Data sets, members and UFS
      files: the ETag comparison.],
    [#cmd("X-IBM-Option")], [UFS routes: an option of the request.],
    [#cmd("X-IBM-Intrdr-Recfm"), #cmd("X-IBM-Intrdr-Lrecl"),
     #cmd("X-IBM-Intrdr-Mode")], [Job submit: the attributes of the
      internal reader.],
    [#cmd("X-MVSMF-Client"), #cmd("Sec-Fetch-Mode")], [They mark a request that
      comes from the script of a web page. They suppress the
      #cmd("WWW-Authenticate") header of a 401 (@ref-conv-401).],
  )
] <ref-conv-reqhdr>

The area chapters give the meaning of the area headers in full. HTTPD reads
more headers than these, for example #cmd("Cookie"). The table lists the
headers that mvsMF itself reads.

=== Response headers <ref-conv-resphdr>

#idx("response header")
Every response that mvsMF builds carries these headers, except the bare 405
for an unknown method (@ref-conv-methods):

#deflist(width: 2.1in,
  [#cmd("Cache-Control")], [#cmd("no-store")],
  [#cmd("Pragma")], [#cmd("no-cache")],
  [#cmd("X-Content-Type-Options")], [#cmd("nosniff")],
  [#cmd("Content-Language")], [#cmd("en")],
)

mvsMF sends no CORS header. A response with a body carries
#cmd("Content-Type") and #cmd("Content-Length"). A response that the handler
sends without a body has #cmd("Content-Length: 0"). That is the case for the
201 of a file or directory create and the 204 of a file or directory delete.
Three kinds of reply are exceptions. The 201 of a data set create and the 204 of
a data set or member write, delete and rename declare
#cmd("Content-Type: application/json") and no length. The 204 of a USS file
write and the 204 of the logout carry neither header. The 304 carries neither
header.

#idx("cookie", "LtpaToken2")
When the request has an #cmd("Authorization") header and HTTPD holds a token for
the credential, the response carries a cookie:

#screen(raw("Set-Cookie: LtpaToken2=<token>; Path=/; HttpOnly; SameSite=Strict"))

The cookie has no #cmd("Secure") attribute. The token stands for the credential
that HTTPD keeps for the user, the password and the client address.
@ref-auth-cookie describes it. A request that carries no #cmd("Authorization")
header, for example one that sends the token in a cookie, gets no cookie. The
routes #cmd("POST") and #cmd("DELETE /zosmf/services/authenticate") are the
exception: they set only the cookie that @ref-auth-login and @ref-auth-logout
describe, or none.

== Status Codes <ref-conv-status>

#idx("status code")
z/OSMF names a closed list of status codes for its REST services: 200, 204,
206, 304, 400, 401, 404, 405, 412, 413, 429, 500 and 503. mvsMF keeps within
that list, with one exception, status 201 for the create of a data set, of a
file or of a directory.
@ref-conv-statustab shows where each code appears.

#tab(caption: [Status codes that mvsMF sends])[
  #table(columns: (0.55in, 1fr),
    [Code], [Where mvsMF sends it],
    [200], [Success with a body. An empty list is also 200, with an empty
      #cmd("items") array. A list that was cut short is 200 and sets
      #cmd("moreRows").],
    [201], [Create of a data set (#cmd("POST /zosmf/restfiles/ds/{dataset-name}"))
      and create of a file or directory (#cmd("POST /zosmf/restfiles/fs/{*filepath}")).
      It is outside the z/OSMF list.],
    [204], [Success without a body: a write, a delete, and the logout.],
    [304], [A read whose ETag matches #cmd("If-None-Match"). The answer carries
      the ETag, also without #cmd("X-IBM-Return-Etag").],
    [400], [A request that the handler rejects: a missing or bad parameter, a
      bad body, a name that does not fit. An object that already exists and a
      directory that is not empty are also 400.],
    [401], [No credential, or a credential that RACF refuses
      (@ref-conv-401).],
    [404], [The object does not exist, or the route does not exist
      (@ref-conv-methods).],
    [405], [A method that the route does not offer: the error report of
      @ref-conv-methods. A method that mvsMF cannot parse, such as HEAD, gets
      no body.],
    [412], [An #cmd("If-Match") that does not match the ETag.],
    [413], [A request body that is longer than the request accepts: more than
      65,536 bytes for a body in JSON, 16 MB or more for JCL and for the content
      of a UNIX file (@ref-conv-limits). HTTPD before 4.5.0 also sends a 413 of
      its own.],
    [429], [Console: another command holds the correlation lock.],
    [500], [An error in the server, an I/O error, an abend, a denial by the
      security product or by UFSD, a full volume or a full file system, or from
      mvsMF 1.6.0 a volume that is not mounted (@ref-ds-mounted).],
    [503], [Console: the server is quiescing. UFS routes: UFSD is not reachable
      or of a different level, or it refused the user of the request
      (@ref-uss-session). Data sets, from mvsMF 1.5.0: another request kept writing
      the data set, or HTTPD is stopping (@ref-ds-lock).],
  )
] <ref-conv-statustab>

mvsMF sends none of 206, 403, 409, 414 and 507:

- There is no 206. A list that exceeds the limit is cut, and the answer says
  so in #cmd("moreRows").
- There is no 403 from mvsMF. A user that the security product refuses gets a
  500 with category 4 (@ref-conv-fixed). HTTPD answers 403 itself for a route
  with a #cmd("RES=") check (@ref-conv-401).
- An object that already exists is 400, a full volume or file system is 500.

=== The 401 answer <ref-conv-401>

#idx("401")
#idx("WWW-Authenticate")
Two parties send a 401, and the two answers differ.

*HTTPD* sends the 401 for a route with #cmd("AUTH=TOKEN") (the route
#cmd("/zosmf/*") of the shipped configuration) when the request has no valid
credential. The answer has status 401, #cmd("Cache-Control: no-store"),
#cmd("Content-Type: text/plain") and the body #cmd("401 Unauthorized"). It has
no #cmd("WWW-Authenticate") header.

*mvsMF* sends the 401 for the routes with #cmd("AUTH=NONE") of the shipped
configuration (#cmd("/zosmf/info") and #cmd("/zosmf/services/authenticate")),
and for any route that reaches it without a credential. The answer has:

- status 401,
- #cmd("WWW-Authenticate: Basic realm=\"name\""), where the name is the
  #cmd("REALM") of the HTTPD parameters or, if there is none, the SMF system
  ID,
- no body and #cmd("Content-Length: 0"), except for a failed login, which has
  a JSON body (@ref-auth-login).

mvsMF leaves the #cmd("WWW-Authenticate") header out when the request comes
from the script of a web page: when it has the header #cmd("X-MVSMF-Client"),
or a #cmd("Sec-Fetch-Mode") header whose value is not #cmd("navigate"). The
header #cmd("X-CSRF-ZOSMF-HEADER") has no such effect.

When a #cmd("RES=") check of the route fails for an authenticated user, HTTPD
answers 403 with the body #cmd("403 Forbidden") as #cmd("text/plain"). mvsMF is
not involved. @ref-httpd describes the route lines.

== Error Reports <ref-conv-errors>

#idx("error report")
A failed request gets a JSON body. The shape depends on the area.

=== The report of data sets, files and jobs <ref-conv-report>

#idx("error report", "restfiles")
The data set routes, the UFS routes, the job routes and the router use one
shape:

#screen(raw("{\"rc\":4,\"category\":6,\"reason\":7,\"message\":\"Not Found\"}"))

#deflist(width: 1.35in,
  [#cmd("rc")], [A number. 4 is a warning, 8 an error, 16 a severe error.
    Two other values appear: 121 for an encoding error and 900 for a failed
    allocation.],
  [#cmd("category")], [A number that names the kind of error. The numbers are
    not a shared vocabulary (@ref-conv-categories).],
  [#cmd("reason")], [A number that names the error within its area.],
  [#cmd("message")], [A sentence. It is not always present.],
  [#cmd("details")], [An array of sentences. It is not always present.],
)

The fields come in this order. The report goes out with the HTTP status of
the error and with #cmd("Content-Type: application/json").

The writer of the report does not escape the text of #cmd("message"). A message
with a double quote in it, or one of more than about 250 characters, can give
a JSON document that does not parse. The messages of mvsMF itself avoid both.

=== Reports with a fixed content <ref-conv-fixed>

Some conditions have the same report in every area:

#tab(caption: [Reports that every area shares])[
  #table(columns: (1.45in, 0.5in, 0.4in, 0.35in, 0.6in, 1fr),
    [Condition], [Status], [Cat.], [rc], [Reason], [Message and details],
    [Unknown route], [404], [6], [4], [7],
      [#cmd("Not Found")],
    [A route that does not offer the method], [405], [6], [4], [7],
      [#cmd("Http method DELETE is not supported by this URL"), with the method
      of the request],
    [Authorization refused: a protected data set, or the abend S913], [500], [4], [8],
      [0], [#cmd("LMOPEN error"). #cmd("details") has one sentence:
      #cmd("Authorization failed - You may not use this protected data set."),
      and for the abend the same sentence followed by #cmd("Open 913 abend.")],
    [Authorization refused: the console services, or the diagnostic endpoint], [500], [4], [8],
      [0], [#cmd("LMOPEN error"). #cmd("details") has one sentence:
      #cmd("Authorization failed - You may not use this service.") (@ref-cons-auth)],
    [Encoding not supported], [500], [16], [121], [-1037303780],
      [#cmd("iconv_open() failed."), and a sentence in #cmd("details") that
      names the encoding from #cmd("X-IBM-Data-Type")],
    [Request body longer than the request accepts], [413], [6], [8], [0],
      [#cmd("The request body is too large")],
    [No storage for the request body], [500], [7], [16], [0],
      [#cmd("Storage for the request body could not be obtained")],
    [Abend in a handler], [500], [6], [8], [99],
      [#cmd("Internal server error (abend S0C4)"), see below],
  )
] <ref-conv-fixedtab>

The text for an abend names the code. A user abend appears as
#cmd("Internal server error (abend U0100)"), a system abend as
#cmd("Internal server error (abend S0C4)"). Three space abends carry an added
text: B37 gives #cmd("(abend SB37: out of space on the volume)"), D37 gives
#cmd("(abend SD37: primary extent full, no secondary allocation)") and E37 gives
#cmd("(abend SE37: extent limit reached)"). The abend is also written to the
operator console (@apx-messages). If the abend happens after mvsMF has begun
the response, no error report can follow. mvsMF then closes the connection in
the middle of the body, without the last chunk, and the client sees a failed
transfer (curl exits with 18). Before 1.4.1 the body ended with a clean last
chunk and the client saw a complete-looking #cmd("200"). The console gets
#cmd("MVSMF902W") after the #cmd("MVSMF901E").

=== Category numbers <ref-conv-categories>

#idx("category")
The number in #cmd("category") does not mean the same in every area. The
names come from z/OSMF, and the areas of mvsMF fill them with their own
numbers. Read #cmd("category") together with the route that sent the report.

#tab(caption: [Category numbers as mvsMF emits them])[
  #table(columns: (0.55in, 1fr),
    [No.], [Use],
    [1], [UFS: a bad value of #cmd("X-IBM-Data-Type") (rc 4, reason 12), and the
      503 when UFSD is not reachable or of a different level.],
    [2], [UFS: a bad request, such as a parameter that does not fit, a name that
      is too long, a path that is not a directory or is a directory.],
    [4], [Authorization, in the data set routes. In the UFS routes: a refused
      access, a failed ETag check, an object that exists, a directory that is not empty, a
      read-only file system.],
    [6], [Service errors. Router (unknown route), the request body, abends,
      most errors of the data set routes and the job routes, the UFS "not found",
      the diagnostic endpoint.],
    [7], [Data set routes and the request body: unexpected error. Job routes:
      VSAM error.],
    [8], [Data set routes: failed dynamic allocation (rc 900, reason 7,
      message #cmd("Dynamic allocation Error")). Job routes: unexpected error.
      UFS: no space, no inodes.],
    [10], [UFS: I/O error, and any error without a category of its own.],
    [16], [An encoding that is not supported.],
  )
] <ref-conv-cattab>

The UFS routes use rc 8 and reason 1 for all errors that come from UFSD. The
message is one of #cmd("File or directory not found"),
#cmd("File or directory already exists") and the like; @ref-uss lists them.

The data set routes use these reasons, mostly with category 6:

#tab(caption: [Reasons of the data set routes])[
  #table(columns: (0.55in, 1fr),
    [Reason], [Meaning],
    [1], [The request is not valid, for example a sequential request for a partitioned data set, a name that breaks the rules, or a malformed volume serial.],
    [2], [No storage for a read or a write.],
    [3], [Invalid or missing allocation parameters. Also an I/O error and other failures of a read or a write.],
    [4], [The data set is not found.],
    [5], [The member is not found.],
    [6], [Unsupported or malformed rename request.],
    [7], [The rename target exists.],
    [8], [The rename failed.],
    [9], [The member pattern is too long.],
    [10], [The ETag does not match.],
    [11], [The delete failed.],
    [12], [Record mode is not supported for a read of variable records.],
    [13], [The data set is not on the volume named in the path.],
    [14], [Another write request uses the data set.],
    [15], [The data set could not be locked for writing.],
    [16], [Record mode is not supported for writing.],
    [17], [A direct access data set cannot be written.],
    [18], [A volume of the data set is not mounted.],
  )
] <ref-conv-dsreasons>

The reason 7 of the failed allocation (category 8,
rc 900) is another case than the reason 7 of the rename target.

The job routes use these reasons, mostly with category 6:

#tab(caption: [Reasons of the job routes])[
  #table(columns: (0.55in, 1fr),
    [Reason], [Meaning],
    [1], [Server error.],
    [2], [Job not found.],
    [3], [Invalid query.],
    [4], [Invalid request.],
    [5], [The job is a running started task or a logged-on TSO user and cannot be
      purged.],
    [6], [The JES VSAM handle could not be opened.],
    [7], [The field #cmd("file") is missing from the submit request.],
    [8], [The data set for the submit cannot be opened.],
    [9], [JES2 is busy.],
    [10], [The spool data is gone.],
    [11], [The spool could not be read.],
    [12], [The JOB card cannot be continued onto the card mvsMF adds.],
    [13], [The job is a running started task or a logged-on TSO user and cannot be
      cancelled.],
    [14], [The job is on the output queue and cannot be cancelled.],
    [15], [The job request #cmd("hold") or #cmd("release") is not
      implemented.],
    [16], [The JCL of a submit holds a byte X'00'.],
    [17], [A volume of the data set to submit from is not mounted.],
  )
] <ref-conv-jobreasons>

An unknown job gets category 6, rc 4, reason 2 and the message
#cmd("Job 'NAME(ID)' not found"). The name and the ID in the message are cut
at 64 characters, and a double quote, a backslash and any byte below 0x40 in
them become a question mark.

=== The report of the console <ref-conv-consoleerr>

#idx("error report", "console")
The console routes use another shape, with hyphens in the names:

#screen(raw("{\"return-code\":8,\"reason-code\":16,\"reason\":\"...\"}"))

@ref-cons gives the values for each case. If the server cannot build the JSON
document, the answer has the status and no body.

=== The report of the login <ref-conv-loginerr>

The login of @ref-auth uses a third shape:

#screen(raw("{\"returnCode\":8,\"reasonCode\":1,\"message\":\"...\"}"))

== Character Sets <ref-conv-codepage>

#idx("codepage")
#idx("CP037")
#idx("IBM-1047")
mvsMF does not use one codepage for everything. The wire carries ASCII. The
payload of a request or a response is translated between ASCII and the
codepage of its area:

#tab(caption: [Codepage by area])[
  #table(columns: (1.5in, 1fr),
    [Area], [Codepage of the payload],
    [Data sets and members], [CP037. IBM-1047 when the request has
      #cmd("X-IBM-Data-Type: text;fileEncoding=IBM-1047").],
    [UFS files], [IBM-1047. CP037 when the request has
      #cmd("X-IBM-Data-Type: text;fileEncoding=IBM-037").],
    [Job JCL, spool and records], [CP037.],
    [JSON and headers], [Translated by HTTPD. Its default table is CP037.],
  )
] <ref-conv-cptab>

The two codes differ in a few characters, among them the square brackets, the
circumflex, the exclamation mark and the not sign. A payload translated with
the wrong table is still delivered with status 200, and these characters are
wrong. That is why each area has a fixed table.

Binary data (#cmd("X-IBM-Data-Type: binary")) is not translated.

A #cmd("fileEncoding") other than the two in the table gets the encoding report
of @ref-conv-fixedtab. mvsMF translates bytes with a table. It does not decode
UTF-8, so a character that is not in the table is not converted to its code
point (mvsmf\#234).

The tables are part of HTTPD. To change a codepage, change HTTPD; mvsMF has no
setting for it.

== JSON <ref-conv-json>

#idx("JSON")
Every JSON body that mvsMF sends has these properties:

- It goes out with #cmd("Content-Type: application/json") and with
  #cmd("Content-Length"). The diagnostic endpoint is the exception
  (@ref-test-resp).
- The numbers are integers.
- The fields come in a fixed order, as the tables of the area chapters list
  them.
- A request body in JSON is read by the handler that expects it. A body that
  does not parse is a 400 from that handler.

mvsMF builds the text of a JSON body in the character set of the program,
EBCDIC, and HTTPD translates the finished response to ASCII. The escapes
therefore name the character that the client receives, not the byte that the
program holds. For each byte of a string value or of an array element the
builder looks up the character that HTTPD's translation makes of it, with the
default table of the server (CP037, unless HTTPD is configured otherwise), and
decides on that character:

#tab(caption: [Escapes in a JSON string])[
  #table(columns: (1.9in, 1fr),
    [Character the client receives], [Written as],
    [Double quote, backslash], [#cmd("\\\""), #cmd("\\\\")],
    [Backspace, form feed, line feed, carriage return, tab], [#cmd("\\b"),
      #cmd("\\f"), #cmd("\\n"), #cmd("\\r"), #cmd("\\t")],
    [Any other character below U+0020, and U+007F to U+009F],
      [#cmd("\\u00XX"), XX being the code point of the character in two
      hexadecimal digits (A to F in upper case)],
    [Every other character], [The byte as it is. HTTPD translates it with the
      rest of the response.],
  )
] <ref-conv-esctab>

The string function, the escaped string function and the array element function
all follow @ref-conv-esctab, and none of them cuts a long text.

#note[This is the behaviour from mvsMF 1.4.0 on. In 1.3.0 and earlier the escaped
string function and the array element function wrote only the double quote, the
backslash, the carriage return, the line feed and the tab with an escape. Every
other byte went out as it was, and the plain string function escaped nothing and
cut a text of 254 characters or more.]

== Limits <ref-conv-limits>

#idx("limits")
@ref-conv-limtab lists the limits that apply to every route. The limits of one
area are in its chapter.

#tab(caption: [Limits that apply to every route])[
  #table(columns: (1.9in, 1fr),
    [Item], [Limit],
    [Length of the path], [1023 characters. A longer path is cut off.],
    [Value of a path variable], [1023 characters.],
    [Routes], [100 can be registered. mvsMF registers 29.],
    [Middleware], [10 can be registered. mvsMF registers three (route matching, path variables and authentication).],
    [Files that one request has open at the same time], [4\. A fifth is not
      tracked, so the recovery after an abend does not close it (message
      MVSMF903W).],
    [Request body in JSON], [65,536 bytes. This applies to the create of a data
      set, the rename of a data set or member, the cancel request for a job, the
      submit of a job from a data set, the create of a file or directory, the
      utility request (chtag) and the console command. A longer body gets 413.],
    [Request body with JCL or file content], [Less than 16 MB (16,777,216
      bytes): JCL that is submitted inline, and the content of a UNIX file. A
      body of that length or more gets 413. LIBC/370 hands out no block above
      6 MB, so a body from 6,291,456 bytes up to that limit is answered with 500.
      A body below 6 MB is held in storage in one block; if the storage is not
      there, the answer is also 500.],
    [Content of a data set or member], [mvsMF writes it record by record. It
      sets no upper limit on the size of the upload or on its total duration.],
    [Wait for the request body], [10 seconds without a byte. From mvsMF 1.6.0
      also a limit on the rate and on the total waiting time
      (@ref-conv-bodywait). The operator gets MVSMF007W.],
    [Wait for another writer of a data set], [10 seconds, then the answer is
      503 (@ref-ds-lock). From mvsMF 1.5.0.],
    [Wait for the client to receive], [A response that makes no progress is
      abandoned after 100 tries of 100 ms, that is after 10 seconds. The
      operator gets MVSMF008W.],
    [Stack of the module], [64 KB.],
    [Size of a UFS file], [Limited by UFSD, not by mvsMF: the room on the disk,
      and less than 4 GB (@ref-uss-limits). A write through mvsMF meets the limit
      of the request body first.],
  )
] <ref-conv-limtab>

#idx("413")#idx("request body", "limits")
A limit counts the #cmd("Content-Length"), or, for a chunked request, the data of
all chunks together. For a job submit, a PUT on a UNIX file and a PUT on a data
set or member, the #cmd("Content-Type") decides: one that contains
#cmd("application/json") makes the body a body in JSON. The limit of 65,536
bytes comes with mvsMF 1.5.0.

Before it answers 413, mvsMF reads a body of up to 1 MB (1,048,576 bytes) to its
end. A longer body it may not read to the end. The client can then see the
connection reset instead of the 413. The same holds for the body of a data set
or member write that mvsMF refuses with 400 (@ref-ds-refused).

#note[*HTTPD before 4.5.0* answers a POST with a #cmd("Content-Length") of 4000
bytes or more itself, before mvsMF gets the request: status 413,
#cmd("Content-Type: text/plain"), the text #cmd("413 Payload Too Large"), and no
JSON error report. This concerns the create of a data set and the create of a
file or directory. A PUT and a chunked POST are not affected. With HTTPD 4.5.0
or later such a body reaches mvsMF, and the limits of @ref-conv-limtab apply.]

@ref-ds, @ref-uss, @ref-jobs and @ref-cons give the limits of names, lists and
commands.

=== Waiting for the Request Body <ref-conv-bodywait>

#idx("request body", "waiting time")#idx("upload", "slow")#idx("timeout", "request body")#idx("MVSMF007W")
mvsMF reads a request body while the client sends it. From mvsMF 1.6.0, it takes
what has arrived, up to 256 bytes in one read. Up to 1.5.0, it read every body
except that of a binary data set write byte by byte. A text write of a data set
or member also pauses 10 ms after every 4 KB received, so that other requests
get the processor. This pause counts against no limit. When nothing has arrived,
mvsMF waits 50 ms and asks again. Up to mvsMF 1.5.0, one limit applies: 10 seconds
without a byte. From mvsMF 1.6.0, three limits apply to every body that mvsMF
reads, and the first one that is reached ends the request:

#tab(caption: [Limits of the waiting time, from mvsMF 1.6.0])[
  #table(columns: (0.8in, 1fr, 1.6in),
    [Limit], [The request is given up when], [Number in MVSMF007W],
    [Silence], [no byte arrives for 10 seconds.],
      [201, the waits in a row],
    [Rate], [the client has used up 30 seconds of waiting. Every 4100 bytes
      received give one second back, up to the full 30 seconds.],
      [all waits of the request\; 601 for a client that sends next to nothing],
    [Total], [the waiting of one request adds up to 30 minutes.], [36001],
  )
] <ref-conv-waittab>

The rate limit cuts off a client that stays below about 4 KB/s: one that sends a
byte every few seconds after about 30 seconds, one that sends 2000 bytes a
second after about a minute. Waiting cannot be saved up. A client that sends
much data at once and then only a little is cut off like one that is slow from
the start.

The limits count the waiting for the client. They do not count the time that
the server needs for the data, and the size of the body does not matter. On a
busy system a cut-off can come later by the clock.

#idx("upload", "size and duration")
*Data set and member uploads have no upper limit on their size or their total
duration.* The 30 minutes bound the waiting for the client only. An upload that
keeps the server busy can run longer. For a large upload over a slow line the
total limit still matters: at 50 KB/s, about 92 MB fit into 30 minutes even if
the server does nothing but wait.

When a limit is reached, mvsMF writes MVSMF007W once for the request, answers,
and closes the connection. The answer is the one for a body that cannot be
read:

#tab(caption: [Answers to a request that is given up])[
  #table(columns: (1.7in, 1fr),
    [Request], [Answer],
    [Write a data set or member], [#cmd("500"), category 6, rc 8, reason 3.
      With a #cmd("Content-Length") the message is #cmd("Error reading data").
      For a chunked body it says where the request stood, for example
      #cmd("Error reading chunk size") or #cmd("Error reading chunk data").],
    [Write a UNIX file], [#cmd("400"), #cmd("Failed to read request body").],
    [Submit a job], [#cmd("400"), #cmd("Failed to read request content").],
    [Console command], [#cmd("400"), #cmd("The body of the request is not in
      JSON format.")],
    [Create, rename, cancel, chtag], [#cmd("400").],
  )
] <ref-conv-waitans>

A body that is refused before it is read, for example with 413, keeps that
answer. Nothing is created from a body that did not arrive: no data set, no
UNIX file and no job. A UNIX file that exists is not touched, because mvsMF
reads the whole body before it opens the file. @ref-ds-write-cut tells what a
data set or member holds afterwards.

The request line and the headers are read by HTTPD, under its
#cmd("CLIENT_TIMEOUT").

=== A Create Body That Arrives in Pieces <ref-conv-shortbody>

#idx("request body", "in pieces")#idx("short body")#idx("Content-Length")
This concerns two requests: the create of a data set and the create of a file
or directory. For a POST with a #cmd("Content-Type") header and a
#cmd("Content-Length") of 1 to 3999 bytes, HTTPD reads the body itself, with one
read, and hands mvsMF what has arrived by then. A body that a client or the
network sends in pieces can be incomplete at that moment.

From mvsMF 1.6.0, mvsMF compares the length of what it gets with the
#cmd("Content-Length"). A shorter body is refused with 400 and the message
#cmd("The request body is shorter than the Content-Length"), and nothing is
created. An earlier mvsMF takes the part that has arrived for the whole body,
and can answer 201.

mvsMF does not complete the request from the later pieces. Before it answers, it
reads the rest of the body and discards it. When the rest does not come, mvsMF
gives up at one of the limits in @ref-conv-bodywait, after 10 seconds if nothing
more arrives. It writes #cmd("MVSMF007W") and answers 400 as well. Send the
request again.

A body that contains a byte of the value zero gets the same answer and the same
message on the console, after about 10 seconds: the text that HTTPD hands over
ends at that byte.

A request without a #cmd("Content-Type"), a chunked request and a request with a
#cmd("Content-Length") of 4000 bytes or more are not affected. mvsMF reads such
a body itself.

#note[*A defect* (httpd\#634): when no byte of the body has arrived at the
moment of that read, HTTPD 4.7.0 closes the connection without an answer. mvsMF
is not called, and nothing is created. Send the request again.]
