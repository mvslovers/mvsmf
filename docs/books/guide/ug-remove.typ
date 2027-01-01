#import "../bookmaster/bookmaster.typ": *

= Removing mvsMF <ug-remove>

#idx("removal")#idx("uninstall")
This chapter removes mvsMF (mvsmf) from a system. It frees the entries of
SMP4, takes the two changes of the installation out of the configuration of
HTTPD (httpd), and scratches the data sets. The chapter is for a product that
goes away. It is not the way to upgrade.

#note[An upgrade is the install job and the accept job of the new package
(@ug-install-upgrade). The SYSMOD of a release deletes the SYSMOD of its
predecessor. If you run the data set deletion of this chapter in between, you
scratch the libraries the new install writes to.]

#note[If you installed a development build of the main branch with SMP, go to
@ug-remove-dev first. Such a build carries the id of a release, or a throwaway
id that the jobs of this chapter do not name.]

== Why UCLIN <ug-remove-why>

#idx("UCLIN")#idx("REJECT")
#cmd("RESTORE") and #cmd("REJECT") no longer work once the SYSMOD is accepted. The
accept job #cmd("MVSMFACC") accepts it, so that a later #cmd("RESTORE") has a
previous level to go back to (@ug-install-accept). The install job
#cmd("MVSMFINS") ends after the #cmd("APPLY") and does not. After the accept job
the #cmd("UCLIN") statements, which edit the inventory directly, are the way
back. Before it, the function is applied and not accepted. What a
#cmd("RESTORE") can do then depends on how the function came there
(@ug-install-accept). After a first install it takes the function out. After an
upgrade SMP4 refuses it with return code 12, #cmd("HMA2452") and
#cmd("HMA3703"), and changes nothing: there the #cmd("UCLIN") job and then a
#cmd("REJECT") are the way out, also before the accept. The comments in the
generated jobs name the refusal, but not this way out. @ug-remove-applied tells
what the inventory holds in the state applied and not accepted.
A #cmd("REJECT") is still needed for a package that was received and not
accepted (@ug-remove-pts).

== Freeing the Inventory <ug-remove-uclin>

#idx("UCLIN", "removal")#idx("TZMF142")#idx("TZMF160")#idx("FMID", "spent ids")
The module #cmd("MVSMF") is the only element of the product. Delete the
element entries as well as the SYSMOD entries. SMP4 keys the ownership of an
element on #cmd("MOD(MVSMF)"). If the SYSMOD id is free and the module still
belongs to another SYSMOD, a later install reports #cmd("NOT SEL") and copies
nothing, and every step ends with return code 0.

Each of the two zones needs its own block. #cmd("CDS") is the target zone and
#cmd("ACDS") is the distribution zone. The entry for the load module,
#cmd("LMOD(MVSMF)"), exists in the target zone only.

#tab(caption: [The SYSMOD ids of mvsMF])[
  #table(columns: (1.2in, 1.2in, 1fr),
    [SYSMOD], [mvsMF release], [Note],
    [#cmd("TZMF160")], [1.6.0], [The current release. It deletes #cmd("TZMF150"), #cmd("TZMF142"), #cmd("TZMF141") and #cmd("TZMF140").],
    [#cmd("TZMF150")], [1.5.0], [Spent.],
    [#cmd("TZMF142")], [1.4.2], [Spent.],
    [#cmd("TZMF141")], [1.4.1], [Spent.],
    [#cmd("TZMF140")], [1.4.0], [Spent.],
    [#cmd("TZMF130")], [1.3.0], [Spent.],
    [#cmd("TZMF120")], [1.2.0], [Spent.],
    [#cmd("TZMF110")], [1.1.0], [Spent. The oldest release that SMP4 installed.],
  )
]

Each id is used once and never again. Name every id in both zones, whether or
not the system ever held the release. An id that an upgrade deleted is not gone: the zone keeps an
entry of the type #cmd("FUNCTION") that says the next release deleted it. One
such entry remains per upgrade. If the job names only the current release and
its predecessor, older entries stay in the zone, and no message reports them.

This job removes all eight ids from both zones. It is written for a system at
mvsMF 1.6.0. *On a system at 1.5.0, write #cmd("TZMF150") instead of
#cmd("TZMF160") in the first #cmd("DEL") of both blocks* (below):

```
//MVSMFUCL JOB (SYS),'MVSMF UNINSTALL',
//             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1),
//             REGION=4096K
//UCLIN   EXEC SMPAPP
//SMPCNTL  DD *
 UCLIN CDS .
  DEL SYSMOD(TZMF160) MOD(MVSMF) .
  DEL MOD(MVSMF) .
  DEL LMOD(MVSMF) .
  DEL SYSMOD(TZMF160) .
  DEL SYSMOD(TZMF150) .
  DEL SYSMOD(TZMF142) .
  DEL SYSMOD(TZMF141) .
  DEL SYSMOD(TZMF140) .
  DEL SYSMOD(TZMF130) .
  DEL SYSMOD(TZMF120) .
  DEL SYSMOD(TZMF110) .
 ENDUCL .
 RESETRC .
 UCLIN ACDS .
  DEL SYSMOD(TZMF160) MOD(MVSMF) .
  DEL MOD(MVSMF) .
  DEL SYSMOD(TZMF160) .
  DEL SYSMOD(TZMF150) .
  DEL SYSMOD(TZMF142) .
  DEL SYSMOD(TZMF141) .
  DEL SYSMOD(TZMF140) .
  DEL SYSMOD(TZMF130) .
  DEL SYSMOD(TZMF120) .
  DEL SYSMOD(TZMF110) .
 ENDUCL .
/*
//
```

A #cmd("DEL") that finds its entry reports #cmd("HMA2550 UPDATE COMPLETE"). A
#cmd("DEL") for an id that the system never held reports #cmd("HMA2532") and
#cmd("HMA2560"), and the #cmd("UCLIN") block ends with return code 08. That is
no fault: the id is free, and the statements after it still run. A system that
never held every release lacks some of the ids, and the job above ends with
return code 08 there. This is the output of the job above on a TK5 test system
that had held 1.5.0 and then 1.6.0. The #cmd("DEL") statements for
#cmd("TZMF130"), #cmd("TZMF120") and #cmd("TZMF110"), which the system never
held, report #cmd("HMA2532")\; all others found their entry:

#screen(raw(read("../ex/ug-remove/uclin-release.txt"), block: true))

*The first statement names the id that owns the module.* The job is written for
a system at 1.6.0. On a system whose newest release is 1.5.0, the module belongs
to #cmd("TZMF150"). Write #cmd("TZMF150") in the first #cmd("DEL") of both
blocks instead of #cmd("TZMF160"), and in the same way #cmd("TZMF142") on a
system at 1.4.2, #cmd("TZMF141") at 1.4.1 and #cmd("TZMF140") at 1.4.0. This
follows from the
ownership rule and
from the failure of @ug-remove-dev, where the first statement named an id that
did not own the module. It was not run. If you are not sure, ask SMP which id
owns the module (@ug-remove-dev-detect).

*Keep the #cmd("RESETRC") between the two blocks.* Without it, SMP ignores the
whole #cmd("UCLIN ACDS") block after the return code 08 of the first one
(#cmd("HMA2293 ** CONTROL STATEMENT IGNORED DUE TO PREVIOUS ERROR"), return code
12), and the distribution zone keeps its entries. The job gives no other sign.

=== Applied but Not Accepted <ug-remove-applied>

#idx("removal", "applied only")
If the install job ran and the accept job did not, the two zones differ. If the
install job ended as expected and copied #cmd("MVSMF") (the #cmd("HMA2380")
line), the shortest way is to run #cmd("MVSMFACC") first and then the job of
@ug-remove-uclin as it stands.

To remove the product without accepting it, take the measured case. This is what
a TK5 test system held after #cmd("MVSMFINS") of 1.6.0, as an upgrade from an
accepted 1.5.0:

- The target zone has #cmd("TZMF160") with the status #cmd("REC APP"), and
  #cmd("TZMF150") as a deleted function (#cmd("DELBY = TZMF160")).
- The distribution zone does not have #cmd("TZMF160"): a #cmd("LIST") reports it
  as not found. #cmd("TZMF150") is still there with the status
  #cmd("REC APP ACC RGN"), and it owns #cmd("MOD(MVSMF)").
- #cmd("MVSMF.MVSMFLOD") still exists, and #cmd("MVSMF.AMVSMFLD") still holds the
  module of 1.5.0.

The job of @ug-remove-uclin is written for the accepted state, where the same id
owns the module in both zones. Here the distribution zone names
#cmd("TZMF150") as the owner. Write #cmd("TZMF150") in the first #cmd("DEL") of
the #cmd("UCLIN ACDS") block, and leave #cmd("TZMF160") in the first
#cmd("DEL") of the #cmd("UCLIN CDS") block. On a system that came from 1.4.x the
owner in the distribution zone is #cmd("TZMF142"), #cmd("TZMF141") or
#cmd("TZMF140"). The job so changed ends with return code 08, and the
#cmd("LIST") job of @ug-remove-check then reports every id as not found. That was
run on a TK5 test system that came from 1.5.0.
The statement #cmd("DEL SYSMOD(TZMF160)") in the #cmd("UCLIN ACDS") block names
an id that the zone does not hold: it reports #cmd("HMA2532"), which is no
fault. #cmd("MVSMF.MVSMFLOD") is in the list of @ug-remove-delete.

*Then reject the package* (@ug-remove-pts). The install job has also received
#cmd("TZMF160"), and #cmd("UCLIN") does not take that back.

*If the earlier release was not accepted either*, the distribution zone holds
neither release, and the PTS holds both packages. The job so changed ends with
return code 08 there as well. Reject both packages, each with its own id. That
was run with the packages of earlier releases, on a TK5 test system that had
applied 1.4.1 and then 1.5.0 and had accepted neither.

== Checking the Inventory <ug-remove-check>

#idx("LIST", "removal")
Do not stop at the return code of the UCLIN job. A return code says that the
job ran, not that the work happened. Run a #cmd("LIST") for every id in both
zones:

```
//MVSMFLST JOB (SYS),'MVSMF LIST',
//             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1)
//LIST    EXEC SMPAPP
//SMPCNTL  DD *
 RESETRC .
 LIST CDS  SYSMOD(TZMF160) .
 LIST ACDS SYSMOD(TZMF160) .
 LIST CDS  SYSMOD(TZMF150) .
 LIST ACDS SYSMOD(TZMF150) .
 LIST CDS  SYSMOD(TZMF142) .
 LIST ACDS SYSMOD(TZMF142) .
 LIST CDS  SYSMOD(TZMF141) .
 LIST ACDS SYSMOD(TZMF141) .
 LIST CDS  SYSMOD(TZMF140) .
 LIST ACDS SYSMOD(TZMF140) .
 LIST CDS  SYSMOD(TZMF130) .
 LIST ACDS SYSMOD(TZMF130) .
 LIST CDS  SYSMOD(TZMF120) .
 LIST ACDS SYSMOD(TZMF120) .
 LIST CDS  SYSMOD(TZMF110) .
 LIST ACDS SYSMOD(TZMF110) .
/*
//
```

An id is free when its #cmd("LIST") ends with return code 4 and an empty list.
If the list prints the id, the id is still in the zone. An id that is in use
prints its type, its status and an FMID. The entry of a deleted release prints
the type #cmd("FUNCTION") and the entry #cmd("DELBY"), and SMP4 answers it with
return code 0. Read the output, not the return code.

== The Package in the PTS <ug-remove-pts>

#idx("PTS")#idx("REJECT", "removal")#idx("HMA3862")#idx("reinstall")
The #cmd("UCLIN") job edits the target zone and the distribution zone. It does
not touch the SMP PTS, where #cmd("RECEIVE") stored the package. Whether the PTS
still holds it depends on the accept job:

- *The accept job #cmd("MVSMFACC") ran.* The PTS no longer holds the package.
  There is nothing more to do, and the same release installs again.
- *The package was received and not accepted.* The PTS still holds it, also
  after the #cmd("UCLIN") job. The next install job of the same release ends
  with return code 8 in the step #cmd("RECV"), and its #cmd("APPLY CHECK") and
  #cmd("APPLY") do not run:

#screen(raw(read("../ex/ug-remove/reinstall-refused.txt"), block: true))

To see which of the two you have, ask the PTS:

```
//MVSMFPTS JOB (SYS),'MVSMF PTS',
//             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1),
//             REGION=4096K
//LIST    EXEC SMPAPP
//SMPCNTL  DD *
 LIST PTS SYSMOD(TZMF160) .
/*
//
```

Return code 4 with the id reported as not found means that there is nothing to
do. Return code 0 with an entry means that the PTS holds the package. This is
the entry after an install job that ran its #cmd("APPLY"), listed after the
#cmd("UCLIN") job:

#screen(raw(read("../ex/ug-remove/pts-list.txt"), block: true))

Then reject the package, after the #cmd("UCLIN") job:

```
//MVSMFREJ JOB (SYS),'MVSMF REJECT',
//             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1),
//             REGION=4096K
//REJECT  EXEC SMPAPP
//SMPCNTL  DD *
 REJECT S(TZMF160) .
/*
//
```

For a package that was applied and then removed by the #cmd("UCLIN") job, the
job ends with return code 4:

#screen(raw(read("../ex/ug-remove/reject.txt"), block: true))

For a package that the PTS does not hold, the same job ends with return code 12,
reports #cmd("HMA2462 ** SYSMOD") #var("id") #cmd("NOT FOUND ON SMPPTS LIBRARY")
and changes nothing. That was measured with the package of 1.5.0.

The runs of this section were made with mvsMF 1.6.0 on a TK5 test system. After
an upgrade that was not accepted, the install job was refused as shown above. A
package that was received and not accepted installed after the #cmd("REJECT").
After an accept job and the #cmd("UCLIN") job, the install job ran through
without a #cmd("REJECT").

== You Installed a Development Build with a Later FMID <ug-remove-dev>

#idx("development build")#idx("TZMF150")#idx("FMID", "development build")
A development build of the main branch was packaged under the FMID of the
release that the branch was heading for. A build before the release of 1.5.0,
for example, carried #cmd("TZMF150"). A current #cmd("mbt") refuses to package a
pre-release without an FMID of its own, so a package of this kind comes from an
older #cmd("mbt"). If you installed such a package with SMP, the system holds
#cmd("TZMF150"), and that id owns #cmd("MOD(MVSMF)"). A package that was built
with a throwaway id of its own is the same case with another name: the job of
@ug-remove-uclin does not name that id and cannot free it. For such a package,
read your id wherever this section says #cmd("TZMF150").

The runs of this section used the job of 1.4.0. The job of @ug-remove-uclin
names #cmd("TZMF150"), so on a system with such a build you write
#cmd("TZMF150") in its first #cmd("DEL") statements, and the other two changes
described below are already in it. It was not run on a system with a development
build.

On a system that holds #cmd("TZMF150"), the first statement of the job of 1.4.0
fails in the target zone, because it names #cmd("TZMF140"), which does not own
the module:

#screen(raw(read("../ex/ug-remove/dev-fail.txt"), block: true))

The statements after it still run. #cmd("DEL MOD(MVSMF)") and
#cmd("DEL LMOD(MVSMF)") remove the module and the load module entry although
#cmd("TZMF150") owns them, and #cmd("SYSMOD TZMF150") stays in the target zone
with the status #cmd("REC APP ACC"). The id that owns the module is not freed.

=== Detecting the Development Build <ug-remove-dev-detect>

Ask SMP which id owns the module:

```
//MVSMFQRY JOB (SYS),'MVSMF QUERY',
//             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1),
//             REGION=4096K
//LIST    EXEC SMPAPP
//SMPCNTL  DD *
 LIST CDS  MOD(MVSMF) .
 LIST ACDS MOD(MVSMF) .
/*
//
```

The releases of mvsMF that SMP installs are #cmd("TZMF110"), #cmd("TZMF120"),
#cmd("TZMF130"), #cmd("TZMF140"), #cmd("TZMF141"), #cmd("TZMF142"),
#cmd("TZMF150") and #cmd("TZMF160"). If #cmd("FMID") is one of them, the job of
@ug-remove-uclin is the one to run, with the id that you found in the first
#cmd("DEL") statement of both blocks. Any other #cmd("FMID") means that you are
in this section, and so does the id of a release that came from a development
build. On a system that holds the development build the output reads:

#screen(raw(read("../ex/ug-remove/dev-owner-before.txt"), block: true))

=== Freeing the Ids

The jobs of @ug-remove-uclin and @ug-remove-check have to carry the development
id in three places. For #cmd("TZMF150") they carry it in the last two already.
For another id, change all three:

+ The owner of the module is the development id. In both zones, the first
  #cmd("DEL") statement names it.
+ #cmd("DEL SYSMOD(")#var("id")#cmd(") .") with that id is in both zones, above
  the one for #cmd("TZMF142").
+ #cmd("LIST CDS SYSMOD(")#var("id")#cmd(") .") and
  #cmd("LIST ACDS SYSMOD(")#var("id")#cmd(") .") with that id are in the
  #cmd("LIST") step. Every statement of that step must show its id as not found.
  The test systems ran the job of 1.4.0, whose #cmd("LIST") step had ten
  statements with the development id.

Keep the #cmd("RESETRC") between the two #cmd("UCLIN") blocks. On a system that
held 1.4.0 and then the development build, the job of 1.4.0 ended with return
code 08.
Both blocks run to the end. The 08 comes only from ids that the system never
held: #cmd("TZMF110") on the TK5 system, and #cmd("TZMF120") as well on the
MVS/CE system. Every other #cmd("DEL") reports #cmd("HMA2550"). This is the
target zone of the TK5 system:

#screen(raw(read("../ex/ug-remove/dev-uclcds.txt"), block: true))

The #cmd("UCLIN ACDS") block reports the same, without the statement for
#cmd("LMOD"). Then read the #cmd("LIST") statements as in
@ug-remove-check. There were ten in the run. These are the first two:

#screen(raw(read("../ex/ug-remove/dev-list-gone.txt"), block: true))

All ten ended with return code 04 and the id reported as not found, and so did
#cmd("LIST CDS MOD(MVSMF)"), #cmd("LIST ACDS MOD(MVSMF)") and
#cmd("LIST CDS LMOD(MVSMF)").

*Without the #cmd("RESETRC") between the blocks this section fails.* The
#cmd("UCLIN ACDS") block is then ignored, and the distribution zone keeps
#cmd("MOD(MVSMF)") with #cmd("FMID = TZMF150"), #cmd("TZMF150") and the marks of
the older releases. The target zone is clean, the distribution zone is not:

#screen(raw(read("../ex/ug-remove/dev-noresetrc.txt"), block: true))

=== Installing the Release Afterwards

This section was measured with the release of 1.4.0, whose SYSMOD is
#cmd("TZMF140"). The lines below name that id. The packages of 1.4.1 and later
were not installed over a development build.

If a release is to follow, do not undo the configuration and do not scratch the
libraries (@ug-remove-config, @ug-remove-delete). The configuration stays, and
the install job of the release package copies into the libraries that exist.
*Do not run the allocation job #cmd("MVSMFALC")* (@ug-install-alloc). A new
allocation of an existing name fails. #cmd("UCLIN") has not touched the libraries. Until the
release is installed, #cmd("MVSMF.LINKLIB") still holds the module of the
development build.

The install of 1.4.0 over the cleaned system, with the install job and without
#cmd("MVSMFALC"), ends with return code 00. The package of 1.4.0 is one job: its
install job runs #cmd("APPLY") and #cmd("ACCEPT"), and #cmd("HMA2380") reports the
copy into both libraries. In the packages of 1.4.1 and 1.4.2 the #cmd("APPLY") of the install
job #cmd("MVSMFINS") prints the line for #cmd("LIBRARY=LINKLIB"), and the
#cmd("ACCEPT") of the accept job #cmd("MVSMFACC") prints the line for
#cmd("LIBRARY=AMVSMFLD"). From mvsMF 1.5.0 the line of the #cmd("APPLY") names
#cmd("LIBRARY=ZMFLINK") (@ug-install-ddname). The apply of 1.4.0 prints:

#screen(raw(read("../ex/ug-remove/dev-install-apply.txt"), block: true))

The accept of 1.4.0 prints the same line with #cmd("LIBRARY=AMVSMFLD"). Then check
the result as in @ug-install-check, in both zones. #cmd("MVSMF.LINKLIB") and
#cmd("MVSMF.AMVSMFLD") each hold the member #cmd("MVSMF"), and
#cmd("MVSMF.SAMPLIB") holds #cmd("MVSMFPRM") and #cmd("MVSMFSTC"). The two
#cmd("LIST") statements show the release as the owner of the module and not
the development build:

#screen(raw(read("../ex/ug-remove/dev-owner.txt"), block: true))

After the install, #cmd("TZMF130") shows in both zones as an entry of the type
#cmd("FUNCTION") with #cmd("DELBY = TZMF140"), and a #cmd("LIST") of it ends with
return code 00. That is the mark that a release leaves for its predecessor
(@ug-remove-uclin), not a leftover of the development build.

*Without this section the release does not install over a development build.*
The development build deleted #cmd("TZMF140") in the inventory. The apply stops
and the job ends with return code 12. Nothing is installed: the development build
keeps running, and #cmd("LIST CDS MOD(MVSMF)") still shows
#cmd("FMID = TZMF150"):

#screen(raw(read("../ex/ug-remove/dev-control-apply.txt"), block: true))

*Do not clean the target zone only.* If the #cmd("UCLIN CDS") block ran and the
#cmd("UCLIN ACDS") block did not (the missing #cmd("RESETRC") above), the
release install is quieter. The #cmd("APPLY") ends with return code 00 and puts
the new #cmd("MVSMF") into #cmd("MVSMF.LINKLIB"). Then the #cmd("ACCEPT") fails:

#screen(raw(read("../ex/ug-remove/dev-cdsonly-accept.txt"), block: true))

The target zone says #cmd("FMID = TZMF140"), while the distribution zone still
says #cmd("FMID = TZMF150"), and #cmd("MVSMF.AMVSMFLD") got no #cmd("HMA2380")
line. That was measured with the install job of 1.4.0, where the #cmd("ACCEPT")
was a step of the job. Since 1.4.1 the #cmd("ACCEPT") is a step of the accept job,
and this case was not run with it. After every accept job, check the return code
of the #cmd("ACCEPT") and the #cmd("HMA2380") line for #cmd("AMVSMFLD"), not only
those of the #cmd("APPLY") of the install job.

=== The Running Build and the Development Library

On the TK5 system, #cmd("GET /zosmf/info") reported #cmd("zosmf_full_version")
as #cmd("1.5.0-dev") while the development build was in place, and as
#cmd("1.4.0") after the release install (@ug-ops-build). On the MVS/CE system the
value stayed #cmd("1.3.0") throughout. There the member lists, the
#cmd("HMA2380") lines and the #cmd("LIST") are the check.

#cmd("MVSMF.DEV.LINKLIB") is not part of any of this. #cmd("mbt deploy") writes
to it. SMP does not know it, and neither the #cmd("UCLIN") job nor the release
install touches it. If your HTTPD procedure names it in the STEPLIB ahead of
#cmd("MVSMF.LINKLIB"), HTTPD keeps loading the development build after the
release is installed. Read the STEPLIB, and take the library out of it or
scratch it, before you judge the result. The runs did not use a development
library.

=== What Was Measured

Two test systems. The TK5 system held 1.3.0 by SMP (#cmd("TZMF130"), with
#cmd("TZMF120") as its mark). The MVS/CE system held no mvsMF entry in SMP, and
its libraries were allocated with #cmd("MVSMFALC") before the first install. On
both, 1.4.0 was installed by SMP from its release package, and then the
development build over it. A missing id in a #cmd("UCLIN") block did not stop
the statements after it (#cmd("TZMF120") followed by #cmd("TZMF110") on the
MVS/CE system).

*The removal job for 1.4.2*, the job of @ug-remove-uclin without the statements
for #cmd("TZMF150"), was run on TK5 test systems, on one that had held 1.4.1 and
1.4.2 and on one that had held 1.3.0, 1.4.0 and 1.4.2. After it, the #cmd("LIST") of every id and of #cmd("MOD(MVSMF)") reported
it as not found. On the first system the data sets were then scratched
(@ug-remove-delete), and a new install of 1.4.2 with its accept job went
through. The job as it is shown, with #cmd("TZMF160"), was run on a TK5 test
system after an upgrade from 1.5.0 to 1.6.0 and its accept job. After it, the
#cmd("LIST") step of @ug-remove-check reported all eight ids as not found in
both zones.


*What has not been measured.* A system with an older history than
#cmd("TZMF110"). A second development build installed over the first. A
development build under another throwaway id than #cmd("TZMF150"). The removal
of the product after a development build, that is this section followed by
@ug-remove-config and @ug-remove-delete. A production system. The install of
1.4.1 or a later release over a development build. The upgrade from 1.3.0 through 1.4.0, and the
upgrade from 1.4.1, were run with the packages on TK5 test systems
(@ug-install-upgrade).

== Undoing the Configuration <ug-remove-config>

#idx("HTTPPRM", "removal")#idx("STEPLIB", "removal")#idx("APF", "removal")
The installation changed two things in the configuration of HTTPD
(@ug-install-steplib, @ug-install-routes). Undo them in this order.

+ Take the four #cmd("MOD=MVSMF") route lines out of the member that the
  DD #cmd("HTTPPRM") of the HTTPD procedure names. A route that names a
  module HTTPD cannot load answers 503 and writes the message
  #cmd("HTTPD908E") with the text that the module could not be loaded. The
  message does not say why.
+ Take #cmd("MVSMF.LINKLIB") out of the STEPLIB concatenation of the HTTPD
  procedure.
+ Stop HTTPD with #cmd("/P HTTPD") and start it again.

HTTPD reads the STEPLIB and the route lines when it starts (@ug-ops-replace).
The running server keeps its old configuration until the restart.

If you added #cmd("MVSMF.LINKLIB") to the list of authorized libraries in
#cmd("SYS1.PARMLIB(IEAAPF00)"), the entry may stay. It names a data set that
does not exist. Remove it at the next IPL, because the member is read at IPL.

== Scratching the Data Sets <ug-remove-delete>

#idx("MVSMF.LINKLIB", "removal")#idx("IDCAMS")
Run this job only when the product goes away for good. Compare the names with
the names that the allocation job of the package used (@ug-install-alloc).

```
//MVSMFDEL JOB (SYS),'MVSMF DELETE',
//             CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1)
//DELETE  EXEC PGM=IDCAMS
//SYSPRINT DD SYSOUT=*
//SYSIN    DD *
  DELETE MVSMF.LINKLIB
  DELETE MVSMF.AMVSMFLD
  DELETE MVSMF.MVSMFLOD
  DELETE MVSMF.SAMPLIB
  SET MAXCC = 0
/*
//
```

The accept job scratches #cmd("MVSMF.MVSMFLOD") in its last step, so the data
set is there after an install job that no accept job followed, and after an
install that stopped early. The statement
#cmd("SET MAXCC = 0") keeps the job from failing for a data set that does not
exist. Because of it, the return code does not tell you whether a data set
went away. Read the messages of IDCAMS, and list the catalog for the level
#cmd("MVSMF") to see that no data set remains.

== What Removal Leaves <ug-remove-left>

Removal does not touch what mvsMF wrote for its users through its own
services. The data sets that clients created, the jobs that clients
submitted, and the files in the UFSD container belong to the users who
created them. The SMP package has no files for the UFS, so removal leaves none
of its own there.

SMP never owned #cmd("MVSMF.DEV.LINKLIB"), the library that #cmd("mbt deploy")
writes a development build to. Neither this chapter nor the install of a release
clears it. Scratch it yourself when you no longer need it
(@ug-remove-dev).
