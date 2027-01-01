# Create Dataset

Creates a new sequential or partitioned dataset with the specified allocation parameters.

## HTTP Method
POST

## URL Path
`/zosmf/restfiles/ds/{dataset-name}`

## Path Parameters
- `dataset-name`: Name of the dataset to create

## Request Headers
- `Content-Type: application/json` (optional)

## Request Body (JSON)

### Required Fields

Required **unless `like` is given** — with a model, every one of them becomes an
optional override:

- `dsorg`: Dataset organization (`PS` for sequential, `PO` for partitioned;
  see [Accepted values](#accepted-values))
- `recfm`: Record format (e.g. `FB`, `VB`, `U`; see
  [Accepted values](#accepted-values))
- `lrecl`: Logical record length
- `blksize`: Block size
- `primary`: Primary space allocation

### Optional Fields
- `like`: Model the new data set on an existing one (see below)
- `secondary`: Secondary space allocation (default: 0)
- `dirblk`: Directory blocks for PDS (default: 0)
- `alcunit`: Allocation unit — `TRK` or `CYL` (default: `TRK`)

### Accepted values

`dsorg`, `recfm` and `alcunit` take only these values, in upper or lower case,
with and without `like`:

| Field | Accepted |
|---|---|
| `dsorg` | `PS`, `PSU`, `PO`, `POU`, `DA`, `DAU` |
| `recfm` | `F`, `V` or `U`, followed by any of `B`, `S`, `T`, `A`, `M`, each at most once, `A` and `M` not together |
| `alcunit` | `TRK`, `CYL` |

Any other value is answered with **400** and nothing is allocated. A longer
value is refused, not shortened.

An empty `alcunit` is treated like a missing one: the default applies. An empty
`dsorg` or `recfm` is not passed to the allocation.

## `like` — model on an existing data set

```json
{"like": "MY.MODEL.PDS"}
{"like": "MY.MODEL.PDS", "blksize": 800}
```

This is what `zowe files cp ds` sends when it creates the copy target.

**DSORG, RECFM, LRECL and BLKSIZE come from the model**, read off its DSCB by
MVS itself through the SVC 99 `DALDCBDS` text unit — the same mechanism as JCL
`DCB=(dsname)`. Any of those fields present in the body overrides the model.

**Space does not come from the model in the same way.** `DCB=` never copied
`SPACE`; the thing that does is DFSMS `LIKE=`, which MVS 3.8j has no equivalent
for. mvsMF derives it instead:

| | with `like`, field absent |
|---|---|
| `primary` | the model's total allocated tracks over **all** its extents, in `TRK` |
| `secondary` | the model's secondary quantity, converted to tracks |
| `alcunit` | forced to `TRK`, because the two above are track counts |
| `dirblk` | `20` when the **target** is partitioned — see below |

**If the model's extents cannot be read, no space is derived.** A model with
more than three extents keeps the rest in a further DSCB on its volume (the
format-3 DSCB, see `sizex` in [list.md](list.md)); where that chain cannot be
read, mvsMF does not guess from a partial sum. The create still goes ahead and
answers **201**, with the space you sent: your `primary`, `secondary` and
`alcunit`, or, for what you left out, a `primary` of 1 track, a `secondary` of
`0` and `TRK`. The new data set can therefore be far smaller than its model.
Send `primary` (and `secondary`) yourself when the model's size matters, and
check the result with the [list](list.md) call (`sizex`).

Supplying `primary` yourself leaves your `alcunit` alone — and in that case the
secondary is only derived when the unit in force is `TRK`. Under `CYL`
there is no safe way to express a track count, so an omitted `secondary` stays
`0` rather than being emitted in the wrong unit.

`dirblk` follows the `dsorg` actually going out, not the model's: `{"like":
"PS.MODEL", "dsorg": "PO"}` still gets directory blocks.

`dirblk` is the one value with no source at all: a DSCB records no directory
quantity, so there is nothing to model. 20 blocks is roughly 100 members once
ISPF statistics are present, which covers the copy case and costs about 5 KB.
Send `dirblk` explicitly when you know better.

A `like` naming a data set that is not cataloged answers **404**, not the
generic allocation 500 — otherwise nothing would say it was the *model* that
was missing.

## Response
On successful completion, this request returns HTTP status code 201 (Created).

## Error Responses
- HTTP 400 (Bad Request)
    - Missing or invalid allocation parameters, or a `like` name longer than 44
      characters
    - A `dsorg`, `recfm` or `alcunit` value that is not one of the
      [accepted values](#accepted-values)
    - Dataset or `like` name holds a character outside the MVS name alphabet
      (see [Authorization](authorization.md))
    - The body arrived shorter than its `Content-Length` ("The request body is
      shorter than the Content-Length"); nothing is allocated. With a
      `Content-Type`, HTTPD reads a body of up to 3999 bytes itself, once, and
      hands on what had arrived by then (mvslovers/httpd#634). mvsMF reads the
      rest and discards it; a client that does not send it is answered after
      about 10 seconds, one that only dribbles it after about 30 seconds (see
      [Slow uploads](../README.md#slow-uploads)). The same request sent again
      usually arrives in one piece.
- HTTP 404 (Not Found)
    - The data set named by `like` is not cataloged
- HTTP 413 (Request Entity Too Large)
    - The request body is longer than 65536 bytes (see
      [Request body size](../README.md#request-body-size))
- HTTP 500 (Internal Server Error)
    - Storage for the request body could not be obtained
    - `{"category":8,"rc":900,"reason":7,"message":"Dynamic allocation Error"}`
      — every allocation failure, whatever the cause: the name already exists,
      no space, parameters that do not fit, or no authority for the name. The
      reference answers all of them identically; see the *Authorization* section.

## Authorization

The caller needs **ALTER** on the name of the new data set, the attribute the
security manager asks for when an allocation defines one. mvsMF checks it
before it allocates (#621): a caller without it is refused and no allocation is
attempted. A name that no profile covers is refused the same way (#656), unless
it is under the caller's own qualifier (see
[Authorization](authorization.md#creating-a-data-set)).

When the first qualifier of the name has no alias in the catalog, the data set
goes to the master catalog, and the caller also needs **UPDATE** on that
catalog, under their own qualifier as well. The system checks this during the
allocation.

A refusal and a request for more space than the volume has answer **byte for
byte the same**, and that is correct: measured, a real z/OSMF answers both with

```
500 {"category":8,"rc":900,"reason":7,"message":"Dynamic allocation Error"}
```

mvsMF sends exactly that since #317. It *can* tell the two apart, and
deliberately does not, because the reference does not. Do not "improve" this
into a distinct authorization error; the suite asserts the sameness.

mvsMF writes no message of its own for any of these (#317 retired `MVSMF102E`).
A refusal on the **new name** leaves nothing on the console at all, because the
check asks RACF with logging off. A refusal at the **master catalog** does: the
security manager writes `RAKF0005` and `RAKF000A` naming the catalog, followed by
`IEC331I`. An empty console therefore does not rule out a missing authority.

## Examples

### Using curl
```bash
# Create a sequential dataset
curl -X POST \
  -H "Content-Type: application/json" \
  -d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1}' \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.TEST.SEQ

# Create a PDS
curl -X POST \
  -H "Content-Type: application/json" \
  -d '{"dsorg":"PO","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1,"dirblk":5}' \
  http://mvs:1080/zosmf/restfiles/ds/MIKE.TEST.PDS
```

### Using Zowe CLI
```bash
# Create a sequential dataset
zowe files create ps "MIKE.TEST.SEQ" --recfm FB --lrecl 80 --blksize 3120 --size 1TRK

# Create a PDS
zowe files create pds "MIKE.TEST.PDS" --recfm FB --lrecl 80 --blksize 3120 --size 1TRK --dirblk 5
```
