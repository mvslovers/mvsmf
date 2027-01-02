# Delete Dataset

Deletes a sequential or partitioned dataset. The dataset is uncataloged and scratched.
An expiration date does not protect a data set from this request.

## HTTP Method
DELETE

## URL Path
`/zosmf/restfiles/ds/{dataset-name}`

Also available with a volume serial: `/zosmf/restfiles/ds/-({volume-serial})/{dataset-name}`.
The request is served only when the data set is cataloged on that volume;
otherwise it is answered 404 (or 400 for a malformed volume serial). See
[volume-serial.md](volume-serial.md).

## Path Parameters
- `dataset-name`: Name of the dataset to delete

## Response
On successful completion, this request returns HTTP status code 204 (No Content).

## Error Responses
- HTTP 400 (Bad Request)
    - Missing dataset name
    - Dataset name holds a character outside the MVS name alphabet (see [Authorization](authorization.md))
- HTTP 404 (Not Found)
    - Dataset not found in catalog
- HTTP 500 (Internal Server Error)
    - A volume of the data set is not mounted (`reason` 18), see [A volume that is not mounted](volume-serial.md#a-volume-that-is-not-mounted)
    - `{"rc":8,"category":6,"reason":11,"message":"Dataset delete failed"}` —
      the scratch or uncatalog failed after the data set was found. The caller
      was authorized and the target existed, so what is left is a data set in
      use, an I/O error, or a scratch that the security product refuses (a data
      set that no profile covers, on a system without `DATASET *`);
      `MVSMF103E` carries the detail to the operator. (Reason 11 since #319; it
      reported the allocation failure's reason 2 before, which was never right
      for a delete.)

## Next to other requests

The delete is done by `remove()` of libc370, inside the server. Built with
libc370 2.30.6 or later, a cataloged non-VSAM data set on one volume is deleted
with `SCRATCH` and `UNCATALOG` instead of IDCAMS `DELETE`, which could fail
next to other requests (issue #672).

Every other data set is still deleted with IDCAMS `DELETE`, which **can fail, or
stop the whole server** (no request is answered any more and `CANCEL` has no
effect), while other requests allocate or open data sets:

- a VSAM or ISAM data set;
- a data set on more than one volume;
- a password-protected data set;
- a catalog entry whose volume is not online, or whose data set is not on that
  volume;
- an alias name;
- a data set that the HTTPD address space has allocated, for example through a
  DD statement of the HTTPD procedure. `SCRATCH` would leave that allocation
  behind, and the name could not be created again.

Delete such a data set when the server is otherwise idle, or with a batch job.

## Authorization

Requires **ALTER** on the data set in class `DATASET` (issue #228). The check runs
before any catalog, VTOC or data set access, so a refusal is indistinguishable
from "does not exist".

A refusal answers **HTTP 500** with `category 4`, `rc 8`, `reason 0` and the
explanation in `details[]` — the shape a real z/OSMF sends; 403 is not a z/OSMF
status. See [authorization.md](authorization.md).

## Examples

### Using curl
```bash
# Delete a dataset
curl -X DELETE \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.DUMMY.DATA
```

### Using Zowe CLI
```bash
zowe files delete ds "MIKE.DUMMY.DATA" -f
```
