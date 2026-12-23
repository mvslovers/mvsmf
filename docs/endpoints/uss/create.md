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
  "mode": "rwxr-xr-x"
}
```

| Field  | Required | Default     | Description |
|--------|----------|-------------|-------------|
| `type` | Yes      | —           | `file`, `directory`, or `dir` |
| `mode` | No       | `rwxr-xr-x` | Unix permission string (9 characters, e.g. `rw-r--r--`) |

## Behavior

- **`type: "file"`**: Creates an empty file via `ufs_fopen("w")` + `ufs_fclose()`. Returns 400 if an entry of that name already exists, a file or a directory (does not truncate).
- **Path length**: the whole path, with the leading `/`, is at most 255 characters; 256 or more is `400` "Path name too long". Whether a file can be created at 252 to 255 characters depends on the UFSD the module is built against: with UFSD 2.0 it is created (`201`), with UFSD 1.x the library cannot send that open request and the answer is `400` "Path name too long" with no file made (#599). A directory takes up to 255 characters in both. The answer is never `2xx` without a file.
- **`type: "directory"` or `"dir"`**: Creates a directory via `ufs_mkdir()`. Returns 400 if the directory already exists.
- **`mode`**: Parsed as a Unix permission string (`rwxr-xr-x` → octal 0755). Applied via `ufs_set_create_perm()` before creation, then restored to the previous default.

## Response

### Success (201 Created)

No response body.

## Error Responses

| Status | Condition |
|--------|-----------|
| 400    | Missing filepath, missing or invalid `type`, file/directory already exists, path too long (`category` 2), or a path that runs through a file |
| 404    | Parent directory not found |
| 413    | `Content-Length` of 16 MB or more -- more than 24-bit storage can hold. Nothing is read, and the connection is closed |
| 500    | No storage for the request body (`category` 7, `rc` 16). The body is read to its end first, so the answer reaches the client (#412) |
| 503    | UFSD subsystem not available |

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

- The `mode` field accepts only symbolic permission strings (`rwxr-xr-x`), not octal values
- No support for creating symbolic links
- Maximum path length is limited by `UFS_PATH_MAX`

## Handler

- Function: `ussCreateHandler`
- Source: `src/ussapi.c`
- ASM label: `UAPI0004`
