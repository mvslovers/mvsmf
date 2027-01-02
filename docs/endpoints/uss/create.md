# POST /zosmf/restfiles/fs/{filepath} — Create File or Directory

Creates a new file or directory at the specified USS path.

## Request

```
POST /zosmf/restfiles/fs/{filepath}
```

### Path Parameters

| Parameter  | Description |
|------------|-------------|
| `filepath` | Absolute path to the file or directory to create (wildcard capture, includes `/`); a literal `%` is sent as `%25` and a literal `+` as `%2B`, see [Names in the URL](../README.md#names-in-the-url-are-percent-encoded-once) |

### Headers

| Header         | Required | Default            | Description |
|----------------|----------|--------------------|-------------|
| `Content-Type` | Yes      | `application/json` | Must be `application/json` |

### Body (JSON)

```json
{
  "type": "file",
  "mode": "rw-r--r--"
}
```

| Field  | Required | Default     | Description |
|--------|----------|-------------|-------------|
| `type` | Yes      | —           | `file`, `directory`, or `dir` |
| `mode` | No       | file `rw-r--r--`, directory `rwxr-xr-x` | Unix permission string, for example `rw-------`: nine characters, see [Behavior](#behavior). Any other value is refused (`400`). With a `mode`, the path is at most 251 characters |

## Behavior

- **`type: "file"`**: Creates an empty file via `ufs_fopen("w")` + `ufs_fclose()`. Returns 400 if an entry of that name already exists, a file or a directory (does not truncate).
- **Path length**: the whole path, with the leading `/`, is at most 255 characters, for a file and a directory alike; 256 or more is `400` "Path name too long". The answer is never `2xx` without a file.
- **Path length with a `mode`**: a request that sends a `mode` takes a path of at most 251 characters. 252 to 255 characters are `400` "Path name too long to set a mode", and nothing is created. Without `mode` the same path is created with the default permissions. The permissions cannot be changed afterwards either: UFSD has no room for them next to a path of that length.
- **`type: "directory"` or `"dir"`**: Creates a directory via `ufs_mkdir()`. Returns 400 if the directory already exists.
- **`mode`**: Parsed as a Unix permission string (`rwxr-xr-x` → octal 0755) and applied to what is created. The value is a JSON string of exactly nine characters, three for the owner, three for the group, three for others; each three are `r` or `-`, `w` or `-`, `x` or `-`, in that order. The letters count in either case: `RWXRW-RW-` is the same as `rwxrw-rw-`.
- **A body that arrives in pieces**: see [Error Responses](#error-responses). With a `Content-Type`, HTTPD reads a body of up to 3999 bytes itself, once, and hands mvsMF what had arrived by then (mvslovers/httpd#634). If that is less than the `Content-Length`, the request is `400` "The request body is shorter than the Content-Length" and nothing is created. mvsMF first reads the rest and discards it; a client that does not send it is answered after about 10 seconds, one that only dribbles it after about 30 seconds (see [Slow uploads](../README.md#slow-uploads)). The same request sent again usually arrives in one piece. A request without a `Content-Type` is read by mvsMF to its declared length and is not affected.
- **An unreadable `mode`**: a `mode` that is not such a string is `400` "Invalid 'mode': must be a permission string like 'rwxr-xr-x'" (`category` 2), and nothing is created. That includes octal digits (`"0600"`), a leading file type (`"drwx------"`), blanks, a letter at a wrong position, `s` or `t`, a number and `null`. To get the default permissions, leave `mode` out.

## Response

### Success (201 Created)

No response body.

## Error Responses

| Status | Condition |
|--------|-----------|
| 400    | Missing filepath, missing or invalid `type`, file/directory already exists, path too long (`category` 2), a `mode` that cannot be read (`category` 2), a `mode` with a path of more than 251 characters (`category` 2), a path that runs through a file, or a body shorter than its `Content-Length` (`category` 2), see [Behavior](#behavior) |
| 404    | Parent directory not found |
| 413    | Body longer than 65536 bytes (see [Request body size](../README.md#request-body-size)) |
| 500    | Permission denied (`category` 4), see [Identity and permissions](../README.md#identity-and-permissions) |
| 500    | No storage for the request body (`category` 7, `rc` 16). The body is read to its end first, so the answer reaches the client (#412) |
| 500    | No space left on device (`category` 8): a directory on a full file system; nothing is created |
| 503    | UFSD not reachable or a different level |

A full file system still takes `type: "file"` (an empty file needs no data
block) and answers 201. The upload into it can then fail, see
[Full File System](put.md#full-file-system).

## Examples

### Create a directory with curl

```bash
curl -X POST -u IBMUSER:sys1 \
  -H "Content-Type: application/json" \
  -d '{"type":"directory","mode":"rwxr-xr-x"}' \
  "http://mvs:1080/zosmf/restfiles/fs/home/ibmuser/mydir"
```

### Create a file with curl

```bash
curl -X POST -u IBMUSER:sys1 \
  -H "Content-Type: application/json" \
  -d '{"type":"file","mode":"rw-r--r--"}' \
  "http://mvs:1080/zosmf/restfiles/fs/home/ibmuser/myfile.txt"
```

### Create a directory with Zowe CLI

```bash
zowe zos-uss issue ssh "mkdir /home/ibmuser/mydir"
```

> **Note:** Zowe CLI does not have a direct `zos-files create uss-file` command.
> The closest equivalent is `zowe zos-uss issue ssh` with a mkdir/touch command,
> or using the API directly via `zowe zos-files invoke rest-api`.

## Limitations vs Real z/OSMF

- The `mode` field accepts only symbolic permission strings (`rwxr-xr-x`), not octal values, and no set-user-ID or sticky letters
- No support for creating symbolic links through this API
- Maximum path length is limited by `UFS_PATH_MAX`

## Handler

- Function: `ussCreateHandler`
- Source: `src/ussapi.c`
- ASM label: `UAPI0004`
