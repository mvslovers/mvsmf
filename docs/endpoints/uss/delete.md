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

1. Tries `ufs_remove()` first (works for regular files)
2. If the target is a directory (UFSD_RC_ISDIR):
   - Without `X-IBM-Option: recursive`: calls `ufs_rmdir()` (fails if not empty)
   - With `X-IBM-Option: recursive`: walks the directory tree depth-first,
     removing all files and subdirectories before removing the directory itself.
     A path inside the tree of 256 characters or more stops the delete with
     400 "Path name too long"; nothing is done to that entry, and what was
     removed before it stays removed. A directory the caller may not read is
     removed when it is empty; with entries in it the delete stops there with
     "Permission denied". The walk does not stop at a mount point below the
     directory: it deletes what the caller may delete in the mounted file
     system, and then fails at the mount point itself (500 "Unknown UFSD
     error")

## Response

### Success (204 No Content)

No response body.

## Error Responses

| Status | Condition |
|--------|-----------|
| 400    | Missing filepath, path too long, or directory not empty without recursive |
| 404    | File or directory not found |
| 400    | Read-only file system |
| 500    | Permission denied (`category` 4), see [Identity and permissions](../README.md#identity-and-permissions) |
| 500    | The path is a mount point (`Unknown UFSD error`, `category` 10), with or without `recursive`; nothing is deleted |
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
