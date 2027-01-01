# USS/UFS handlers -- patterns and mappings

Moved verbatim from `CLAUDE.md` on 2026-10-19; `CLAUDE.md` keeps the rules every session needs and points here.

Read before working on `ussapi.c`. The design is `uss-spec.md`; the codepage rule is in `CLAUDE.md` (**Codepage Override**).

## USS/UFS Endpoints

> **Spec:** `internals/uss-spec.md` — the authoritative architecture and design document.
> **Status:** Phase 1 complete (Issues #77–#89). chtag utility implemented (#106).

### Architecture

- All USS handlers live in `ussapi.c` / `ussapi.h`
- UFS session lifecycle: HTTPD-managed via `http_get_ufs()` — no `ufsnew()`/`ufsfree()` in mvsMF
- ESTAE recovery for UFS: handled by HTTPD's worker ESTAE (not mvsMF)
- Route pattern `{*filepath}` captures entire remaining path including `/` characters
- PUT to /fs/ dispatches by Content-Type: application/json → USS utilities handler, else → file write
- chtag utility: `list` returns "untagged" stub, `set`/`remove` are accepted no-ops
- libufs/ufsd dependency is managed via mbt (mbt.toml)

### Handler Naming Convention and ASM Labels

- `ussListHandler`    — GET    /zosmf/restfiles/fs?path=         — asm("UAPI0001")
- `ussGetHandler`     — GET    /zosmf/restfiles/fs/{*filepath}   — asm("UAPI0002")
- `ussPutHandler`     — PUT    /zosmf/restfiles/fs/{*filepath}   — asm("UAPI0003")
- `ussCreateHandler`  — POST   /zosmf/restfiles/fs/{*filepath}   — asm("UAPI0004")
- `ussDeleteHandler`  — DELETE /zosmf/restfiles/fs/{*filepath}   — asm("UAPI0005")

### Encoding Rules (CRITICAL)

> Read **Codepage Override** above first. USS is **IBM-1047**, not CP037 —
> `httpx->xlate_1047`. Using the dataset table here corrupts `[ ] ^ ! ¬` silently.

- UFSD stores RAW BYTES — no encoding transformation
- Convention: files stored in EBCDIC (so MVS programs can read them)
- ussPutHandler (text mode): ASCII→EBCDIC via `http_xlate(..., cp->atoe)` BEFORE ufs_fwrite()
- ussGetHandler (text mode): EBCDIC→ASCII via `http_xlate(..., cp->etoa)` AFTER ufs_fread()
- `cp` comes from `uss_data_type()`: `xlate_1047` by default, `xlate_cp037` for
  `X-IBM-Data-Type: text;fileEncoding=IBM-037` (#393)
- Binary mode: NO conversion, pass bytes through
- X-IBM-Data-Type is parsed by `parse_data_type()` (`src/datatype.c`, shared
  with the data set API): "text" (default) or "binary", any case, parameters
  allowed; "record" is answered 400 like the reference

### UFS Session Pattern (use in EVERY handler)

Use `uss_get_ufs()` which calls `http_get_ufs()` (HTTPD-managed, lazy init per connection) and sets the session owner via `ufs_setuser()` from the ACEE. UFSD checks every call against that user (#607), so a failed `ufs_setuser()` ends the request: any non-zero return code, and a request without a user, answers 500 category 10 with `MVSMF302E`, and an unreachable UFSD answers 503. `http_get_ufs()` of HTTPD 4.7.0 sets the same user first, so a refusal by UFSD normally ends there: it returns NULL, HTTPD writes `HTTPD046E` (once per start) and the client gets 503. `MVSMF302E` needs the second call to fail after the first one succeeded. The step is `uss_set_identity()` (`src/ussident.c`, host test `TSTUSSID`):

```c
int ussXxxHandler(Session *session) {
    UFS *ufs = uss_get_ufs(session);
    if (!ufs) return -1;  // 503 or 500 already sent

    /* ... handler logic ... */

    // NO ufsfree — HTTPD manages the UFS session lifecycle
    return rc;
}
```

### Error Code Mapping (UFSD_RC_* → HTTP)

Use the `ufsd_rc_to_http()`, `ufsd_rc_to_category()`, and `ufsd_rc_message()` mapping functions
in `src/ussrc.c`. ALWAYS call `sendErrorResponse()` with the mapped values.

**Note:** the table below is correct as it stands — see **HTTP Status Codes**
above. EXIST/NOTEMPTY map to 400 and NOSPACE/NOINODES to 500 not because httpd
lacks 409/507 (it has both), but because the z/OSMF status list does not contain
them. Same for NAMETOOLONG → 400, and since #248 every handler agrees with it:
the 414s that used to sit in `ussGetHandler` and `ussPutHandler` are gone, as is
the 501 for an unsupported USS utility (now 400 — the service offers one
utility, so naming another is an incorrect parameter).

**201 for a created resource is correct** (`dsapi.c:2597`, `ussapi.c:960`),
even though it is absent from the enumerated list. Measured against a real
z/OSMF: `POST /zosmf/restfiles/ds/<new PDS>` answers **201** with an empty body.
The list bounds which codes are permitted, it does not mandate one per
condition — see **Checking behaviour against a real z/OSMF**.

**`UFSD_RC_ROFS → 400` since #250.** It used to be 403, the last row outside the
list. It could not be settled by measurement — a read-only file system is a UFSD
condition and the reference has no equivalent state to provoke — so it was
decided together with the 410 that used to come back for purged spool output,
and both followed the list rather than becoming sanctioned exceptions. Category
4 still separates it. The row is reachable: a UFSD mount is read-only unless
`MODE=RW` is given (`ufsd#cmd.c`, `ufsd#cfg.c`), and every write on it (mkdir,
rmdir, remove, open for write, write) answers 68 from `ufsd_check_write()`
(`ufsd#fil.c`). That function also answers 72 (`UFSD_RC_EACCES`) when the session
owner is not the owner of a RW mount; that is a refused access and has its own
row below. The table lives in `src/ussrc.c`, so that the host test `TSTUSSRC`
checks it against the constants of `ufsdrc.h`.

| UFSD RC | Constant | HTTP | Category | Description |
|---------|----------|------|----------|-------------|
| 0  | UFSD_RC_OK       | 200 | —  | Success |
| 28 | UFSD_RC_NOFILE   | 404 | 6  | Not found |
| 32 | UFSD_RC_EXIST    | 400 | 4  | Already exists |
| 36 | UFSD_RC_NOTDIR   | 400 | 2  | Not a directory |
| 40 | UFSD_RC_ISDIR    | 400 | 2  | Is a directory |
| 44 | UFSD_RC_NOSPACE  | 500 | 8  | No space left |
| 48 | UFSD_RC_NOINODES | 500 | 8  | No inodes available |
| 52 | UFSD_RC_IO       | 500 | 10 | I/O error |
| 56 | UFSD_RC_BADFD    | 500 | 10 | Bad file descriptor |
| 60 | UFSD_RC_NOTEMPTY | 400 | 4  | Directory not empty |
| 64 | UFSD_RC_NAMETOOLONG | 400 | 2 | Path name too long |
| 68 | UFSD_RC_ROFS     | 400 | 4  | Read-only file system |
| 72 | UFSD_RC_EACCES   | 500 | 4  | Permission denied |
| 76 | UFSD_RC_LOOP     | 400 | 2  | Too many levels of symbolic links |
| 80 | UFSD_RC_XDEV     | 400 | 2  | Not the same file system |
| 84 | UFSD_RC_PERM     | 500 | 4  | Operation not permitted |
| 88 | UFSD_RC_MLINK    | 500 | 8  | Too many links |
| 92 | UFSD_RC_BUSY     | 400 | 4  | Resource is in use |
| 96 | UFSD_RC_WOULDBLOCK | 503 | 8 | Resource is locked |

Why a refused access is 500 category 4 is written above the table in
`src/ussrc.c`: it is what a data set the caller may not open answers (#228),
measured for data sets, not for USS files.

### I/O Pattern for File Read

`send_all()` does not translate — convert the payload before handing it over,
and never reach past it to `http_send()` (see **Sending**).
`uss_data_type()` derives the mode and the table from the `X-IBM-Data-Type`
header, and answers the request itself (unsupported encoding, `record`) when
it returns non-zero.

The loop is `uss_stream_file()` (`src/ussread.c`, header `include/ussread.h`),
a TU of its own so `TSTUSSRD` (`test/host/tstussrd.c`) drives the real one on
the host; `ussapi.c` injects `ufs_fread`, `send_all`, `http_xlate` and the
error probe through `USS_READ_OPS`. The handler's part:

```c
USS_GET_CTX ctx = { session, fp, cp };
int         read_rc = 0;

rc = uss_stream_file(&ctx,
    (data_type == DATA_TYPE_TEXT) ? &uss_get_ops : &uss_get_ops_binary,
    (unsigned char *)buf, sizeof(buf), &read_rc);

if (read_rc != 0) {                     /* the read failed, not the send */
    wtof(MSG_USS_READ_ERROR, abspath, read_rc);
    abort_response(session);
    rc = -1;
}
```

**`ufs_fread()` returns 0 for a failed read exactly as for the end of the
file** (#423). Only the handle's state tells them apart, so every loop over it
has to look afterwards -- `uss_etag()` does, and so does the GET since #423.
The probe (`uss_get_failed()`) treats a loop that ended *without* `ufs_feof()`
as a failure as well as one with `ufs_ferror()`: libufs sets the error flag
with whatever rc the request block holds, and `ufs_ferror()` returns that rc,
so a flag set with rc 0 would read as "no error". The loop ending anywhere but
at the end of the file is a failure either way. The code reported is `fp->error`, or `UFSD_RC_IO` when
there is none. Measured with UFSD stopped under a running download:
`fp->error` is `-1` (the SSI request failed), so `MVSMF301E ... RC=-1`.

What "visibly aborted" means once the headers are out: the 200 cannot be taken
back, so `abort_response()` (`common.c`) clears `chunked` and `keepalive` and
marks the client done. httpd then does not write the chunk terminator
(`0\r\n\r\n`) and closes the socket in the middle of the body; curl exits 18
("transfer closed with outstanding read data remaining"). A send that fails
goes through the same `abort_response()` inside `send_all()`, so the
handler does not repeat it for that case. The bytes read *before* the failure were already sent; the client has a prefix of the file
and an error, never a prefix that looks like the file. Operator side:
`MVSMF301E` (`docs/messages.md`). Nothing on the wire is sent after the abort,
so there is no error body -- the status line said 200 a moment ago.

### Stat of a single file (`GET /zosmf/restfiles/fs?path=<file>`)

When `ufs_diropen()` of the path fails because the path is no directory
(`uss_list_as_file()`: NOTDIR, NOFILE or no return code), `uss_stat_file()` is
asked; any other failure is answered from the table above. UFSD checks the type
before the permission, so a directory the caller may not read answers EACCES
and is refused, where it used to be listed as one item describing itself
(#607). `uss_stat_file()` answers one list item
from **one `ufs_stat()` of the whole path** (#596). It used to open the parent,
scan it for the name and keep the name in `char filename[60]`, the size of a
UFSD 1.x directory entry: a name of 60 characters or more was refused with
400 "Filename too long" although the file existed. The name has no limit of its
own now; the path's 255 characters are the limit, and UFSD 2.0 names go up to
255. What the stat's answer means is decided in `uss_stat_path()`
(`src/ussstat.c`), driven by `test/host/tstussst.c`:

| Case | Answer |
|---|---|
| no slash, or a slash at the end | 404, category 6, "Path not found" (UFSD is not asked) |
| 256 characters or more | 400, category 2, "Path too long" (UFSD is not asked) |
| `UFSD_RC_OK` | 200, one item |
| `UFSD_RC_NOFILE`, `UFSD_RC_NOTDIR` | 404, category 6, "File not found" |
| any other code, and `-1` (the request never went out) | the table above (`ufsd_rc_to_http()`): 500, category 10 unless the table names it; `-1` is read as `UFSD_RC_IO` |

A missing parent used to be "Path not found" and a missing entry "File not
found"; `ufs_stat()` cannot tell them apart, so both are "File not found".
`ufs_stat()` follows a symbolic link in the last component (UFSD 2.0), where the
parent scan listed the link itself; `ufs_lstat()` exists only from UFSD 2.0 on,
so that difference is for the day the dependency moves there.

### I/O Pattern for File Write

```c
char         *body = NULL;
size_t        body_len = 0;
int           data_type;
const HTTPCP *cp = NULL;

/* Before the body is read and before the truncating "w" open */
if ((rc = uss_data_type(session, &data_type, &cp)) != 0) {
    return rc < 0 ? rc : 0;
}

// Supports Content-Length and Transfer-Encoding: chunked
if (read_request_content(session, &body, &body_len) < 0) {
    return sendErrorResponse(session, 400, ...);
}

if (data_type == DATA_TYPE_TEXT) {
    /* ASCII -> EBCDIC: IBM-1047 unless fileEncoding said CP037 */
    http_xlate((unsigned char *)body, (int)body_len, cp->atoe);
}

UFSFILE *fp = ufs_fopen(ufs, filepath, "w");
if (!fp) { /* handle error */ }
ufs_fwrite(body, 1, (UINT32)body_len, fp);
ufs_fclose(&fp);
free(body);
```

### Recursive Delete

`DELETE` with `X-IBM-Option: recursive` runs `uss_delete_tree()`
(`src/ussrdel.c`, header `include/ussrdel.h`, host test `TSTUSSDL`). The walk is
its own TU, with the libufs calls injected through `USS_DEL_OPS`, so the host
test drives the real one; `ussapi.c` supplies the services (`uss_del_*`).

- **Only the target is named by its path** (`ufs_ldiropen()`, at the end
  `ufs_rmdir()`). Below it every entry is named by the open directory that holds
  it and its name (`ufs_diropenat()`, `ufs_removeat()`, `ufs_rmdirat()`).
  **Do not build a child path**: UFSD resolves a path again on every call, while
  an open directory stays the same directory when it is renamed.
- The calls need libufs and UFSD 2.1.0. An older UFSD answers the first one,
  the open of the target, with `UFSD_RC_NOTIMPL`: 500 "Recursive delete needs
  UFSD 2.1.0 or later", nothing removed. **There is no fallback** to calls by
  path, `ufs_lstat()` and then remove included.
- **The tree is gone through twice** (#746): the first pass reads and changes
  nothing, the second removes. A mount point, a tree that is too deep and a
  directory that cannot be opened therefore end the delete with nothing gone.
  Skipping a mount point instead would leave the tree half removed.
- The second pass stops at the first failure and returns that UFSD return code,
  which `uss_del_failed()` maps. An entry that is no longer what the listing said
  fails like any other and is not looked at a second time. What was removed
  before stays removed: the delete is not atomic.
- A file system mounted below the target is not entered: `ufs_diropenat()`
  answers `UFSD_RC_XDEV` there (400 "A file system is mounted below the
  directory"), before it asks for the read right.
- **The target itself as a mount point** (400 "The directory is a mount point",
  `USS_DEL_MOUNTPOINT`) is seen in two places. UFSD refuses `ufs_remove()` of a
  file system's root with INVALID, not ISDIR, so the handler asks
  `uss_delete_is_mount()` (`ufs_stat()`, inode 2) before it answers that
  failure. The walk looks at the inode of the "." entry on the handle it opened,
  which libufs returns first, so a target that leads to a root by another way is
  refused too.
- **Depth:** `USS_DEL_MAX_DEPTH` (24), the target counted; a deeper tree stops
  with `USS_DEL_TOODEEP` (400). The limit is there for the handles, not for the
  stack: every level holds its directory open until the levels below are done,
  and UFSD has 256 open files for the whole system and 64 per session
  (`UFSD_MAX_GFILES`, `UFSD_MAX_FD`). With the 9 workers HTTPD starts by
  default, 9 x 24 = 216 leaves 40 for others. A higher `MAXTASK` voids that
  sum.
- The 255 characters of a request path do not limit the paths inside a tree.
- A listing cannot fail half way: libufs reads the whole directory when it is
  opened, and a failed read fails the open.
- The first pass steps over a directory that may not be read; the second cannot
  list it either.
- A directory that may not be read (EACCES on open) is removed with
  `ufs_rmdirat()`, the target with `ufs_rmdir()`, so an empty one goes (#607).
  If that fails, EACCES is returned.
- A target whose last part is `.` or `..` is refused before anything is done
  (`uss_del_dot_target()`). HTTPD refuses such a path before that.

### The create "mode"

`uss_body_mode()` (`src/ussmode.c`, header `include/ussmode.h`, host test
`TSTUSSMD`) reads the `mode` of a create and tells three cases apart: none,
readable, unreadable (#731). It does not go through
`uss_extract_json_string()`, which answers a missing key and a value that is no
string alike and cuts a long value to the buffer.

### File Create

`POST` with `{"type":"file"}` runs `uss_create_file()` (`src/ussmkfil.c`, header
`include/ussmkfil.h`, host test `TSTUSSMK`). The libufs calls are injected
through `USS_MKFIL_OPS` (`uss_mk_*` in `ussapi.c`), so the host test drives the
real decision against a scripted libufs 1.x and 2.0 (#599).

- `ufs_fopen()` returns NULL **without storing a code** when its request does
  not fit one 256-byte block: the open request carries a 4-byte mode ahead of
  the path, so libufs 1.x never sends a path of 252 characters or more; 2.0
  sends a longer path in a short form and fails from 256. `ufs_last_rc()` then
  holds what an earlier call left, usually 0, and `ufsd_rc_to_http(0)` is
  `200` "Success". That was the `200 {"rc":8,"category":10,"message":"Success"}`
  with no file. `ufs_mkdir()` has no mode and takes 255.
- The existence check is a `ufs_stat()` of the whole path (255 characters, in
  both libufs generations), not an open of "r": a file or a directory of that
  name is `400` "File or directory already exists".
- The parent directory is stat'ed before the open. It is needed anyway, and a
  `ufs_stat()` that succeeds leaves the library at 0, so a NULL from the open
  with 0 means "never sent": a path over 251 characters is answered `400`
  "Path name too long" (`category` 2), anything shorter `500` (I/O). A stale
  code from an earlier call can no longer pass for the open's answer.
- `uss_create_file()` never reports a failure with the code 0; a failed create
  has a status of 4xx or 5xx.
- `ussPutHandler` still reads `ufs_last_rc()` through `uss_open_rc()` for the
  same NULL, which maps a 0 to `404` rather than success (#269).

### File Size Limit

- Max file size: 16 direct + one single-indirect block, `(16 + blksize/4) × blksize`
  = 1040 blocks, 4,259,840 bytes (4.06 MB) at BLKSIZE=4096 -- every released UFSD
  (`blk_resolve`/`blk_alloc_at` in ufsd `src/ufsd#fil.c`); double/triple indirect
  are not implemented
- ufs_fwrite beyond it → UFSD_RC_NOSPACE → HTTP 500, category 8; the "w" open has
  already truncated the file and the part that fit stays
- mvsMF adds no file-size limit: GET streams 4 KB (`USS_READ_BUFSZ`) until EOF;
  PUT holds the whole body in one buffer of its Content-Length (413 from 16 MB,
  500 category 7 when the storage is not there), libufs splits the write into
  4 KB requests


### Testing Requirements (when implemented)

- Every handler needs matching curl test in tests/curl-uss.sh
- Every handler needs matching Zowe CLI test in tests/zowe-uss.sh
- Error paths MUST be tested (UFSD not running → 503, non-existent → 404, etc.)
