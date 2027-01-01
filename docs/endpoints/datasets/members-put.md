# Write PDS Member

Writes content to a member in a partitioned dataset (PDS) in text or binary mode. Handles both chunked transfer encoding and Content-Length based transfers. `X-IBM-Data-Type: record` is accepted on read but **not implemented on write** — see below.

## HTTP Method
PUT

## URL Path
`/zosmf/restfiles/ds/{dataset-name}({member-name})`

Also available with a volume serial: `/zosmf/restfiles/ds/-({volume-serial})/{dataset-name}({member-name})`.
The request is served only when the data set is cataloged on that volume;
otherwise it is answered 404 (or 400 for a malformed volume serial). See
[volume-serial.md](volume-serial.md).

## Path Parameters
- `dataset-name`: Name of the partitioned dataset
- `member-name`: Name of the member to write

## Request Headers
- `Content-Length` or `Transfer-Encoding: chunked`: One of these is required
- `X-IBM-Data-Type` (optional): Data transfer mode
    - `text` (default): ASCII-to-EBCDIC conversion, records split at newlines;
      the code page is CP037 unless `text;fileEncoding=IBM-1047` asks for
      IBM-1047 (see [encoding.md](encoding.md))
    - `binary`: Raw bytes written without conversion, split at LRECL boundaries
    - `record`: **accepted but not implemented on write — do not use.** The read
      path emits a 4-byte big-endian length before every record; the write path
      frames nothing. `record` is sent down the *text* loop, which cuts the body
      at newlines, so the four bytes then taken as a length are one only by
      accident: the request stores garbage or answers 500. **A body produced by
      a `GET` with `X-IBM-Data-Type: record` cannot be written back** — use
      `binary` for a byte-exact round trip. (A `record` read of a RECFM=V
      library is refused, see [members-get.md](members-get.md#error-responses).)
      Whether the write gets length-prefix framing or an outright 400 is
      issue #245.
- `If-Match` (optional): An `ETag` from an earlier read. The write proceeds
  only if the member still matches it (see **Conditional writes** below).
- `X-IBM-Return-Etag` (optional): `true` returns the `ETag` of the member as
  it stands after the write.

## Response
On successful completion, this request returns HTTP status code 204 (No Content).

## Error Responses
- HTTP 400 (Bad Request)
    - Dataset or member name holds a character outside the MVS name alphabet (see [Authorization](authorization.md))
    - Missing Content-Length or Transfer-Encoding header
- HTTP 404 (Not Found)
    - Dataset not cataloged (`reason` 4)
- HTTP 412 (Precondition Failed)
    - `If-Match` was supplied and the member no longer matches it
      (`reason` 10, `The resource was modified since the supplied ETag was
      created`). Nothing was written.
- HTTP 413 (Request Entity Too Large)
    - A rename request (`Content-Type: application/json`) longer than 65536
      bytes (see [Request body size](../README.md#request-body-size))
- HTTP 503 (Service Unavailable)
    - Another request kept writing the library for the whole 10 second wait, or
      the server is stopping (`reason` 14). Nothing was written; repeat the
      request. See **One writer per library** below.
- HTTP 500 (Internal Server Error)
    - The client stopped sending or sent too slowly ("Error reading data",
      "Error reading chunk data" and the like), see
      [Slow uploads](../README.md#slow-uploads)
    - The library could not be locked for writing (`reason` 15): it is cataloged
      but cannot be allocated, typically because a job holds it exclusively
      without taking the lock, or a catalog alias was redefined while the
      request waited. Nothing was written; the console shows `MVSMF108E`,
      `MVSMF109E`, `MVSMF112E` or `MVSMF113E`. See
      [messages](../../messages.md).
    - The library was taken exclusively, without the lock, while the request
      waited for another writer. Nothing was written. A member rename answers
      `reason` 15 (`MVSMF108E`); a member write answers "Cannot open dataset
      member for writing" (`MVSMF114E`)
    - `fileEncoding` names a code page other than IBM-037 or IBM-1047
      (`category` 16, `rc` 121, see [encoding.md](encoding.md)); nothing was
      written
    - The dataset exists but cannot be opened for writing (I/O error)
    - I/O error during write
    - The library ran out of space or directory blocks mid-upload. The write
      abends, the router's recovery closes and frees the DD, and the message
      names the abend: `Internal server error (abend SB37: out of space on the
      volume)`, `SD37: primary extent full, no secondary allocation` or
      `SE37: extent limit reached` (issue #256). Any other handler abend
      carries its code the same way, e.g. `(abend S0C4)`.

Only a missing *dataset* is an error here. A member that does not exist yet is
what a create looks like, and it is written normally.

## One writer per library

Two programs that write into one partitioned data set at the same time
overwrite each other's blocks. mvsMF therefore lets the requests that change a
library take turns: **member PUT, member DELETE and member rename**.

- The lock is per data set, not per member. Writes into different members of
  one library wait for each other; writes into different libraries do not.
- A catalog alias and the data set behind it are one lock.
- A program that holds the library exclusively (`DISP=OLD`) **and** takes the
  lock is waited for like any other writer.
- Reading never waits: member GET, member list and data set list are not held
  up by a writer.
- A request waits up to 10 seconds. Requests waiting for one library are served
  in the order they arrived. After 10 seconds it is answered
  **503**, and nothing has changed:

  ```json
  {"rc":8,"category":6,"reason":14,"message":"Data set MIKE.TEST.JCL is in use by another write request; try again later"}
  ```

  The message names the data set as the request did. No console message is
  written.
- The lock is held while the body is received, so a slow upload holds up every
  other writer of the library. A client that is too slow is cut off (see
  [Slow uploads](../README.md#slow-uploads)): one that stops sending after
  about 10 seconds, and one that stays below about 4 KB/s after about 30 seconds
  if it sends next to nothing, later the closer it comes to 4 KB/s. No request
  waits more than about 30 minutes for its body. The limits count waiting only:
  a member upload has no upper limit on its size or its total duration, and an upload that keeps the server busy can hold the library
  longer. At 50 KB/s, about 92 MB fit into those 30 minutes even if the server
  does nothing but wait. A request that is cut off answers **500**, and the
  library is free. What the member holds then is described under
  [Limitations](#limitations).
- A lost connection or an abend of the writing request frees the library.
- A waiting request occupies one of the server's workers. When all of them are
  busy, further requests of any kind wait for a free one.
- With `If-Match`, the comparison is made under the lock: of two conditional
  writes based on the same `ETag`, one answers 204 and the other 412.

The lock is an ENQ with QNAME `MVSLDSW` and the 44 character data set name as
RNAME, exclusive, scope SYSTEM. It protects only against programs that take the
same ENQ. **TSO editors and batch jobs do not**, and the deletion of a whole
library is not covered. A `PUT` to a sequential data set takes the same lock,
see [One writer per data set](put.md#one-writer-per-data-set).

## Conditional writes (optimistic locking)

Without `If-Match`, a PUT is last-write-wins: whoever saves last wins, and the
edit that was overwritten is gone with no indication that it happened.

`If-Match` closes that hole. Read the member with `X-IBM-Return-Etag: true`,
keep the `ETag`, and send it back when saving. The handler re-reads the member
and compares before opening anything for output:

- Still matching → the write proceeds as normal, 204.
- No longer matching → **412**, and nothing is written. The member on disk is
  untouched, so the client can reload, re-apply its change and save again.

Details that matter in practice:

- **The check runs before the member is opened for output.** That is why a 412
  leaves the previous content intact, unlike the truncation case under
  *Limitations*.
- **Send `X-IBM-Return-Etag: true` on the PUT as well** if the client intends to
  save more than once. The write normalizes what it stores (records split at
  newlines, F/FB padded to LRECL) and the read normalizes back, so the stamp of
  the stored member is generally *not* the stamp of the body that was sent. The
  ETag in the PUT response is computed by re-reading the member afterwards and
  is the one the next `If-Match` must carry. Reusing the pre-save stamp fails.
- **Accepted forms**: bare (`If-Match: 7F3A…`), quoted (`"7F3A…"`), weak
  (`W/"7F3A…"`), a comma-separated list of any of those, and `*`.
- **`*` asserts only that the member exists.** On a member that does not, the
  request fails 412 — that is the "someone deleted it while I was editing" case.
- A **missing data set** is still 404, not 412: the more specific answer wins.
- Without `If-Match` nothing changes; existing clients are unaffected.

## Text mode framing
- A record ends at LF, CR or CRLF. The terminator is not part of the record.
- On RECFM=F a line of exactly LRECL characters is accepted. A longer line is
  **truncated to LRECL** — the overflow is discarded, the record is written, the
  rest of the body is written after it, and the request then answers 500 "Record truncated
  to the record length of the data set". It is never silently split across two
  records. Until issue #233 the usable length was LRECL-2, so 80-column source
  could not be uploaded into an FB80 library at all.
- For RECFM=V the usable line length is LRECL-4: the record descriptor word is
  not content. A longer line used to be split into a second record without
  notice, and is now truncated like any other.
- On a **spanned** data set the usable line length is **LRECL-8**: RECFM=VBS, or
  RECFM=VB with `BLKSIZE` smaller than `LRECL`+4 (the open makes such a data set
  spanned). On VBS 255 that is 247 bytes. Up to mvsMF 1.4.0 the limit was
  LRECL-4, and on VBS 255 a line of 248 to 251 bytes made the write abend (user
  abend U0002, the answer `Internal server error (abend U0002)`).
  Such a line is now truncated like any other over-long line: the answer is 500
  `{"rc":8,"category":6,"reason":3,"message":"Record truncated to the record
  length of the data set"}`, the line is stored cut to LRECL-8 (247 bytes) and
  the other records are kept.
- A blank line is written as a record of blanks — it used to disappear (#233).
- A body whose last line carries no terminator still produces that record, and
  a body ending in a newline does not gain a trailing blank one.
- With `Transfer-Encoding: chunked` a line split across two chunks stays one
  record; a chunk boundary is a transport boundary, not a record boundary.

## Limitations
- **An upload that did not finish is not rolled back.** This is the case when
  the request is cut off (see [Slow uploads](../README.md#slow-uploads)) and
  when the client closes the connection in the middle of the body; the latter
  gets no answer and causes no console message.
    - If not one record had arrived, an existing member is as it was. A member
      that did not exist yet is left behind, empty.
    - Otherwise the member holds the records that had arrived in full, and the
      previous content is gone. A line, or in binary mode a record, that had
      arrived only in part is not written.
    - **The client has to send the whole body again.** With `If-Match`, the
      `ETag` from before the attempt no longer matches once a record has been
      written: read the member again first, or the retry answers **412**.

  This applies to text and binary uploads, with `Content-Length` or chunked.

- **After a closed connection, do not send again at once** (issue #761). The
  server can still be working on the aborted upload. A repeat that is sent right
  away can be answered **204** and then be overwritten by the aborted upload:
  the member holds the incomplete content, and nothing reports it. Wait some
  seconds before you send the body again, and check the content afterwards.
  Waiting alone is no guarantee.
- **Spanned libraries** (RECFM=VBS, or RECFM=VB with `BLKSIZE` smaller than
  `LRECL`+4, which the open makes spanned): a record that does not fit in the
  space left in the current block is split over two blocks and read back whole.
  Before mvsMF 1.4.1 (libc370 2.25.1) the tail of such a record was lost, the
  write was still answered **204**, and the member could not be read from that
  record on (mvsmf#570). The measurements are on sequential data sets (see
  [put.md](put.md#limitations)); a member is written by the same access method
  code.
- Binary mode: the body is cut into pieces of LRECL bytes and the final
  incomplete piece is padded with binary zeros to LRECL. On a spanned data set
  (see "Text mode framing" above) a piece is **LRECL-8** bytes, the most a record holds, and the
  padding goes to LRECL-8. Measured on VBS 255: a body of 250 bytes reads back
  as 494 bytes, the 250 bytes and 244 zeros, two pieces of 247.
- A request that produces **no record at all** leaves the member exactly as it
  was — a dropped connection, a body that never arrives. (A member that did not
  exist yet is created before the body is read and stays, empty.) The member is not
  opened for output until there is a record to put in it, and it is CLOSE that
  stows the new directory entry over the old one, so an unopened member is an
  untouched member (issue #246). An over-long first line is no longer such a
  case: it is truncated to LRECL and written like any other record.
- **A failed write does not roll back, and real z/OSMF does not roll back
  either.** Measured on version 29 (#243): a body whose second of three lines is
  200 characters lands in an FB/80 member as three records of 5, 80 and 6, the
  previous content replaced, and answers 500. A rejected PUT to a member that
  did not exist yet also leaves the member behind, on both. mvsMF matches that.
  Staging under a temporary name would spend a directory entry per write and
  would not buy conformance, because there is nothing to conform to.
- An empty body is a truncate, not a no-op: `Content-Length: 0` empties the
  member.

There is no fixed upper bound on the record size: the write buffer is sized
from the dataset's own DCB (LRECL, or BLKSIZE for RECFM=U). Records above
1024 bytes used to overrun a fixed stack buffer and abend the handler
(issue #198) — the binary path was affected as well as text.

## Authorization

Requires **UPDATE** on the library in class `DATASET` (issue #228). The check runs
before any catalog, VTOC or data set access, so a refusal is indistinguishable
from "does not exist". For a member rename, the old member name taken from the
request body is checked against the MVS member alphabet the same way the URL
member is (see [Authorization](authorization.md)); a name outside it is a 400,
before either is authorized.

A refusal answers **HTTP 500** with `category 4`, `rc 8`, `reason 0` and the
explanation in `details[]` — the shape a real z/OSMF sends; 403 is not a z/OSMF
status. See [authorization.md](authorization.md).

## Examples

### Using curl
```bash
# Text mode (default)
curl -X PUT \
  -H "Content-Type: application/octet-stream" \
  --data-binary @myjob.jcl \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.TEST.JCL\(MYJOB\)

# Binary mode
curl -X PUT \
  -H "X-IBM-Data-Type: binary" \
  --data-binary @mypgm.bin \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.LOAD.LIB\(MYPGM\)

# Conditional write: read, edit, save only if nobody else did
ETAG=$(curl -sD - -o myjob.jcl -H "X-IBM-Return-Etag: true" \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.TEST.JCL\(MYJOB\) \
  | grep -i '^ETag:' | tr -d '\r' | sed 's/^[^ ]* //')

curl -X PUT \
  -H "If-Match: ${ETAG}" \
  -H "X-IBM-Return-Etag: true" \
  --data-binary @myjob.jcl \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.TEST.JCL\(MYJOB\)
# -> 204 and a new ETag, or 412 if the member changed in the meantime
```

### Using Zowe CLI
```bash
zowe files upload ftds myjob.jcl "MIKE.TEST.JCL(MYJOB)"
```
