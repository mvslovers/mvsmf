# mvsMF REST API Endpoints

z/OSMF-compatible REST API for MVS 3.8j. All endpoints require Basic Auth unless noted otherwise.

> **Copy-paste examples** (curl & Zowe CLI) for every endpoint:
> [examples.md](../examples.md).

## Sessions — a Basic request gets a cookie back

Any request authenticated with `Authorization: Basic` is answered with

```
Set-Cookie: LtpaToken2=<token>; Path=/; HttpOnly; SameSite=Strict
```

so a client that keeps cookies is in a session from its first call and need not
resend credentials. This mirrors the reference z/OSMF, which does the same on
any Basic-authenticated request rather than only at `/zosmf/services/authenticate`.

A caller arriving **with** the cookie sends no `Authorization` header and gets
no new `Set-Cookie` — the session is not refreshed per request. Command-line
clients that ignore cookies are unaffected: they keep sending Basic and it keeps
working.

`POST /zosmf/services/authenticate` remains the explicit way in, and the only
way to get the cookie without also making an API call.

## Unknown path, wrong method

A path no endpoint serves answers `404`. A path an endpoint serves, requested
with a method that endpoint does not offer (for example `DELETE /zosmf/info`),
answers `405` with the usual error report
(`"message":"Http method DELETE is not supported by this URL"`). Like the
reference z/OSMF, the response carries no `Allow` header. Authentication comes
first: a request without credentials is a `401`. The one path mvsMF's
authentication check lets through to its handler is
`/zosmf/services/authenticate` (it is how a client logs in), so the method check
applies there like anywhere else.

Methods other than `GET`, `POST`, `PUT` and `DELETE` are not decided by the
endpoint. HTTPD answers `PATCH`, `OPTIONS` and any other method it does not know
itself with a `405` and the plain text `405 Method Not Allowed`. A `HEAD` request
reaches mvsMF, which answers `405` with no body.

## `X-MVSMF-Client` — for browser clients only

A `401` carries `WWW-Authenticate: Basic realm="<SMF ID>"`, as the reference
z/OSMF does. **Send `X-MVSMF-Client: <name>` on every request if your client is
a browser page**, and the challenge is left off your 401s.

This exists because of one browser behaviour, measured rather than assumed
(`tests/probe-401-dialog.py`, issue #324): a `fetch` or `XMLHttpRequest` that
receives a 401 carrying the challenge makes the browser open its **native**
credential dialog and **withhold the response** until a human dismisses it —
6080 ms in the run that settled it. Your own 401 handling never runs, and the
Basic credentials the browser then caches replay on every same-origin request
and outlive a token logout.

- **Command-line and SDK clients want no part of this.** curl, Zowe, the SDKs
  and anything else that sends credentials preemptively should simply not send
  the header; they then get exactly what the reference sends.
- `Sec-Fetch-Mode`, which browsers set themselves, is honoured the same way, so
  a browser client is covered even without the header. `Sec-Fetch-Mode:
  navigate` is deliberately excluded — a typed URL should get the browser's
  prompt.
- `X-CSRF-ZOSMF-HEADER` is **not** a suppression signal, even though browser
  clients commonly send it: Zowe sends it too. Send `X-MVSMF-Client` as well.
- Note that HTTPD's own 401s (for anything outside `/zosmf/`) follow a
  different rule — they key on `X-CSRF-ZOSMF-HEADER`.

## System Information

| Method | Path | Description |
|--------|------|-------------|
| GET | [`/zosmf/info`](info.md) | System information |

## Authentication (`/zosmf/services`)

| Method | Path | Description |
|--------|------|-------------|
| POST | [`/zosmf/services/authenticate`](auth/authenticate.md) | Log in; returns `LtpaToken2` cookie |
| DELETE | [`/zosmf/services/authenticate`](auth/authenticate.md) | Log out; invalidates the token |

## Jobs (`/zosmf/restjobs/jobs`)

Which jobs a caller sees, reads, cancels and purges is decided per job by RACF, see
[Job spool authorization](../jesspool.md).

| Method | Path | Description |
|--------|------|-------------|
| GET | [`/zosmf/restjobs/jobs`](jobs/list.md) | List jobs |
| PUT | [`/zosmf/restjobs/jobs`](jobs/submit.md) | Submit job (inline JCL or dataset reference) |
| GET | [`/zosmf/restjobs/jobs/{name}/{id}`](jobs/status.md) | Job status |
| PUT | [`/zosmf/restjobs/jobs/{name}/{id}`](jobs/cancel.md) | Cancel job (`{"request":"cancel"}`); the output stays on the spool |
| DELETE | [`/zosmf/restjobs/jobs/{name}/{id}`](jobs/purge.md) | Purge job |
| GET | [`/zosmf/restjobs/jobs/{name}/{id}/files`](jobs/files.md) | List spool files |
| GET | [`/zosmf/restjobs/jobs/{name}/{id}/files/{ddid}/records`](jobs/records.md) | Read spool file content |

## Datasets (`/zosmf/restfiles/ds`)

| Method | Path | Description |
|--------|------|-------------|
| GET | [`/zosmf/restfiles/ds`](datasets/list.md) | List datasets |
| GET | [`/zosmf/restfiles/ds/{name}`](datasets/get.md) | Read sequential dataset |
| PUT | [`/zosmf/restfiles/ds/{name}`](datasets/put.md) | Write sequential dataset |

Each of these, and each of the PDS member routes below, also exists with a
volume serial: `/zosmf/restfiles/ds/-({volser})/{name}`. The request is served
only when the data set is cataloged on that volume, and is answered 404
otherwise; see [volume-serial.md](datasets/volume-serial.md).

## PDS Members (`/zosmf/restfiles/ds`)

| Method | Path | Description |
|--------|------|-------------|
| GET | [`/zosmf/restfiles/ds/{name}/member`](datasets/members-list.md) | List PDS members |
| GET | [`/zosmf/restfiles/ds/{name}({member})`](datasets/members-get.md) | Read PDS member |
| PUT | [`/zosmf/restfiles/ds/{name}({member})`](datasets/members-put.md) | Write PDS member |

## Data set names are folded to upper case

Every data set, member and `dslevel` name on the `/zosmf/restfiles/ds` endpoints
is upper-cased before it is used, so `ibmuser.cntl`, `IBMUSER.CNTL` and
`IBMUSER.cntl` all address the same data set. Trailing blanks are trimmed.

This matches z/OSMF, which folds both the path variable and the `dslevel` query
value. It applies to the names in a `rename` control body as well.

A name longer than its limit is **refused with 400**, not truncated — 44
characters for a data set or `dslevel`, 8 for a member.

**USS paths are not folded.** `/zosmf/restfiles/fs` addresses a case-sensitive
file system, where `/tmp/Foo` and `/tmp/foo` are different files.

## Names in the URL are percent-encoded once

A client sends a name in the URL path percent-encoded **once**. The server
decodes the path one time and uses the result as the name, so what the client
meant is what is stored, read or deleted.

- A name that contains a literal `%` is sent as `%25`. A file named `a%41` is
  addressed as `/zosmf/restfiles/fs/tmp/a%2541`. A name sent as `a%41` is the
  name `aA`.
- A name that contains a literal `+` is sent as `%2B`. The server reads `+` in
  the path as a blank, as it does in a query parameter.
- A client that encodes every name twice, because an earlier mvsMF decoded the
  path a second time, must send the name once-encoded. This changed in 1.4.0;
  before it, a literal `%` followed by two hexadecimal digits was read as an
  escape, so `a%2541` named the file `aA` instead of `a%41`.
- Query parameters (`path=`, `pattern=`, `dslevel=`, ...) follow the same rule:
  they are decoded once, and a literal `%` is sent as `%25`.

Data set and member names cannot contain these characters. The rule matters for
USS paths.

## USS Files (`/zosmf/restfiles/fs`)

| Method | Path | Description |
|--------|------|-------------|
| GET | [`/zosmf/restfiles/fs?path=...`](uss/list.md) | List directory |
| GET | [`/zosmf/restfiles/fs/{filepath}`](uss/get.md) | Read file |
| PUT | [`/zosmf/restfiles/fs/{filepath}`](uss/put.md) | Write file (or invoke utilities) |
| POST | [`/zosmf/restfiles/fs/{filepath}`](uss/create.md) | Create file or directory |
| DELETE | [`/zosmf/restfiles/fs/{filepath}`](uss/delete.md) | Delete file or directory |

### Identity and permissions

A USS request acts as the user it was authenticated as. UFSD maps that user ID
to a uid and gid through `/etc/passwd` and `/etc/group` of its root file
system; a user without a line there is `nobody`. What the permission bits of
files and directories, and the `OWNER()` of a mount, allow is decided by UFSD.

A request UFSD refuses answers **500** with `category` 4 and the message
`Permission denied` (or `Operation not permitted`, for what only the owner or
uid 0 may do):

```json
{"rc":8,"category":4,"reason":1,"message":"Permission denied"}
```

500 is what a data set the caller may not open answers too; z/OSMF has no 403.

If the session cannot be set to the user of the request, nothing in the file
system is touched. HTTPD sets that user first, so a refusal by UFSD normally
ends there: the answer is 503 `UFSD not reachable or a different level`, and
HTTPD writes `HTTPD046E` to the console, once per start. Only if that call
succeeds and the one of mvsMF then fails is the answer 500 `The UFS user of the
request could not be set` (`category` 10, operator message `MVSMF302E`).

## Console Services (`/zosmf/restconsoles`)

| Method | Path | Description |
|--------|------|-------------|
| PUT | [`/zosmf/restconsoles/consoles/{name}`](console/issue-command.md) | Issue operator command (SVC 34 → MTT) |
| GET | [`/zosmf/restconsoles/consoles/{name}/solmsgs/{key}`](console/collect.md) | Collect command response (deltas) |
| GET | [`/zosmf/restconsoles/consoles/{name}/detections/{key}`](console/detections.md) | Detect keyword in unsolicited messages |
| GET | [`/zosmf/restconsoles/v1/log`](console/hardcopy-log.md) | Get messages from the hardcopy log |

## Request body size

| Request body | Longest accepted |
|--------------|------------------|
| A JSON control body: create a data set, rename a data set or member, cancel a job, submit a job from a data set or file, create a USS file or directory, USS utilities, console command | 65536 bytes |
| JCL submitted inline, USS file contents | under 16 MB, if the server has the storage for it |

A longer body is answered **413**. The limit applies to the `Content-Length`
and, for `Transfer-Encoding: chunked`, to the data of all chunks together. It
belongs to the endpoint: job submit takes a `Content-Type: application/json`
body as a control body and anything else it accepts as JCL, and a USS `PUT`
takes `application/json` as a utility request and anything else as file
contents. Data set and member contents are written record by record and have
no limit here.

A refused body of up to 1 MB (1048576 bytes) is read to its end before the
answer goes out. A longer one may not be, and the client can then see the
connection reset instead of the 413. The same holds for the body of a data set
or member write that is
[refused with 400](datasets/put.md#refused-writes).

An HTTPD before 4.5.0 answers a `POST` with a `Content-Length` above 3999
bytes (create a data set, create a USS file or directory) with a 413 of its
own.

## Slow uploads

The server reads a request body while the client sends it, and waits whenever
nothing has arrived. How long one request may keep the server waiting is
limited. Only the waiting counts — not the time the server needs for the data,
and not the size of the body.

**Data set and member uploads have no upper limit on their size or their total
duration.** The limits below bound the waiting for the client only.

| Limit | The request is given up when |
|-------|------------------------------|
| Silence | no byte arrives for **10 seconds** |
| Rate | the client has used up **30 seconds** of waiting. Every 4100 bytes received give one second back, up to the full 30 seconds. So a client that stays below about **4 KB/s** is cut off: one that sends a byte every few seconds after about 30 seconds, one at 2000 bytes per second after about a minute |
| Total | the waiting of one request adds up to **30 minutes** |

Waiting cannot be saved up: a client that sends 10 MB at once and then only
dribbles is cut off 30 seconds later, like one that dribbles from the start.

For a large upload over a slow line this means:

- A client that keeps sending faster than about 4 KB/s is not cut off by the
  rate limit, however long the upload takes, and a pause of a few seconds is
  made up by the data that follows it.
- The 30 minutes count waiting only; an upload that keeps the server busy can
  take longer. At 50 KB/s, up to about 92 MB fit into them even if the server
  does nothing but wait; a larger upload at that speed can be cut off.

What the client gets:

- The status is the one the endpoint answers when the client stops in the
  middle of a body: **400** for a USS file, a job submit, a console command and
  a create request, **500** for the contents of a data set or member. A body
  that was refused before it was read (for example **413**) keeps that answer.
- The server closes the connection after the answer.
- The console shows `MVSMF007W`, once per request (see
  [messages](../messages.md)).
- Nothing is created from a body that did not arrive: no data set, USS file or
  job. For what a data set or member keeps, see
  [Write Dataset](datasets/put.md#what-is-left-after-an-upload-that-did-not-finish)
  and [Write Member](datasets/members-put.md#limitations).

These limits cover the body. The request line and the headers are read by
HTTPD, under its own `CLIENT_TIMEOUT`.

Uploads that run at the same time share the server. On a system with one CPU:

- Uploads into data sets and members are finished one after another, also when
  four start at once. With four text uploads of 1 MB each, one was left unread
  for up to 6 seconds.
- A binary upload into a data set can stand much longer next to others: up to
  14 seconds with four of 1 MB each (RECFM=FB) and up to 22 seconds with four
  of 4 MB each (RECFM=U). Larger files were not measured. Upload one file at a
  time, or set a generous time limit in the client.
- With several clients uploading again and again without a pause, they are not
  served evenly: one upload can take about a minute while others finish in
  seconds.

## Slow clients

This applies to every download: a USS file, a data set, a PDS member and the
records of a job spool file. These responses carry no `Content-Length`. An
HTTP/1.1 client receives them as `Transfer-Encoding: chunked`; an HTTP/1.0
client receives the body bare, and the end of the connection ends it.

The server sends as long as the client takes data. When the client stops
reading and its TCP receive window is closed, the server waits for the window
to open. If it stays closed for about **10 seconds** in a row (100 tries of
100 ms) and not one byte is accepted in that time, the server gives up and
closes the connection. Any progress starts the count again, so this is neither
a limit on the total time nor on the size of a download.

What the client sees:

- The status line was already sent, so the status is **200**, and there is no
  error body. The connection ends in the middle of the body, and the closing
  zero-length chunk (`0`, CRLF, CRLF) never arrives. A client that checks for it
  reports an incomplete body — curl ends with **exit code 18**.
- An HTTP/1.0 client, which has no closing chunk to look for, cannot tell the
  cut-off from a complete file.
- There is **no message on the operator console** when a chunked download is
  cut off. An HTTP/1.0 download is cut off by the same rule and does leave
  `MVSMF008W` (see [messages](../messages.md)); so does a response that carries
  a `Content-Length`, such as every JSON reply, which then ends short of the
  announced length.

When it happens:

- A client that does not read at all for more than about 10 seconds. In a
  test, pauses of up to 9.5 seconds were survived and pauses of 11 seconds and
  more were not.
- A client that reads at a very low rate. What counts is the longest stretch
  in which the client's TCP stack leaves the window closed, not the average
  rate, so it cannot be predicted from the rate alone. In a test, a Linux
  client with the default receive buffer reading 887 KB at 4 KB/s
  (`curl --limit-rate 4k`) was cut off after about three minutes, at a
  different byte count each time. The same client at the same rate with a
  16 KB receive buffer received the whole file.

What to do:

- Do not throttle the transfer below what the client can keep up with, and do
  not stop reading while the data is processed. Read the response to a file or
  to memory first, then work on it.
- For a client that has to read slowly, set a small receive buffer on its
  socket (`SO_RCVBUF`), so that it announces window updates often.
- Check that the download is complete. Use a client that reports an incomplete
  chunked body. For a file, compare the number of bytes received with the
  size from the listing.
- Repeat the request. A download is a read and can be repeated safely, but it
  starts from the beginning: file and data set reads accept no byte range.

## Common Headers

| Header | Used By | Description |
|--------|---------|-------------|
| `X-IBM-Data-Type` | Dataset/member GET | `text` (default), `binary`, `record`. `record` is answered `400` for RECFM=V, VB, VS and VBS data sets, with a message that names `binary` and `text` as the way to read them (#455, #524) |
| `X-IBM-Data-Type` | Dataset/member PUT | `text` (default), `binary`. `record` is answered `400`, see [Refused writes](datasets/put.md#refused-writes) |
| `X-IBM-Intrdr-Mode` | Job submit | Validated but fixed to `TEXT` |
| `X-IBM-Intrdr-Lrecl` | Job submit | Validated but fixed to `80` |
| `X-IBM-Intrdr-Recfm` | Job submit | Validated but fixed to `F` |
| `X-IBM-Max-Items` | Directory listing (datasets & USS) | Maximum items to return (0 = unlimited) |
| `X-IBM-Option` | USS delete | `recursive` for non-empty directory deletion |
