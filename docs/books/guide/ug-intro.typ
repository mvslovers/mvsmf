#import "../bookmaster/bookmaster.typ": *

= Introducing mvsMF <ug-intro>

#idx("mvsMF")
#idx("z/OSMF")
mvsMF (mvsmf) is a REST API for MVS 3.8j. It copies the part of the IBM z/OSMF REST
interface that a client needs to work with data sets, jobs, UNIX files and the
console. A client sends an HTTP request and gets JSON or the text of a file in
return. mvsMF is a clone: it is not z/OSMF, and it offers only the services
that this chapter lists.

mvsMF runs as a CGI module of HTTPD (httpd). HTTPD takes the connection, finds
out who the user is, and starts mvsMF for every request. This chapter describes
what mvsMF does, which clients it is made for, what it needs, and what it does
not do.

== What mvsMF Does <ug-intro-what>

#idx("services")
mvsMF has six services. All paths begin with #cmd("/zosmf/"):

#tab(caption: [The services of mvsMF])[
  #table(columns: (1.1in, 2.0in, 1fr),
    [Service], [Path], [What it offers],
    [System information], [#cmd("/zosmf/info")], [Version and host of the
      server (@ug-first).],
    [Login], [#cmd("/zosmf/services/authenticate")], [Log in and get a token,
      log out (@ug-first).],
    [Data sets], [#cmd("/zosmf/restfiles/ds")], [List data sets and members,
      read, write, create and delete them (@ug-data).],
    [UNIX files], [#cmd("/zosmf/restfiles/fs")], [List, read, write, create and
      delete files and directories in the file systems of UFSD (@ug-uss).],
    [Jobs], [#cmd("/zosmf/restjobs/jobs")], [Submit a job, list jobs, see the
      status, read the spool output, cancel and purge a job (@ug-jobs).],
    [Console], [#cmd("/zosmf/restconsoles")], [Issue an operator command, read
      its answer, read the log (@ug-console).],
  )
]

Another path, #cmd("/zosmf/test"), is a diagnostic endpoint for the people who
look after the system. It is not a service for users, and a release build does
not have it. The _mvsMF Reference_
describes it in "The Diagnostic Endpoint".

The _mvsMF Reference_ lists every request of these services with its parameters,
headers, answers and status codes. This book shows how to do the work and
leaves the protocol detail to the reference.

== Clients <ug-intro-clients>

#idx("client")
#idx("curl")
A program that speaks HTTP and knows the z/OSMF requests can use mvsMF. The
clients that mvsMF is made for are Zowe CLI, Zowe Explorer and the JetBrains
IDEs. This edition of the book shows none of them. Every session in this book
is typed with #cmd("curl"), because it makes each request and each answer
visible. @ug-first-read says how the sessions are written.

What you learn from a #cmd("curl") session applies to any client: the request
is the same, whoever sends it.

== How a Request Travels <ug-intro-flow>

#idx("request", "path")
A request passes these stations on its way to a data set, a job or a file:

+ *HTTPD* reads the request. It finds the credential in a cookie or in the
  #cmd("Authorization") header and asks the security product whether the user
  ID and the password are good. Then it looks at the route lines of its own
  configuration: some paths need a credential, some do not, and a path can be
  tied to a security profile (@ug-security).
+ HTTPD starts the module mvsMF.
+ A small piece of code, the middleware, takes over the user of the request.
  The access to data sets, files and jobs is checked for that user. If HTTPD
  found no good credential, the middleware answers 401.
  Only the login (@ug-first-token) goes past it without a credential.
+ mvsMF finds the handler for the method and the path. A request that no
  handler matches gets the status 404, with a JSON error report. A path that
  mvsMF serves, requested with a method that it does not offer, gets the status
  405\.
+ The handler does the work and sends the answer. Most answers are JSON. A file
  or a data set is sent as text or as bytes.

The first station decides which user ID is used, so most of the access rules
are the rules of HTTPD and of the security product. They are described in
@ug-security.

== What mvsMF Needs <ug-intro-needs>

#idx("requirements")
mvsMF runs on MVS 3.8j as a module of HTTPD. The build file of mvsMF 1.6.0
names these products as dependencies:

#tab(caption: [Products that mvsMF 1.6.0 is built with])[
  #table(columns: (1.2in, 1.1in, 1fr),
    [Product], [Version], [Used for],
    [HTTPD (httpd)], [4.7.0 or later], [The web server that runs mvsMF. mvsMF
      and HTTPD must be built for the same UFSD, and HTTPD 4.7.0 is the first
      HTTPD for UFSD 2.0 (@ug-install-prereq).],
    [crypto370], [1.0.0 or later], [A library of cryptographic functions. mvsMF
      uses its base64 coding for the token of the login.],
    [UFSD (ufsd)], [2.1.0 or a later 2.x level], [The file systems behind the
      UNIX file services. A UFSD 1.x does not work (@ug-install-prereq).],
  )
]

The recursive delete of a UNIX directory needs this level. With UFSD 2.0.0 it is
refused (@ug-uss-delete), and the other requests for UNIX files work.

mvsMF 1.5.0 needs other levels: HTTPD 4.2.0 or later and UFSD 1.5.x
(@ug-install-prereq).

UFSD is needed only for the UNIX file services. If UFSD is not available, a
request for a UNIX file is answered with the status 503, and the other services
are not affected.

@ug-install describes how to install mvsMF and the products it needs, and
@ug-ops how to run it.

== What mvsMF Does Not Do <ug-intro-not>

#idx("limits")
mvsMF offers a part of z/OSMF. These points differ from the IBM product:

- *No other services.* A request for any other z/OSMF path gets the status 404
  (a request without a credential gets 401 first).
- *No hold or release of a job.* A client can submit, list, read, cancel and
  purge jobs. It cannot hold or release a job, and it cannot change the class
  of a job (@ug-jobs-cancel).
- *Data sets by volume only when cataloged.* The forms of the data set paths
  that name a volume (#cmd("-(VOLSER)")) check the volume against the catalog.
  A data set that is on a volume but not in the catalog cannot be reached, and
  a request for one gets the status 404 (“Addressing by Volume
  Serial” in the _mvsMF Reference_).
- *No data sets on tape.* From mvsMF 1.6.0, a request to read, write, rename or
  delete a data set that is cataloged on tape, or to submit a job from it, is
  refused, also when the tape is mounted (@ug-data-mounted).
- *No partial content.* mvsMF never answers 206. A list that is cut says so in
  the answer, in the field #cmd("moreRows").
- *No 403 and no 409 from mvsMF.* A refusal by the security product is
  reported as a server error (status 500) with its own report. A UNIX file that
  exists already, or a directory that is not empty, is a 400. Only HTTPD itself
  answers 403, when a profile on a route refuses a user (@ug-first-fail).
- *No extra header.* Real z/OSMF wants the header #cmd("X-CSRF-ZOSMF-HEADER")
  on a request. mvsMF does not require it and does not look at its value.

== Platform Facts <ug-intro-platform>

#idx("EBCDIC")
#idx("code page")
Some facts of the platform show in every service. They matter when you move
text and numbers between a client and MVS.

- *Code pages.* The text of a data set and of a job is in code page 037
  (IBM-037). The text of a UNIX file is in code page 1047 (IBM-1047). The two
  differ in a few characters, such as the square brackets, the circumflex and
  the not sign. A client can ask for the other code page of a data set
  or a file. @ug-data and @ug-uss describe how.
- *Size of a UNIX file.* A file of UFSD 2.0 is limited by the room on its disk
  and stays below 4 GB. A write through mvsMF carries the whole content in one
  request, so the size of a request limits it first (next point). With mvsMF
  1.5.0 and UFSD 1.5 a file cannot be larger than 4,259,840 bytes at the usual
  block size of 4096 bytes.
- *Size of a request.* mvsMF refuses with the status 413 a body in JSON, such as
  a create request or a console command, of more than 65,536 bytes. JCL and the
  content of a UNIX file must be less than 16 MB (16,777,216 bytes). For them the
  free storage of the address space of HTTPD is the more likely limit: a body
  that does not fit is answered with the status 500. The content of a data set
  is written record by record: mvsMF sets no upper limit on the size of a data
  set or member upload or on its total duration. It limits only how long it
  waits for a slow client (@ug-data-slow).

== Finding a Task <ug-intro-tasks>

#idx("tasks")
The chapters for the user follow the work that a user does. Each has sessions
that were typed with #cmd("curl"):

#tab(caption: [Where to find a task])[
  #table(columns: (2.8in, 1fr),
    [I want to ...], [Chapter],
    [check the connection, log in, or find out why a login fails], [@ug-first],
    [list, read, write, create or delete a data set or a member], [@ug-data],
    [work with a UNIX file or a directory], [@ug-uss],
    [submit a job, see its status, read its output, cancel it, purge it],
      [@ug-jobs],
    [issue an operator command and read the answer], [@ug-console],
    [find out what an error answer means], [@ug-errors],
    [decide who may use mvsMF and what they may do], [@ug-security],
    [install mvsMF], [@ug-install],
    [start it, stop it, find a problem], [@ug-ops],
    [remove mvsMF], [@ug-remove],
    [look up a word], [@ug-glossary],
  )
]

== What Is New in mvsMF 1.6.0 <ug-intro-new-160>

#idx("mvsMF 1.6", "changes")
mvsMF 1.6.0 changes these behaviours against 1.5.0. Several of them come with
UFSD 2.0:

#tab(caption: [Changes in mvsMF 1.6.0])[
  #table(columns: (3.4in, 1fr),
    [Change], [Where],
    [A job submit whose JCL holds a byte X'00' answers 400, and no job is
      created. This includes binary data in an in-stream #cmd("DD *"). Before,
      the answer was 200 and the JCL ran cut short.], [@ug-jobs-submit],
    [A slow upload is cut off: a client that stays below about 4 KB/s, after
      about 30 seconds if it sends next to nothing, and later the closer it
      comes to 4 KB/s. No request waits more than about 30 minutes for its
      body. Before, only 10 seconds without a byte ended it. Data set and member
      uploads have no upper limit on their size or total duration.],
      [@ug-data-slow],
    [mvsMF reads request bodies in blocks. Parallel uploads of UNIX files no
      longer stall for long\; before, single ones could stand for 30 to 80
      seconds. A text upload into a data set or member pauses 10 ms after every
      4 KB. Binary uploads into data sets can still wait long when several run
      at once.], [@ug-uss-parallel, @ug-data-parallel],
    [mvsMF needs HTTPD 4.7.0 or later, and the UNIX file services need UFSD
      2.x. A UFSD 1.x does not work.], [@ug-install-prereq],
    [The recursive delete of a UNIX directory needs UFSD 2.1.0 or a later 2.x
      level. With UFSD 2.0.0 it is refused.], [@ug-uss-delete],
    [A recursive delete of a UNIX directory takes a tree of at most 24
      directory levels. A deeper one answers 400. The paths in the tree may be
      longer than 255 characters. Before, the delete stopped at such a path.],
      [@ug-uss-delete],
    [A recursive delete does not enter a file system that is mounted below the
      directory. It stops there with 400. Before, it deleted what was on that
      file system.], [@ug-uss-delete],
    [UFSD checks the permission bits and the owner of files and directories,
      for reading as well as for writing. A user without a line in
      #cmd("/etc/passwd") of UFSD is #cmd("nobody").], [@ug-uss-permissions],
    [A UNIX file request that UFSD refuses answers 500 with #cmd("category") 4
      and #cmd("Permission denied") or #cmd("Operation not permitted"). Before,
      it was #cmd("category") 10 and #cmd("Unknown UFSD error").],
      [@ug-uss-errors],
    [The #cmd("mode") of a create request takes effect. Before, it had none. A
      request with #cmd("mode") takes a path of at most 251 characters.],
      [@ug-uss-make],
    [A create request with a #cmd("mode") that is not nine characters of
      permissions, such as #cmd("0600"), answers 400 and makes nothing. Before,
      it was accepted.], [@ug-uss-make],
    [A UNIX file at a path of 252 to 255 characters can be made.],
      [@ug-uss-make],
    [The #cmd("user") and #cmd("group") of a listing are numbers, not names.],
      [@ug-uss-list],
    [Without a UFSD that mvsMF can use, the UNIX file services answer 503 with
      #cmd("UFSD not reachable or a different level"). Before, the message was
      #cmd("UFSD subsystem not available").], [@ug-uss-ufsd],
    [A UNIX file is no longer limited to 4,259,840 bytes.], [@ug-uss-errors],
    [A rename of a data set to a name that no RAKF profile covers, outside the
      user ID of the caller, is refused.], [@ug-data-rename],
    [A rename of a data set to a name of another catalog is refused with 500
      when you may not update that catalog, or when the data set cannot be moved
      there. Before, it could answer 204, and the data set could then be reached
      under neither name.], [@ug-data-rename],
    [A write of a data set or member with the data type #cmd("record") is
      refused with 400. A write to a direct access data set
      (#cmd("DSORG=DA")) is refused in the same way. Neither changes anything.
      Before, the first stored something else than was sent or left the data set
      empty, and the second replaced the records of the data set.],
      [@ug-data-write],
    [A create request for a data set, a file or a directory whose body has
      arrived only in part answers 400 and creates nothing. Before, mvsMF used
      the part that had arrived, and could answer 201.],
      [@ug-data-create, @ug-uss-make],
  )
]

== What Is New in mvsMF 1.5.0 <ug-intro-new-150>

#idx("mvsMF 1.5", "changes")
mvsMF 1.5.0 changes these behaviours against 1.4.2:

#tab(caption: [Changes in mvsMF 1.5.0])[
  #table(columns: (3.4in, 1fr),
    [Change], [Where],
    [SMP installs the library through the DD name #cmd("ZMFLINK") instead of
      #cmd("LINKLIB"). The data set names and the way to install stay the same.
      An SMP job of your own names #cmd("ZMFLINK").], [@ug-install-ddname],
    [A create request takes only known values for #cmd("dsorg"), #cmd("recfm")
      and #cmd("alcunit"). Another value answers 400.], [@ug-data-create],
    [A body in JSON may have at most 65,536 bytes. A longer one answers 413.],
      [@ug-intro-platform],
    [A create of a data set that the caller may not create answers 500 with
      #cmd("Dynamic allocation Error"). On TK5 it ended in an abend
      #cmd("S130") before, and it left storage behind in HTTPD.],
      [@ug-data-create],
    [In the value of #cmd("dslevel"), #cmd("%") is a wildcard for exactly one
      character. Before, it was compared as it stands.], [@ug-data-list],
    [A recursive delete of a UNIX directory stops with 400
      #cmd("Path name too long") at a path of 256 characters or more. Before,
      the path was cut, and the delete could remove another entry.],
      [@ug-uss-delete],
    [A UNIX file at a path of 252 to 255 characters is refused with 400. Before,
      the request answered 200 and made no file.], [@ug-uss-make],
    [A list of a path that names a file has no limit of its own for the file
      name any more.], [@ug-uss-list],
    [A submit that JES2 accepted answers 200 also when the job is already gone
      when mvsMF looks it up for the answer. #cmd("status"), #cmd("retcode") and
      #cmd("class") are then null. Before, the answer was 404.],
      [@ug-jobs-submit],
    [One request at a time writes a data set, and deletes or renames a member
      in it. A request that waits 10 seconds for its turn answers 503. Before,
      parallel uploads into one data set could overwrite each other and still
      answer 204.], [@ug-data-busy],
  )
]

== What Is New in mvsMF 1.4.2 <ug-intro-new-142>

#idx("mvsMF 1.4", "changes in 1.4.2")
mvsMF 1.4.2 changes these behaviours against 1.4.1:

#tab(caption: [Changes in mvsMF 1.4.2])[
  #table(columns: (3.4in, 1fr),
    [Change], [Where],
    [A data set name and a member name in a request must be MVS names. Another
      name answers 400. A name with a qualifier of more than 8 characters
      answers 400 too, where it answered 404 or 500 before.],
      [@ug-data-names],
    [The value of #cmd("dslevel") in the data set list may hold only the
      characters of a level. Another character answers 400.], [@ug-data-list],
    [A job submit from a data set needs READ access to that data set.],
      [@ug-jobs-submit-ds],
    [With HTTPD 4.5.0 or later a create request is no longer limited to 4095
      bytes of its body. A body
      that is too large for the server to hold answers 413, and a storage
      shortage answers 500.], [@ug-data-create],
  )
]

== What Is New in mvsMF 1.4.0 <ug-intro-new>

#idx("mvsMF 1.4", "changes")
mvsMF 1.4.0 changes these behaviours against 1.3.0. Each is described where the
book explains the subject:

#tab(caption: [Changes in mvsMF 1.4.0])[
  #table(columns: (3.4in, 1fr),
    [Change], [Where],
    [A user lists, reads, cancels and purges the jobs of the own user ID. A job of
      another owner needs a profile in the RAKF class #cmd("JESSPOOL"): READ
      to list and read it, UPDATE to cancel or purge it. A job that the user may not see
      answers 404, as a job that does not exist. The value of #cmd("owner") in
      the job list is compared as a whole. Before, every user who could log on
      could read and purge the jobs of everybody. Define the profiles before
      you upgrade.], [@ug-jobs-change, @ug-security-jesspool],
    [The sample route lines of HTTPD have a route of its own for
      #cmd("/zosmf/restconsoles/*"). It asks RAKF for READ access to the
      resource #cmd("MVSMF.CONSOLE") in the class #cmd("FACILITY"), and mvsMF
      checks the same resource itself for every console request and every
      request of the diagnostic endpoint. Before, any user who got in could
      issue any operator command. Without the profile every user is refused.
      The diagnostic endpoint is part of a development build only.],
      [@ug-security-console, @ug-install-upgrade],
    [A list of data sets that fails for lack of storage, and the check why a
      member could not be opened, answer the status 500. Before, the answer was
      an empty list with 200, or "member not found" with 404.], [@ug-data-list],
    [The end of the data of a binary or record read of a data set with fixed
      records is estimated from the layout of the device, so it is right on a
      3380 disk too. For a device that mvsMF does not know, it does not
      estimate.], [@ug-data-binary],
    [The job services no longer need the DD statements #cmd("HASPCKPT") and
      #cmd("HASPACE1") in the procedure of HTTPD. They are still used if
      they are present, and needed if JES2 uses a data set prefix other
      than #cmd("SYS1").], [@ug-jobs-change, @ug-install-jes],
  )
]
