# Authorization (data set endpoints)

Every data set endpoint makes an explicit RACF decision before it touches
anything. Before issue #228 the decision happened by accident, inside OPEN,
under whatever ACEE the address space held at the time; now the operation is
authorized against the caller's own identity first, and the open is a second
net rather than the only one.

## The name is checked before it is authorized

A data set or member name taken from a request is folded to upper case and
checked against the MVS name rules before it is authorized or looked up:

- a data set name is at most 44 characters long and consists of one or more
  qualifiers, separated by dots;
- a qualifier has 1 to 8 characters: the first is a letter or `$ # @`, the
  others are letters, digits, `$ # @` or `-`;
- a member name has 1 to 8 characters: the first is a letter or `$ # @`, the
  others are letters, digits, `$ # @` or `{` (some members of `SYS1.LPALIB`
  end in it).

Any other name answers `400 Bad Request` and is never looked at by RACF or the
catalog. This runs on every
handler in this file and on the data-set-reference form of
[job submit](../jobs/submit.md) (`PUT /zosmf/restjobs/jobs` with a `file`
value), which authorizes the named data set the same way a `GET` would before
it opens it for the internal reader.

The `dslevel` query parameter of `GET /zosmf/restfiles/ds` is a listing
pattern, not a name. It may hold letters, digits, `$ # @`, `-`, `.`, `*`, `?`
and `%`; the qualifier rules do not apply to it. Its wildcards are `*`, `?` and
`%` ([list](list.md#wildcards-in-dslevel)). Any other character answers
`400 Bad Request`.

## Attribute per operation

The class is always `DATASET`. A member operation is authorized on the
**library**, never on `DSN(MEMBER)`: RACF profiles cover data sets, and there is
no member-level profile to ask about.

| Endpoint | Operation | Resource | Attribute |
|---|---|---|---|
| `GET /ds/{dsn}` | read a sequential data set | the data set | READ |
| `GET /ds/{dsn}/member` | list members | the library | READ |
| `GET /ds/{dsn}({mbr})` | read a member | the library | READ |
| `PUT /ds/{dsn}` | write a sequential data set | the data set | UPDATE |
| `PUT /ds/{dsn}({mbr})` | write a member | the library | UPDATE |
| `PUT /ds/{dsn}({mbr})` + `request:rename` | rename a member | the library | UPDATE |
| `PUT /ds/{dsn}` + `request:rename` | rename a data set | **both names** ([stricter on the new one](#renaming-a-data-set)) | ALTER |
| `DELETE /ds/{dsn}({mbr})` | delete a member (STOW) | the library | UPDATE |
| `DELETE /ds/{dsn}` | uncatalog and scratch | the data set | ALTER |
| `POST /ds/{dsn}` | create (allocate) a data set | the new name | ALTER |

A data set rename checks the **source and the target**. Checking only the source
would let a caller with ALTER over their own qualifier move a data set into a
namespace they have no authority over.

## Renaming a data set

The new name is checked more strictly than the old one. mvsMF renames only when
the security manager answers that the caller is permitted to ALTER it (return
code 0). A name that **no profile covers** is refused, for every user, an
administrator included, with the same answer as a name that a profile denies,
and nothing is changed (#661). Nothing is written to the console. The caller's
own qualifier needs no profile.

The shipped RAKF profile set has `DATASET *` and therefore no uncovered name. To
rename a data set to a name refused this way, define a profile that covers it.

**A new name in another catalog also needs UPDATE on that catalog** (#667), as
the catalog entry has to be written there. mvsMF checks it before anything is
changed and answers like any other refusal, with `details[]` naming the catalog
authority. A catalog that no profile covers needs no authority, because the
catalog itself accepts the entry then. The shipped RAKF profiles of TK5 and
MVS/CE give an ordinary user no update access to the master catalog, so such a
user cannot rename a data set from a user catalog to a name whose first
qualifier has no catalog alias. Some data sets cannot be moved to another
catalog by anyone, see [put.md](put.md#a-new-name-in-another-catalog).

## What RAKF actually grants (measured, both distributions)

The attribute column above is only half the picture; the other half is what the
security manager answers. On MVS 3.8j that is RAKF, and its shipped profile set
is nearly identical on MVS/CE and TK5:

```
DATASET *                     READ        <- everyone, on everything
DATASET *          ADMIN      ALTER
DATASET *          STCGROUP   ALTER
DATASET SYS1.SECURE.*         NONE        (RAKFADM: UPDATE)
...
```

Read that table on its own and you conclude that an ordinary user cannot write
anywhere, and that adding an UPDATE check would break every non-admin write.
**That conclusion is wrong**, and the reason is not in the table: RAKF grants a
user full access to data sets under their own userid implicitly, with no profile
line for it. Measured — `MVSCE02` gets READ, UPDATE *and* ALTER on
`MVSCE02.TEST.DATA`, while getting READ-only on `IBMUSER.*` and `SYS1.PARMLIB`,
and nothing at all on `SYS1.SECURE.*`.

Practical consequences when reasoning about these checks:

- An **admin** userid is nearly useless for testing a refusal: `ADMIN`/`RAKFADM`
  hold ALTER through the generic profile, so only `SYS1.SECURE.*` (where RAKFADM
  is capped at UPDATE) can refuse anything, and only for ALTER.
- An **ordinary** userid is the one that exercises READ and UPDATE refusals.
  A further user `test2` of the mbt target enables that section of
  `tests/curl-datasets.sh`.
- RAKF resolution is **not** "most specific wins": a universal `NONE` line is
  overridden by a group grant from the *generic* profile, while a group line on
  the specific profile does bind. Matching is by group membership across
  profiles.

## Not authorized here

- `GET /zosmf/restfiles/ds?dslevel=` — the listing reads the catalog and the
  VTOC and opens nothing, so it has no check at all. That is deliberate and
  matches the reference implementation; see issue #229 and the *Authorization*
  section of `CLAUDE.md`.

## Creating a data set

`POST /zosmf/restfiles/ds/{dsn}` is checked like the others, ahead of the
allocation (#621), but its refusal does **not** look like the others. It is
deliberately indistinguishable from any other allocation failure —
`500 {"category":8,"rc":900,"reason":7,"message":"Dynamic allocation Error"}` —
because that is byte for byte what the reference answers for both. See #317, and
do not add an authorization body here: it would put mvsMF ahead of the thing it
clones.

**A create passes a second check, at the catalog.** When the first qualifier of
the name has no alias in the catalog, the data set goes to the master catalog,
and the caller also needs **UPDATE** on that catalog. This holds for the
caller's own qualifier too. mvsMF does not make this check: the system does,
inside the allocation. The answer is the same allocation error, no data set is
left behind, and unlike a refusal by mvsMF's check it is logged: the console
shows `RAKF0005`, `RAKF000A` naming the master catalog, and `IEC331I`.

**The check on the new name comes first, and it is stricter than most
checks** (a [rename](#renaming-a-data-set) applies the same rule to its new name). mvsMF allocates only when the security manager answers that the caller
is permitted (return code 0). The caller's own qualifier and temporary names get
that answer without a profile. A name that **no profile covers** does not, for
any user, an administrator included, and it is refused like any other (#656).
The system cannot create such a data set either: RAKF answers the define request
of the MVS allocation routines (DADSM) with "not protected", which they take as
a failure. Without the check, the request would end in abend S130 on TK5, each
one leaving storage behind in HTTPD's region, and in "data set previously
defined" on MVS/CE. The shipped RAKF profile set has `DATASET *` and therefore
no such name. To create data sets under a name refused this way, define a
profile that covers it; no restart is needed.

## What a refusal looks like

```
HTTP/1.1 500 Internal Server Error
Content-Type: application/json

{"rc":8,"category":4,"reason":0,"message":"LMOPEN error",
 "details":["Authorization failed - You may not use this protected data set."]}
```

**500 is the conformant status, not 403.** Measured against a real z/OSMF
(version 29 / z/OS 05.29.00): a read of a data set the caller may not open
answers 500 with `category 4`, `rc 8`, `reason 0` and the explanation in
`details[]`. 403 is absent from the z/OSMF status list *and* is not what the
reference sends. `category 4` here is measured rather than documented.

The reference's own `details[]` text ends `Open 913 abend.`, because OPEN is what
refused it. mvsMF refuses before the open, so it stops one clause earlier — it
does not claim an abend it did not take.

**A denial OPEN catches answers the same report**, with the abend clause restored
(#315). That happens when a pre-check and OPEN disagree, and on the handlers
outside `dsapi.c` that have no pre-check. The console still shows `RAKF0005` and
`MVSMF901E` there, because an abend really did happen and it costs the CGI its
storage subpool — that is a thing an operator must know, unlike the refusal
itself.

## The refusal is decided before existence

Every check runs ahead of the operation's first catalog or VTOC access —
including ahead of the `is_pds()` probe on the read and write paths. A caller who
may not touch a name therefore gets the same answer whether or not it exists, so
the check cannot be used to enumerate. A 404 from these endpoints always means
"you were allowed to ask, and it is not there".

## Console

A request that mvsMF's check refuses writes **nothing** to the console (the
catalog check of a [create](#creating-a-data-set) is the system's own and does
write there). RAKF logs `RAKF0005` for a denial it catches inside OPEN, but not
for the RACHECK this pre-check issues, and mvsMF does not add a message of its
own: a client polling a denied endpoint would turn one refusal into a flood,
which its own console API would then serve back
(see *Operator Messages* in `CLAUDE.md`).
