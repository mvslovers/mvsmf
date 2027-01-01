# PUT /zosmf/restfiles/fs/{filepath} — Write File

Writes content to a USS file. Creates the file if it does not exist.

## Request

```
PUT /zosmf/restfiles/fs/{filepath}
```

### Path Parameters

| Parameter  | Description |
|------------|-------------|
| `filepath` | Absolute path to the file (wildcard capture, includes `/`); a literal `%` is sent as `%25` and a literal `+` as `%2B`, see [Names in the URL](../README.md#names-in-the-url-are-percent-encoded-once) |

### Headers

| Header            | Required | Default | Description |
|-------------------|----------|---------|-------------|
| `Content-Length`     | Yes      | —       | Size of the request body in bytes |
| `X-IBM-Data-Type`    | No       | `text`  | `text`, `text;fileEncoding=IBM-037`, or `binary` (any case, parameters allowed); `record` is refused 400 — see [Encoding](#encoding) |
| `Content-Type`       | No       | —       | If `application/json`, dispatches to the USS utilities handler |
| `If-Match`           | No       | —       | An `ETag` from an earlier read. The write proceeds only if the file still matches it; otherwise **412** and nothing is written |
| `X-IBM-Return-Etag`  | No       | —       | `true` returns the `ETag` of the file as it stands after the write |

### Body

Raw file content to write.

## Encoding

- **Text mode (default):** Request body is converted from ASCII to EBCDIC
  before writing to UFS: IBM-1047 by default, CP037 with
  `X-IBM-Data-Type: text;fileEncoding=IBM-037`. Same rules as on a read, see
  [get.md](get.md#encoding)
- **Binary mode:** Raw bytes written with no conversion

## Response

### Success (204 No Content)

No response body. Carries an `ETag` header when `X-IBM-Return-Etag: true` was
sent.

### Content-Type Dispatch

| Content-Type        | Behavior |
|---------------------|----------|
| `application/json`  | Dispatches to USS utilities handler (see below) |
| Everything else     | Writes file content |

## USS Utilities (Content-Type: application/json)

When the request Content-Type is `application/json`, the body is parsed as a
utility request. The `"request"` field determines which utility to invoke.

### chtag — File Tag Operations

```json
{"request": "chtag", "action": "list|set|remove"}
```

| Action   | Behavior |
|----------|----------|
| `list`   | Returns `{"stdout":["- untagged    T=off <filepath>"]}` (UFSD has no file tagging) |
| `set`    | Accepted as no-op (200, no body) |
| `remove` | Accepted as no-op (200, no body) |

All other utility requests return **400 Bad Request**: the service offers
exactly one utility, so naming another is an incorrect parameter, and 501 is
not one of the statuses z/OSMF uses (issue #248).

## Conditional writes (If-Match)

Without `If-Match`, a PUT is last-write-wins: two clients editing the same file
both get 204 and the later save silently discards the earlier one. Nothing in
the response distinguishes that from a clean save.

`If-Match` closes that hole. Read the file with `X-IBM-Return-Etag: true`, keep
the `ETag`, and send it back when saving. The handler re-reads the file and
compares before opening it for output; on a mismatch it answers **412
Precondition Failed** and writes nothing.

- **Take the next `If-Match` from the PUT response**, not from the value you
  sent. The ETag in the PUT response is computed by re-reading the file after
  the write, and is the one the next `If-Match` must carry. Reusing the
  pre-save stamp fails.
- **Accepted forms**: bare (`If-Match: 3F5C…`), quoted (`"3F5C…"`), weak
  (`W/"3F5C…"`), and comma-separated lists of those. Comparison is
  case-insensitive.
- **`If-Match: *`** asserts only that the file exists.
- Without `If-Match` nothing changes; existing clients are unaffected.

### What a missing path answers

A PUT creates the file if it is not there, so there is no 404 to compete with:
when `If-Match` (including `*`) names a path that does not exist, the
precondition has failed and the answer is **412** — nothing is created. This is
the opposite ordering from a GET, where a missing path is **404** before any
conditional header is looked at, because the more specific answer wins.

A path that *is* a directory answers exactly as it would without `If-Match`:
**400** (`UFSD_RC_ISDIR`). Adding a precondition does not change how a non-file
path is reported. It was 404 on both sides until issue #269 — `ufs_fopen()`
returns NULL for a directory in either mode, and the diagnosis has to be read
off the UFS session rather than off the (absent) file handle.

## Error Responses

| Status | Condition |
|--------|-----------|
| 400    | Missing filepath, invalid utility request, or the path is a directory |
| 400    | Read-only file system |
| 400    | `X-IBM-Data-Type: record` (`category` 1, `reason` 12); nothing is written |
| 404    | Parent directory not found |
| 412    | `If-Match` was supplied and the file no longer matches it — including a file that no longer exists |
| 400    | Path name too long |
| 500    | Permission denied (`category` 4), see [Identity and permissions](../README.md#identity-and-permissions) |
| 500    | No space left on device (an empty or incomplete file can stay behind, see [Full File System](#full-file-system)) or I/O error |
| 500    | `fileEncoding` names a code page other than IBM-037 or IBM-1047 (`category` 16, `rc` 121); nothing is written |
| 400    | Unsupported USS utility (Content-Type: application/json with unknown request) |
| 400    | The body could not be read: a malformed `Content-Length`, or a client that stopped sending or sends too slowly (see [Slow uploads](../README.md#slow-uploads)) |
| 413    | File contents of 16 MB or more -- more than 24-bit storage can hold -- or a utility request longer than 65536 bytes (see [Request body size](../README.md#request-body-size)) |
| 500    | No storage for the request body (`category` 7, `rc` 16). The body is read to its end first, so the answer reaches the client (#412) |
| 503    | UFSD not reachable or a different level |

### A file that may not be read

`If-Match` needs the current content of the file. A caller without read
permission gets **412** for a request with `If-Match`, and nothing is written.

## Full File System

A write that finds no free space is answered **500** "No space left on device"
(`category` 8). The file has already been opened for output at that point:

- The previous content is gone.
- The file holds the bytes that fitted. **It can be empty**, also when it is a
  new file.
- mvsMF does not remove it. A file that exists is therefore no proof that an
  upload succeeded; the status is.
- The answer carries no `ETag`. With `If-Match`, a retry with the `ETag` from
  before a file that had content answers **412**.

The client frees space and sends the whole content again, or deletes the file.
Deleting it frees only the space that it holds itself, and the previous content
may not fit any more while the file system is full.

## Max File Size

UFSD 2.x limits a file by the free space of its file system, and to less than
4 GB. A write through mvsMF is limited by the request body:

mvsMF itself reads the whole request body into one buffer of the
`Content-Length` before writing it, so a large upload needs that much
contiguous storage in the HTTPD region; a body that does not fit is
answered 500 (`category` 7, `rc` 16), and one of 16 MB or more is
answered 413 (see Error Responses). The write to UFSD is split into
pieces by the UFS client library and has no limit of its own.

## Examples

### Write a text file with curl

```bash
curl -X PUT -u IBMUSER:sys1 \
  -H "Content-Length: 12" \
  -d "Hello World!" \
  "http://mvs:1080/zosmf/restfiles/fs/home/ibmuser/hello.txt"
```

### Write a binary file with curl

```bash
curl -X PUT -u IBMUSER:sys1 \
  -H "X-IBM-Data-Type: binary" \
  -H "Content-Length: 4" \
  --data-binary $'\x00\x01\x02\x03' \
  "http://mvs:1080/zosmf/restfiles/fs/home/ibmuser/data.bin"
```

### Write a file with Zowe CLI

```bash
echo "Hello World!" | zowe files upload stdin-to-uf "/home/ibmuser/hello.txt"
```

### Save a file conditionally with curl

```bash
# Read, keeping the stamp
ETAG=$(curl -s -o hello.txt -D - -u IBMUSER:sys1 \
  -H "X-IBM-Return-Etag: true" \
  "http://mvs:1080/zosmf/restfiles/fs/home/ibmuser/hello.txt" \
  | grep -i '^ETag:' | tr -d '\r' | sed 's/^[^ ]* //')

# Save it back only if nobody else changed it in the meantime
curl -X PUT -u IBMUSER:sys1 \
  -H "If-Match: ${ETAG}" \
  -H "X-IBM-Return-Etag: true" \
  --data-binary @hello.txt \
  "http://mvs:1080/zosmf/restfiles/fs/home/ibmuser/hello.txt"
# -> 204 and a new ETag, or 412 if the file changed in the meantime
```

### Query file tag with curl (chtag utility)

```bash
curl -X PUT -u IBMUSER:sys1 \
  -H "Content-Type: application/json" \
  -d '{"request":"chtag","action":"list"}' \
  "http://mvs:1080/zosmf/restfiles/fs/home/ibmuser/hello.txt"
```

## Limitations vs Real z/OSMF

- No `Transfer-Encoding: chunked` on response (request chunked encoding is supported)
- USS utilities limited to `chtag` — `chmod`, `chown`, `extattr` return 400

## Handler

- Function: `ussPutHandler`
- Source: `src/ussapi.c`
- ASM label: `UAPI0003`
