# Read PDS Member

Retrieves the content of a member in a partitioned dataset (PDS).

## HTTP Method
GET

## URL Path
`/zosmf/restfiles/ds/{dataset-name}({member-name})`

Also available with a volume serial: `/zosmf/restfiles/ds/-({volume-serial})/{dataset-name}({member-name})`.
The request is served only when the data set is cataloged on that volume;
otherwise it is answered 404 (or 400 for a malformed volume serial). See
[volume-serial.md](volume-serial.md).

## Path Parameters
- `dataset-name`: Name of the partitioned dataset
- `member-name`: Name of the member to read

## Request Headers
- `X-IBM-Data-Type` (optional): Data transfer mode
    - `text` (default): EBCDIC-to-ASCII conversion, Content-Type: `text/plain`;
      the code page is CP037 unless `text;fileEncoding=IBM-1047` asks for
      IBM-1047 (see [encoding.md](encoding.md))
    - `binary`: Raw bytes without conversion, Content-Type: `application/octet-stream`
    - `record`: Like binary, but each record prefixed with 4-byte big-endian length, Content-Type: `application/octet-stream`.
      **RECFM=F and FB only**: on a member of a RECFM=V, VB, VS or VBS library it is
      refused (see [Error Responses](#error-responses)); use `binary` or `text` there.
- `X-IBM-Return-Etag` (optional): `true` returns an `ETag` for the member. Any
  other value, or an absent header, returns none.
- `If-None-Match` (optional): makes the read conditional — a member that still
  holds the stamped state is answered 304 without a body. See
  [Conditional reads](#conditional-reads-if-none-match).

## Response
On successful completion, this request returns HTTP status code 200 (OK) with the member content. In text mode, trailing space padding on F/FB records is stripped so the output matches VB-style line endings.

With `If-None-Match`, a member that still holds the stamped state is answered
304 (Not Modified) with the `ETag` header and no body.

## ETag

With `X-IBM-Return-Etag: true` the response carries an `ETag` header — a
16-hex-digit stamp of the member's current content. Passing it back on a
subsequent PUT as `If-Match` makes that write conditional: it succeeds only if
the member still holds the state that was read, and fails with 412 otherwise.
That is what keeps two editors from silently overwriting each other. See
[members-put.md](members-put.md) for the write side.

The value is opaque — clients must echo it, never parse it. Two properties are
guaranteed and are the only ones to rely on:

- Reading the same unchanged member twice yields the same stamp.
- The stamp does not depend on `X-IBM-Data-Type`: a text read and a binary read
  of the same member return the same value, because it is computed over the
  stored records rather than over the converted bytes that go on the wire.

It is opt-in because it costs a second read pass over the member. Requests
without the header are unaffected.

The header is emitted unquoted, the way z/OSMF emits it. `Access-Control-Expose-Headers: ETag`
accompanies it so a cross-origin client can read the value at all.

## Conditional reads (If-None-Match)

Sending the stamp back as `If-None-Match` makes the read conditional. If the
member still holds that state, the answer is **304 Not Modified** with no body;
otherwise the request proceeds exactly as it would without the header.

```bash
# Read once, keep the stamp
ETAG=$(curl -sD - -o member.txt -H "X-IBM-Return-Etag: true" \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.TEST.JCL\(MYJOB\) \
  | grep -i '^ETag:' | tr -d '\r' | sed 's/^[Ee][Tt][Aa][Gg]: *//')

# Later: 304 while unchanged, 200 with the new content once it changes
curl -s -o member.txt -w '%{http_code}\n' -H "If-None-Match: ${ETAG}" \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.TEST.JCL\(MYJOB\)
```

Accepted forms are the ones `If-Match` takes: bare, quoted, weak (`W/"…"`), a
comma-separated list, and `*`. **`*` answers 304 for any member that exists** —
per RFC 9110 the wildcard fails the `If-None-Match` condition whenever a
representation is there, and a failed condition on a GET is a 304. (The
opposite reading, "only if it does not exist", is the conditional-*create*
semantic of a PUT, which this endpoint does not implement.)

Two consequences worth knowing:

- **A request carrying `If-None-Match` gets the `ETag` back either way** —
  on the 304 and on the 200 that follows a change — without
  `X-IBM-Return-Etag: true`. That is not a hole in the opt-in: the stamp had to
  be computed to answer at all, and a reader polling on `If-None-Match` alone
  would otherwise receive the changed content with no validator to ask about the
  next change.
- **A 304 saves the transfer, not the read.** The stamp is computed by reading
  the member, so the server does the same I/O either way. A cheaper freshness
  check would need a modification time, and MVS keeps one per data set, not per
  member.

A member that cannot be read gets no 304 — the open then produces the real
diagnosis (404, or 500 on an I/O error), which is the more specific answer.

## Error Responses
- HTTP 400 (Bad Request)
    - Dataset or member name holds a character outside the MVS name alphabet (see [Authorization](authorization.md))
    - `X-IBM-Data-Type: record` on a member of a RECFM=V library (V, VB, VS or
      VBS), `category` 6, `rc` 8, `reason` 12:
      `{"rc":8,"category":6,"reason":12,"message":"Record mode (X-IBM-Data-Type: record) is not supported for RECFM=V data sets; use X-IBM-Data-Type: binary or text"}`.
      The check runs before the first byte of the answer, so no data is sent.
      Text and binary reads of the same member are unaffected.
- HTTP 404 (Not Found)
    - Dataset not cataloged (`reason` 4, `Dataset not found`)
    - Dataset exists but has no such member (`reason` 5, `PDS member not found`)
- HTTP 500 (Internal Server Error)
    - `fileEncoding` names a code page other than IBM-037 or IBM-1047
      (`category` 16, `rc` 121, see [encoding.md](encoding.md))
    - A volume of the data set is not mounted (`reason` 18), see [A volume that is not mounted](volume-serial.md#a-volume-that-is-not-mounted)
    - The member exists but cannot be opened (I/O error)
    - Memory allocation failed
    - A failed open could not be diagnosed for lack of storage (`MVSMF006E`
      naming `THE MEMBER LIST`); the answer is not a 404, because nothing
      established that the member is missing (issue #360)

A failed open used to be reported as 500 whatever the cause, so a member that
was simply not there looked like a broken server (issue #191). The two cases are
now told apart by a catalog lookup and a filtered directory read.

## Limitations
- Record mode is refused for RECFM=V libraries (issue #455). Framing one record
  per length prefix needs the logical records, and the read used here returns
  LRECL-sized chunks that cross record boundaries on variable-length data. A
  correct variable-length record mode is not available yet (#361). Read such a
  member with `X-IBM-Data-Type: binary` or `text`.
- Binary/record mode: no DSCB-based record count limit (reads until fread returns 0). This works correctly for PDS members but may include padding for the last block.
- A client that stops reading for about 10 seconds is cut off without the closing chunk and without a console message: see [Slow clients](../README.md#slow-clients)

## A read that fails mid-body

A read that fails after the status line went out, by an I/O error or an abend,
breaks the response instead of ending it cleanly. The client sees a failed
transfer (curl exit 18). The rules, the console messages and what to do are the
same as for a data set: see [a read that fails
mid-body](get.md#a-read-that-fails-mid-body).

## Authorization

Requires **READ** on the library in class `DATASET` (issue #228). The check runs
before any catalog, VTOC or data set access, so a refusal is indistinguishable
from "does not exist".

A refusal answers **HTTP 500** with `category 4`, `rc 8`, `reason 0` and the
explanation in `details[]` — the shape a real z/OSMF sends; 403 is not a z/OSMF
status. See [authorization.md](authorization.md).

## Examples

### Using curl
```bash
# Text mode (default)
curl http://mvs:1080/zosmf/restfiles/ds/MIKE.TEST.JCL\(MYJOB\)

# Binary mode
curl -H "X-IBM-Data-Type: binary" \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.LOAD.LIB\(MYPGM\) \
  -o mypgm.bin
```

### Using Zowe CLI
```bash
zowe files download ds "MIKE.TEST.JCL(MYJOB)"
```
