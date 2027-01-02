# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/).

mvsMF is a **CGI module**: it runs inside HTTPD's address space with its own
statically linked C runtime, so the libc370 version named in an entry below is
the one *this* module was built against. Relinking the server does not change
it, and `HTTPD005I` reports the server's, not mvsMF's.

## [Unreleased]

mvsMF is built against UFSD (ufsd) 2.1.0 and HTTPD (httpd) 4.7.0.

### Read this first

- **The USS endpoints need UFSD 2.x and HTTPD 4.7.0 or later.** UFSD 1.x is not
  supported any more. Upgrade UFSD, HTTPD and mvsMF together.
- **Owner and group in a file listing are numbers** on a UFSD 2.0 disk, for
  example `"0"`, not names.
- **The recursive delete of a UNIX directory needs UFSD 2.1.0 or later.** With
  UFSD 2.0.0 it answers 500 `Recursive delete needs UFSD 2.1.0 or later` and
  deletes nothing. The other requests work with UFSD 2.0.0.
- **A slow upload is now cut off.** A client that stays below about 4 KB/s is
  given up: after about 30 seconds if it sends next to nothing, later the closer
  it comes to 4 KB/s. No request waits more than about 30 minutes for its body.
  These limits count the waiting for the client only: data set and member
  uploads have no upper limit on their size or their total duration.
- **Some data set renames to another catalog are now refused.** They answered
  204 and left the data set unreachable under both names, see "Fixed" below.
  A data set that an earlier release renamed this way stays as it is.

### Changed

- **Change of behaviour:** two writes that could not be carried out are refused
  with 400 and change nothing (#758): a `PUT` of a data set or member with
  `X-IBM-Data-Type: record` (reason 16), and a `PUT` to a `DSORG=DA` data set
  (reason 17). Before, a record mode write answered 204 and stored something
  else than was sent, or answered 500 and left the target empty; a write to a
  direct access data set replaced its records and answered 204. Use `binary` or
  `text`.
- **Change of behaviour:** the time a request may wait for its body is limited.
  Before, every byte received started the 10 second count again. Now a request
  is also given up when a client stays below about 4 KB/s (after about 30
  seconds of waiting if it sends next to nothing, later the closer it comes to
  4 KB/s) and after about 30 minutes of waiting in total. It is answered
  as a client that stops sending is answered, the connection is closed and
  `MVSMF007W` is written once. This applies to every request body (#741).
- A recursive delete takes a tree of at most 24 directory levels, the directory
  of the request counted. A deeper one answers 400 `Directory tree is too deep
  for a recursive delete`. The paths in the tree may now be longer than 255
  characters.
- A recursive delete does not enter a file system mounted below the directory.
  It stops there with 400 `A file system is mounted below the directory`.
- The USS endpoints answer 503 `UFSD not reachable or a different level` (was
  `UFSD subsystem not available`) when no UFSD of the 2.x line can be reached,
  also behind an HTTPD older than 4.7.0.
- **Change of behaviour:** a USS request acts as its own user and UFSD enforces
  the permissions of files, directories and mounts. A refused access answers
  500 `category` 4 with `Permission denied` or `Operation not permitted` (was
  500 `Unknown UFSD error`, `category` 10). A user without a line in
  `/etc/passwd` of UFSD's root file system is `nobody` (#607).
- If the UFS session cannot be set to the user of the request, a USS request
  touches nothing. HTTPD sets the user first, so the answer is normally 503
  `UFSD not reachable or a different level` with `HTTPD046E` on the console.
  If only the call of mvsMF fails, it is 500 `The UFS user of the request could
  not be set` with `MVSMF302E`; before, mvsMF did not check that failure (#607).
- The `mode` of `POST /zosmf/restfiles/fs/<path>` now takes effect. Without it
  a file is created `rw-r--r--` and a directory `rwxr-xr-x`. A file path of 252
  to 255 characters can now be created.
- A request that sends a `mode` takes a path of at most 251 characters. With 252
  to 255 characters it answers 400 `Path name too long to set a mode` and
  creates nothing, also for a directory, which was created before. Leave the
  `mode` out to create such a path.
- **Change of behaviour:** a `mode` that cannot be read is now refused. `POST
  /zosmf/restfiles/fs/<path>` answers 400 `Invalid 'mode': must be a permission
  string like 'rwxr-xr-x'` and creates nothing. Before, it answered 201 and
  ignored the value (`"0600"` and `600` gave the default permissions) or took
  every character other than `-` as a permission (nine blanks gave
  `rwxrwxrwx`). The value must be a string of nine characters, three times `r`,
  `w` and `x` in this order with `-` for a permission that is not given. The
  letters count in either case (`RWXRW-RW-`). A request without `mode` is
  unchanged.

### Fixed

- A request for a data set that is cataloged on a volume that is not mounted
  stopped the whole server until an operator replied to `IEF238D` or to a tape
  mount request. Reading, writing, deleting, renaming, every member request and
  a submit from such a data set are now answered at once with 500 `A volume of
  the data set is not mounted`, and nothing is changed. This covers a volume
  that is offline, one missing volume of a multi-volume data set, and every data
  set cataloged on tape, mounted or not. A disk that was varied offline and
  online again is served as before (#707).
- Uploads that run at the same time hold each other up much less. mvsMF reads a
  request body in blocks of up to 256 bytes instead of one byte at a time, and
  while it receives a text upload into a data set or member it pauses 10 ms
  after every 4 KB. Measured on one CPU with four uploads at the same time:
  - UNIX files: no upload stood unread for 5 seconds or more, 8 to 18 seconds
    before, and the same files took about a third of the time.
  - Text into data sets or members, 600 KB each: below 5 seconds in every
    round, 9 to 18 before (data sets).
  - Text, 1 MB each: up to 6 seconds into data sets, 19 before, and up to 3
    seconds into members.

  Uploads into data sets are still finished one after another, also when four
  start at once. The pause has a price: a single text upload of 1 MB took 7.7
  seconds, 5.4 without the pause and about 13 before this change. Binary uploads
  into data sets are not helped, see "Known issues". Uploads that follow each
  other without a pause are still served unevenly: some of them can take a
  minute while others finish in seconds, see #753 (#594).
- **Change of behaviour:** a job submit with a X'00' byte in the JCL is now
  refused with 400 `JCL line <n> holds a X'00' byte; the job was not
  submitted`, and no job is created. Before, the JCL was cut at that byte and
  the shorter job was submitted and reported as accepted: inline JCL lost
  everything behind the byte, a submit from a data set lost the rest of that
  record. This also applies to binary data in an in-stream `DD *`, such as an
  object deck, which did not arrive whole before either. A data set whose
  records are padded with X'00' at the end is still submitted. A record that
  holds nothing but X'00' was left out of the job without a word: in a
  `RECFM=F` data set it is now refused as well, in a `RECFM=V` or `U` data set
  it is still skipped (#699).
- A few authenticated clients that send their request bodies very slowly could
  keep every worker of the server busy, and the write lock of a data set or
  library, for as long as they kept sending (#741).
- Listing a directory the caller may not read is refused. It answered 200 with
  one item that described the directory itself (#607).
- A recursive delete removes an empty directory the caller may not read, as the
  delete without `recursive` does. It answered 500 (#607).
- A create request whose body arrived in pieces is now refused with 400 `The
  request body is shorter than the Content-Length`, and nothing is created.
  Before, HTTPD handed on the first piece only and the answer could still be
  201: a file or directory without its `mode` got the default permissions, so a
  file asked for as `rw-------` was readable by everyone, and a data set was
  allocated without the values behind the cut. This affects `POST
  /zosmf/restfiles/fs/<path>` and `POST /zosmf/restfiles/ds/<dataset>` with a
  `Content-Type`; the request is not completed from the later pieces, send it
  again (#738).
- A data set rename to a name that no RAKF profile covers, outside the caller's
  own qualifier, is now refused before anything is changed, with the answer a
  new name denied by a profile gets (500, `category` 4). Before, TK5 answered
  "Rename operation failed" and wrote `MVSMF104E` to the console, and MVS/CE
  renamed the data set, which its owner could then no longer open. Only systems
  without a `DATASET *` profile are affected (#661).
- A data set rename to a name of another catalog no longer answers 204 while the
  data set can be reached under neither name. It is refused with 500 before
  anything is changed when the caller may not update the catalog of the new
  name, as for an ordinary user of TK5 Update 6 or MVS/CE who renames from a
  user catalog into the master catalog; and for every user when the data set
  cannot be moved to another catalog: VSAM and ISAM, more than one volume,
  password protection, aliases, a generation name (`GnnnnVnn`), a volume that is
  not online. Renames within one catalog are unchanged (#667).

### Known issues

- Binary uploads into data sets that run at the same time can still stall. With
  four of them on one CPU, one was left unread for up to 14 seconds (1 MB each,
  RECFM=FB) or 22 seconds (4 MB each, RECFM=U). Larger files were not measured
  and may stand longer. Two text and two binary uploads of 1 MB at once left a
  text one unread for up to 5 seconds and a binary one for up to 10. All
  contents were correct. Upload one file at a time, or set a generous time
  limit in the client. (#753)

## [1.5.0] - 2027-01-01

A release about requests that run at the same time. Up to 1.4.2, parallel
writes into one data set could mix or lose content although every upload was
reported as successful, and a rename or delete next to other requests could
stop the server. Writers of one data set now take turns, and the common case of
rename and delete no longer stops the server. FMID `TZMF150`, and its SYSMOD
deletes `TZMF142`, `TZMF141` and `TZMF140`, so 1.4.x upgrades directly. Built
with CC/370 (cc370) 1.6.6 against LIBC/370 (libc370) 2.30.6, HTTPD (httpd)
4.4.0, UFSD (ufsd) 1.5.1 and crypto370 1.0.1; these are build levels, not the
levels to run.

### Read this first

- **The USS endpoints need UFSD 1.5.x, not 2.0.** mvsMF 1.5.0 does not find a
  UFSD 2.0 server, and HTTPD 4.7.0 works with UFSD 2.0 only: if you use these
  endpoints, do not upgrade to either yet. Run HTTPD 4.6.0 and the UFSD 1.5.4
  server or a later 1.5 level. Details are in [What you need
  first](https://github.com/mvslovers/mvsmf/blob/v1.5.0/docs/installation.md#what-you-need-first).
- **After an upgrade there is no way back through SMP `RESTORE`.** Before you
  install, copy the libraries of the product and the SMP data sets, and keep the
  package of the release you run now: [Upgrading](docs/installation.md#upgrading).
- **Do not remove the `//HMASMP.LINKLIB` statement from the jobs.** Without it
  the delete of the old module goes to `SYS1.LINKLIB`: [From 1.5.0 the library
  has a DD name of its
  own](docs/installation.md#from-150-the-library-has-a-dd-name-of-its-own).
- **From 1.3.0 or older, install 1.4.0 first.** Do not install 1.5.0 straight
  over 1.3.0: every step of the install job ends RC 00, SMP prints the module as
  `NOT SEL` and the old module keeps running. The way out is in [Do not install
  1.5.0 straight over
  1.3.0](https://github.com/mvslovers/mvsmf/blob/v1.5.0/docs/installation.md#do-not-install-150-straight-over-130).
- **TK5 carries mvsMF without an entry in SMP.** Stop HTTPD and rename or
  scratch its `MVSMF.LINKLIB` before you install: [TK5: mvsMF is already
  there](docs/installation.md#tk5-mvsmf-is-already-there).

### Changed

- SMP installs `MVSMF.LINKLIB` through the DD name `ZMFLINK` instead of
  `LINKLIB`, which the standard SMP procedures use for `SYS1.LINKLIB`. Data set
  names and the way you install stay the same. The install and accept jobs carry
  a statement for each of the two names, both for `MVSMF.LINKLIB`: do not remove
  the one for `LINKLIB`, an upgrade from 1.4.2 or older deletes the old module
  through it. An SMP job of your own for this or a later release names
  `ZMFLINK` (#654).
- The install and accept jobs of the package promise that a `RESTORE` can take
  the installation out again before the `ACCEPT` only after a first install.
  After an upgrade SMP refuses the `RESTORE` with RC 12 and `HMA2452`: the
  install job now says so at its top, and asks for a copy of the libraries of
  the product and of the SMP data sets before you submit it (#683).
- Built with cc370 1.6.6, up from 1.6.3. The linker (`ld370`) up to 1.6.5
  could leave a section out of a load module without any message and with
  return code 0 (mvslovers/cc370#1052).
- Built with libc370 2.30.6, up from 2.29.1. Temporary data set names are now
  unique in the server's address space: up to libc370 2.30.1 two programs in
  one server could name the same one, and one of them ended with abend S213.
  The data set list uses such a data set (mvslovers/libc370#942). The patterns
  of the data set, member and job lists are matched in bounded time
  (mvslovers/libc370#949) (#650).
- Renaming a data set to a name that belongs to another catalog now catalogs
  the data set in that catalog. Before, the entry stayed in the old catalog,
  where the new name is not found, or the rename failed (#672). This does not
  hold for a data set that is still renamed with IDCAMS `ALTER`, for example
  because the caller may not update the catalog of the new name: the answer can
  be 204 and the new name is then not found (#667).
- Creating a data set accepts only known values for `dsorg` (`PS`, `PSU`, `PO`,
  `POU`, `DA`, `DAU`), `recfm` (`F`, `V` or `U`, followed by any of `B`, `S`,
  `T`, `A`, `M`, each at most once, `A` and `M` not together) and `alcunit`
  (`TRK`, `CYL`), in upper or lower case. Any other value is refused with 400.
  An empty `alcunit` is treated like a missing one (`TRK`). `BLK`, which the
  documentation listed for `alcunit`, is not accepted.
- A JSON control body is limited to 65536 bytes: creating a data set, renaming
  a data set or member, cancelling a job, submitting a job from a data set or
  file (`Content-Type: application/json`), creating a USS file or directory,
  the USS utilities and the console command. A longer body is answered with
  413. JCL submitted inline and USS file contents keep their limit of less
  than 16 MB.
- Writing, deleting or renaming a PDS member can now wait for another request
  that writes the same library, and answer 503 "Data set ... is in use by
  another write request; try again later" after 10 seconds. Nothing is changed
  then; repeat the request. A client that sends an upload slowly keeps the
  library busy for as long as the upload takes, and one that stops sending is
  given up after about 10 seconds. Reading, and writing into another data set,
  does not wait (#674).
- A member write into a library that cannot be allocated, typically because a
  job holds it exclusively, answers 500 "The data set could not be locked for
  writing; nothing was changed", and the console shows `MVSMF108E`. Deleting a
  member of such a library answered 404 "Member not found" before (#674).
  Deleting or renaming a member answers the same when the job takes the library
  while the request waits for another writer (#693).
- Writing a sequential data set can now wait for another request that writes the
  same data set, and answer 503 "Data set ... is in use by another write
  request; try again later" after 10 seconds. The data set is unchanged then.
  Writes of other data sets and reads do not wait (#693).
- Writing a sequential data set that a job holds exclusively answered 404
  "Dataset not found". It now answers 500 "The data set could not be locked for
  writing; nothing was changed", with `MVSMF108E` on the console. A program that
  holds a data set exclusively and takes the same write lock is waited for, for
  sequential and partitioned data sets alike (#693).
- A write of a data set that another program is using now tries for about a
  second before it answers 500, and the console shows `MVSMF114E` instead of
  `MVSMF101E`. A write never allocates a new data set (#693).

### Fixed

- Overlapping requests no longer fail with an S913 abend on a data set the user
  has access to.
- Renaming a data set while the server worked on other requests could stop the
  whole server: no request was answered any more and `CANCEL` had no effect.
  Deleting one could fail although it was not in use. With libc370 2.30.6 this
  is fixed for a cataloged non-VSAM data set on one volume
  (mvslovers/libc370#975). The other cases still go through IDCAMS and can still
  fail or stop the server next to other requests: VSAM and ISAM data sets, data
  sets on more than one volume, password-protected data sets, a catalog entry
  whose volume is not online or whose data set is not on that volume, and for a
  rename also a generation name (`GnnnnVnn`) as old or new name, a data set
  that has aliases, and a user who may not update the catalog of the new name;
  for a delete also a data set that the HTTPD address space has allocated, for
  example through a DD statement of its procedure. A failed rename or delete of
  a data set is answered as before. Where it is done without IDCAMS, the console
  message now carries return code 8 (#672).
- Two requests that wrote the same sequential data set at the same time could
  both be answered 204 while the data set held a mix of both contents. They now
  take turns, whether they name the data set or a catalog alias of it. TSO
  editors and batch jobs do not take part (#693).
- Requests that wrote members into the same partitioned data set at the same
  time overwrote each other's blocks: members ended up with the content of
  another member, with mixed content, empty or missing, and the upload was
  answered 204. Member upload, delete and rename now take turns per data set,
  whether the request names the data set or a catalog alias of it. TSO editors
  and batch jobs do not take part, so they are not protected against (#674).
- The `SHA256SUMS` file of a release lists every other file of that release: the
  install package (`.tar.gz` and `.zip`), the load module XMIT and both manuals.
  It listed only the manuals before (#585).
- Submitting a job could answer 404 "not found" although JES2 had accepted the
  job and run it: a short job whose output is printed and purged at once was
  gone before mvsMF read it back for the response. A client that took this for a
  failure could run the job a second time. The submit now answers 200 with the
  job name and id; `status`, `retcode` and `class` are `null` in that case
  (#625).
- Creating a data set the caller may not create ended, on TK5 and other systems
  at the same service level of the MVS allocation routines, in "Internal server
  error (abend S130)". mvsMF now checks the authority (ALTER on the new name)
  before it allocates, and answers the documented "Dynamic allocation Error".
  Such a refusal no longer writes a RAKF message to the console. Every such
  refusal on those systems also left storage behind in HTTPD's region until
  HTTPD was restarted, so repeated attempts reduced the storage available to
  the server (#621).
- Creating a data set under a name that no RAKF profile covers, outside the
  caller's own qualifier, ended on TK5 in "Internal server error (abend S130)",
  for administrators too, and every such request left storage behind in HTTPD's
  region. mvsMF now answers "Dynamic allocation Error" without attempting the
  allocation, which could not succeed: MVS/CE already answered the same. Only
  systems without a `DATASET *` profile are affected (#656).
- A recursive delete of a USS directory (`X-IBM-Option: recursive`) did not
  check the length of the paths it built inside the tree. A path of 256
  characters or more was cut, and the delete then acted on the shortened path,
  which could name another entry. It now stops with 400 "Path name too long"
  before it touches that entry. What was removed before stays removed, and the
  directory named in the request is not removed (#549).
- Listing a path that names a file (`GET /zosmf/restfiles/fs?path=`) no longer
  has a limit of its own for the file name; from 60 characters on it answered
  400 "Filename too long". A UFSD 1.5.x file system holds names of at most 59
  characters, so there such a request now answers 404 "File not found". A
  missing parent directory also answers "File not found", where it answered
  "Path not found" (#596).
- Creating a USS file at a path of 252 to 255 characters answered 200 with the
  message "Success" and made no file. It now answers 400 "Path name too long".
  A directory takes up to 255 characters, as before. A request to create a file
  where a directory exists now answers "File or directory already exists"
  instead of "Is a directory" (#599).
- `%` in the `dslevel` value of the data set list is now a wildcard, next to
  `*` and `?`, and stands for exactly one character. It was compared
  literally, so a level holding it answered 200 with an empty list (#617).
- The install job ran `APPLY CHECK` and `APPLY` although the `TSO RECEIVE` of
  the sample library (step `RECV2`) had failed, and could then apply a package
  that an earlier run had received. Both steps are now skipped (#683).

### Known issues

- Known limitation: on a system with two CPUs the server can stop answering
  while several data set requests run in parallel. The cause is a defect in
  MVS 3.8j, not in mvsMF: with two CPUs, MVS can lose track of a task that is
  ready to run. 1.4.1 behaves the same way. To avoid it, run the system with
  one CPU; in the tests run so far it did not happen there. (#709)
- Known limitation, only on systems whose RAKF profiles have no `DATASET *`
  entry (the profiles TK5 and MVS/CE ship have one): a data set rename to a name
  that no profile covers, outside the caller's own userid, is not refused up
  front. On MVS/CE the answer is 204 and the data set has the new name, but it
  can then not be opened, by an administrator either: reading it answers 500
  with an S913 abend. It is readable again once a profile covers the new name.
  TK5 answers 500 and changes nothing. (#661)
- Renaming a data set to a name in a catalog that the caller may not update can
  answer 204, and the new name is then not found. The data is still on the
  volume. As they are shipped, TK5 Update 6 and MVS/CE give an ordinary user no
  update access to the master catalog, so do not rename a data set from a user
  catalog to a name whose first qualifier has no catalog alias. After a rename,
  check that the data set opens under its new name. (#667)
- Parallel uploads of USS files can stall: with two or more uploads at the same
  time, single uploads can stand still, usually for 30 to 80 seconds and in one
  measured case for more than 300. Every upload that was reported as
  successful had the correct content. Upload one file at a time, or set a
  generous time limit in the client. (#594)
- An upload that stops leaves half a data set: if the client sends nothing for
  more than 10 seconds in the middle of an upload, mvsMF gives up and answers
  500. The previous content is gone, and what had arrived until then is in its
  place. This was measured with a text upload to a sequential data set; members
  were not measured. Repeat the upload. (#719)
- Writers can be refused under load: a write waits up to 10 seconds for other
  writers of the same data set and is then answered 503. A refused request
  changes nothing; repeat it. This was seen with several clients that uploaded
  large members into one library. (#720)

## [1.4.2] - 2026-12-27

A fix release for 1.4.1. Names taken from a request are checked before they are
used, a job submit from a data set requires READ on it, and the create request
reads its body like the other endpoints. FMID `TZMF142`, and its SYSMOD deletes
`TZMF141` and `TZMF140`, so an upgrade from 1.4.1 or 1.4.0 needs nothing beyond
the package. Built against **libc370 2.29.1**, as 1.4.1.

### Read this first

- **From 1.3.0 or older, install 1.4.0 first.** Do not install 1.4.2 straight
  over 1.3.0: every step of the install job ends RC 00, SMP prints the module as
  `NOT SEL`, the old module keeps running, and the package of 1.4.0 then no
  longer applies. The way back is in the installation guide,
  [Upgrading](docs/installation.md#upgrading).
- **TK5 carries mvsMF without an entry in SMP.** Stop HTTPD and rename or
  scratch its `MVSMF.LINKLIB` before you install: [TK5: mvsMF is already
  there](docs/installation.md#tk5-mvsmf-is-already-there).

### Changed

- Dataset and member names taken from a request are now checked against the
  MVS name rules before they are used, on the data set and member endpoints
  and on job submit from a data set (`PUT /zosmf/restjobs/jobs` with a `file`
  value): at most 44 characters in qualifiers of 1 to 8 characters, each
  starting with a letter or `$ # @`, followed by letters, digits, `$ # @` or
  `-`. A member follows the same rule without `-` and also allows `{` after the
  first character. Any other name is refused with 400. The listing values
  `start` and `pattern` are unaffected: the member list's `pattern` takes `*`
  and `%`; `start` is a name without wildcards.
- The data set list (`GET /zosmf/restfiles/ds`) checks the characters of
  `dslevel`: letters, digits, `$ # @`, `-`, `.`, `*`, `?` and `%`. Its
  wildcards are `*` and `?`. Any other character is refused with 400.
- A data set name with a qualifier of more than 8 characters is now answered
  with 400. Before, such a request was answered with 404 or 500.
- Submitting a job from a data set requires READ on that data set, as
  `GET /zosmf/restfiles/ds/{dsn}` does.
- Creating a data set (`POST /zosmf/restfiles/ds/{dsn}`) reads the request body
  the same way the other endpoints do. A body too large for the server to hold
  is answered with 413. An HTTPD before 4.5.0 itself answers a create request
  with a `Content-Length` of 4000 bytes or more with 413 and the plain text
  `413 Payload Too Large`.

## [1.4.1] - 2026-11-07

A release that stops data loss when writing to a data set with spanned records
and a response that looked complete after a read had failed, and that adds ISPF
statistics to the member list. FMID `TZMF141`, and its SYSMOD deletes
`TZMF140`, so an upgrade from 1.4.0 needs nothing beyond the package. Built
against **libc370 2.29.1**, up from 2.25.1.

### Read this first

- **Run httpd 4.5.1 or later, in particular on a system with RAKF 1.2.x.**
  mvsMF has no login of its own: the user ID, the password and the token are
  resolved by httpd, and every request runs under the identity httpd hands over.
  On a system with RAKF 1.2.x (before RAKF 2.0.0; it is the RAKF of the TK5
  image) whose user or profile tables are missing or invalid, an httpd before
  4.5.1 accepts every login, with any user ID and any password. This was
  measured on TK5; TK4- was not measured. From 4.5.1 httpd checks, at login,
  that the answer of the security system belongs to the user who logged in, and
  makes one test logon at every start. If you run an httpd before 4.5.1 on RAKF
  1.2.x, update httpd before you install mvsMF. The installation guide has the
  details and the cure: [A security system that accepts any user
  ID](docs/installation.md#a-security-system-that-accepts-any-user-id).

- **The `stepname` and `procstep` of a job's spool files changed meaning for a
  step in a procedure** (`GET /zosmf/restjobs/jobs/{jobname}/{jobid}/files`),
  with libc370 2.29.0. They now follow z/OSMF: `stepname` is the name of the
  step of the job, `procstep` the name of the step inside the procedure. A
  client that matched the step inside a procedure on `stepname` must match it
  on `procstep` now. Spool files that belong to no step are unchanged
  (`stepname` is `JES2`, `procstep` is `null`).

  | Job `//STEPONE EXEC ASMFCG`, file `SYSLOUT` | `stepname` | `procstep` |
  |---|---|---|
  | 1.4.0 | `GO` | `ASMFCG` |
  | 1.4.1 | `STEPONE` | `GO` |

### Added

- **ISPF statistics in the member list** (#573). `GET
  /zosmf/restfiles/ds/{dsn}/member` with `X-IBM-Attributes: base` returns, for
  each member whose directory entry carries ISPF statistics, the version and
  modification level, the creation and change dates and the time, the record
  counts, the userid of the last change and the SCLM flag, in the fields and
  the order the z/OSMF documentation lists. This is what `zowe files list
  all-members --attributes` asks for. A member without such statistics is listed
  by name only, as before; without the header the answer is unchanged.

### Fixed

- **A write to a spanned data set no longer loses data** (#570). A data set
  with RECFM=VBS, or RECFM=VB with a block size smaller than LRECL plus 4, is
  spanned. When a record did not fit in the space left in a block, the tail of
  the record was lost, the write was still answered `204`, and the data set
  could not be read from that record on. Measured with 100 lines on a VBS data
  set with LRECL 255 and block size 6233: 30 lines could be read back before,
  100 now. A VB data set with LRECL 255 and block size 255 gave 2 of 4 lines
  before and is intact now (libc370 2.29.1).
- **A read that fails after the response has started now breaks the transfer**
  (#570). When a handler abended after the status line had gone out, the chunked
  body was ended cleanly and the connection kept: the client saw a complete
  `200` with a short body. The connection is now dropped without the final
  chunk, so the client sees a failed transfer (curl exit 18).
- **A record of a spanned data set holds at most LRECL minus 8 bytes** (#578),
  not LRECL minus 4. A longer line, or a binary piece of LRECL bytes, ended in
  abend U0002 and was answered `500` with the data set left empty. On a VBS
  data set with LRECL 255 and block size 6233, a line of 247 bytes is the
  longest record. A longer text line is now cut to that, like any overlong line:
  the rest of the body is written and the answer is `500` with the message
  `Record truncated to the record length of the data set`. A binary upload to a
  spanned data set is cut into pieces of LRECL minus 8 bytes (247 on LRECL 255),
  and the last short piece is padded with zeros to a full piece, as on other
  record formats. Plain VB and the other record formats are unchanged.

## [1.4.0] - 2026-10-27

The release that lets a site decide who may see, read and purge which job, and
who may use the console service. FMID `TZMF140`, and its SYSMOD deletes
`TZMF130`, so an upgrade from 1.3.0 needs nothing beyond the package. It is
**not a drop-in**: without profiles in the RAKF class `JESSPOOL` every user sees
only their own jobs, and until the RAKF profile `FACILITY MVSMF.CONSOLE` is
defined and READ granted, the console service refuses every user. Read the
first two items below before you install.

Built against **libc370 2.25.1** (cc370 1.6.3), up from 2.12.1, **httpd
4.4.0**, **ufsd 1.5.1** and **crypto370 1.0.1**. httpd 4.2.0 stays the minimum
(see 1.2.0).

### Read this first

- **Define the JESSPOOL profiles before you upgrade** (#440). Until 1.3.0 any
  authenticated user could list, read and purge every job; from 1.4.0 a job of
  another owner is hidden unless a profile of the class `JESSPOOL` allows it,
  and an administrator is no exception. A client or tool that relied on seeing
  other users' jobs, for example a started task found with `owner=*`, stops
  finding them. The class needs RAKF 2.0.0 or later. See
  `docs/jesspool.md`.
- **Define the console profile before you upgrade** (#347, #460). From 1.4.0
  mvsMF checks READ on the RAKF resource `FACILITY MVSMF.CONSOLE` itself for
  every console request. Until the profile is defined and READ is granted,
  **every user is refused**, administrators included (`500`, category 4).
  Define the profile, grant READ to those who may issue operator commands, and
  add the fourth route line to the HTTPD parmlib member. The deploy user needs
  READ too: the operator commands that restart HTTPD go through this check.
  See `docs/installation.md`, *Who may use the console service*.
- **The `owner` filter of the job list is exact.** `owner=ABC` no longer also
  lists the jobs of `ABCD`, and a pattern such as `ABC*` gives an empty list.
- **A job that was just submitted answers 404 to a status request until JES2
  has written its owner.** The answer to the submit request itself is
  unchanged. A client that polls the status right after submitting has to
  accept a 404 for the first moments.
- **For the USS endpoints, run the UFSD 1.5.2 server** (#453). UFSD servers
  before 1.5.2 could give one disk block to two files while a file was being
  written: the write reported success, and the file held another file's data in
  that block. It was measured on UFSD 1.4.0 and 1.5.1; assume every release
  since 1.3.0 is affected. mvsMF writes USS files through that server, so a
  `PUT` to a USS file can be hit. The fault is in the server, not in mvsMF, and
  mvsMF needs no rebuild (UFSD 1.5.2 leaves the client library unchanged). **UFSD 1.5.2 stops the
  damage; it does not undo it:** a file written through an older server can
  still hold another file's data in one 4096-byte block, and UFSD cannot tell
  which files. Compare such files with a copy, or write them again after the upgrade.
  The operator command `F UFSD,REBUILD` is not a repair. The steps and details
  are on the
  [UFSD 1.5.2 release page](https://github.com/mvslovers/ufsd/releases/tag/v1.5.2).
  mvsMF 1.4.0 is also linked with the client library of UFSD 1.5.1, which
  reports failures the older library hid: a USS request that failed inside it
  can now answer with an error report where 1.3.0 answered success. An older
  server is not refused (the USS tests of this release passed against a 1.4.0
  server, but that is a build finding, not a licence to run one). See
  *Changed*.
- **Only an upgrade from 1.3.0 is the package and nothing else.** The SYSMOD
  deletes `TZMF130`, not `TZMF120`. On a system still at 1.2.0 the install is
  expected to copy nothing and end RC 00 (derived from SMP's ownership rule; the
  step from 1.2.0 to 1.4.0 itself was not run); install 1.3.0 first. The
  installation guide shows how to ask SMP which level owns the module.
- **Stop HTTPD around the install job** (#434). The install replaces the
  module the running server loads from; see `docs/installation.md`.
- **A record-mode read of a RECFM=V data set now fails** (#455). A client that
  sends `X-IBM-Data-Type: record` for a V, VB, VS or VBS data set or member
  used to get `200` with wrong data and now gets `400`; the message says to
  read such data with `X-IBM-Data-Type: binary` or `text` (#524).
  RECFM=F and FB are unchanged.

### Fixed

- **The request path is decoded once** (#507). httpd decodes the percent
  escapes of the path before it hands the request over, and the router then
  decoded the result a second time. A name with a literal `%` was read as the
  start of an escape, so `%25b1` in a URL, which names `%b1`, reached the
  handler as another character, and a path that had been encoded twice was
  decoded twice. The route match, the path variables and the name a handler
  authorizes and opens are now the name the client sent, decoded once. A
  client that relied on double encoding has to send the name once-encoded.
  Query parameters were already decoded once and are unchanged.
- **The data set list names the right device** (#443). The `dev` attribute was
  taken from the tracks per cylinder of the volume, which does not identify a
  device: a 3380 volume, like a 3390, has 15, so it was listed as `3390`, and any
  unknown value was silently answered `3390`. It now comes from the track
  capacity in the volume's format-4 DSCB (3330, 3350, 3375, 3380, 3390). A capacity
  that is none of these, or a DSCB that cannot be read, gives `????`.
- **A JOB card that fills its last line is accepted** (#395). mvsMF adds
  `NOTIFY`, `USER` and `PASSWORD` on a continuation card, which needs a comma
  behind the last operand of the submitted card, and a comma is data only up to
  column 71. A card ending in column 70 or 71 was refused with reason 12 although
  z/OSMF accepts it. A column-70 card now simply gets its comma; a column-71 card
  hands its last operand to a continuation card of its own, so the same operands
  reach JES2 in the same order. A card that cannot be cut anywhere is still
  refused, with the new text `JOB card cannot be continued`.
- **A record-mode read of a RECFM=V data set is refused instead of returning
  wrong data** (#455, #524). `X-IBM-Data-Type: record` on a V, VB, VS or VBS data
  set or member answered 200 with LRECL-sized chunks that ran across record
  boundaries, each with a length prefix that matched no record. It now answers
  `400` with `category` 6, `rc` 8, `reason` 12 and sends no data; the message
  tells the client to use `binary` or `text`. RECFM=F and
  FB, and text and binary reads of any data set, are unchanged. A correct
  variable-length record mode is still to come (#361).
- **`exec-system` and `exec-member` are emitted** (#209). With `exec-data=Y` the
  job object now carries both, as z/OSMF does. MVS 3.8j has no sysplex and one
  JES2 member, so both hold the system id JES2 recorded for the job (the SMF
  id). `exec-submitted` is still missing (#481).
- **A data set name over 44 characters no longer overruns a buffer on job submit** (#477).
  Submitting a job from a data set copied the quoted name into a 45-byte stack
  buffer using a length taken from the request, so a longer name wrote past it.
  The data set name (44 characters) and the member (8) are now checked
  separately, and a name over either limit is refused with the same 400 as a
  value that is not written `//'DSN'`. The form Zowe CLI sends for a name typed
  in quotes, `//''DSN(MEMBER)''`, is accepted as well (#493); the two limits
  apply to the name inside the quotes.
- **Control characters in a JSON string are escaped** (#215). The JSON builder
  escaped the quote, the backslash, carriage return, line feed and tab, and
  wrote every other character below a space raw. One such byte -- console
  message text can hold any -- made the whole response invalid JSON, so a
  client could not parse any of it. All of them are escaped now: backspace, form
  feed, carriage return, line feed and tab in their short form, the rest as
  `\u00XX`.
- **A `\u00XX` escape names the character the client sees** (#473). The escape
  was written from the byte as the program holds it, which is the EBCDIC value,
  while the response is translated to ASCII afterwards: the client decoded a
  different character than the one meant (the EBCDIC tab, 0x05, came out as
  `\u0005`, not as a tab). The escape now carries the code point of the
  translated character, and the remaining C1 controls (U+007F to U+009F) are
  escaped instead of being sent as a lone byte. The member names of a data set
  listing go through the same routine; a quote or a backslash in one is now
  written `\"` and `\\`, which is the same string to any JSON parser.
- **The data set list reports the size of a data set with more than three
  extents** (#370). `sizex` (tracks allocated) and `used` (percent used) summed
  only the three extents of the format-1 DSCB; extents 4 to 16 live in the
  format-3 DSCB, which was never read. A data set with seven extents listed as
  `"sizex":"3","used":"233"` and now as `"sizex":"7","used":"100"`. If the
  extent chain cannot be read, `sizex` and `used` are `"?"` rather than a wrong
  number, and `like=` no longer copies a partial sum from such a model. The
  list fields `extx`, `sizex`, `used` and `spacu` are documented now
  (`docs/endpoints/datasets/list.md`). Not handled: a user-label extent and
  ISAM data sets.
- **A USS file download that fails part-way no longer ends as a clean `200`**
  (#423). The read loop took a failed read for the end of the file, so the
  client got a complete-looking `200` with a truncated file and no error. The
  reply is now aborted: the connection closes in the middle of the body without
  the final chunk, which a client reports as an incomplete transfer, and the
  new operator message `MVSMF301E` names the file. Bytes read before the
  failure were already sent; there is no error body. See
  `docs/endpoints/uss/get.md`.

- **Data set lists no longer fail with HTTP 500 under parallel requests**
  (#436). `GET /zosmf/restfiles/ds` has IDCAMS write the catalog listing into a
  temporary data set. Its name carries nothing that differs from one request
  to the next, so two lists that started in the same second used the same data
  set: one scratched it while the other opened it, the open abended `S213-04`,
  and the client got a 500 with `MVSMF901E` on the console (11 of 600 and 14 of
  400 requests, four at a time). Lists now take turns on a lock, so a list can
  wait for another one that is still running. In 800 requests at four at a time
  and 800 at eight at a time, every one answered 200 with the right entry. If a
  list abends while it holds the lock, recovery releases it and says so
  (`MVSMF915I`).

- **The end-of-data estimate for FB data sets is right on a 3380** (#439).
  Binary and record-mode reads of an FB data set are capped at the number of
  records the VTOC says it holds, so a read stops at the last record instead
  of running into the unused rest of the last block. libc370 2.24.0 corrected
  the layout of the format-4 DSCB, which makes that estimate usable on every
  device -- and the byte-overhead formula it used is wrong on a 3380, which
  counts 32-byte cells: it put 15 blocks of 3120 bytes on a track where 13
  fit, so a data set of 26 blocks was counted as 28. The estimate now follows
  the device (bytes on a 3350, cells on a 3380) and is dropped for a device it
  does not know, where the read simply runs to the end of the data set.
- **A storage shortage while listing or diagnosing a failed open is no longer
  reported as "nothing there"** (#360). `__listds()` and `__listpd()` return
  NULL both for an empty result and for a failed allocation. The data set
  list answered an empty 200 for the second, and a failed open answered 404
  "member not found". Both now answer 500 and write `MVSMF006E` naming the
  list; an empty level is still a 200 with no items. Only the open of a PDS
  member can reach the 500: a sequential data set never looks at a member
  list.
- **A purge that JES2 only accepts no longer answers "Request was successful."**
  (#426). When a device has selected the job's output (a punch waiting for its
  forms, for example), JES2 marks the job for purge and keeps it on the queue
  until that output is released; the request answered 200 as if the spool were
  free. `DELETE /zosmf/restjobs/jobs/{name}/{id}` now looks at the queue again
  after JES2 took the request. If the job is gone the answer is unchanged. If
  it is still there the status stays 200, as the reference answers an
  asynchronous purge, `status` stays 0, and `message` says that the purge is
  requested and the job stays until its output is released. The look costs
  nothing on a purge that completes and about a second when it does not.
- **Collect, detections and the issue command no longer read a failed copy of
  the console's message table as "no matches"** (#407). The console endpoints
  answer from a copy of the Master Trace Table, the in-memory tail of the
  system log. When that copy could not be made, collect, detections and the
  issue command took it for an empty table and gave a wrong answer rather than
  an empty one: a detection could report `detected` for a message that was in
  the table before the command, and a collect could return the block of a
  later identical command. The hardcopy log was fixed in 1.2.0 (#251); these
  three now follow it.
  A collect or a detection poll whose copy fails answers `500` with reason
  code 8/1 and keeps its cursor or its armed detection, so asking again works.
  The issue command answers `500` with reason code 8/14 when no poll of its
  response capture got a copy, when the baseline of an `unsol-key` could not
  be taken, or when the last look of a synchronous `unsol-key` wait failed.
  The command **was issued** in all three, so a retry re-issues it. None of
  them writes an operator message: the console API reads the table back, and a
  polling client would flood it.
- **Collect no longer answers an empty `200` when it has no storage for its
  response buffer** (#475). It needs 32 KB for the lines it returns, and when
  that allocation failed it answered `200` with an empty `cmd-response` before
  it looked at the table. A client that polls collect stops on an empty answer
  and takes the block for finished, so a storage shortage lost the lines still
  to come. It answers `500` with reason code 8/1 now, the same answer as a copy
  of the table that cannot be made (#407), and the cursor is kept as it was, so
  asking again with the same key works. No operator message is written. An
  empty `200` stays the answer for no new lines and for an unknown or evicted
  key.
- **The job endpoints no longer need `HASPCKPT`/`HASPACE1` DD statements in
  the server procedure** (libc370 2.24.0). They are still honoured, and still
  needed when JES2 uses a `$DSNPRFX` other than `SYS1`.
- **`P HTTPD` through the console API now returns its answer** (#398). The
  command stops the server that is answering it, so the request is answered
  503 with `return-code` 8 and `reason-code` 15 ("issued, response capture
  abandoned"). That answer left the server as a status line and headers
  announcing a body that never followed, so a client got an empty 503 (curl:
  exit 18) and could not tell whether the command had run. The body now
  arrives. A console command sent while the server is stopping is refused
  with 503 / 8 / 17 and not issued, or the connection is reset once the
  server has stopped accepting. The answer to the `P` itself closes the
  connection, as the answer to any request that carries a body does. See
  `docs/endpoints/console/issue-command.md`.
- **A detection no longer reports `waiting` for a message that arrived**
  (#195). The unsolicited-message detection compared the number of matching
  lines in the Master Trace Table with a count taken at issue. The table is a
  window that wraps and is bounded in bytes, so after a burst of other
  messages the older matches were gone, the count fell below the baseline, and
  a fresh match went unreported. The detection now remembers where the table
  ended, the time of its newest entry, and reports a match stamped later. The
  command's own reply can still count as a detection, and a detection is read
  afresh on every poll (see `docs/endpoints/console/detections.md`).
- **An error report is valid JSON whatever the message holds** (#480). The
  `message` of an error report was formatted into a 256-byte buffer, so a
  message of 254 characters or more (a submit with a long `file` value is the
  usual way to get one) lost its closing quote and the client could not parse
  the body, and a quote or a backslash in the message ended the string early.
  The message is now escaped and has no length limit. The text some messages
  are built into before it is sent is still cut at 255 characters, but the
  report stays valid JSON.

### Added

- **The `-({volume-serial})` data set routes are back** (#336). They were
  withdrawn in 1.0.0 because the volume was captured and then ignored. Now the
  volume is read: a cataloged data set whose catalog entry is on exactly that
  volume is served like the cataloged form, for GET, PUT and DELETE of a data
  set and of a member, for the member list, and for a rename. A data set
  cataloged on another volume answers `404` (reason 13), a name that is not
  cataloged the same `404` (reason 4, `Dataset not found`) as the route without
  a volume, and a malformed volume serial `400`; nothing is read, written or
  deleted. Data sets that are not cataloged cannot be reached
  yet, and one volume serial, the one the catalog lookup returns, is compared.
  See `docs/endpoints/datasets/volume-serial.md`.
- **A job can be cancelled** (#417). `PUT /zosmf/restjobs/jobs/{name}/{id}`
  with `{"request":"cancel"}` stops the job the way the operator command `$C`
  does and leaves its output on the spool, which is what separates it from a
  purge. It answered 404 before, because the route did not exist; Zowe CLI's
  `zowe zos-jobs cancel job` now works. A cancel is judged by the purge rule:
  UPDATE on the JESSPOOL entity for a job of another owner. A started task or
  TSO user, and a job that has already finished, answer 400. `hold` and
  `release` are recognised and answer 400 "not implemented". See
  `docs/endpoints/jobs/cancel.md`.

- **Two manuals** (#449, #543). *mvsMF for MVS 3.8j, User's Guide* (ML08-0001)
  and *mvsMF for MVS 3.8j, Reference* (ML08-0002), in a Draft edition. They are
  read online at mvslovers.readthedocs.io, and the PDFs are attached to the
  release with their checksums.

### Changed

- **A path mvsMF serves, requested with a method it does not offer, answers
  405 and not 404** (#418). `DELETE /zosmf/info` is the example. The body is
  the usual error report with the message `Http method DELETE is not supported
  by this URL`, and, as in the reference z/OSMF, there is no `Allow` header. A
  path no endpoint serves is still 404, and a request without credentials is
  still 401. A client that tested for 404 to detect "this endpoint does not
  exist" must now accept 405 as well. `PATCH` and `OPTIONS` are still answered
  by HTTPD with its own 405.
- **The USS endpoints use the UFSD 1.5.1 client library** (#453), up from
  1.4.0, and the guide names UFSD 1.5.2 as the server to run with it. The
  library no longer hides failures: a request that the UFSD router refuses is
  returned as an error, and a write the server rejects counts 0 bytes, so a USS
  request that could answer success in 1.3.0 can now answer with an error
  report. A path of 256 characters or more is refused by the library instead of
  being cut to 255, which could name another file; that changes nothing for a
  request, because the handlers already refuse a request path that does not fit
  255 characters. The server-side fixes of UFSD 1.5.0 and 1.5.1 (inodes lost
  when files are removed, a file read that could report end of file early, two
  races in the server's queues on systems with more than one processor) need a
  server of at least 1.5.1, and UFSD 1.5.2 stops a further fault: a server
  before 1.5.2 could give one disk block to two files while a file was being
  written (see *Read this first*). UFSD 1.5.2 leaves the client library
  unchanged, so mvsMF stays built with the library of 1.5.1. An older server is
  not refused: the USS tests of this release passed against a UFSD 1.4.0
  server, but that is a build finding, not a licence to run one.
- **The installation guide says to stop HTTPD around an upgrade** (#434). The
  install replaces the module the running server loads on every request.
  Whether a request that arrives meanwhile fails has not been measured.
- **The documented maximum size of a USS file is 4.06 MB, not 64 KB.** The
  limit is UFSD's: 16 direct blocks and one single-indirect block, 4,259,840
  bytes at the default block size of 4096. mvsMF sets no limit of its own on a
  read. A write that exceeds the limit leaves the part that fit (see
  `docs/endpoints/uss/put.md`).
- Internal: the local `__tzget()` declaration is gone (#375) and the console
  log's time arithmetic uses `timegm()` instead of `mktime()`, which libc370
  may move to local time. No change in output.
- The test endpoint's `fn=dscb` also returns the volume's device geometry and
  the computed blocks per track, and `fn=listds` reports a storage shortage
  as `"nomem": true`.
- The `TSTBODY` unit test expects a 16 MB request body to be refused on MVS,
  where the 24-bit address space cannot hold it.

### Security

- **The job services decide per job who may see, read and purge it** (#440).
  Until now any authenticated user could list the jobs of every owner, read
  their spool output and purge them. A job of the caller's own userid is
  always allowed. A job of another owner needs a profile in the RAKF class
  `JESSPOOL` (resource `<owner>.<jobname>.<jobid>`): READ lists and reads,
  UPDATE or better also purges. Without a profile, or with NONE, the job is
  hidden behind the same 404 a missing job gets. A purge with READ only
  answers 500, category 4. The class needs RAKF 2.0.0 or later. A job id is
  compared whole. Job names, ids and owners are sanitized before they reach a
  response or an operator message.
- **The owner filter of the job list only narrows.** `owner=*` needs READ on
  the entity `..`; without it the list holds the caller's own jobs. Another
  user id `X` needs READ on `X..`; without it the list is empty (HTTP 200,
  `[]`). The value is an exact user id (any case) or `*`: `owner=ABC` no
  longer matches the owner `ABCD`, and a pattern such as `ABC*` gives an empty
  list. An empty `owner=` means the caller's own jobs.
- **The console service refuses every user until you define a profile and
  grant READ** (#347, #460). mvsMF now checks READ on the RAKF resource
  `FACILITY MVSMF.CONSOLE` itself, as the first step of every console request
  (command, response, detection, hardcopy log) and of every request to the
  diagnostic endpoint `/zosmf/test`, which only a development build has (#508),
  `fn=version` included. The check is fail-closed: it
  permits only when RAKF says "permitted". A user without READ, and everybody
  while the profile is not defined, gets `500` with category 4
  (Authorization); a request with no resolved user gets `401`. **This is the
  upgrade behaviour, not an error.** A user with READ can issue any operator
  command, as before; there is still no per-command policy. The shipped route
  configuration gains `MOD=MVSMF /zosmf/restconsoles/* AUTH=TOKEN
  RES=FACILITY:MVSMF.CONSOLE`, listed before `/zosmf/*`, as an additional first
  layer (`403` from httpd for a user without READ); the check in mvsMF does not
  depend on it.

  **Upgrade: define the profile and grant READ to those who may use it.** The
  deploy user needs READ too, and so does whoever checks the build id of a
  development build with `?fn=version`. A release deploy is checked with
  `GET /zosmf/info`, which needs no profile. Rules and the profile commands:
  `docs/installation.md`.
- **The diagnostic endpoint `/zosmf/test` no longer has a function that
  returns session data** (#508). The function is removed, not gated: a
  request to it now gets the endpoint's help text like any unknown `fn`. No
  function of the endpoint may return what identifies a session.
- **A release does not register the diagnostic endpoint `/zosmf/test`** (#508).
  Only a development build, whose version ends in `-dev`, answers it; a release
  answers `404`, and so does a build with `-DMVSMF_NO_TEST_ENDPOINT`. The endpoint
  carries operator commands (`fn=cmd`), deliberate abends and storage probes,
  none of which belongs on a production system. The code is still in the module,
  only unreachable: dropping it from the object needs a compile-time release
  flag from the build tool. **A release deploy is checked with
  `GET /zosmf/info`**, field `zosmf_full_version`, instead of `?fn=version`, and
  `fn=version`, `fn=storage` and `fn=textsum` exist on development builds only.
  `docs/installation.md`, step 5.
- **A refused login no longer hands out a session cookie** (#520). When
  `POST /zosmf/services/authenticate` could not open a session of its own, for
  example because RACF no longer accepted a password that HTTPD still had
  cached from an earlier request, the `500` carried a `Set-Cookie:
  LtpaToken2` header, and the next request accepted that cookie. The token was
  the shared Basic credential's, the one a logout ends for every client that
  logged on the same way. Only a successful login sets the cookie now, and it
  sets it once: a login used to send it twice.

### Known issues

Three problems are open and moved to the next release. The first two were
reported on earlier builds and have **not been reproduced**: the load and
soak runs made for 1.4.0 did not show them, and the issues stay open. If you
see one with 1.4.0, please add the server log and the request that came
before it to the issue.

- **An abend at the entry of a function, with the loaded module overwritten**
  (#425). Two status polls of a running job ended `S0C7` (`MVSMF901E`), and the
  instruction found at the entry of the function was not the one the module
  holds, so the code in storage had been changed after it was loaded. The same
  server shut down badly afterwards. A second server showed an `S0C1`, an
  invalid instruction, on a status poll of a running job, about once in 1,860
  polls of a repeat run; where it happened is unknown. Neither was seen in the
  runs made for 1.4.0.
- **A large upload is cut off** (#428). An upload of about 20 MB ended with a
  broken connection on the client in the middle of the body. It was seen twice.
  For the one whose server log is still there, the server wrote `MVSMF007W`: for
  ten seconds no data had arrived in the middle of the body, so mvsMF gave up.
  The next upload went through.
- **A member read answers `404` "member not found" when the directory of the
  PDS cannot be read** (#514). The open of the member failed, and mvsMF looks
  at the directory to tell a missing member from an I/O error; if the
  directory itself cannot be read, the answer should be an error and is the
  `404`. Making it a `500` needs a measurement on MVS of what an empty
  directory walk leaves behind, which did not fit before this release.

## [1.3.0] - 2026-10-15

The release that stops every request from costing the server storage for
good. FMID `TZMF130`, and its SYSMOD deletes `TZMF120`, so an upgrade from
1.2.0 needs nothing beyond the package. A drop-in: no configuration changes.

Built against **libc370 2.12.1**, **httpd 4.2.0**, **ufsd 1.4.0** and
**crypto370 1.0.1**. httpd 4.2.0 stays the minimum (see 1.2.0).

### Fixed

- **A request no longer leaks 128 bytes of the server's storage** (#430).
  Every C module built against any libc370 release before 2.12.1 left a
  128-byte block of its C runtime in subpool 0 when it ended normally. HTTPD
  runs mvsMF once per request, so the server's free storage shrank by 128
  bytes per request until a restart. At that rate 7 MB of free storage lasts
  about 50,000 requests; after that the 262,144-byte stack every request
  starts with can no longer be obtained, and requests fail until the server
  is restarted. mvsMF is built against libc370 2.12.1, which frees the block.
  Measured on MVS: 900 requests, no storage lost; 300 cost 40,960 bytes
  before. Other modules running in the same server carry their own copy of
  the C runtime and keep leaking until they are rebuilt against libc370
  2.12.1.
- **A read error after the response started breaks the transfer** (#421).
  When reading a data set failed after the status line had been sent, the
  client got a complete-looking `200` with the data missing. The
  connection is now dropped, so the client sees a failed transfer.

### Added

- **`MVSMF913I` and `MVSMF914I` say where a caught abend happened** (#425).
  After every `MVSMF901E` the PSW, the failing instruction and R14 follow,
  as offsets from the module's entry point, and, when they lie inside
  mvsMF, the 16 bytes around the failing instruction. See
  `docs/messages.md` for how to look the offsets up in the link map.
- **`fn=textsum` and `fn=textdump` on the test endpoint** (#425). A checksum
  per 4 KB block of the loaded module, and the bytes at an offset, so that
  code overwritten while it is loaded can be seen before it runs.

### Changed

- **No APF entry is needed for `MVSMF.LINKLIB`** (#415). The installation
  guide called it "not optional". mvsMF runs with HTTPD's authorization, and
  HTTPD authorizes itself through SVC 244 from RAKF when its STEPLIB is not
  all in `IEAAPF00`; `HTTPD002I` names the route it took. The guide now
  describes both routes: SVC 244, with no entry and no IPL, and the APF list,
  which needs an entry for every library in the STEPLIB.
- **The installation guide covers MVS/CE and hand-copied installs** (#419).
  Both `RECEIVE`s of the install job need `VOLUME()` on MVS/CE. A new section
  describes moving from a hand-copied `MVSMF` to the SMP install. The links
  to `uninstall.md` and the `SYZJ201` section now work from inside the
  package.

## [1.2.0] - 2026-10-13

The release that moves mvsMF to **libc370 2.x**, which is why the minor moves.
FMID `TZMF120`, and its SYSMOD deletes `TZMF110`, so an upgrade from 1.1.0
needs nothing beyond the package.

Built against **libc370 2.10.3**, **httpd 4.2.0**, **ufsd 1.4.0** and
**crypto370 1.0.1**. **httpd 4.2.0 is a hard minimum**: see *Read this first*.

### Read this first

- **httpd 4.2.0 or later is required, and nothing checks it.** The token login
  (`POST /zosmf/services/authenticate`) now calls a server function that first
  appeared in httpd 4.2.0. mvsMF reaches the server through a function vector
  and cannot test at run time whether an entry is there (#363). On an older
  server the login abends the CGI. Install httpd first, then mvsMF.

### Added

- **`X-IBM-Data-Type: text;fileEncoding=...`** (#391, #393). `IBM-037` (or
  `037`) and `IBM-1047` (or `1047`) select the code page a text transfer is
  translated with, on reads and writes, for data sets, members and USS files.
  The defaults stay as they were: CP037 for data sets, IBM-1047 for USS files.
  Any other value is answered `500` with the reference's
  `"iconv_open() failed."` body. On a write that check runs before the target
  is opened, so the target is left as it was. On USS files `record` is answered
  `400`, as on the reference. Data sets keep the record mode they already had.

### Changed

- **Each token login gets a session of its own** (#399). Two clients logging
  on with the same userid and password from the same address used to get the
  same token, so a logout by one ended the other. A login whose credentials are
  good but for which no session can be created now answers `500` with
  `returnCode 4, reasonCode 40`. That happens when the server's credential
  store is full, or when the client already holds 16 sessions. Not covered:
  the `LtpaToken2` cookie set on a Basic-authenticated response is still the
  shared credential's token, so a logout with that cookie ends it for every
  holder of the cookie.
- **Rebuilt on libc370 2.x** (#378), now 2.10.3, with the cc370 1.6 toolchain.
  Base64 comes from crypto370, a new static dependency; it adds nothing to
  install. The build now treats every warning as an error
  (`-Wall -Wextra -Werror`). The fixes this needed are not meant to change
  behaviour.
- **Built with mbt 3** (#396). This matters only when building from source:
  `mbt build`, `mbt deploy` and `mbt run restart -- HTTPD` replace the make
  targets. The build id `/zosmf/test?fn=version` reports gains a `-dirty`
  suffix when the tree differed from the commit.

### Fixed

- **A PUT whose last, partial block does not fit is reported** (#371). This
  was the known limitation of 1.1.0. The last block of a write is usually
  partial and is written only when the data set is closed. libc370 reports a
  failed close now, and mvsMF answers `500` "Error writing the last block" and
  writes `MVSMF107E`, where it used to answer `204` with the tail missing. The
  same applies to a member smaller than one block written into a full PDS.
- **A member PUT that runs out of space leaves the member as it was** (#406).
  libc370 up to 2.10.2 wrote the directory entry when it closed a member whose
  write had failed: a failed new member stayed in the directory with no
  records, and a failed overwrite left the existing member empty, although
  the PUT answered `500`. With libc370 2.10.3 a failed new member does not
  appear, and an existing one keeps its old content. Measured on MVS: a PDS
  filled member by member until one fails, with the previous libc370 as the
  control.
- **The `dslevel` listing keeps a name with a hyphen whole** (#402). A data set
  such as `A.B-C` used to be listed as `A.B`, with empty attributes.
- **An empty spool data set reads as empty** (#376). A program that allocates
  its own SYSOUT data sets dynamically and frees one without writing to it
  leaves that data set pointing at the first record of the next one. Reading
  the empty one answered `500`. It answers `200` with no records now; the
  neighbour still reads in full.
- **`X-IBM-Data-Type: BINARY` and `binary;...` are binary** (#391, #393).
  Anything but the exact string `binary` used to be translated as text.
- **The hardcopy log reports a failed snapshot** (#251). When the copy of the
  Master Trace Table could not be allocated, the log answered `200` with no
  items. It answers `500` with reason code 8/1 now. An empty window is still
  `200`.
- **A request body is allocated once, at its size, and a failure is answered**
  (#412). A body with a `Content-Length` (a job submitted as JCL, a USS file,
  a console command) started in a 4 KB buffer that doubled, so a 72 KB body
  asked for one contiguous 128 KB block while holding a 64 KB one, so a region
  without a 128 KB hole could fail a body it had room for. When the read
  failed, the client could see the connection close instead of an error: the
  rest of the body was still unread, and closing such a socket resets the
  connection.
  The body is now allocated once. A body there is no storage for is read to
  its end and answered `500`. A `Content-Length` of 16 MB or more, more than
  24-bit storage holds, is answered `413` without reading. A submit that ran
  out of storage for its line table, or whose job the internal reader
  refused, ended with no answer at all; it answers `500`. The submit no
  longer holds a second copy of the JCL. A malformed `Content-Length` such as
  `abc` is answered `400`; it used to be read as an empty body, and on a USS
  PUT that emptied the file.
  The failure reported in #412 has not been reproduced: on a test system the
  largest free block stayed whole through a 28 MB upload and the submits that
  followed it. #412 stays open until it is checked again where it was seen.

### Known limitations

- **Collect and detections still read a failed snapshot as "no matches"**
  (#407). Under a storage shortage a detection can report `detected` for a
  message that was there before the command, and a collect can return the
  block of a later identical command. The hardcopy log is fixed (above); these
  two need a change of convention and come later. Fixed in 1.4.0.

## [1.1.0] - 2026-09-14

The release that makes mvsMF **SMP4 installable**, which is why the minor
moves: every project in the ecosystem took one when it did. FMID `TZMF110`.

Built against **libc370 1.0.6**, **httpd 4.0.2** and **ufsd 1.2.2**.
**httpd 4.1.0 or later is what the install guide assumes** — it is the first
release carrying unversioned product data sets.

### Added

- **An SMP Release 4 install package** (`TZMF110`). `make package` builds it:
  an allocation job, an install job carrying the SYSMOD inline, and a samplib
  with the two members a site has to act on — the STEPLIB concatenation and
  the three route definitions. [docs/installation.md](docs/installation.md) is
  the guide, [docs/uninstall.md](docs/uninstall.md) the way back out.

  **The module installs into its own `MVSMF.LINKLIB`, not into httpd's**, and
  that library needs an `IEAAPF00` entry before it is concatenated into
  HTTPD's STEPLIB: every library in an authorized STEPLIB concatenation must
  be APF-authorized, or the whole task silently loses authorization. MVS 3.8j
  reads `IEAAPF00` at IPL, so that step needs one.

  **There is no SMP prerequisite on httpd**, deliberately. mvsMF is a CGI and
  does not run without it, but SMP's `REQ()` takes exact SYSMOD ids and has no
  range syntax, so the only expressible requirement is "exactly this level" —
  which fails both for an older httpd and for a system where a newer one was
  installed fresh. The floor is stated in the install guide, where it can be
  written as a floor.

### Changed

- **`make deploy` now targets `MVSMF.DEV.LINKLIB`** instead of a versioned
  library under the caller's HLQ. Three libraries, three owners: SMP owns
  `MVSMF.LINKLIB`, development owns `MVSMF.DEV.LINKLIB`, and httpd owns
  `HTTPD.LINKLIB`. Writing a development build into either of the other two
  makes something lie — SMP's inventory about what is installed, or the
  server's STEPLIB about which level runs.

- **Relinked against libc370 1.0.6.** Two stdio changes arrive with it, both on
  the write side of the data set API. An out-of-space write is a return code
  rather than ABEND SD37 (`libc370#176`): `ferror()` is set and `errno` is
  `ENOSPC`, where the abend used to reach the router's ESTAE and answer 500.
  And a stream that has failed now refuses every further write instead of
  accepting it into the FILE buffer and discarding it at flush time
  (`libc370#149`) — measured there as 46 of 50 writes reporting full length
  with not one record reaching the disk. The `ferror()`/`feof()` macros, which
  returned the raw flag value rather than 1/0, are corrected in the same
  header.

### Fixed

- **A data set PUT no longer reports success after losing records to a full
  data set** (#366). The relink above is what exposed it: an out-of-space write
  used to ABEND `SD37` into the router's ESTAE and answer 500, and now it
  returns. mvsMF flushes after every record but the physical I/O is per
  *block*, so whenever a record completes a block that block's write happens
  inside `fflush()` — whose return value was discarded. Measured on MVS
  2026-09-14 against a 194-record data set: a PUT of 200 records lost ten and
  answered `204`, where the same request on the previous build answered 500.
  The flush is checked now, and a full data set also reaches the operator as
  `MVSMF107E`.

- **A `USER=` on a submitted job card no longer produces invalid JCL** (#365).
  mvsMF injects `USER=`/`PASSWORD=` on every submit because MVS 3.8j does no
  userid propagation, and did so whatever the card already said — so a caller
  who wrote their own got two operands and `IEF652I MUTUALLY EXCLUSIVE
  KEYWORDS`. The card is cleared of both before mvsMF adds its own, so the
  authenticated identity always wins.

  **This deviates from the reference on purpose.** Measured against a real
  z/OSMF: a card carrying `USER=` comes back out of JESJCL byte for byte and
  the job runs under that userid. It can, because there the submitter's
  identity is propagated and SAF checks the card against it. Without
  propagation, honouring a card-supplied `USER=` does not run the job as that
  user — it loses the identity and the job runs as the PROD default. You
  cannot submit under a second identity by putting its credentials on the
  card; authenticate as that user instead.

### Known limitations

- **A PUT whose last block is partial still loses those records silently**
  (#366). The tail block is written by libc370's `@@ACLOSE`, which ends
  `FUNEXIT RC=0` unconditionally, and `fclose()` discards even that — so
  nothing in this repo can see the failure. In the measurement above that band
  is 195..199 records against a 194-record target: `204`, five to nine records
  gone. Closing it needs libc370 to report a failed close; `fclose()` returning
  `EOF` as C requires would be enough.

## [1.0.0] - 2026-09-06

First stable release. The API surface below has been in use against Zowe CLI,
Zowe Explorer and JetBrains plugins throughout the 0.x and `1.0.0-dev` line;
what 1.0.0 adds is the commitment to it.

Built against **libc370 1.0.4**, **httpd 4.0.2** and **ufsd 1.2.2**.
**httpd 4.0.1 is a hard minimum** — see *Known limitations*.

### Added

- **Data sets** (`/zosmf/restfiles/ds`) — list by `dslevel`, read, write,
  create, delete and rename, for sequential data sets and PDS members, with
  `X-IBM-Data-Type` text/binary/record, `X-IBM-Max-Items` paging, and ETag
  optimistic locking (`X-IBM-Return-Etag`, `If-Match`, `If-None-Match`).
- **Jobs** (`/zosmf/restjobs/jobs`) — submit inline JCL or from a data set,
  status, spool file list, spool records, purge. `retcode` needs the JES2
  usermod `SYZJ201`; the README says why and how to check.
- **USS files** (`/zosmf/restfiles/fs`) — list, read, write, create, delete
  through libufs/UFSD, IBM-1047, with the same ETag support.
- **Console services** (`/zosmf/restconsoles`) — issue an operator command,
  collect its response, detect unsolicited messages, read the hardcopy log.
  The data source is the Master Trace Table; MVS 3.8j has no EMCS consoles and
  its active SYSLOG is not browsable.
- **Token login** (`/zosmf/services/authenticate`) and `/zosmf/info`.

### Changed

- **Relinked against libc370 1.0.4.** This is the delivery mechanism for that
  library's stdio fixes — a concurrent `printf()` that corrupted the stream, a
  `fclose()` that tore a FILE down outside its lock, a `DEQ` that dropped its
  scope bits — none of which reach a module until *that module* is rebuilt.
  Take httpd 4.0.2 and ufsd 1.2.2 with it; they are the same relink.
- **The submit response reports the owner mvsMF actually injected** (#210).
  It used to answer with the caller's userid regardless of what went into the
  `USER=` on the job card.
- **The `-({volume-serial})` data set routes are withdrawn** (#336). They were
  registered and the volume operand was captured and then discarded, so a
  request naming the wrong volume was answered as if it had named the right
  one. Unregistered is honest; implementing them properly needs a
  volume-addressed SCRATCH/RENAME that libc370 does not have yet.

### Fixed

- **An uncorrectable I/O error no longer truncates a reply silently** (#362).
  libc370 1.0.4 turns a media error into `ferror()` + `EIO` instead of ABEND
  S001, and deliberately leaves `feof()` clear — so every read loop that reads
  `0`/`NULL` as end of data would have ended on a bad track exactly as it ends
  at the end of the data. Six paths were exposed by the upgrade: the three
  download modes and the PDS directory walk now drop the connection rather
  than end a short body cleanly, `dataset_etag()` returns no stamp rather than
  one over a prefix of the resource, and a JCL data set that cannot be read in
  full is not submitted to JES2. New operator message `MVSMF106E`.

### Known limitations

- **`restconsoles` and `restjobs` are authenticated but not authorized**
  (#347, #345). Any userid that can log in can issue any operator command from
  console 0 and read the whole Master Trace Table; on jobs, `owner=*` and the
  by-jobid paths reach another user's spool output and purge. The README
  security note carries the mitigation. MVS 3.8j security products have no
  JESSPOOL class and no console authority reachable from `MGCR`, so both need
  a policy invented rather than delegated.
- **Data set creation is authorized only by the ambient ACEE** (#329). RAKF
  does refuse it, and the refusal is the reference's dynalloc 500 — what is
  open is which identity decides.
- **`X-IBM-Data-Type: record` is wrong on RECFM=V for reads and unimplemented
  for writes** (#361, #245), and the binary write path mis-frames V records
  (#244). Text mode round-trips V correctly; the three are ranked as one
  ordered block in `TODO.md`.
- **The dataset listing (`?dslevel=`) is not authorized**, deliberately: real
  z/OSMF does not gate it either, and gating it would make mvsMF stricter than
  the thing it clones (#229, measured).
- **`DSORG=DA` data sets cannot be written** (#76) — QSAM extends past the
  primary allocation and `SD37`s.
- **USS files are capped at 64 KB** by UFSD's direct-block layout.
- **An httpd older than 4.0.1 abends the CGI on every unauthenticated request**
  (#363). `http_realm` is the last member of the HTTPX vector and mvsMF calls it
  unguarded to build the `WWW-Authenticate` challenge, so on an older server the
  load reads past the end of the table. There is no version field in the vector
  to test against; the fix that scales is one on the httpd side.

## [1.0.0-dev] - 2026-08-25

Prerelease of the above, built against libc370 1.0.3 and httpd 4.0.1.
