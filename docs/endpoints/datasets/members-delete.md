# Delete PDS Member

Deletes a member from a partitioned dataset (PDS).

## HTTP Method
DELETE

## URL Path
`/zosmf/restfiles/ds/{dataset-name}({member-name})`

Also available with a volume serial: `/zosmf/restfiles/ds/-({volume-serial})/{dataset-name}({member-name})`.
The request is served only when the data set is cataloged on that volume;
otherwise it is answered 404 (or 400 for a malformed volume serial). See
[volume-serial.md](volume-serial.md).

## Path Parameters
- `dataset-name`: Name of the partitioned dataset
- `member-name`: Name of the member to delete

## Response
On successful completion, this request returns HTTP status code 204 (No Content).

## Error Responses
- HTTP 400 (Bad Request)
    - Missing dataset or member name
    - Dataset or member name too long
    - Dataset or member name holds a character outside the MVS name alphabet (see [Authorization](authorization.md))
- HTTP 404 (Not Found)
    - Member not found
- HTTP 503 (Service Unavailable)
    - Another request kept writing the library for 10 seconds, or the server is
      stopping (`reason` 14). Nothing was deleted; repeat the request. A delete
      takes its turn with the writers of the library, see
      [One writer per library](members-put.md#one-writer-per-library).
- HTTP 500 (Internal Server Error)
    - A volume of the data set is not mounted (`reason` 18), see [A volume that is not mounted](volume-serial.md#a-volume-that-is-not-mounted)
    - `{"rc":8,"category":6,"reason":15,"message":"The data set could not be locked for writing; nothing was changed"}`
      — the library is cataloged but cannot be allocated, typically because a
      job holds it exclusively without taking the lock, also one that takes it
      while the request waits for another writer; or a catalog alias was
      redefined while it waited (`MVSMF108E`, `MVSMF109E`, `MVSMF112E` or
      `MVSMF113E` on the console).
    - `{"rc":8,"category":6,"reason":11,"message":"Dataset delete failed"}` —
      the STOW delete failed after the member was found. The caller was authorized and the target existed, so what is left
      is an enqueue held elsewhere or an I/O error; `MVSMF103E` carries the
      detail to the operator. (Reason 11 since #319; it reported the allocation
      failure's reason 2 before, which was never right for a delete.)

## Authorization

Requires **UPDATE** on the library in class `DATASET` (issue #228). The check runs
before any catalog, VTOC or data set access, so a refusal is indistinguishable
from "does not exist".

A refusal answers **HTTP 500** with `category 4`, `rc 8`, `reason 0` and the
explanation in `details[]` — the shape a real z/OSMF sends; 403 is not a z/OSMF
status. See [authorization.md](authorization.md).

## Examples

### Using curl
```bash
# Delete a PDS member
curl -X DELETE \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.TEST.JCL\(MYJOB\)
```

### Using Zowe CLI
```bash
zowe files delete ds "MIKE.TEST.JCL(MYJOB)" -f
```
