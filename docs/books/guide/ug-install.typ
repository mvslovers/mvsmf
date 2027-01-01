#import "../bookmaster/bookmaster.typ": *

= Installing mvsMF <ug-install>

#idx("installation")#idx("SMP")
mvsMF (mvsmf) is installed with SMP4 as the function SYSMOD #cmd("TZMF160"). The
SYSMOD puts one load module, #cmd("MVSMF"), into the library
#cmd("MVSMF.LINKLIB"). You then add that library to the STEPLIB of HTTPD
(httpd), add four route lines to the configuration of HTTPD, and restart
HTTPD. This chapter takes you through these steps, shows how to check them, and
describes the upgrade from mvsMF 1.5.0, 1.4.x and 1.3.0. TK5 carries mvsMF
without an entry in SMP\; @ug-install-tk5 is the way there. The daily work is in
@ug-ops and the removal in @ug-remove. The route lines and their options are listed in full in
the _mvsMF Reference_, in “Configuring HTTPD for mvsMF”.

== What You Need <ug-install-prereq>

#idx("prerequisites")
The installation needs these parts on the system:

#tab(caption: [Prerequisites of mvsMF 1.6.0])[
  #table(columns: (1.4in, 1fr),
    [Part], [What mvsMF needs from it],
    [MVS 3.8j with SMP4], [The install job uses the SMP4 procedures #cmd("SMPREC")
      and #cmd("SMPAPP"), and the TSO command #cmd("RECEIVE") for the two
      XMIT files.],
    [HTTPD 4.7.0 or later], [mvsMF is a CGI module of HTTPD. HTTPD 4.7.0 is
      the first HTTPD that works with UFSD 2.0, and mvsMF 1.6.0 is built for it.
      With an older HTTPD the UNIX file services answer 503. There is no test of
      the level at run time, so the floor is yours to check. The banner
      #cmd("HTTPD000I") shows the version of HTTPD (@ug-ops-start).],
    [UFSD 2.0.0 or a later 2.x level, not 1.x], [Only the UFS file service needs
      it (@ug-uss). The data set, job and console services do not depend on
      it. The recursive delete of a UNIX directory needs UFSD 2.1.0 or a later
      2.x level\; with UFSD 2.0.0 it is refused (@ug-uss).],
    [RAKF], [What a request does is authorized for the caller, whose identity HTTPD
      resolves from the user ID and the password or the token. The job access
      described in @ug-install-upgrade needs RAKF 2.0.0 or later. So do the
      commands #cmd("RDEFINE") and #cmd("PERMIT") that define the console
      profile. TK5 carries RAKF 2.1.1 from Update 6 on, and Update 6 already has
      the profile (@ug-install-tk5). TK5 before Update 6 carries an older RAKF,
      which takes the profile as lines in #cmd("PROFILES")
      (@ug-security-console-old).],
    [JES2], [The jobs service reads the JES2 checkpoint and spool data sets
      (@ug-install-jes).],
  )
]

#note[*mvsMF 1.5.0 needs other levels:* HTTPD 4.2.0 or later (4.6.0 advised)
and, for the UNIX file services, UFSD 1.5.x. With those services do not run
mvsMF 1.5.0 under HTTPD 4.7.0, which works with UFSD 2.0 only.]

#idx("upgrade", "UFSD and HTTPD")#idx("UFSD", "level 2.0")#idx("HTTPD", "level 4.7.0")
*For the UNIX file services, UFSD, HTTPD and mvsMF go up together.* In these
services mvsMF 1.6.0, HTTPD 4.7.0 and UFSD 2.x work only with each other, and
UFSD 2.0 is not a drop-in replacement for 1.x:

- UFSD 2.0 mounts disks of a new format only. Every disk of UFSD 1.x has to be
  converted.
- UFSD 2.0 checks the permission bits and the owner of every file and
  directory, and it finds the user numbers in its own files
  #cmd("/etc/passwd") and #cmd("/etc/group") (@ug-uss-permissions).
- Every other program that uses UFSD, such as a server module or a program of
  your own, needs a build for UFSD 2.0.

Read the release pages of UFSD 2.0.0
(`github.com/mvslovers/ufsd/releases/tag/v2.0.0`) and HTTPD 4.7.0
(`github.com/mvslovers/httpd/releases/tag/v4.7.0`) before you start, and
“Upgrading to UFSD 2.0.0” in the _UFSD User's Guide_. If you upload the files
of the packages through mvsMF, upload all of them before you stop HTTPD.

#note[The floors of HTTPD and UFSD are prose. SMP4 cannot express a floor: a
prerequisite (#cmd("REQ")) in a SYSMOD means one exact level. The SYSMOD
of mvsMF therefore names none, and the install job does not check
either. crypto370 and the C library are linked into the load module of mvsMF.
They need no installation of their own.]

#note[*Coming from UFSD 1.x.* UFSD servers before 1.5.2 could give one disk
block to two files while a file was being written, and the write reported
success. The conversion to UFSD 2.0 does not repair such files: compare files
written with an older server with a copy, or write them again.]

The retcode of a finished job in the jobs service comes from a marker in the
completion word of the job that a JES2 usermod writes. On a JES2 without that
usermod the field #cmd("retcode") is null for jobs that ran (see @ug-jobs).

#idx("HTTPD", "login check")
=== Why not an HTTPD before 4.5.1 <ug-install-httpd-login>

mvsMF does no login check of its own. It takes the identity of every caller
from HTTPD. From HTTPD 4.5.1, HTTPD checks at login that the answer of the
security system belongs to the user who logged in, and refuses the login if it
does not. Earlier versions of HTTPD accept every login, whatever user ID and
password are given, when they run on a system with an old RAKF (release 1.2.x,
that is, before RAKF 2.0.0) whose user and profile tables are missing or
invalid. If you run an earlier HTTPD on RAKF 1.2.x, update HTTPD to 4.5.1 or
later before you install mvsMF.
What HTTPD 4.5.1 does at every start, and how to cure the state, is in
@ug-security-open. mvsMF 1.6.0 needs HTTPD 4.7.0, which has this check.

== The Package <ug-install-package>

#idx("package")#idx("TZMF160")#idx("FMID")
The release of mvsMF is a package with these files. The names carry the version
of the release.

#tab(caption: [The files of the package])[
  #table(columns: (2.1in, 1fr),
    [File], [Content],
    [#cmd("mvsmf-1.6.0-alloc.jcl")], [The job #cmd("MVSMFALC"): allocates the
      libraries that SMP owns. You run it once.],
    [#cmd("mvsmf-1.6.0-inst.jcl")], [The job #cmd("MVSMFINS"): receives and
      applies #cmd("TZMF160"). It ends after the apply. The SYSMOD is part of the
      job as in-stream text.],
    [#cmd("mvsmf-1.6.0-accept.jcl")], [The job #cmd("MVSMFACC"): accepts
      #cmd("TZMF160") and scratches the staging library. You run it when you have
      tried the product (@ug-install-accept).],
    [#cmd("mvsmf-1.6.0-load.xmit")], [The load module, to be uploaded as a
      binary file.],
    [#cmd("mvsmf-1.6.0-samplib.xmit")], [The sample library, to be uploaded as a
      binary file.],
    [A README], [The installation instructions in short form.],
  )
]

The install job and the accept job put these data sets on the system:

#tab(caption: [The data sets of mvsMF])[
  #table(columns: (1.6in, 1fr),
    [Data set], [Use],
    [#cmd("MVSMF.LINKLIB")], [The target library. It holds the module
      #cmd("MVSMF"). HTTPD loads the module from here. Only SMP writes to it.],
    [#cmd("MVSMF.AMVSMFLD")], [The distribution library. SMP keeps the accepted
      copy of the module here.],
    [#cmd("MVSMF.MVSMFLOD")], [A staging library that the load XMIT file is
      received into. The step #cmd("CLEANUP") of the accept job scratches it.],
    [#cmd("MVSMF.SAMPLIB")], [The sample library. It holds the members
      #cmd("MVSMFPRM") (the route lines, @ug-install-routes) and
      #cmd("MVSMFSTC") (the STEPLIB, @ug-install-steplib). It is a plain
      partitioned data set. SMP does not manage it.],
  )
]

== TK5: mvsMF Is Already There <ug-install-tk5>

#idx("TK5")#idx("MVSMF.LINKLIB", "on TK5")#idx("RENAME")
TK5 carries mvsMF. On a TK5 Update 6 test system it was mvsMF 1.4.1, as the
module #cmd("MVSMF") in the library #cmd("MVSMF.LINKLIB"), with a sample library
#cmd("MVSMF.SAMPLIB") and without any entry in SMP. The STEPLIB of the HTTPD
procedure named #cmd("HTTPD.LINKLIB") and then #cmd("MVSMF.LINKLIB"). The
library had three extents on 12 tracks and was full. SMP knows nothing about
the module, so there is no upgrade: you install mvsMF as on a new system, after
you have moved the library out of the way. Do not install into the library
that TK5 carries. It is full.

+ *Stop HTTPD* (#cmd("P HTTPD")). While HTTPD runs, it holds
  #cmd("MVSMF.LINKLIB"), and the allocation job waits for the name. The console
  shows #cmd("IEF863I DSN=MVSMF.LINKLIB") and #cmd("IEF099I"). When HTTPD was
  stopped, the waiting job ran, found the library in the catalog and ended with
  the return code 8 (@ug-install-alloc).
+ *Rename the library*, or scratch it if you do not want to keep it. This job
  renames it:

  ```
  //MVSMFREN JOB (SYS),'MVSMF RENAME',
  //             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1)
  //RENAME  EXEC PGM=IKJEFT01
  //SYSTSPRT DD  SYSOUT=*
  //SYSTSIN  DD  *
    RENAME 'MVSMF.LINKLIB' 'MVSMF.TK5.LINKLIB'
  /*
  //
  ```
+ *Allocate, install and accept* as in the following sections, with the volumes
  of TK5 in the allocation job. The install job scratches the
  #cmd("MVSMF.SAMPLIB") that TK5 carries and receives a new one. Copy any member
  you changed there first.
+ *Start HTTPD* and check the version as in @ug-install-verify.

The library keeps its name, so the STEPLIB of HTTPD needs no change. The new
library is on another volume than the one that TK5 carries. If your system
authorizes HTTPD by library, the APF entry has to name that volume
(@ug-install-apf).

=== What TK5 Update 6 Has Already <ug-install-tk5-settings>

#idx("TK5", "settings of Update 6")#idx("SYS2.SYSINLIB")#idx("JESSPOOL", "on TK5")
TK5 Update 6 carries RAKF 2.1.1, and the settings that mvsMF needs are in place.
There is nothing to add:

- The HTTPD parmlib member, #cmd("SYS2.SYSINLIB(HTTPPRM0)"), holds the four
  #cmd("MOD=MVSMF") routes.
- The member #cmd("PROFILES") of #cmd("SYS1.SECURE.CNTL") holds the resource
  #cmd("MVSMF.CONSOLE") of the class #cmd("FACILITY"): no universal access,
  READ for the group #cmd("ADMIN"), to which #cmd("HERC01") belongs
  (@ug-security-console).
- It also holds profiles of the class #cmd("JESSPOOL") for #cmd("*"): universal
  access READ, UPDATE for #cmd("ADMIN"). So *every user lists and reads the jobs
  of every user*, and a member of #cmd("ADMIN") also cancels and purges them.
  To narrow this, see @ug-security-jesspool.

== Allocating the Libraries <ug-install-alloc>

#idx("allocation")#idx("MVSMFALC")#idx("TGTVOL")#idx("DLBVOL")
Submit #cmd("mvsmf-1.6.0-alloc.jcl") once, before the first install. The job
allocates #cmd("MVSMF.LINKLIB") and #cmd("MVSMF.AMVSMFLD"), each with 5
cylinders primary, 2 secondary and 20 directory blocks, record format U and
block size 15040, on the unit #cmd("SYSDA"). Each library goes to a volume that
you name:

#tab(caption: [The volumes of the allocation job])[
  #table(columns: (1.0in, 1.0in, 1.0in, 1fr),
    [Symbol], [Default (MVS/CE)], [TK5], [Libraries],
    [#cmd("TGTVOL")], [#cmd("MVSRES")], [#cmd("TK5RES")], [The target library
      #cmd("MVSMF.LINKLIB").],
    [#cmd("DLBVOL")], [#cmd("SMP000")], [#cmd("TK5DLB")], [The distribution
      library #cmd("MVSMF.AMVSMFLD").],
  )
]

On TK5 you have to change the two values, on the #cmd("PROC") statement or on
the #cmd("EXEC ALLOC") statement:

```
//SMPALLOC PROC TGTVOL=TK5RES,DLBVOL=TK5DLB
```

The job has two steps. The step #cmd("CHECK") looks for the two libraries in the
catalog. On a first run it prints #cmd("IDC3012I") for each of them and ends with
the return code 0. If one of them is cataloged, it ends with 8, the step
#cmd("ALLOC") does not run, and nothing is allocated.

The job has no step that deletes the data sets, on purpose. After the first
accept, the distribution library holds the accepted copy of the module. If you
scratched it and installed again, the SMP inventory would still say that the
SYSMOD is accepted, and the library behind it would be empty. For the same
reason, do not run the job again for an upgrade: the data sets exist.

== Installing with SMP <ug-install-job>

#idx("RECEIVE")#idx("APPLY")#idx("MVSMFINS")
*Upload the XMIT files.* Upload the two XMIT files to the system as binary files
with record format FB and logical record length 80. Any data set names are fine.
Upload them with a method that does not change a byte of the content.

*Edit the install job.* In #cmd("mvsmf-1.6.0-inst.jcl") replace the two names
after #cmd("INDSN") that start with #cmd("CHANGE.ME") with the names of the
uploaded data sets:

```
  RECEIVE INDSN('CHANGE.ME.MVSMFLOD') -
    /* VOLUME('CHANGE.ME') */ -
    DATASET('MVSMF.MVSMFLOD')
...
  RECEIVE INDSN('CHANGE.ME.SAMPLIB') -
    /* VOLUME('CHANGE.ME') */ -
    DATASET('MVSMF.SAMPLIB')
```

On TK5 these two names are the only changes. On MVS/CE a #cmd("RECEIVE") may
need a volume. In that case take the comment marks off the #cmd("VOLUME") line
of both commands and name the volume, #cmd("PUB000") on a stock MVS/CE.

*Submit it.* The job runs these steps:

#tab(caption: [The steps of the install job])[
  #table(columns: (1.0in, 1fr),
    [Step], [Work],
    [#cmd("DELOLD")], [Scratches #cmd("MVSMF.MVSMFLOD") and #cmd("MVSMF.SAMPLIB"),
      because TSO #cmd("RECEIVE") does not merge into an existing data set. A
      data set that does not exist is not an error.],
    [#cmd("RECV1")], [Receives the load XMIT file into #cmd("MVSMF.MVSMFLOD").],
    [#cmd("RECV2")], [Receives the sample XMIT file into #cmd("MVSMF.SAMPLIB").],
    [#cmd("RECV")], [Receives the SYSMOD #cmd("TZMF160") into the SMP inventory.
      Runs only when #cmd("RECV2") ended with 0.],
    [#cmd("APPLYCHK")], [#cmd("APPLY") with #cmd("CHECK"): reports what would
      happen and changes nothing. Runs only when #cmd("RECV2") and #cmd("RECV")
      ended with 0. The next step runs only when this one ends with 0.],
    [#cmd("APPLY")], [Copies the module #cmd("MVSMF") into #cmd("MVSMF.LINKLIB").
      Runs only when #cmd("RECV2"), #cmd("RECV") and #cmd("APPLYCHK") ended with
      0.],
  )
]

Each step from #cmd("RECV") on has conditions on the return codes of one or
more earlier steps. If one of them is not met, the step does not run. A job where
an early step failed therefore runs fewer steps than the table lists.

The install job ends after the #cmd("APPLY"). The function #cmd("TZMF160") is
applied and not accepted. The staging library #cmd("MVSMF.MVSMFLOD") stays on
the system until the accept job scratches it. The accept job is described in
@ug-install-accept.

*What the install deletes.* Three things go away:

+ The staging library #cmd("MVSMF.MVSMFLOD") (step #cmd("CLEANUP") of the accept
  job; the install job scratches it too, in step #cmd("DELOLD") of the next run).
+ The sample library #cmd("MVSMF.SAMPLIB") from an earlier install, before it is
  received again (step #cmd("DELOLD")). A member you changed there is lost.
  Copy the members you want to keep to a library of your own, and change the
  copies. SMP owns the module, and you own the copies of the samples.
+ The earlier level of the product. The SYSMOD says
  #cmd("++VER(Z038) DELETE(TZMF150,TZMF142,TZMF141,TZMF140)"). SMP deletes the
  load module of the
  one that is installed from #cmd("MVSMF.LINKLIB") (#cmd("HMA2240")) and copies
  the new one in (#cmd("HMA2380")). The ids stay in the inventory as deleted
  functions (tombstones) with the entry #cmd("DELBY"). @ug-install-upgrade
  describes the upgrade.

#idx("tombstone")#idx("DELBY")
A first install of 1.6.0 also enters #cmd("TZMF150"), #cmd("TZMF142"),
#cmd("TZMF141") and #cmd("TZMF140") as deleted by #cmd("TZMF160"), although the
system never held them. They are in the target zone after the install job, and
in both zones after the accept job. These entries are expected. After an
upgrade, an id that an earlier release had already deleted keeps the
#cmd("DELBY") of that release: on a system that came from 1.5.0,
#cmd("TZMF142"), #cmd("TZMF141") and #cmd("TZMF140") stay deleted by
#cmd("TZMF150"), and on a system that came from 1.4.2, #cmd("TZMF141") and
#cmd("TZMF140") stay deleted by #cmd("TZMF142").

The function SYSMOD ids of mvsMF are #cmd("TZMF110"), #cmd("TZMF120"),
#cmd("TZMF130"), #cmd("TZMF140"), #cmd("TZMF141"), #cmd("TZMF142"),
#cmd("TZMF150") and #cmd("TZMF160"). The id is the letter T, the product letters
ZMF, and the major and minor version and a last digit. The last digit is zero for
a minor release, such as 1.6.0. 1.4.1 and 1.4.2 are patch releases and have the
ids #cmd("TZMF141") and #cmd("TZMF142"), which the build file names. Each id is
used once. The SYSMOD of 1.6.0 deletes #cmd("TZMF150"), #cmd("TZMF142"),
#cmd("TZMF141") and #cmd("TZMF140"), and no older id. On a system that still
holds #cmd("TZMF130"), that id keeps owning the module, the install of 1.6.0
copies nothing and every step ends with 0 (@ug-install-upgrade-130).

#note[*Ending with 0 is not the proof.* A return code says that the job ran. It
does not say that the work happened. SMP installs an element only when the SYSMOD
owns the module name in the inventory (#cmd("MOD(MVSMF)")). If another SYSMOD owns
it, SMP prints the element as #cmd("NOT SEL") and copies nothing, and every step
of the job still ends with 0. Check the install as the next section shows.]

#note[An upgrade shows a #cmd("NOT SEL") line that is no fault. The element
summary of the #cmd("APPLY") lists #cmd("MVSMF") as #cmd("APPLIED") for
#cmd("TZMF160"), and in a second line as #cmd("NOT SEL") for the function that
is deleted, such as #cmd("TZMF150"). The module was copied when the message
#cmd("HMA2380") is there.]

== Checking the Install <ug-install-check>

#idx("verification")#idx("HMA2380")
Check three things after the install job. First, the output of the step
#cmd("APPLY") contains the message #cmd("HMA2380 COPY SUCCESSFUL") for the module
#cmd("MVSMF"). #cmd("LIBRARY=") in that message names the DD name that SMP
installed through, not the data set: #cmd("ZMFLINK")
(@ug-install-ddname). Up to mvsMF 1.4.2 it was #cmd("LINKLIB"). A job where the module
was #cmd("NOT SEL") has no such message.

Second, the target library has the member. Use TSO:

```
LISTDS 'MVSMF.LINKLIB' MEMBERS
```

The list shows the member #cmd("MVSMF").

Third, the inventory has the SYSMOD in both zones. Run a job like this one:

```
//MVSMFLST JOB (SYS),'MVSMF LIST',
//             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1)
//LIST    EXEC SMPAPP
//SMPCNTL  DD *
 RESETRC .
 LIST CDS  SYSMOD(TZMF160) .
 LIST ACDS SYSMOD(TZMF160) .
/*
//
```

The target zone shows the status of #cmd("TZMF160") as received and applied
(#cmd("REC APP")). The distribution zone does not hold #cmd("TZMF160") yet: the
#cmd("LIST ACDS") reports it as not found. That is the state after the install
job, measured on a TK5 test system. The function is applied and not accepted. The
module is installed. mvsMF is not yet running, because HTTPD does not know the
library. @ug-install-accept shows the check after the accept job.

== Putting the Library in the STEPLIB <ug-install-steplib>

#idx("STEPLIB")#idx("MVSMF.LINKLIB")
HTTPD loads #cmd("MVSMF") from its own STEPLIB. Change the STEPLIB of the HTTPD
procedure so that #cmd("MVSMF.LINKLIB") comes first. The member #cmd("MVSMFSTC")
of #cmd("MVSMF.SAMPLIB") has the two statements:

```
//STEPLIB  DD  DISP=SHR,DSN=MVSMF.LINKLIB
//         DD  DISP=SHR,DSN=HTTPD.LINKLIB
```

Use the name of your HTTPD library in the second statement. The order is
deliberate. HTTPD takes the module from the first library that has a member
named #cmd("MVSMF"). If a copy of the module was ever put into
#cmd("HTTPD.LINKLIB") by hand, and that library comes first, the SMP install
changes nothing: every step ends with 0 and the old module keeps running.
Put the SMP library first. Better, delete the copy in the other library, so
that only one module of that name exists.

The development library #cmd("MVSMF.DEV.LINKLIB") is the target of the deploy
of the developers of mvsMF. It has no place in the STEPLIB of a production
system.

== Authorization and the APF List <ug-install-apf>

#idx("APF")#idx("authorization")#idx("SVC 244")
Most systems need no action here. mvsMF runs inside HTTPD and uses the
authorization of the HTTPD task. It needs an authorized task, not an
authorized library. HTTPD gets its authorization in one of two ways, and it
writes the way to the console at start in the message #cmd("HTTPD002I"):

#tab(caption: [How HTTPD becomes authorized])[
  #table(columns: (2.8in, 1fr),
    [Message], [What it means for #cmd("MVSMF.LINKLIB")],
    [#cmd("HTTPD002I AUTHORIZED BY SVC (MODULE KEY 8)")], [HTTPD authorized
      itself with SVC 244 of RAKF. No APF entry is needed, and no IPL.],
    [#cmd("HTTPD002I AUTHORIZED BY LIBRARY (MODULE KEY 0)")], [The job step
      started authorized. This works only if every library of the STEPLIB is in
      the APF list. Add #cmd("MVSMF.LINKLIB") next to #cmd("HTTPD.LINKLIB") (below).],
  )
]

For the second case add the entry to #cmd("SYS1.PARMLIB(IEAAPF00)"), with the
volume on which the library lives:

```
MVSMF.LINKLIB volser,
```

The volume is part of the entry. An entry that names another volume authorizes
nothing. Find the volume with #cmd("LISTDS 'MVSMF.LINKLIB'") in TSO. MVS 3.8j reads
the list at IPL only, so this way needs an IPL.

If one library of the STEPLIB is missing from the list, the step starts
unauthorized and HTTPD falls back to SVC 244. HTTPD writes no warning. The
message #cmd("HTTPD002I") then names the SVC. If neither way works, HTTPD writes
#cmd("HTTPD012E") and does not start.

== Registering the Routes <ug-install-routes>

#idx("HTTPPRM")#idx("route")
HTTPD sends a request to mvsMF only when a route line in its configuration says
so. The configuration is the member that the data definition #cmd("HTTPPRM") of
the HTTPD procedure names. Add these four lines to it. The member
#cmd("MVSMFPRM") of #cmd("MVSMF.SAMPLIB") has them too:

```
MOD=MVSMF /zosmf/info                    AUTH=NONE
MOD=MVSMF /zosmf/services/authenticate   AUTH=NONE
MOD=MVSMF /zosmf/restconsoles/*          AUTH=TOKEN RES=FACILITY:MVSMF.CONSOLE
MOD=MVSMF /zosmf/*                       AUTH=TOKEN
```

The order matters. HTTPD uses the first line that matches the path of the
request. Put the line with the wild card last. If it stands first, it takes the
requests of the other three lines.

#idx("AUTH=")#idx("RES=")
#cmd("AUTH=NONE") on the first two lines means that HTTPD does not gate these
two routes. It is not a hole: mvsMF still answers a request to
#cmd("/zosmf/info") without a credential with 401, and the login service has to
reach its handler to answer a failed login in the form the clients expect.
#cmd("AUTH=TOKEN") on the last line makes HTTPD answer 401 to a request with no
valid credential, before mvsMF runs.

The third line protects the console services, which issue operator commands.
HTTPD lets a user through only if the user has READ access to the resource
#cmd("MVSMF.CONSOLE"). Define the profile before you start HTTPD with this
line (@ug-security-console). With no profile, HTTPD writes #cmd("HTTPD425W")
and does not gate the route, but mvsMF refuses every console request until the
profile exists.

To let only some users into mvsMF, add a check of a RACF resource to the last
line:

```
MOD=MVSMF /zosmf/*  AUTH=TOKEN RES=FACILITY:MVSMF.ACCESS
```

The profile and the permissions are part of the security setup (@ug-security).
Define the profile before you add the option. If the profile does not exist,
HTTPD writes #cmd("HTTPD425W") and does not gate the route. The _mvsMF Reference_
describes the options and the rule for the order in “Configuring HTTPD for
mvsMF”.

== Starting HTTPD and Checking mvsMF <ug-install-verify>

#idx("verification")#idx("curl")#idx("GET /zosmf/info")
HTTPD reads the STEPLIB and the route lines when it starts. A change of either
takes effect when you stop HTTPD and start it again (@ug-ops-start). After the
start, the console shows one message
#cmd("HTTPD036I MODULE MVSMF REGISTERED FOR path") for each of the four lines,
and then #cmd("HTTPD001I"). @ug-ops-start shows these messages from a real
start. With HTTPD 4.5.1 or later and a working RAKF, the console also shows one
line #cmd("RAKF0004 INVALID ATTEMPT TO ACCESS SYSTEM:  USER:HTTPPRB") after the
message about the identity of the started task. It is the test logon of HTTPD
and it is expected. The message #cmd("HTTPD042W") in its place means that HTTPD
refuses every login (@ug-security-open).

With curl, first send a request without a credential:

#screen(raw(read("../ex/ug-install/i-noauth.txt"), block: true))

The answer 401 shows that HTTPD sent the request to mvsMF, and that mvsMF
wants a credential. The header #cmd("WWW-Authenticate") names the Basic realm
of HTTPD. Then send the request with your user ID and password:

#screen(raw(read("../ex/ug-install/i-info.txt"), block: true))

The answer is 200 and a JSON document. The header #cmd("Set-Cookie") sets the
cookie #cmd("LtpaToken2"). The field #cmd("zosmf_full_version") has the version
of mvsMF. #cmd("zos_version") says #cmd("MVS 3.8j"). The released module says
#cmd("1.6.0"), as the session shows. A version that ends in #cmd("-dev") belongs
to a development build. The field is the way to see that the new module is the one
that runs (@ug-ops-build). The check needs no profile.

#note[*The test service.* The diagnostic service of mvsMF, the path
#cmd("/zosmf/test"), is part of a development build only. A release does not
register it and answers 404. On a development build the service needs READ
access to #cmd("MVSMF.CONSOLE"), like the console services
(@ug-security-console). Use #cmd("/zosmf/info") to check a release.]

If the answers are not the ones above, the table in @ug-ops-trouble lists the
causes by symptom.

== Accepting the SYSMOD <ug-install-accept>

#idx("ACCEPT")#idx("MVSMFACC")#idx("accept job")
The install job does not accept the SYSMOD. ACCEPT is the point without a way
back: SMP4 refuses #cmd("RESTORE") and #cmd("REJECT") for an accepted function
(@ug-remove-why). The decision is yours, so the accept job is a job of its own.
Submit #cmd("mvsmf-1.6.0-accept.jcl") when you have tried the product: start
HTTPD (@ug-install-verify) and check that it works as you expect.

#idx("RESTORE")#idx("HMA2452")#idx("HMA3703")
*Before the ACCEPT, a #cmd("RESTORE") works only in some cases.* The comments in
the generated jobs say that it works after a first install, and that SMP4 refuses
it after an upgrade. They do not name the third case of the table below. This is
what a #cmd("RESTORE S(TZMF160)") does on a system where #cmd("TZMF160") is
applied and not accepted:

#tab(caption: [RESTORE of 1.6.0 before the accept])[
  #table(columns: (1.7in, 1fr),
    [The install job was], [The #cmd("RESTORE")],
    [A first install], [Ends with 0. It deletes the module from
      #cmd("MVSMF.LINKLIB") (#cmd("HMA2240")) and takes #cmd("TZMF160") out of
      the inventory. The entries of the older ids that it entered as deleted
      stay.],
    [An upgrade from 1.5.0 or 1.4.x], [Is refused with return code 12:
      #cmd("HMA2452 ** SYSMOD TZMF160 SELECTED FOR RESTORE DELETES SYSMODS") and
      #cmd("HMA3703 ** RESTORE PROCESSING TERMINATED BECAUSE FUNCTION SYSMOD")
      #cmd("TZMF160 FAILED"). The inventory stays as it is. This was measured
      from an accepted 1.5.0. The way back is @ug-install-upgrade-return.],
    [1.6.0 straight over 1.3.0], [Ends with 0 (@ug-install-upgrade-back).],
  )
]

The accept job needs no edit. It runs these steps:

#tab(caption: [The steps of the accept job])[
  #table(columns: (1.0in, 1fr),
    [Step], [Work],
    [#cmd("GUARD")], [Runs #cmd("LIST CDS SYSMOD(TZMF160)"). It ends with 0 when
      the target zone holds the function.],
    [#cmd("ACCEPT")], [Copies the module into #cmd("MVSMF.AMVSMFLD") and accepts
      the SYSMOD. Runs only when #cmd("GUARD") ended with 0.],
    [#cmd("CLEANUP")], [Scratches #cmd("MVSMF.MVSMFLOD"). Runs only when
      #cmd("GUARD") and #cmd("ACCEPT") ended with 0.],
  )
]

The gate is the entry of #cmd("TZMF160") in the target zone, not the return code
of the install job. After an upgrade from an accepted release the install job
ends with condition code 4, because the #cmd("APPLY") ends with return code 4
and #cmd("HMA2461") (@ug-install-upgrade-14x). If the earlier release was applied
and not accepted, the #cmd("APPLY") ends with 0 and without #cmd("HMA2461"), as
measured with the package of 1.5.0. In both cases the #cmd("GUARD") ends with 0,
and the accept job runs through. The
header of the job says to submit it after an install job whose
#cmd("APPLY CHECK") and #cmd("APPLY") ended with 0, or with 4 for #cmd("HMA2461")
or #cmd("HMA4441") alone, and not after 8 or 12.

On a TK5 test system, an upgrade from an accepted 1.5.0 to 1.6.0 ended in this
state:

#tab(caption: [The system after each job of the upgrade from 1.5.0])[
  #table(columns: (1.5in, 1fr, 1fr),
    [], [After #cmd("MVSMFINS")], [After #cmd("MVSMFACC")],
    [Job end], [Condition code 4. The steps before #cmd("APPLY") ended with 0,
      #cmd("APPLY") with 4.], [Condition code 0. #cmd("GUARD"), #cmd("ACCEPT") and
      #cmd("CLEANUP") ended with 0.],
    [#cmd("TZMF160"), target zone], [#cmd("REC APP")], [#cmd("REC APP ACC")],
    [#cmd("TZMF160"), distribution zone], [Not found],
      [#cmd("REC APP ACC RGN")],
    [#cmd("TZMF150")], [Target zone: deleted (#cmd("DELBY = TZMF160")).
      Distribution zone: still #cmd("REC APP ACC RGN").],
      [Deleted (#cmd("DELBY = TZMF160")) in both zones.],
    [#cmd("MVSMF.LINKLIB")], [The new #cmd("MVSMF").], [The new #cmd("MVSMF").],
    [#cmd("MVSMF.AMVSMFLD")], [Still the module of 1.5.0.], [The new
      #cmd("MVSMF").],
    [#cmd("MVSMF.MVSMFLOD")], [Present.], [Scratched.],
  )
]

After the accept job, check the same things as after the install job
(@ug-install-check), and one more. The #cmd("ACCEPT") step prints
#cmd("HMA2380 COPY SUCCESSFUL") for #cmd("MVSMF") with
#cmd("LIBRARY=AMVSMFLD"). Both libraries hold the member #cmd("MVSMF"). The two
#cmd("LIST") statements of @ug-install-check show #cmd("TZMF160") as accepted in
both zones, and #cmd("MVSMF.MVSMFLOD") is gone.

*A second run of the accept job* ends with #cmd("JCL ERROR"). The message is
#cmd("IEF212I") and names #cmd("MVSMFLOD") as a data set that was not found,
because the first run scratched the staging library. The #cmd("GUARD") ends with
0, and no step after it runs. The second run changes nothing.

*Without an applied SYSMOD* the accept job accepts nothing. The #cmd("GUARD")
ends with 4, the step #cmd("NOTAPPL") ends the job with return code 8, and
#cmd("ACCEPT") and #cmd("CLEANUP") do not run.

*What was not measured.* The accept job after an apply that printed
#cmd("NOT SEL").

== Upgrading mvsMF <ug-install-upgrade>

#idx("upgrade")#idx("JESSPOOL")#idx("TZMF130")#idx("TZMF140")#idx("TZMF141")#idx("TZMF142")#idx("TZMF150")
The library keeps its name, and the SYSMOD of a release deletes the SYSMOD of its
predecessor. An upgrade is therefore the install job and the accept job of the
new package. The SYSMOD of 1.6.0 is #cmd("TZMF160"). It deletes
#cmd("TZMF150"), #cmd("TZMF142"), #cmd("TZMF141") and #cmd("TZMF140"). A system
at 1.5.0 or 1.4.x takes 1.6.0 directly. A system at 1.3.0 or older installs
1.4.0 first
(@ug-install-upgrade-130). A TK5 system that still has the mvsMF that TK5 carries
has no entry in SMP and follows @ug-install-tk5.

#note[*After an upgrade there is no way back through #cmd("RESTORE").* SMP4
refuses it also before the accept job (@ug-install-accept). Keep the package of
the release you have. @ug-install-upgrade-return is the way back. The header of
the install job also asks for a copy of the libraries of the product and of the
SMP data sets before you submit it (@ug-install-upgrade-14x).]

Ask SMP which level owns the module before you start:

```
//MVSMFQRY JOB (SYS),'MVSMF QUERY',
//             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1)
//LIST    EXEC SMPAPP
//SMPCNTL  DD *
 LIST CDS  MOD(MVSMF) .
 LIST ACDS MOD(MVSMF) .
/*
//
```

#idx("FMID")
#cmd("FMID = TZMF150"), #cmd("TZMF142"), #cmd("TZMF141") or #cmd("TZMF140")
means the direct way.
#cmd("TZMF130") or older means the way over 1.4.0.

=== The DD Name ZMFLINK from mvsMF 1.5.0 <ug-install-ddname>

#idx("ZMFLINK")#idx("LINKLIB", "DD name")#idx("SYS1.LINKLIB")#idx("upgrade", "from 1.4")
From 1.5.0, mvsMF installs #cmd("MVSMF.LINKLIB") through the DD name
#cmd("ZMFLINK").
The releases up to 1.4.2 used the DD name #cmd("LINKLIB"), and that is the name
that the procedure #cmd("SMPAPP") has for #cmd("SYS1.LINKLIB"). SMP records the
DD name with every module, and it deletes the module of an old level through
the recorded name. For that reason the steps #cmd("APPLY CHECK") and
#cmd("APPLY") of the install job of 1.6.0, and the step #cmd("ACCEPT") of its
accept job, have two statements for the same data set:

```
//HMASMP.LINKLIB  DD  DISP=SHR,DSN=MVSMF.LINKLIB
//HMASMP.ZMFLINK  DD  DISP=SHR,DSN=MVSMF.LINKLIB
```

#note[*Do not remove the #cmd("LINKLIB") statement.* Without it an upgrade from
1.4.x deletes the module #cmd("MVSMF") through the DD #cmd("LINKLIB")
of the procedure, that is in #cmd("SYS1.LINKLIB"), and not in
#cmd("MVSMF.LINKLIB"). The message #cmd("HMA2240") names the DD and not the data
set, so the job output does not show the difference.]

*Your own SMP jobs.* A job that you write yourself for 1.5.0 or a later release
names the DD #cmd("ZMFLINK"). The #cmd("RESTORE") job of
@ug-install-upgrade-back carries both statements.

=== From mvsMF 1.5.0 or 1.4.x <ug-install-upgrade-14x>

#idx("upgrade", "from 1.5.0")
The package of 1.6.0 upgrades 1.5.0, 1.4.2, 1.4.1 and 1.4.0 in place. It needs
no new profile and no new route line. The library #cmd("MVSMF.LINKLIB") keeps
its name, so the STEPLIB of HTTPD needs no change. Do these steps in this order.

+ *Plan the levels of HTTPD and UFSD.* mvsMF 1.6.0 needs HTTPD 4.7.0, and with
  the UNIX file services UFSD 2.x (@ug-install-prereq). Raise them in the same
  window.
+ *Check the clients.* See what changes with 1.6.0 (@ug-intro-new-160). From
  1.4.x, see also what changed with 1.5.0 (@ug-intro-new-150), and from 1.4.1 or
  1.4.0 what changed with 1.4.2 (@ug-intro-new-142).
+ *Stop HTTPD.* Send #cmd("P HTTPD") and wait for #cmd("HTTPD099I"). Stopped, no
  request reaches the library while SMP replaces the module.
+ *Do not run the allocation job* and do not scratch any data set. The libraries
  exist.
+ *Take a copy* of the libraries of the product and of the SMP data sets, all at
  the same point in time, so that the inventory and the libraries match
  (@ug-install-upgrade-copy). The header of the install job asks for it.
+ *Edit and submit* #cmd("mvsmf-1.6.0-inst.jcl") as in @ug-install-job. SMP
  deletes the load module of the old level and copies in the new one. If the
  release you have was accepted, an #cmd("APPLY") that deletes it ends with the
  return code 4 and the message #cmd("HMA2461"), because the deleted function has
  no entry for a restore. The install job then ends with condition code 4. This
  was measured on TK5 test systems from 1.5.0, from 1.4.2 and from 1.4.0. If the
  release you have was applied and never accepted, the #cmd("APPLY") ends with 0
  and without #cmd("HMA2461"), and so does the job. That was measured with the
  package of 1.5.0 over 1.4.1.
+ *Check* as in @ug-install-check. The list of the old id shows in the target
  zone a function that was deleted by #cmd("TZMF160")\; the list of
  #cmd("TZMF160") shows #cmd("REC APP") there. The function is applied and not
  accepted.
+ *Look at the STEPLIB.* It must still name #cmd("MVSMF.LINKLIB") before any
  library that holds a copy of #cmd("MVSMF"). An upgrade where the STEPLIB names
  another library ends with 0 in every step, and the old module keeps serving.
+ *Start HTTPD* and check the build as in @ug-install-verify. It answers
  #cmd("1.6.0"). Try the product.
+ *Submit* #cmd("mvsmf-1.6.0-accept.jcl") (@ug-install-accept). The list of
  #cmd("TZMF160") then shows the status accepted in both zones, and
  #cmd("MVSMF.MVSMFLOD") is gone.

This is what the #cmd("APPLY") step reports on a system at an accepted 1.4.2:

#screen(raw(read("../ex/ug-install/i-apply-ddname.txt"), block: true))

The first line is the delete of the old module, the second the copy of the new
one. On a system at 1.5.0 the first line names the DD #cmd("ZMFLINK").

=== The Copy Before an Upgrade <ug-install-upgrade-copy>

#idx("backup")#idx("SMP data sets", "copy before an upgrade")#idx("SMPCDS")#idx("SMPACDS")#idx("SMPPTS")
The header of the install job asks you to take this copy before you submit it.
It covers these data sets:

#tab(caption: [The data sets to copy before an upgrade])[
  #table(columns: (1.5in, 1fr),
    [What], [Data sets],
    [The libraries of the product], [#cmd("MVSMF.LINKLIB"),
      #cmd("MVSMF.AMVSMFLD")],
    [The SMP data sets], [#cmd("SYS1.SMPACDS"), #cmd("SYS1.SMPACRQ"),
      #cmd("SYS1.SMPCDS"), #cmd("SYS1.SMPCRQ"), #cmd("SYS1.SMPMTS"),
      #cmd("SYS1.SMPPTS"), #cmd("SYS1.SMPSCDS"), #cmd("SYS1.SMPSTS")],
  )
]

The SMP data sets are those that the procedure #cmd("SMPAPP") names. The names
are the same on TK5 and on MVS/CE. Use the backup method of your system. The SMP
data sets serve the whole system: a copy that you put back also takes back the
SMP work done after you took it. A restore from such a copy was not run for this
guide. The way back that was run is @ug-install-upgrade-return.

=== Returning to the Earlier Release <ug-install-upgrade-return>

#idx("upgrade", "going back")#idx("downgrade")#idx("UCLIN", "after an upgrade")#idx("REJECT", "after an upgrade")
After an upgrade, #cmd("UCLIN") and #cmd("REJECT") take the place of the
#cmd("RESTORE") that SMP4 refuses. You remove mvsMF from the inventory and
install the earlier release again. This was run on a TK5 test system that had
gone from an accepted 1.5.0 to 1.6.0 and had not accepted 1.6.0. After the accept
of 1.6.0 it was not run.

mvsMF 1.5.0 and the releases before it need other levels of HTTPD and UFSD for
the UNIX file services (@ug-install-prereq). If you raised them for 1.6.0, these
services of the earlier release do not work until the levels are back.

+ *Stop HTTPD.*
+ *Submit the #cmd("UCLIN") job* of @ug-remove-uclin. In the first #cmd("DEL") of
  the #cmd("UCLIN ACDS") block write the id of the release you had, for example
  #cmd("TZMF150"), and leave #cmd("TZMF160") in that of the #cmd("UCLIN CDS")
  block (@ug-remove-applied). The job ends with return code 8, for the ids that
  a zone does not hold. Do not scratch any data set, and leave the configuration
  of HTTPD as it is.
+ *Reject the package of 1.6.0* with #cmd("REJECT S(TZMF160)")
  (@ug-remove-pts). The job ends with return code 4.
+ *If the earlier release was never accepted*, the PTS holds its package too.
  Reject it in the same way, for 1.5.0 with #cmd("REJECT S(TZMF150)"). Without
  that its install job ends with return code 8, with
  #cmd("HMA3862 ** SYSMOD TZMF150 ALREADY RECEIVED").
+ *Submit the install job* of the earlier release, start HTTPD, check the version
  (@ug-install-verify) and submit its accept job. The package of 1.4.0 has no
  accept job: its install job accepts.

=== From mvsMF 1.3.0 or Older <ug-install-upgrade-130>

#idx("NOT SEL")#idx("upgrade", "from 1.3.0")
A system at 1.3.0 or older goes to 1.4.0 first, and from there to 1.6.0 as
above. The package of 1.6.0 does not delete the ids before 1.4.0.

#note[*Do not install 1.6.0 straight over 1.3.0.* Every step of the install job
ends with 0, the #cmd("APPLY") prints the module as #cmd("NOT SEL"), and the old
module keeps running. #cmd("TZMF160") is then applied, #cmd("TZMF140"),
#cmd("TZMF141"), #cmd("TZMF142") and #cmd("TZMF150") are entered as deleted in
the target zone, and the entry #cmd("LMOD(MVSMF)") names both DD names,
#cmd("LINKLIB") and
#cmd("ZMFLINK"). The package of 1.4.0 fails on that with
#cmd("HMA3792 ** SYSMOD TZMF140 SELECTED FOR APPLY IS DELETED"), and its
#cmd("ACCEPT") step still runs and accepts #cmd("TZMF140"). If you did this, do
not accept #cmd("TZMF160"). Go back as in @ug-install-upgrade-back.]

The package of 1.4.0 upgrades 1.3.0 in place: the SYSMOD #cmd("TZMF140") deletes
#cmd("TZMF130"). The package of 1.4.0 is a release of its own, and its file
names carry 1.4.0. It is a package of one install job: that job runs the
#cmd("ACCEPT") in the same run as the #cmd("APPLY"), and it has no accept job.
Do these steps in this order, then continue with 1.6.0 as above.

+ *Check HTTPD.* mvsMF 1.4.0 needs HTTPD 4.2.0 or later, and 4.6.0 is advised
  (@ug-install-httpd-login). mvsMF 1.6.0 needs HTTPD 4.7.0 (@ug-install-prereq).
+ *Prepare the job profiles.* Version 1.4.0 decides which jobs a user may see,
  read and purge with the RACF class #cmd("JESSPOOL"). The commands that define
  the profiles need RAKF 2.0.0 or later, and the profiles have to exist
  _before_ the upgrade. Without profiles, every user sees only the
  jobs of their own, and a started task that a client found with
  #cmd("owner=*") disappears from the list. @ug-security describes the profiles
  and the setup step by step. The job authorization is described and tested
  for RAKF 2.0.0 or later. A RAKF before 2.0.0, such as the one of TK5 before
  Update 6, has no class table and has not been tested with job profiles.
  Without a profile, every user sees only their own jobs.
+ *Prepare the console profile.* Version 1.4.0 checks READ access to the
  resource #cmd("MVSMF.CONSOLE") in the class #cmd("FACILITY") for every
  console request and every request of the diagnostic endpoint, and it refuses
  every user, an administrator included, until the profile exists and READ is
  granted. Define it as in @ug-security-console, and grant READ to those who
  may issue operator commands. With RAKF 2.0.0 or later use the commands
  #cmd("RDEFINE") and #cmd("PERMIT"). A RAKF before 2.0.0, such as the one of
  TK5 before Update 6, does not have them: write the two lines into
  #cmd("PROFILES") as @ug-security-console-old shows. The user ID that deploys
  and restarts HTTPD needs READ too, or its restart is abandoned.
+ *Stop HTTPD.* Send #cmd("P HTTPD") and wait for #cmd("HTTPD099I"). Stopped, no
  request reaches the library while SMP replaces the module.
+ *Do not run the allocation job* and do not scratch any data set. The libraries
  exist, and the accepted copy of 1.3.0 is in them.
+ *Edit and submit* #cmd("mvsmf-1.4.0-inst.jcl") as in @ug-install-job. SMP
  deletes the load module of #cmd("TZMF130") and copies in the new one. An APPLY
  that deletes the predecessor ends with the return code 4 and the message
  #cmd("HMA2461") after the message #cmd("HMA2270"), because the deleted function
  has no entry for a restore. The step #cmd("ACCEPT") accepts a return code up
  to 4 for that reason.
+ *Check* as in @ug-install-check. The list of #cmd("TZMF130") shows a function
  that was deleted by #cmd("TZMF140")\; the list of #cmd("TZMF140") shows
  #cmd("REC APP ACC").
+ *Look at the STEPLIB.* It must still name #cmd("MVSMF.LINKLIB") before any
  library that holds a copy of #cmd("MVSMF"). An upgrade where the STEPLIB names
  another library ends with 0 in every step, and the old module keeps serving.
+ *Compare the route lines* in your member of HTTPD with #cmd("MVSMFPRM") of the
  new #cmd("MVSMF.SAMPLIB"). A member of 1.3.0 has three lines. The line for
  #cmd("/zosmf/restconsoles/*") is new in 1.4.0 and must stand above the line
  with the wild card. mvsMF refuses a user without READ on its own, so the line
  does not open or close the console, but it makes HTTPD refuse such a user one
  layer earlier.
+ *Start HTTPD* and check the build as in @ug-install-verify.
+ *Continue* with @ug-install-upgrade-14x.


=== Going Back After 1.6.0 Was Installed Over 1.3.0 <ug-install-upgrade-back>

#idx("RESTORE")#idx("UCLIN", "after NOT SEL")
This works as long as #cmd("TZMF160") is applied and not accepted. It was run on
a TK5 test system that held 1.3.0, on which the install job of 1.6.0 had run.

+ Stop HTTPD. Restore #cmd("TZMF160") with this job. The job names both DD
  statements (@ug-install-ddname):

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
   RESTORE S(TZMF160) .
  /*
  //
  ```

  The #cmd("RESTORE") takes #cmd("TZMF160") out of the inventory, copies the
  module of 1.3.0 back (#cmd("HMA2380"), #cmd("LIBRARY=LINKLIB")) and sets
  #cmd("LMOD(MVSMF)") back to #cmd("LINKLIB") alone.
+ The entries that call #cmd("TZMF140"), #cmd("TZMF141"), #cmd("TZMF142") and
  #cmd("TZMF150") deleted stay. Remove them from the target zone:

  ```
  //MVSMFUTB JOB (SYS),'MVSMF UCLIN',
  //             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1),
  //             REGION=4096K
  //UCLIN   EXEC SMPAPP
  //SMPCNTL  DD *
   UCLIN CDS .
    DEL SYSMOD(TZMF140) .
    DEL SYSMOD(TZMF141) .
    DEL SYSMOD(TZMF142) .
    DEL SYSMOD(TZMF150) .
   ENDUCL .
  /*
  //
  ```
+ Then install 1.4.0 as above and 1.6.0 after it. On the test system both went
  through, and 1.6.0 was accepted.

*If it was the package of 1.5.0* that you installed over 1.3.0, the
#cmd("RESTORE") job says #cmd("RESTORE S(TZMF150)"), and the #cmd("UCLIN") job
removes #cmd("TZMF140"), #cmd("TZMF141") and #cmd("TZMF142"). *If it was the
package of 1.4.2*, the #cmd("RESTORE") job has no #cmd("HMASMP.ZMFLINK")
statement and says #cmd("RESTORE S(TZMF142)"), and the #cmd("UCLIN") job removes
#cmd("TZMF140") and #cmd("TZMF141") only. Both were run with those packages.

*Change from mvsMF 1.3.0.* The class #cmd("JESSPOOL") is new in 1.4.0. Version
1.3.0 does not check it.

*Change from mvsMF 1.3.0.* Version 1.3.0 let every user who could log on issue
operator commands. Version 1.4.0 asks for READ access to #cmd("MVSMF.CONSOLE")
in every console request. A system that has not defined the profile answers
every console request with the 500 of @ug-errors.

*Change from mvsMF 1.3.0.* The data definitions #cmd("HASPCKPT") and
#cmd("HASPACE1") in the HTTPD procedure are no longer needed for a standard JES2
(@ug-install-jes). You can leave them in the procedure.

== Access to the JES2 Data Sets <ug-install-jes>

#idx("HASPCKPT")#idx("HASPACE1")#idx("JES2", "checkpoint")
The jobs service reads the JES2 checkpoint and spool data sets. mvsMF 1.6.0 is

linked with libc370 2.30.6. The library uses the data definitions
#cmd("HASPCKPT") and #cmd("HASPACE1") of the HTTPD procedure when they exist.
Without them it allocates #cmd("SYS1.HASPCKPT") and #cmd("SYS1.HASPACE") by name.
So a standard JES2 with the data set prefix #cmd("SYS1") needs nothing. A JES2
with another prefix, or a checkpoint that is neither cataloged nor on an online
volume, needs the two statements with the right data set names, units and
volumes. The sample procedure of HTTPD still carries them, with the values of one
site. A wrong value breaks the jobs service. If the data sets cannot be opened,
mvsMF writes #cmd("MVSMF201E UNABLE TO OPEN THE JES2 CHECKPOINT AND SPOOL DATA SETS").
