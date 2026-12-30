# Installing mvsMF

mvsMF is delivered as an **SMP Release 4** install package — the SMP that ships
with MVS 3.8j, not SMP/E. `mbt package` builds it; a release attaches it.

FMID **`TZMF150`** (mvsMF 1.5.0). Each release spends one id and **deletes its
predecessors**, so an upgrade from 1.4.2, 1.4.1 or 1.4.0 needs nothing beyond
the package. From any older level, see [Upgrading](#upgrading).

## What you need first

mvsMF is a **CGI module**: it does not run on its own. It is LINKed per request
by Mike Rayborn's **HTTPD** server, which must be installed and running.

| | |
|---|---|
| **httpd** | **4.2.0 or later; run 4.6.0. With the USS endpoints, do not upgrade to HTTPD 4.7.0.** HTTPD 4.7.0 works with UFSD 2.0 only, and mvsMF 1.5.0 does not work with UFSD 2.0 (see the UFSD row). mvsMF 1.5.0 was not tried with HTTPD 4.7.0. 4.6.0 is a security update of HTTPD ([release page](https://github.com/mvslovers/httpd/releases/tag/v4.6.0)). The [HTTPD 4.7.0 release page](https://github.com/mvslovers/httpd/releases/tag/v4.7.0) names security points that stay open on 4.6.0. The token login calls `http_new_session()`, which first appeared in 4.2.0, and mvsMF cannot test for it at run time (#363): on an older server the login abends the CGI. Install httpd first, then mvsMF. These instructions also assume the unversioned product data sets httpd carries since 4.1.0. The startup message `HTTPD001I HTTPD <version> READY` names the level that runs. **Why not older than 4.5.1:** mvsMF does no login check of its own. It takes the identity of every caller from httpd. From 4.5.1 httpd checks, at login, that the answer of the security system belongs to the user who logged in, and refuses the login if it does not. Earlier versions of httpd accept every login, whatever user ID and password are given, when they run on a system with an old RAKF (release 1.2.x, that is, before RAKF 2.0.0) whose user and profile tables are missing or invalid. If you run an earlier httpd on RAKF 1.2.x, update httpd to 4.5.1 or later before you install mvsMF. What httpd 4.5.1 does at every start, and how to cure the state, is in [A security system that accepts any user ID](#a-security-system-that-accepts-any-user-id). |
| **RAKF 2.0.0 or later** | Only to see jobs of other users: the class `JESSPOOL` that decides this is in the class table of RAKF 2.0.0 and later. Without the class every user sees only their own jobs. See [Job spool authorization](jesspool.md). |
| **RAKF** | For the console service and `/zosmf/test`, in every case: they are open only to a user that RAKF reports as holding READ on `FACILITY MVSMF.CONSOLE` (see step 4). The RAKF commands `RDEFINE` and `PERMIT` that step 4 uses to define the profile **come with RAKF 2.0.0**. TK5 carries RAKF 2.1.1 from Update 6 on, and Update 6 already has the profile ([TK5: mvsMF is already there](#tk5-mvsmf-is-already-there)). TK5 before Update 6 carries an older RAKF, which takes the profile as lines in `PROFILES` (step 4, *RAKF before 2.0.0*). mvsMF asks the system's RACHECK service through libc370's `racf_auth()` and permits only the answer 0, so a system where that service answers anything else, "not protected" (4) included, refuses everybody. From mvsMF 1.5.0, creating a data set needs the answer 0 too, for ALTER on the new name: a name that no profile covers is created only under the caller's own user ID as first qualifier. Any other such name is answered with "Dynamic allocation Error". It has not been run on a system without RAKF. |
| **UFSD 1.5.x, not 2.0** | Only for the USS endpoints (`/zosmf/restfiles/fs`). Everything else works without it. **mvsMF 1.5.0 needs UFSD 1.5.x. It does not work with UFSD 2.0:** its USS endpoints do not find a 2.0 server. **Run the 1.5.4 server or a later 1.5 level.** UFSD servers before 1.5.2 could give one disk block to two files while a file was being written: the write reported success and the file held another file's data in that block (measured on UFSD 1.4.0 and 1.5.1; assume every release since 1.3.0 is affected). mvsMF writes USS files through that server, so a `PUT` to a USS file can be hit. UFSD 1.5.2 stops it and does not undo it: compare files written earlier with a copy, or write them again, and do not rely on `F UFSD,REBUILD` as a repair. Steps and details: the [UFSD 1.5.2 release page](https://github.com/mvslovers/ufsd/releases/tag/v1.5.2). UFSD [1.5.3](https://github.com/mvslovers/ufsd/releases/tag/v1.5.3) and [1.5.4](https://github.com/mvslovers/ufsd/releases/tag/v1.5.4) fix further faults that lose or overwrite file data without a report. For the fixes in the server mvsMF needs no rebuild. One fix of UFSD 1.5.4 is in the client library and therefore not in mvsMF 1.5.0: a USS write that runs short of storage while it opens the file can leave the file empty. Since 1.4.0 mvsMF is built with the client library of UFSD 1.5.1, which reports failures the 1.4.0 library hid (a refused request, a rejected write), so a USS request that could answer success with 1.3.0 can now answer with an error report. The server-side fixes of UFSD 1.5.0 and 1.5.1 (inodes lost when files are removed, a file read that could report end of file early, races in the server's queues on systems with more than one processor) are not in an older server either. An older server is not refused: the USS tests of mvsMF 1.4.0 passed against a UFSD 1.4.0 server, but that is a build finding, not a licence to run one. |
| **JES2 usermod `SYZJ201`** | Only for `retcode` on submitted jobs. Without it every job reports `"retcode": null`. See [The `SYZJ201` usermod](https://github.com/mvslovers/mvsmf/blob/main/README.md#the-syzj201-usermod) in the project README. |

**None of these is an SMP prerequisite, and that is deliberate.** SMP's `REQ()`
takes exact SYSMOD ids and has no range syntax, so a prerequisite could only
say *"exactly this level"*. Every project in this ecosystem now spends one FMID
per release, so such a requirement would break in both directions: a system
with an older httpd could not install mvsMF, and a system where a newer httpd
was installed fresh never saw the id we would have named. A floor belongs in
prose, where it can be written as a floor.

**Known limitation:** on a system with two CPUs the server can stop answering
while several data set requests run in parallel. The cause is a defect in MVS
3.8j, not in mvsMF: with two CPUs, MVS can lose track of a task that is ready
to run. 1.4.1 behaves the same way. To avoid it, run the system with one CPU;
in the tests run so far it did not happen there.
([mvsmf#709](https://github.com/mvslovers/mvsmf/issues/709))

## TK5: mvsMF is already there

TK5 carries mvsMF. On a TK5 Update 6 test system it was mvsMF 1.4.1, as the
module `MVSMF` in `MVSMF.LINKLIB`, with a sample library `MVSMF.SAMPLIB` and
**no entry in SMP**. The HTTPD procedure names `HTTPD.LINKLIB` and then
`MVSMF.LINKLIB` in its STEPLIB. That library had three extents on 12 tracks and
was full. So there is no upgrade: install mvsMF as on a new system, after you
have moved that library out of the way. Do not install into it.

1. **Stop HTTPD** (`P HTTPD`). While it runs, it holds `MVSMF.LINKLIB` and the
   allocation job waits (`IEF863I DSN=MVSMF.LINKLIB`, `IEF099I`). Once HTTPD
   stopped, the waiting job found the library in the catalog and ended RC 8.
2. **Rename the library**, or scratch it:

   ```jcl
   //MVSMFREN JOB (SYS),'MVSMF RENAME',
   //             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1)
   //RENAME  EXEC PGM=IKJEFT01
   //SYSTSPRT DD  SYSOUT=*
   //SYSTSIN  DD  *
     RENAME 'MVSMF.LINKLIB' 'MVSMF.TK5.LINKLIB'
   /*
   //
   ```

3. **Allocate, install and accept** as in section 1, with the TK5 volumes in the
   allocation job. The install job scratches the `MVSMF.SAMPLIB` that TK5
   carries and receives a new one; copy a member you changed there first.
4. **Start HTTPD** and check the version (section 5). The STEPLIB needs no
   change. The new library is on another volume, so a system that authorizes
   HTTPD by library needs the APF entry for that volume (section 2).

**What TK5 Update 6 has already.** It carries RAKF 2.1.1, and the settings of
step 4 are in place, so step 4 has nothing to add:

- the HTTPD parmlib member, `SYS2.SYSINLIB(HTTPPRM0)`, holds the four
  `MOD=MVSMF` routes;
- `PROFILES` of `SYS1.SECURE.CNTL` holds `FACILITY MVSMF.CONSOLE`: no universal
  access, READ for the group `ADMIN`, to which `HERC01` belongs;
- `PROFILES` also holds profiles of the class `JESSPOOL` for `*`: universal
  access READ, UPDATE for `ADMIN`. So **every user lists and reads the jobs of
  every user**, and a member of `ADMIN` also cancels and purges them. To narrow
  this, see [Job spool authorization](jesspool.md).

## 1. Receive and install

The package contains three jobs. Run them in this order:

| Job | File | What it does |
|---|---|---|
| `MVSMFALC` | `mvsmf-1.5.0-alloc.jcl` | Allocates the target and distribution libraries. Run it once, for the first install; not for an upgrade |
| `MVSMFINS` | `mvsmf-1.5.0-inst.jcl` | Steps `DELOLD`, `RECV1`, `RECV2`, `RECV` (RECEIVE), `APPLYCHK` (APPLY CHECK) and `APPLY`. It **ends after the APPLY**: the function is applied, not accepted |
| `MVSMFACC` | `mvsmf-1.5.0-accept.jcl` | Steps `GUARD`, `ACCEPT` and `CLEANUP`. Submit it when you have tried the product |

The package holds six files: these three jobs, the load module and the sample
library as XMIT files, and this guide as `README.md`.

**The allocation job names a volume for each library.** `TGTVOL` is the volume
of `MVSMF.LINKLIB`, `DLBVOL` that of `MVSMF.AMVSMFLD`. The defaults, `MVSRES`
and `SMP000`, are those of MVS/CE. **On TK5 change them**, on the `PROC` or the
`EXEC ALLOC` statement:

```
//SMPALLOC PROC TGTVOL=TK5RES,DLBVOL=TK5DLB
```

The step `CHECK` looks for both libraries in the catalog first. On a first run it
prints `IDC3012I` for each and ends RC 0. If one is cataloged, it ends RC 8,
`ALLOC` does not run and nothing is allocated.

**On MVS/CE the install job may need one more change.** Each of its two
`RECEIVE` commands (steps `RECV1` and `RECV2`) carries a `VOLUME()` operand in
comment marks. Where your system needs it, take the marks off and name the
volume to allocate on — `PUB000` on a stock MVS/CE:

```
  RECEIVE INDSN('CHANGE.ME.MVSMFLOD') -
    VOLUME('PUB000') -
    DATASET('MVSMF.MVSMFLOD')
```

On TK5 leave those two lines as they are.

**The install job stops after the APPLY, on purpose.** ACCEPT is the point
without a way back: SMP refuses RESTORE and REJECT for an accepted FMID. So the
install job does not make that decision for you. Try the product first, then
submit `MVSMFACC`.

**Before the accept, a `RESTORE` works after a first install, not after an
upgrade.** The comments in the generated jobs say the same, in the header and at
the end of `MVSMFINS` and in the header of `MVSMFACC`. They do not name the last
case of this table. This is what `RESTORE S(TZMF150)` does while `TZMF150` is
applied and not accepted:

| The install job was | The `RESTORE` |
|---|---|
| a first install | ends RC 00. It deletes the module from `MVSMF.LINKLIB`; a new install then ends CC 0000 |
| an upgrade from 1.4.1 or 1.4.2 | is refused with RC 12: `HMA2452 ** SYSMOD TZMF150 SELECTED FOR RESTORE DELETES SYSMODS` and `HMA3703 ** RESTORE PROCESSING TERMINATED BECAUSE FUNCTION SYSMOD TZMF150 FAILED`. The inventory and the module stay as they are, and mvsMF still answers 1.5.0. The way back is [Returning to the earlier release](#returning-to-the-earlier-release) |
| 1.5.0 [straight over 1.3.0](#do-not-install-150-straight-over-130) | ends RC 00 |

What the two jobs leave behind, measured on a TK5 test container, as an upgrade
from 1.4.2:

| | After `MVSMFINS` | After `MVSMFACC` |
|---|---|---|
| Job end | CC 0004: steps `DELOLD`, `RECV1`, `RECV2`, `RECV`, `APPLYCHK` end RC 00, `APPLY` ends RC 04 (`HMA2461`, see [Upgrading](#upgrading)) | CC 0000: steps `GUARD`, `ACCEPT`, `CLEANUP` end RC 00 |
| `TZMF150` in the target zone (CDS) | `REC APP` | `REC APP ACC` |
| `TZMF150` in the distribution zone (ACDS) | not found | `REC APP ACC RGN` |
| `TZMF142` | CDS: tombstone (`DELBY = TZMF150`). ACDS: still `REC APP ACC RGN` | tombstone (`DELBY = TZMF150`) in both zones |
| `MVSMF.LINKLIB` | the new `MVSMF` | the new `MVSMF` |
| `MVSMF.AMVSMFLD` | still the module of 1.4.2 | the new `MVSMF`, the same as in `MVSMF.LINKLIB` |
| `MVSMF.MVSMFLOD` (staging library) | present | scratched |

**The accept job.** Nothing in it needs editing. `GUARD` runs
`LIST CDS SYSMOD(TZMF150)`; only when it ends RC 00 does `ACCEPT` run, and
`CLEANUP` scratches `MVSMF.MVSMFLOD` only when `GUARD` and `ACCEPT` both ended RC
00. The gate is the entry of `TZMF150` in the target zone, not the return code of
the install job: after an upgrade from an accepted release the install job ends
CC 0004, and the accept job still runs through. The header of the accept job
says to submit it after an install job whose APPLY CHECK and APPLY ended RC 0, or RC 4 for `HMA2461`
(a predecessor in delete) or `HMA4441` alone, and not after RC 8 or 12. The
`ACCEPT` step prints `HMA2380 COPY SUCCESSFUL … LIBRARY=AMVSMFLD`
for `MVSMF`.

**Submitting the accept job a second time** ends the job with `JCL ERROR`:
`IEF212I … MVSMFLOD - DATA SET NOT FOUND`, because the first run scratched the
staging library. `GUARD` ends RC 00 and no step after it runs, so the second
run changes nothing (measured with 1.5.0).

The accept job of 1.5.0 ran on the test system while HTTPD was up, and ended RC
00. **Without an applied `TZMF150`** the accept job accepts nothing: `GUARD` ends
RC 04, the step `NOTAPPL` ends the job with RC 08, and `ACCEPT` and `CLEANUP` do
not run (measured on TK5). **Not measured:** the accept job after an APPLY that
printed `NOT SEL`.

**Verify the install by listing the members of `MVSMF.LINKLIB` (and, after the
accept job, of `MVSMF.AMVSMFLD`), never by the condition codes.** SMP keys element ownership on `MOD(name)`, and a SYSMOD that
does not own an element skips it: the element summary prints

```
ELEM   ELEMENT   ELEM
TYPE   NAME      STATUS
MOD    MVSMF     NOT SEL
```

nothing is copied, and every other line still says success. In the one-job
packages up to 1.4.0, whose install job also ran the ACCEPT, that meant RECEIVE,
APPLY CHECK, APPLY and ACCEPT all RC 00, `HMA2270 … SUCCESSFULLY COMPLETED`, and
`STATUS = REC APP ACC` in both zones. Since 1.4.1 the ACCEPT is a job of its own
(`MVSMFACC`). With 1.5.0 installed over 1.3.0 the install job ends RC 00 in every
step, prints `NOT SEL`, and the old module keeps running (see
[Upgrading](#upgrading)). The message that separates a real install from that one is:

```
HMA2380 COPY SUCCESSFUL - MOD=MVSMF - LMOD=MVSMF - LIBRARY=…
```

If that line is not in the job log, nothing was copied. `LIBRARY=` names the DD
name, not the data set. The line for
`LIBRARY=ZMFLINK` is in the `APPLY` step of `MVSMFINS`; the one for
`LIBRARY=AMVSMFLD` is in the `ACCEPT` step of `MVSMFACC`.

After the accept job, check three more things: `MVSMF.AMVSMFLD` holds the member
`MVSMF`, `MVSMF.MVSMFLOD` is gone, and

```
//LIST    EXEC SMPAPP
//SMPCNTL  DD  *
 LIST CDS  SYSMOD(TZMF150) .
 LIST ACDS SYSMOD(TZMF150) .
/*
```

shows `TZMF150` as accepted in both zones. A first install also shows `TZMF142`,
`TZMF141` and `TZMF140` as deleted by `TZMF150`, although the system never held
them.

## 2. Authorization — usually nothing to do

mvsMF does authorized work: around each call that is authorized against the user
of the address space it sets that user to the caller (ACEE handling in key 0),
and the console API issues operator commands (SVC 34). It does not authorize
anything itself: who may use a data set is decided by RACF under the caller's
identity, and who may see, read and purge which job by the RAKF class
`JESSPOOL` (see
[Job spool authorization](jesspool.md)). It is never a job step
program; HTTPD LINKs it per request, so it runs with **HTTPD's** authorization,
and what it needs is an authorized task, not an authorized library.

HTTPD gets that authorization one of two ways, and says at startup which one it
took:

```
HTTPD002I AUTHORIZED BY SVC (MODULE KEY 8)         SVC 244, from RAKF
HTTPD002I AUTHORIZED BY LIBRARY (MODULE KEY 0)     every STEPLIB library in IEAAPF00
```

**SVC 244 — no APF entry, no IPL.** HTTPD's documentation calls this the normal
route on a stock TK4- or TK5, and it is the one to take unless you have a reason
not to. HTTPD needs RAKF anyway; with RAKF in place, `MVSMF.LINKLIB` goes into
the STEPLIB in step 3 and that is all. Without RAKF *and* without an APF entry
HTTPD does not start at all (`HTTPD012E`, see HTTPD's message reference), so a
server that is up is authorized.

**The APF list.** If you want HTTPD authorized by library, add
`MVSMF.LINKLIB` to `SYS1.PARMLIB(IEAAPF00)` with the volume it was allocated
on:

```
MVSMF.LINKLIB WORK00,
```

On MVS a STEPLIB concatenation is authorized only if *every* library in it is,
so this route needs an entry for **each** of them — `HTTPD.LINKLIB`, a
development library you put in front, and this one. Because the rule is
all-or-nothing, a single library missing does not break anything either: the
step starts unauthorized and HTTPD falls back to SVC 244. No warning is
written, but `HTTPD002I` names the SVC route instead of `LIBRARY` — read it
rather than assume the route.

The volume is part of the entry rather than decoration: an entry naming a
different volume than the allocation authorizes nothing — **so read the volume
off the allocation rather than assuming it.** `MVSMFALC` allocates on the volume
that `TGTVOL` names (section 1). The
allocation job's `IEF285I` lines name what it actually used; `LISTCAT` or
`GET /zosmf/restfiles/ds?dslevel=MVSMF` answers it afterwards.

MVS 3.8j reads `IEAAPF00` at IPL and has no dynamic APF update, so **this route
needs an IPL** before the entry takes effect.

## 3. Concatenate it into HTTPD's STEPLIB

See `MVSMF.SAMPLIB(MVSMFSTC)`. Edit the STEPLIB DD of your HTTPD procedure:

```jcl
//STEPLIB  DD  DISP=SHR,DSN=MVSMF.LINKLIB
//         DD  DISP=SHR,DSN=HTTPD.LINKLIB
```

`MVSMF.LINKLIB` goes **first** on purpose. If a copy of `MVSMF` was ever placed
into `HTTPD.LINKLIB` by hand — older development setups did exactly that —
whichever library comes first wins, and an install into the other one activates
nothing while every step reports success. Better still: delete the hand-placed
copy.

## 4. Register the routes

See `MVSMF.SAMPLIB(MVSMFPRM)`. Add these four lines to the member your HTTPD
started task names on its `//HTTPPRM` DD:

```
MOD=MVSMF /zosmf/info                    AUTH=NONE
MOD=MVSMF /zosmf/services/authenticate   AUTH=NONE
MOD=MVSMF /zosmf/restconsoles/*          AUTH=TOKEN RES=FACILITY:MVSMF.CONSOLE
MOD=MVSMF /zosmf/*                       AUTH=TOKEN
```

**Order matters — first match wins.** The three specific routes must precede
the catch-all. Listed after it, the console route is never reached and nothing
says so.

`AUTH=NONE` on the first two is not a hole. Both endpoints resolve the caller
themselves and answer 401 without a credential: `/zosmf/info` is authenticated
like every other route (#324 — the "anonymous liveness probe" it was once
documented as never existed, and the reference gates its own too), and the token
login must reach its handler even when the login fails, to produce the
z/OSMF-shaped 401 body.

To narrow access, protect the catch-all with a resource check rather than
widening the prefix:

```
MOD=MVSMF /zosmf/*  AUTH=TOKEN RES=FACILITY:MVSMF.ACCESS
```

### Who may use the console service and `/zosmf/test`

The console service issues operator commands, and the diagnostic endpoint
`/zosmf/test` can run them too. Both check the same RAKF resource themselves,
in the handler: **READ on `FACILITY MVSMF.CONSOLE`**. The check is fail-closed.
It permits only when RAKF answers "permitted". A user without READ, and
**every user while the profile is not defined**, get `500` (category 4,
"Authorization failed") from mvsMF on every `/zosmf/restconsoles/...` URL
(command, response, detection and log) and on every `/zosmf/test` request,
including `fn=version` in a development build (a release does not have the
endpoint, see step 5). A request that carries no resolved user gets `401`. The
rest of the API is not affected. The route line of step 4 additionally requires
READ in HTTPD: a user without it gets `403` from HTTPD on
`/zosmf/restconsoles/...`, before mvsMF is reached.

**This is the upgrade behaviour, not an error:** after installing this version,
console and `/zosmf/test` refuse everybody until you have defined the profile
and granted READ.

**Which RAKF do you have?** The RAKF commands `RDEFINE` and `PERMIT` come with
**RAKF 2.0.0**. TK5 carries **RAKF 2.1.1 from Update 6 on**, with the commands,
and Update 6 already has the profile ([TK5: mvsMF is already
there](#tk5-mvsmf-is-already-there)). TK5 before Update 6 carries an older RAKF
without them.

The test is the command itself. Run the `RDEF` command shown below in a batch
TSO step. An older RAKF answers `IKJ56500I COMMAND RDEF NOT FOUND`: skip to
*RAKF before 2.0.0*. A RAKF with the commands answers `RDEFINE:`, also when the
profile exists already (`RDEFINE: Profile already defined`). Do not test with
`HELP`: TK5 Update 6 has the commands, and `HELP RDEFINE` and `HELP PERMIT`
answer `COMMAND ... NOT FOUND` there all the same.

**With RAKF 2.0.0 or later: do not edit `PROFILES` by hand; RAKF's maintainer
recommends the commands.**
Define the profile with the RAKF commands `RDEFINE` and `PERMIT`, then reload
the profiles. The commands keep `PROFILES` sorted and refuse a group line that
has no universal line (the reasons are in [Job spool
authorization](jesspool.md), *Create the profiles with the RAKF commands*, which
also says who may run the commands). Start each command in column 1:

```
RDEF MVSMF.CONSOLE CL(FACILITY) UACC(NONE)
PE MVSMF.CONSOLE CL(FACILITY) ID(MVSCONS) ACCESS(READ)
```

The commands answer:

```
RDEFINE: FACILITY profile defined: MVSMF.CONSOLE
RDEFINE: Run RAKFPROF to activate the changes
PERMIT:  access READ    granted to FACILITY/MVSMF.CONSOLE
PERMIT: ID = MVSCONS
PERMIT: Run RAKFPROF to activate the changes
```

Then reload with `S RAKFPROF`; the console acknowledges it with
`RAKFPROF7  RAKF PROFILES UPDATED`. `PROFILES` contains these two lines
afterwards, shown so that you can check the result (class in columns 1-8,
resource from column 9, group from column 53, access from column 61):

```
FACILITYMVSMF.CONSOLE                                       NONE
FACILITYMVSMF.CONSOLE                               MVSCONS READ
```

The universal line (`UACC(NONE)`) closes the resource for everybody; the
`PERMIT` line lets the group `MVSCONS` in, a name chosen for this example.
READ is the only level that matters, and it means every operator command, from
console 0 and without a `UCMAUTH` filter: nothing narrows it per command. Use a
group of its own that holds just the people who may do that, not a broad one
such as `ADMIN` that exists for other reasons.

Three things to know:

- **Without the profile everybody is refused.** An unprotected resource would
  permit the access in RAKF, but mvsMF does not take "no profile" for "allowed":
  the endpoints stay closed until the profile exists. HTTPD still warns at
  startup (`HTTPD425W NO PROFILE FOR FACILITY:MVSMF.CONSOLE --
  /zosmf/restconsoles/* NOT GATED`) about its own route; that warning no longer
  means the console is open.
- **The deploy user needs the profile.** `mbt run restart -- HTTPD` and
  `mbt target console` send `P`, `S` and `D` commands through this service. A
  user without READ is refused with the `500` above. With such a user
  `mbt run restart -- HTTPD` prints `WARNING: P HTTPD went out but its answer
  was lost` (naming the HTTP 500 and "Authorization failed") and then `ERROR:
  restart: HTTPD is still active after P -- not started again`. The restart is
  abandoned and HTTPD keeps running. The same holds for `?fn=version` on a development build, the call that
  confirms a deploy there: the user who checks the build id needs READ too.
  A release deploy is checked with `GET /zosmf/info`, which needs no profile
  (step 5).
- **One profile for both.** There is no separate resource for `/zosmf/test`; a
  user who may use the console may use the test endpoint, and the other way
  round. A release does not register `/zosmf/test` at all, and a build with
  `-DMVSMF_NO_TEST_ENDPOINT` leaves it out of a development build too.

### RAKF before 2.0.0: write the lines into `PROFILES`

A RAKF without `RDEFINE` and `PERMIT`, such as the one of TK5 before Update 6,
has no other way: you write the two lines of the example above into the member
`PROFILES` of `SYS1.SECURE.CNTL` yourself. Do this only on such a system. On
RAKF 2.0.0 or later use the commands: a wrong hand-written table aborts the
reload (the abends are in [Job spool authorization](jesspool.md), *Writing
`PROFILES` by hand*).

1. Keep a copy of `PROFILES`.
2. Add the two lines. Keep the member in ascending order of class, resource and
   group, as [Job spool authorization](jesspool.md) recommends: it is easier to
   read and a duplicate is easier to see. The line for `FACILITY MVSMF.CONSOLE`
   goes among the `FACILITY` lines, and the line without a group (the universal
   access) stands before the line with the group. A second line with the same
   class, resource and group aborts the reload.
3. Use this layout: the class in columns 1-8 (`FACILITY` fills them), the
   resource from column 9, the group from column 53, the access from column 61.
4. Reload with `S RAKFPROF` and look at the console, before the next IPL. A
   reload that worked answers `RAKFPROF7  RAKF PROFILES UPDATED`.

```
FACILITYMVSMF.CONSOLE                                       NONE
FACILITYMVSMF.CONSOLE                               MVSCONS READ
```

The first line closes the resource for everybody, the second lets the group
`MVSCONS` in. On TK5 before Update 6 the layout was measured with the group `ADMIN`
in the second line; `MVSCONS` is the group of this example. The users who may
use the console must be connected to the group you name in the member `USERS` of
`SYS1.SECURE.CNTL`; this guide does not describe that member for an older RAKF.
Everything else in this step applies unchanged, the deploy user included.

## 5. Restart httpd and verify

```
P HTTPD
S HTTPD
```

Then ask the server what it is actually running. On a **release** (the
package from a GitHub release, version `1.5.0` and the like):

```
curl -u USER:PASS 'http://your.host:port/zosmf/info'
```

The field `zosmf_full_version` is the release the live module was built as. A
successful install that still reports the previous version means something else
is shadowing it — see step 3. The call needs no profile; a release does not
register `/zosmf/test`, and `GET /zosmf/test?fn=version` answers `404`. The
release carries no git hash in its answer: the version is the identity of a
tagged build.

On a **development build** (version ending in `-dev`, deployed by `mbt deploy`)
`/zosmf/test` exists, and its `fn=version` also names the git hash the module
was built from:

```
curl -u USER:PASS 'http://your.host:port/zosmf/test?fn=version'
```

That call needs READ on `FACILITY MVSMF.CONSOLE` (see
[Who may use the console service and `/zosmf/test`](#who-may-use-the-console-service-and-zosmftest));
before the profile is defined it answers `500`, category 4, and that is the
check working.

A `-dev` version in `zosmf_full_version` on a system that should run a release
means the module is a development build: it has the diagnostic endpoint. Install
the release package.

### A security system that accepts any user ID

mvsMF has no login of its own. The user ID, the password and the token are
resolved by HTTPD, and every request is authorized for the user ID that HTTPD
hands over. So the answer to every login depends on a security system that says
*no* to a user it does not know.

**RAKF before 2.0.0 does not always say no.** The RAKF of TK5 before Update 6
(RAKF 1.2.x) loads its user table from `SYS1.SECURE.CNTL(USERS)` at the IPL.
When that table is missing or invalid, it answers every logon with return code
0. RAKF 2.0.0 and later (the RAKF of MVS/CE) refuse a user they do not know.
This was measured on TK5 before Update 6; TK4- was not measured. A `USERS` line with a blank
password is enough to make the table invalid: the load stops with
`RAKFUIDS2  INPUT DATA INVALID OR OUT OF SEQ.` and `RAKFUIDSX  ** PROGRAM
TERMINATED **`.

**What HTTPD does about it.** HTTPD 4.5.1 and later make one test logon at every
start, with the reserved user ID `HTTPPRB` and a password that cannot be right.
Two outcomes:

- **The security system refuses it. That is the healthy case.** RAKF writes one
  line for it at every start, and the line is expected, not a fault:

  ```
  RAKF0004 INVALID ATTEMPT TO ACCESS SYSTEM:  USER:HTTPPRB
  ```

- **The security system accepts it.** HTTPD writes

  ```
  HTTPD042W SECURITY SYSTEM ACCEPTS ANY USERID, ALL LOGINS REFUSED
  ```

  and goes on with the start. HTTPD runs, but it refuses every login, for every
  user ID, also for those you defined.

**What the client sees.** Every mvsMF request that needs a user gets a 401,
`/zosmf/info` included. A login at `POST /zosmf/services/authenticate` gets the
answer for a wrong password, with its JSON body; the client cannot tell the two
apart (headers shortened):

```
$ curl -i -X POST -u HERC01:****** -H "X-CSRF-ZOSMF-HEADER: true" http://localhost:8080/zosmf/services/authenticate
HTTP/1.1 401 Unauthorized
Content-Type: application/json
WWW-Authenticate: Basic realm="MVS.EXAMPLE"

{"returnCode":8,"reasonCode":1,"message":"Login failed. Check whether the user ID and password you use for the Basic Auth is correct, and if the user ID has the required SAF permissions."}
```

HTTPD writes no message for a refused login, so the console does not show it.
The one sign is `HTTPD042W` at the start. RAKF with no valid table adds its own
lines at the start: `RAKF0001` and `RAKF0002` for a missing or invalid user
table (the pair appears for HTTPD and for `HTTPPRB`), `RAKF0003` and `RAKF0009`
for a missing or invalid profile table. A rejected user table alone gives
`RAKF0001`, `RAKF0002` and `HTTPD042W`, without `RAKF0003`.

**What to do.**

1. Correct the tables **before the next IPL**. RAKF reads them at the IPL. With
   RAKF 2.0.0 or later use the RAKF commands (`ADDUSER`, `ALTUSER`, `CONNECT`,
   `DELUSER`; `ADDSD`, `RDEFINE`, `PERMIT`, `RDELETE`). Only with an older RAKF
   edit `USERS` and `PROFILES` in `SYS1.SECURE.CNTL`. Then run `S RAKFUSER` and
   `S RAKFPROF`: the console shows `RAKFUIDS4  USER TABLE UPDATED` and
   `RAKFPROF7  RAKF PROFILES UPDATED` when they are loaded.
2. **Restart HTTPD** (`P HTTPD`, `S HTTPD`). HTTPD makes the test once, at the
   start, and does not repeat it: a server that wrote `HTTPD042W` keeps
   refusing logins until it is restarted, also after the tables are right.
3. Read the start again: the good start has the one `RAKF0004` line and no
   `HTTPD042W`.

Two more points. Do not define a user `HTTPPRB`: the server makes one failed
logon with that name at every start. And a login as `STC` is always refused; it
is the account RAKF 1.2.x gives to started tasks. If `HTTPD003W` appears at the
start, HTTPD could not make the test and writes no `HTTPD042W`; correct that
first. HTTPD's own documentation (the *HTTPD User's Guide*, chapter
"Authentication and Security") has the details.

## Upgrading

From 1.2.0 onwards each release's SYSMOD deletes its predecessor, so an upgrade
is the install job and the accept job of the new package. Do **not** run the
uninstall job's `DELETE` step in between: it names the data sets the new install
is about to use.

**1.5.0 deletes `TZMF142`, `TZMF141` and `TZMF140`.** So 1.4.2, 1.4.1 and 1.4.0
upgrade to 1.5.0 directly. **A system at 1.3.0 or older installs 1.4.0 first,
then 1.5.0.**
A TK5 system that still has the mvsMF that TK5 carries follows
[TK5: mvsMF is already there](#tk5-mvsmf-is-already-there). Check which level
owns the module before you start:

```
//LIST    EXEC SMPAPP
//SMPCNTL  DD  *
 LIST CDS  MOD(MVSMF) .
 LIST ACDS MOD(MVSMF) .
/*
```

`FMID = TZMF142`, `TZMF141` or `TZMF140` means the direct way, `TZMF130` or
older the way over 1.4.0. An id that is not found means a fresh install (or a
hand-copied `MVSMF`, see below).

**After an upgrade there is no way back through SMP `RESTORE`, not even before
the accept job.** SMP refuses it with RC 12. Before you submit the install job,
make sure that you have the package of the release you run now: installing it
again is the way back, see
[Returning to the earlier release](#returning-to-the-earlier-release).

**Copy the libraries and the SMP data sets before you submit the install job.**
The header of the job asks for it. Take all copies at the same point in time, so
that the inventory and the libraries match:

- the product libraries `MVSMF.LINKLIB` and `MVSMF.AMVSMFLD`
- the SMP data sets that the procedure `SMPAPP` names: `SYS1.SMPACDS`,
  `SYS1.SMPACRQ`, `SYS1.SMPCDS`, `SYS1.SMPCRQ`, `SYS1.SMPMTS`, `SYS1.SMPPTS`,
  `SYS1.SMPSCDS` and `SYS1.SMPSTS` (the same on TK5 and on MVS/CE)

Use the backup method of your system. The SMP data sets serve the whole system:
a copy that you put back also takes back the SMP work done after you took it. A
restore from such a copy was not run for this guide. The way back that was run
is [Returning to the earlier release](#returning-to-the-earlier-release).

**Expected return codes of an upgrade to 1.5.0.** RECEIVE and APPLY CHECK end
RC 00. The APPLY ends **RC 04**, on `HMA2461 ... NOT FOUND ON SMPSCDS LIBRARY`
for the deleted id: a deleted SYSMOD has no backup entry. That is expected, the
install job ends CC 0004, and the accept job runs through. Measured on TK5 test
containers, from 1.4.2, from 1.4.1 and from 1.4.0. A fresh install ends RC 00
throughout. If the earlier release was applied and never accepted, the APPLY
ends RC 00 and prints no `HMA2461` (measured from 1.4.1).

**Stop HTTPD before the install job and start it afterwards:**

```
P HTTPD
(copy the libraries and the SMP data sets)
(run the install job)
S HTTPD
```

The APPLY replaces `MVSMF` in `MVSMF.LINKLIB`, which a running HTTPD holds in
its STEPLIB and loads the module from on every request. A request that arrives
while the member is being replaced can find no module, and a copy that lands
in a new extent may not be visible to the running server. Neither has been
measured; stopping first avoids both. Upgrading HTTPD in the same window needs
only the one stop and start. Then check the level as in step 5.

**1.4.2 and 1.5.0 change what a request may hold.** Since 1.4.2 a data set or
member name must be an MVS name, the value of `dslevel` may hold only level
characters, and a job submit from a data set needs READ on that data set. Since
1.5.0 creating a data set takes only known values for `dsorg`, `recfm` and
`alcunit`, and a JSON control body is limited to 65536 bytes. See the
[CHANGELOG](https://github.com/mvslovers/mvsmf/blob/main/CHANGELOG.md).

### From 1.5.0 the library has a DD name of its own

From 1.5.0 SMP installs `MVSMF.LINKLIB` through the DD name `ZMFLINK`. Up to
1.4.2 it used `LINKLIB`, which the SMPAPP procedures use for `SYS1.LINKLIB`.
SMP records the DD name with every module, and it deletes the module of an
older level through the name it recorded. That is why the `APPLY CHECK`,
`APPLY` and `ACCEPT` steps of the jobs carry two statements for the same data
set:

```
//HMASMP.LINKLIB  DD  DISP=SHR,DSN=MVSMF.LINKLIB
//HMASMP.ZMFLINK  DD  DISP=SHR,DSN=MVSMF.LINKLIB
```

**Do not remove the `LINKLIB` statement.** Without it the delete of the old
module goes to `SYS1.LINKLIB`. Measured on an MVS/CE test system with a
stand-in member `MVSMF` in `SYS1.LINKLIB`: the `APPLY` ended RC 04 with the
same `HMA2240` line as a good run, and the stand-in was gone.

An upgrade from 1.4.x needs no change to the jobs. `MVSMF.LINKLIB` keeps its
name, and so does the STEPLIB of HTTPD. An SMP job of your own for 1.5.0 or
later names the DD `ZMFLINK`, not `LINKLIB`.

### Returning to the earlier release

After an upgrade, `UCLIN` and `REJECT` take the place of the `RESTORE` that SMP
refuses: you remove mvsMF from the inventory and install the earlier release
again. This was run on TK5 test containers that had gone to 1.5.0 and had not
accepted it, coming from an accepted 1.4.2, from an accepted 1.4.1 and from a
1.4.1 that was only applied. Not run: the way back after 1.5.0 was accepted,
and the way back to 1.4.0.

1. Stop HTTPD.
2. Submit the `UCLIN` job of
   [Free the inventory entries](uninstall.md#1-free-the-inventory-entries). In
   the first `DEL` of the `UCLIN ACDS` block write the id of the release you
   had, for example `TZMF142`, and leave `TZMF150` in the first `DEL` of the
   `UCLIN CDS` block (see
   [Applied, not accepted](uninstall.md#applied-not-accepted)). The job ends
   RC 08, for the ids that a zone does not hold. Do not scratch any data set, and
   leave the configuration of HTTPD as it is.
3. Reject the package of 1.5.0 with `REJECT S(TZMF150)`, using the job in
   [The package in the SMP PTS](uninstall.md#the-package-in-the-smp-pts). It
   ends RC 04.
4. If the earlier release was never accepted, the PTS holds its package too.
   Reject it in the same way, for 1.4.1 with `REJECT S(TZMF141)`. Without that,
   its install job ends RC 08 with
   `HMA3862 ** SYSMOD TZMF141 ALREADY RECEIVED`.
5. Submit the install job of the earlier release, start HTTPD, check the version
   (see [Restart httpd and verify](#5-restart-httpd-and-verify)) and submit its
   accept job. The package of 1.4.0 has no accept job: its install job runs the
   `ACCEPT` itself.

### Do not install 1.5.0 straight over 1.3.0

`TZMF130` keeps owning `MOD(MVSMF)`. The install job of 1.5.0 ends RC 00 in every
step, the APPLY prints the module as `NOT SEL`, and the old module keeps running.
`TZMF150` is then applied, `TZMF140`, `TZMF141` and `TZMF142` are entered as
deleted in the target zone, and the entry `LMOD(MVSMF)` names both DD names,
`LINKLIB` and `ZMFLINK`. The package of 1.4.0 does not install over deletion
entries like these: it fails with
`HMA3792 ** SYSMOD TZMF140 SELECTED FOR APPLY IS DELETED`, and its `ACCEPT`
step still runs (measured after 1.4.2).

If you did this, **do not accept `TZMF150`.** While it is only applied, this was
measured to work (TK5 test container, HTTPD stopped):

1. Restore it. The `RESTORE` takes `TZMF150` out of the inventory, sets
   `LMOD(MVSMF)` back to `LINKLIB` alone, and mvsMF still answers 1.3.0:

   ```
   //MVSMFRST JOB (SYS),'MVSMF RESTORE',
   //             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1),
   //             REGION=4096K
   //RESTORE EXEC SMPAPP
   //HMASMP.LINKLIB  DD  DISP=SHR,DSN=MVSMF.LINKLIB
   //HMASMP.ZMFLINK  DD  DISP=SHR,DSN=MVSMF.LINKLIB
   //HMASMP.MVSMFLOD DD  DISP=SHR,DSN=MVSMF.MVSMFLOD
   //HMASMP.AMVSMFLD DD  DISP=SHR,DSN=MVSMF.AMVSMFLD
   //SMPCNTL  DD  *
    RESTORE S(TZMF150) .
   /*
   //
   ```

2. Remove the three deletion entries from the target zone:

   ```
   //MVSMFUTB JOB (SYS),'MVSMF UCLIN',
   //             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1),
   //             REGION=4096K
   //UCLIN   EXEC SMPAPP
   //SMPCNTL  DD  *
    UCLIN CDS .
     DEL SYSMOD(TZMF140) .
     DEL SYSMOD(TZMF141) .
     DEL SYSMOD(TZMF142) .
    ENDUCL .
   /*
   //
   ```

3. Install 1.4.0, then 1.5.0. On the test system both went through.

**The same with the package of 1.4.2** (measured with that package): the
`RESTORE` job keeps `HMASMP.LINKLIB`, has no `HMASMP.ZMFLINK` statement and says
`RESTORE S(TZMF142)`; the `UCLIN` job deletes `TZMF140` and `TZMF141`.

### From 1.3.0 to 1.4.0

**Upgrading from 1.3.0 to 1.4.0: define the console profile and add the route.**
1.4.0 checks READ on the RAKF resource `FACILITY MVSMF.CONSOLE` for every
console request and every `/zosmf/test` request, and refuses all users, an
administrator included, until the profile is defined and READ granted. Before
you start the new level:

- define the profile and grant READ to those who may issue operator commands,
  **the deploy user included** (step 4, *Who may use the console service*). With
  RAKF 2.0.0 or later use the commands `RDEFINE` and `PERMIT`. A RAKF before
  2.0.0, such as the one of TK5 before Update 6, does not have them: write the
  two lines into `PROFILES` as step 4 shows under *RAKF before 2.0.0*, then
  reload with `S RAKFPROF`;
- add the fourth route line of step 4 to the HTTPD parmlib member, before
  `/zosmf/*`. An existing system has the three lines of 1.3.0. The check in
  mvsMF does not depend on the line, but the line makes HTTPD refuse a user
  without READ one layer earlier.

After the restart, `?fn=version` answers `500` until the caller has READ; that
is the check working (step 5).

**Upgrading from 1.3.0 to 1.4.0: define the JESSPOOL profiles too.** 1.4.0
decides for every job who may see, read and purge it. Without a profile in the
RAKF class `JESSPOOL` every user, an administrator included, sees only their own
jobs, and `owner=*` lists only those. If a client or a tool relied on seeing the
jobs of others, for example a started task found with `owner=*`, create the
profiles before you start the new level. The commands need **RAKF 2.0.0 or
later**. Create the profiles with `RDEFINE` and `PERMIT`, then
reload with `S RAKFPROF`: **with these commands, do not edit `PROFILES` by hand;
RAKF's maintainer recommends the commands.** The rules, the commands and examples
are in [Job spool authorization](jesspool.md) (section *Create the profiles
with the RAKF commands*). The job authorization is described and tested for
RAKF 2.0.0 or later. A RAKF before 2.0.0, such as the one of TK5 before Update
6, has no class table and has not been tested with job profiles. Without a profile,
every user sees only their own jobs, as the prerequisites say.

`RESTORE` and `REJECT` are not the way to make room for a new level. Both are
refused once the FMID has been accepted.

## Coming from a hand-copied MVSMF

mvsMF 1.0.0 and 1.0.1 shipped without an install package, so a system that ran
them has the `MVSMF` module in a library SMP knows nothing about. Two shapes
have been met: a library of its own (`MVSMF.V1R0M0.LINKLIB` on TK5), and a
copy placed into a non-SMP `HTTPD.LINKLIB` beside HTTPD itself (MVS/CE). There
is no SMP level to upgrade from; treat it as a fresh install and retire the
copy:

1. **Install as above** (steps 1 to 4). The package's SYSMOD names its
   predecessor for deletion. On a system that never had it, nothing is deleted
   and the APPLY still ends RC 00. SMP still records the deletion: a `LIST` of
   the predecessor id is expected to show `TYPE = FUNCTION` / `DELBY = …`, a
   tombstone SMP leaves even for an id that was never installed. It marks the
   id as spent, and an uninstall has to name it.
2. **Put `MVSMF.LINKLIB` first in the STEPLIB** (step 3). While the
   hand-copied module sits in a library ahead of it, that copy is what runs.
3. **Replace the old route lines** with the four of step 4. A `MOD=MVSMF`
   line without `AUTH=` is public to HTTPD. After the restart an
   unauthenticated request must be refused:

   ```
   curl -i 'http://your.host:port/zosmf/restjobs/jobs'      # expect 401
   ```

4. **Restart and check the level** with `GET /zosmf/info` (step 5). Once it
   reports the release you installed, retire the old library, so the copy
   cannot come back to the front of a concatenation later. A library of its own
   can simply be scratched.

**If the old copy sits in a non-SMP `HTTPD.LINKLIB`,** that library is HTTPD's
problem before it is mvsMF's: HTTPD's own allocation job cannot allocate
`HTTPD.LINKLIB` while the old one exists. Rename it aside first (IDCAMS
`ALTER HTTPD.LINKLIB NEWNAME(…)`, which renames catalog entry and VTOC entry on
MVS 3.8j), install HTTPD and then mvsMF through SMP, and scratch the renamed
library whole once both run — the hand-copied `MVSMF` and anything copied in
alongside it go with it. HTTPD's side of this is
[mvslovers/httpd#295](https://github.com/mvslovers/httpd/issues/295).

## Removing mvsMF

See [uninstall.md](https://github.com/mvslovers/mvsmf/blob/main/docs/uninstall.md).
