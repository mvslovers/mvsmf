# DELETE /zosmf/restfiles/fs/{filepath} — Delete File or Directory

Deletes a file or directory from the UFS filesystem.

## Request

```
DELETE /zosmf/restfiles/fs/{filepath}
```

### Path Parameters

| Parameter  | Description |
|------------|-------------|
| `filepath` | Absolute path to the file or directory (wildcard capture, includes `/`); a literal `%` is sent as `%25` and a literal `+` as `%2B`, see [Names in the URL](../README.md#names-in-the-url-are-percent-encoded-once) |

### Headers

| Header         | Required | Default | Description |
|----------------|----------|---------|-------------|
| `X-IBM-Option` | No       | —       | Set to `recursive` to delete non-empty directories |

## Behavior

1. A path whose last part is `.` or `..` is never deleted. HTTPD refuses a
   path with such a part, or with `//`, with 400 `Bad Request` (plain text, not
   a JSON error report) before mvsMF sees it, percent-encoded or not; mvsMF
   checks the last part again before it does anything
2. Tries `ufs_remove()` first (works for regular files)
3. If the target is a directory (UFSD_RC_ISDIR):
   - Without `X-IBM-Option: recursive`: calls `ufs_rmdir()` (fails if not empty)
   - With `X-IBM-Option: recursive`: removes the directory and everything
     below it, depth-first, see [Recursive delete](#recursive-delete)

## Recursive delete

**Needs UFSD 2.1.0 or a later 2.x level.** With an older UFSD the request
answers 500 "Recursive delete needs UFSD 2.1.0 or later" and deletes nothing.
This is every `X-IBM-Option: recursive` request for a directory, an empty one
included. Without the option, and for a file with it, the older UFSD is enough.

- A link inside the tree is removed itself; what it names stays
- A directory the caller may not read is removed when it is empty; with
  entries in it the delete stops there with "Permission denied"
- **Depth:** at most 24 directory levels, the directory of the request counted.
  A deeper tree stops the delete with 400 "Directory tree is too deep for a
  recursive delete". Delete a subtree first, then the rest. The paths in a tree
  may be longer than the 255 characters a request path can have. With more than
  10 HTTPD worker tasks (`MAXTASK`), many deep recursive deletes at the same
  time can use up the files and directories UFSD can keep open; other requests
  may fail until they finish
- **Mounted file systems:** a file system mounted on a directory below the
  target is not entered. The delete stops there with 400 "A file system is
  mounted below the directory" and nothing on that file system is deleted
- **A delete that stops is partial.** It stops at the first failure; what was
  removed before stays removed. This includes an entry that another user of the
  file system removed, renamed or replaced in the meantime

## Response

### Success (204 No Content)

No response body.

## Error Responses

| Status | Condition |
|--------|-----------|
| 400    | Missing filepath, path too long, or directory not empty without recursive |
| 400    | A `.` or `..` part or `//` in the path (answered by HTTPD) |
| 400    | Recursive: tree deeper than 24 directory levels, or a file system mounted below the directory |
| 404    | File or directory not found |
| 400    | Read-only file system |
| 500    | Permission denied (`category` 4), see [Identity and permissions](../README.md#identity-and-permissions) |
| 500    | The path is a mount point (`Unknown UFSD error`, `category` 10), with or without `recursive`; nothing is deleted |
| 500    | Recursive delete with a UFSD before 2.1.0 |
| 500    | I/O error or other server error |
| 503    | UFSD not reachable or a different level |

## Examples

### Delete a file with curl

```bash
curl -X DELETE -u IBMUSER:sys1 \
  "http://mvs:1080/zosmf/restfiles/fs/home/ibmuser/myfile.txt"
```

### Delete a directory recursively with curl

```bash
curl -X DELETE -u IBMUSER:sys1 \
  -H "X-IBM-Option: recursive" \
  "http://mvs:1080/zosmf/restfiles/fs/home/ibmuser/mydir"
```

### Delete with Zowe CLI

```bash
zowe files delete uf "/home/ibmuser/myfile.txt"
```

## Limitations vs Real z/OSMF

- Only `recursive` is supported for `X-IBM-Option` (no other options)
- A symbolic link is removed itself, never its target

## Handler

- Function: `ussDeleteHandler`
- Source: `src/ussapi.c`
- ASM label: `UAPI0005`
