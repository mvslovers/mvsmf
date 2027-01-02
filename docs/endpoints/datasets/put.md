# Write Dataset

Writes content to a sequential dataset in text or binary mode. Handles both chunked transfer encoding and Content-Length based transfers. Record mode and direct access data sets cannot be written — see [Refused writes](#refused-writes).

## HTTP Method
PUT

## URL Path
`/zosmf/restfiles/ds/{dataset-name}`

Also available with a volume serial: `/zosmf/restfiles/ds/-({volume-serial})/{dataset-name}`.
The request is served only when the data set is cataloged on that volume;
otherwise it is answered 404 (or 400 for a malformed volume serial). See
[volume-serial.md](volume-serial.md).

## Path Parameters
- `dataset-name`: Name of the dataset to write

## Request Headers
- `Content-Length` or `Transfer-Encoding: chunked`: One of these is required
- `X-IBM-Data-Type` (optional): Data transfer mode
    - `text` (default): ASCII-to-EBCDIC conversion, records split at newlines;
      the code page is CP037 unless `text;fileEncoding=IBM-1047` asks for
      IBM-1047 (see [encoding.md](encoding.md))
    - `binary`: Raw bytes written without conversion, split at LRECL boundaries
    - `record`: **refused, 400** — records cannot be written in this mode, see
      [Refused writes](#refused-writes). It can be read (see [get.md](get.md)),
      but **a body produced by such a `GET` cannot be written back**: use
      `binary` for a byte-exact round trip
- `If-Match` (optional): An `ETag` from an earlier read; the write proceeds only
  if the dataset still matches it.
- `X-IBM-Return-Etag` (optional): `true` returns the `ETag` of the dataset as it
  stands after the write.

Both behave exactly as on the member endpoint, including the requirement to
take the next `If-Match` from the PUT response rather than reusing the
pre-save value — see
[members-put.md](members-put.md#conditional-writes-optimistic-locking).

## Response
On successful completion, this request returns HTTP status code 204 (No Content).

## Error Responses
- HTTP 404 (Not Found)
    - Dataset not cataloged (`reason` 4)
- HTTP 400 (Bad Request)
    - Dataset is a PDS (use the member endpoint instead)
    - `X-IBM-Data-Type: record` (`reason` 16) or a `DSORG=DA` data set
      (`reason` 17), see [Refused writes](#refused-writes). Nothing was written.
    - Dataset name holds a character outside the MVS name alphabet (see [Authorization](authorization.md))
    - Missing Content-Length or Transfer-Encoding header
- HTTP 412 (Precondition Failed)
    - `If-Match` was supplied and the dataset no longer matches it (`reason` 10).
      Nothing was written.
- HTTP 503 (Service Unavailable)
    - Another request kept writing the data set for the whole 10 second wait, or
      the server is stopping (`reason` 14). Nothing was written; repeat the
      request. See [One writer per data set](#one-writer-per-data-set) below.
    - A **member** rename waited 10 seconds for another request that was
      writing the library. Nothing was renamed, see
      [One writer per library](members-put.md#one-writer-per-library).
- HTTP 413 (Request Entity Too Large)
    - A rename request (`Content-Type: application/json`) longer than 65536
      bytes (see [Request body size](../README.md#request-body-size))
- HTTP 500 (Internal Server Error)
    - A volume of the data set is not mounted (`reason` 18), for a
      write and for a rename, see [A volume that is not mounted](volume-serial.md#a-volume-that-is-not-mounted)
    - The client stopped sending or sent too slowly ("Error reading data",
      "Error reading chunk data" and the like), see
      [Slow uploads](#slow-uploads)
    - `fileEncoding` names a code page other than IBM-037 or IBM-1047
      (`category` 16, `rc` 121, see [encoding.md](encoding.md)); nothing was
      written
    - The data set could not be locked for writing (`reason` 15): it is
      cataloged but cannot be allocated, typically because a job holds it
      exclusively without taking the lock, or a catalog alias was redefined
      while the request waited. Nothing was written; the console shows
      `MVSMF108E`, `MVSMF109E`, `MVSMF112E` or `MVSMF113E`. See
      [messages](../../messages.md).
    - The data set cannot be opened for writing. Another program that has it
      (`DISP=SHR` is enough) and takes no write lock is asked again for about a
      second, then the request fails with nothing written (`MVSMF114E`)
    - I/O error during write
    - The dataset ran out of space mid-upload. The write abends, the router's
      recovery closes and frees the DD, and the message names the abend:
      `Internal server error (abend SB37: out of space on the volume)`,
      `SD37: primary extent full, no secondary allocation` or
      `SE37: extent limit reached` (issue #256). Any other handler abend
      carries its code the same way, e.g. `(abend S0C4)`. The dataset is left
      as the abend left it — the upload is not retried.

## Refused writes

Two writes are answered **400** before the data set is opened. Nothing is
changed.

- **`X-IBM-Data-Type: record`**, on a data set and on a member:

  ```json
  {"rc":8,"category":6,"reason":16,"message":"Record mode (X-IBM-Data-Type: record) is not supported for writing; use X-IBM-Data-Type: binary or text"}
  ```

- **A direct access data set** (`DSORG=DA` or `DAU`), in any mode:

  ```json
  {"rc":8,"category":6,"reason":17,"message":"Writing to a direct access data set (DSORG=DA) is not supported"}
  ```

Both come after the authorization check, so a caller without UPDATE learns
nothing about the data set. The request body is read and thrown away before the
answer, up to 1 MB, as for a 413; with a longer body the client can see the
connection reset instead of the 400 (see
[Request body size](../README.md#request-body-size)).

Up to mvsMF 1.5.0 both were accepted. A `record` write answered 204 and stored
something else than was sent, or answered 500 and left the target empty; a
write to a DA data set replaced its records with a sequential copy of the body
and answered 204, or, with a body that did not fit, wrote part of it and
answered 500.

## Slow uploads

How long a request may wait for its body is limited, see
[Slow uploads](../README.md#slow-uploads): about 10 seconds without a byte; a
client below about 4 KB/s after about 30 seconds if it sends next to nothing,
later the closer it comes to 4 KB/s; about 30 minutes of waiting in total. A
data set upload has no upper limit on its size or its total duration: the limits
count the waiting for the client only. The last one still sets the
slowest speed for a very large upload: at 50 KB/s, about 92 MB fit into the
30 minutes even if the server does nothing but wait.

A request that is cut off answers **500** and closes the connection. The write
lock is free again.

### What is left after an upload that did not finish

Nothing is rolled back. The same holds for an upload that is given up for one of
the limits above and for one whose client closes the connection in the middle of
the body; the latter gets no answer and causes no console message.

- If not one record had arrived, the data set is as it was.
- Otherwise it holds the records that had arrived in full, and the previous
  content is gone. A line, or in binary mode a record, that had arrived only in
  part is not written.
- **The client has to send the whole body again.** With `If-Match`, the `ETag`
  from before the attempt no longer matches once a record has been written: read
  the data set again first, or the retry answers **412**.

This applies to text and binary uploads, with `Content-Length` or chunked.

**After a closed connection, do not send again at once** (issue #761). The
server can still be working on the aborted upload. A repeat that is sent right
away can be answered **204** and then be overwritten by the aborted upload: the
data set holds the incomplete content, and nothing reports it. Wait some seconds
before you send the body again, and check the content afterwards. Waiting alone
is no guarantee.

## One writer per data set

Two requests that write one sequential data set at the same time would
overwrite each other's blocks. They take turns instead, through the same lock
that serializes the writers of a partitioned data set, see
[One writer per library](members-put.md#one-writer-per-library):

- A catalog alias and the data set behind it are one lock.
- Writes into different data sets do not wait for each other. Reading never
  waits; a read of a data set that is being written returns what is there at
  that moment.
- A request waits up to 10 seconds, then it is answered **503** and the data set
  is unchanged:

  ```json
  {"rc":8,"category":6,"reason":14,"message":"Data set MIKE.TEST.DATA is in use by another write request; try again later"}
  ```

- A program that holds the data set exclusively (`DISP=OLD`) **and** takes the
  lock is waited for in the same way. One that holds it without the lock is
  not: the request is answered 500. That is `reason` 15 also when it takes the
  data set while the request waits for another writer; a data set that exists
  is not reported as 404.
- A write never creates a data set: the data set is allocated as it is in the
  catalog, or the request fails.
- With `If-Match`, the comparison is made under the lock: of two conditional
  writes based on the same `ETag`, one answers 204 and the other 412.
- Deleting or renaming a whole data set does not take the lock, and neither do
  TSO editors and batch jobs.

## Renaming a data set

A `PUT` with `Content-Type: application/json` renames a data set. The path names
the new data set, the body the existing one:

```json
{"request": "rename", "from-dataset": {"dsn": "MIKE.OLD.DATA"}}
```

```bash
curl -X PUT -H "Content-Type: application/json" \
  -d '{"request":"rename","from-dataset":{"dsn":"MIKE.OLD.DATA"}}' \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.NEW.DATA
```

The answer is 204. A source name that is not cataloged is 404. A rename that
fails after that, for example because a job holds the data set or the new name
exists, is 500
(`{"rc":8,"category":6,"reason":8,"message":"Rename operation failed"}`) and
writes `MVSMF104E` to the console.

### A new name in another catalog

The first qualifier of a name decides which catalog holds it: the user catalog
it is an alias of, otherwise the master catalog. A new name that belongs to
another catalog is cataloged there, and the entry of the old name is removed.

Where that cannot be done, the request is refused with **500** before anything
is changed, and the data set keeps its old name:

| Cause | `category` / `reason` | `details[0]` |
|---|---|---|
| The caller may not update the catalog of the new name | 4 / 0 (`LMOPEN error`) | `The new name belongs to a catalog that you are not authorized to update` |
| The data set cannot be moved to another catalog | 6 / 8 (`Rename operation failed`) | `The new name belongs to another catalog, and this data set cannot be moved there` |
| A catalog cannot be determined | 6 / 8 (`Rename operation failed`) | `The catalog of the old or the new name cannot be determined` |

A data set cannot be moved to another catalog in these cases, by an
administrator either:

- a VSAM or ISAM data set;
- a data set on more than one volume;
- a password-protected data set;
- a data set that has aliases, or a rename by an alias name;
- a generation name (`GnnnnVnn`) as old or new name;
- a catalog entry whose data set is not on its volume.

Nothing is written to the console for these refusals. Within one catalog such a
data set is renamed as before.

Up to mvsMF 1.5.0 several of these requests answered 204, and the data set could
then be reached under neither name: it was on the volume under the new name, and
its catalog entry was in the catalog of the old name.

### How the rename is done

The rename is done by `rename()` of libc370, inside the server. Built with
libc370 2.30.6 or later, a cataloged non-VSAM data set on one volume is renamed
with `CATALOG`, `RENAME` and `UNCATALOG` instead of IDCAMS `ALTER`, which could
stop the server next to other requests (issue #672). Every other case is still
renamed with IDCAMS `ALTER`, which **can stop the whole server** (no request is
answered any more and `CANCEL` has no effect) while other requests allocate or
open data sets:

- a VSAM or ISAM data set;
- a data set on more than one volume;
- a password-protected data set;
- a catalog entry whose data set is not on its volume;
- a generation name (`GnnnnVnn`) as old or new name;
- a data set that has aliases;
- a user who may not update the catalog of the new name, where that is the
  catalog of the old name too (this also writes a security message to the job
  log of the server).

Rename such a data set when the server is otherwise idle, or with a batch job.

A data set with a volume that is not mounted does not get this far: its rename is
refused, see [A volume that is not mounted](volume-serial.md#a-volume-that-is-not-mounted).

## Text mode framing
- A record ends at LF, CR or CRLF. The terminator is not part of the record.
- On RECFM=F a line of exactly LRECL characters is accepted. A longer line is
  **truncated to LRECL** — the overflow is discarded, the record is written, the
  rest of the body is written after it, and the request then answers 500 "Record truncated
  to the record length of the data set". It is never silently split across two
  records. Until issue #233 the usable length was LRECL-2, so 80-column source
  could not be uploaded into an FB80 dataset at all.
- For RECFM=V the usable line length is LRECL-4: the record descriptor word is
  not content. A longer line used to be split into a second record without
  notice, and is now truncated like any other.
- On a **spanned** data set the usable line length is **LRECL-8**: RECFM=VBS, or
  RECFM=VB with `BLKSIZE` smaller than `LRECL`+4 (the open makes such a data set
  spanned). On VBS 255 that is 247 bytes. Up to mvsMF 1.4.0 the limit was
  LRECL-4, and on VBS 255 a line of 248 to 251 bytes made the write abend (user
  abend U0002, the answer `Internal server error (abend U0002)`) and left the data set empty.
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
- Only sequential (PS) datasets are supported; PDS datasets return HTTP 400
- **Spanned data sets** (RECFM=VBS, or RECFM=VB with `BLKSIZE` smaller than
  `LRECL`+4, which the open makes spanned): a record that does not fit in the
  space left in the current block is split over two blocks and read back whole.
  Measured with 100 lines of 200 bytes on a VBS data set and on a VB data set,
  both LRECL 255 and BLKSIZE 6233, and with four lines of 79, 80, 81 and 10
  bytes on VB data sets with LRECL 255 and BLKSIZE 255 (the 81-byte record is
  the one that is split) and 259: every line came back. Before mvsMF 1.4.1 (libc370 2.25.1) the tail of such a record was
  lost, the write was still answered **204**, and the data set could not be
  read from that record on (mvsmf#570).
- Binary mode: the body is cut into pieces of LRECL bytes and the final
  incomplete piece is padded with binary zeros to LRECL. On a spanned data set
  (see "Text mode framing" above) a piece is **LRECL-8** bytes, the most a record holds, and the
  padding goes to LRECL-8. Measured on VBS 255: a body of 250 bytes reads back
  as 494 bytes, the 250 bytes and 244 zeros, two pieces of 247.
- A request that produces **no record at all** leaves the dataset exactly as it
  was — a dropped connection, a body that never arrives. The dataset is not
  opened for output until there is a record to put in it (issue #246). An
  over-long first line is no longer such a case: it is truncated to LRECL and
  written like any other record.
- **A failed write does not roll back, and real z/OSMF does not roll back
  either.** Measured on version 29 (#243): a body whose second of three lines is
  200 characters lands in an FB/80 data set as three records of 5, 80 and 6, the
  previous content replaced, and answers 500. mvsMF matches that. Staging the
  write elsewhere and swapping it in would turn a PUT into
  allocate/write/delete/rename and would not buy conformance, because there is
  nothing to conform to.
- An empty body is a truncate, not a no-op: `Content-Length: 0` empties the
  dataset.

There is no fixed upper bound on the record size: the write buffer is sized
from the dataset's own DCB (LRECL, or BLKSIZE for RECFM=U). Records above
1024 bytes used to overrun a fixed conversion buffer and abend the handler
(issue #198).

## Authorization

Requires **UPDATE** on the data set (ALTER on both names for a rename) in class `DATASET` (issue #228). The check runs
before any catalog, VTOC or data set access, so a refusal is indistinguishable
from "does not exist". For a rename, the source name taken from the request
body is checked against the MVS name alphabet the same way the URL name is
(see [Authorization](authorization.md)); a name outside it is a 400, before
either name is authorized. The new name of a rename must be permitted outright:
a name that no profile covers is refused, unless it is under the caller's own
qualifier (#661, see [authorization.md](authorization.md#renaming-a-data-set)).

A refusal answers **HTTP 500** with `category 4`, `rc 8`, `reason 0` and the
explanation in `details[]` — the shape a real z/OSMF sends; 403 is not a z/OSMF
status. See [authorization.md](authorization.md).

## Examples

### Using curl
```bash
# Text mode (default)
curl -X PUT \
  -H "Content-Type: application/octet-stream" \
  --data-binary @mydata.txt \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.TEST.DATA

# Binary mode
curl -X PUT \
  -H "X-IBM-Data-Type: binary" \
  --data-binary @upload.xmi \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.LOAD.XMI
```

### Using Zowe CLI
```bash
zowe files upload ftds mydata.txt "MIKE.TEST.DATA"
zowe files upload ftds upload.xmi "MIKE.LOAD.XMI" -b
```
