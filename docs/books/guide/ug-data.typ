#import "../bookmaster/bookmaster.typ": *

= Working with Data Sets <ug-data>

#idx("data sets")#idx("PDS")#idx("restfiles/ds")
This chapter shows how to work with MVS data sets through mvsMF: create a
sequential data set and a partitioned data set (PDS), write and read them, list
data sets and members, move between text and binary, update a data set without
losing a change that somebody else made, rename a member, delete, and see what a
user without access gets. Each section is a task, and each task has a session
that was typed with #cmd("curl"). The _mvsMF Reference_ lists every request,
parameter, header and error report of the data set services, in the chapter
“Data Set Services”.

The variables #cmd("MVSMF_URL"), #cmd("MVSMF_USER") and #cmd("MVSMF_PASS") in
the sessions, and the way to read them, are explained in @ug-first. One more
appears in the sections on the ETag. #cmd("ETAG") holds the value of the header
#cmd("ETag") of an earlier answer. Copy it from that answer by hand.

== Names and What to Expect <ug-data-names>

#idx("data set name")#idx("case")
Every request in this chapter has the address
#cmd("MVSMF_URL/zosmf/restfiles/ds"), followed by the name of a data set. A
member goes in parentheses after the name: #cmd("MY.DATA(HELLO)"). mvsMF turns
the names to upper case, so #cmd("my.data") and #cmd("MY.DATA") are the same
data set. A data set name has at most 44 characters, a member name at most 8.
A longer name gets the status #cmd("400").

#idx("name rules")#idx("invalid character")
The names must be MVS names. A data set name is one or more qualifiers,
separated by periods. A qualifier and a member name have 1 to 8 characters. The
first is a letter or one of #cmd("$ # @"). The others are letters, digits or
#cmd("$ # @"), in a qualifier also #cmd("-"), and in a member name also
#cmd("{"). Another name answers #cmd("400") with
#cmd("Dataset name contains an invalid character") or
#cmd("Member name contains an invalid character"). _Change from mvsMF 1.4.1:_
a name with a qualifier of more than 8 characters answered #cmd("404") or
#cmd("500") before.

The sessions use three data sets below the user ID of the caller:
#cmd("MVSMF_USER.DEMO.SEQ") (a sequential data set), #cmd("MVSMF_USER.DEMO.PDS")
(a PDS) and #cmd("MVSMF_USER.DEMO.BIN") (a sequential data set for binary data).
Where a session shows #cmd("$MVSMF_USER.DEMO.SEQ"), the shell fills in your
user ID. The user needs some space on a volume. Creating a data set needs one
more right than writing it, which @ug-data-create names.

mvsMF does not need the header #cmd("X-CSRF-ZOSMF-HEADER"), and no request in
this chapter sends it. Most sessions use #cmd("curl -si"), so that the output
begins with the status line and the headers. The sessions that show only bytes
use #cmd("curl -s"). The answers carry the header #cmd("Set-Cookie") with a
session token. The sessions show its value as #cmd("<token>").

#note[*The status line is the first thing to read.* A request that fails
returns a JSON error report with the fields #cmd("category"), #cmd("rc"),
#cmd("reason") and #cmd("message"), and sometimes #cmd("details"). The reports
are listed in the _mvsMF Reference_, and @ug-errors explains how to read one.]

=== Parallel Requests on Two CPUs <ug-data-twocpu>

#idx("two CPUs")#idx("CPUs, two")#idx("server", "stops answering")
#note[*A defect* (mvsmf\#709): Known limitation: on a system with two CPUs the
server can stop answering while several data set requests run in parallel. The
cause is a defect in MVS 3.8j, not in mvsMF: with two CPUs, MVS can lose track
of a task that is ready to run. 1.4.1 behaves the same way. To avoid it, run
the system with one CPU; in the tests run so far it did not happen there.]

== Creating a Data Set and a PDS <ug-data-create>

#idx("create", "data set")#idx("PDS", "create")#idx("allocation")
A #cmd("POST") to the name of a new data set allocates and catalogs it. The body
is JSON. A sequential data set needs five fields: #cmd("dsorg"), #cmd("recfm"),
#cmd("lrecl"), #cmd("blksize") and #cmd("primary"). The first two are strings,
the others are numbers without quotes. The fields #cmd("secondary") and
#cmd("alcunit") are optional. The unit defaults to tracks. This session creates
a sequential data set of fixed blocked records of 80 bytes:

#screen(raw(read("../ex/ug-data/d-create-seq.txt"), block: true))

The status is #cmd("201"), and the answer has no body. A PDS is the same
request with #cmd("dsorg") #cmd("PO") and a field #cmd("dirblk"), the number of
directory blocks. The directory limits how many members the library can hold:

#screen(raw(read("../ex/ug-data/d-create-pds.txt"), block: true))

A request with a field missing is refused before anything is allocated. The
status is #cmd("400") and the message is
#cmd("Invalid or missing allocation parameters"):

#screen(raw(read("../ex/ug-data/d-create-bad.txt"), block: true))

A field with a number in quotes counts as missing: write #cmd("80"), not
#cmd("\"80\""). From mvsMF 1.5.0 the fields #cmd("dsorg"), #cmd("recfm") and
#cmd("alcunit") take only known values, in upper or lower case. Another value is
refused with 400 and the same message. The _mvsMF Reference_ lists the values.

RAKF can refuse a create in two steps. The first looks at the name of the new
data set, for which the caller needs ALTER access: a data set whose first
qualifier is the user ID of the caller is always allowed. Under any other first
qualifier a profile must give the access, and a name that no profile covers is
refused. From mvsMF 1.5.0, mvsMF asks for this access before it allocates. The
second looks at the catalog: when the first qualifier has no alias in the
catalog, the caller needs UPDATE access to the master catalog, and the system
checks that during the allocation. The sessions of this chapter were taken by a
user who has this right through a group. @ug-security-dsn-catalog shows how to
give it. If the create fails, the answer is #cmd("500") with the return code
#cmd("900"), the category #cmd("8"), the reason #cmd("7") and the message
#cmd("Dynamic allocation Error"). The report does not say whether RAKF refused
the name, RAKF refused the catalog, or the system could not meet the
parameters: the code gives the same answer for all of them.

A body that mvsMF cannot hold answers #cmd("413")
(#cmd("The request body is too large"), 16,777,216 bytes or more; from
mvsMF 1.5.0 more than 65,536 bytes) or
#cmd("500") (#cmd("Storage for the request body could not be obtained")).
An HTTPD before 4.5.0 itself answers a create request with a
#cmd("Content-Length") of 4000 bytes or more with #cmd("413") and the plain text
#cmd("413 Payload Too Large").

#idx("request body", "in pieces")#idx("short body")
From mvsMF 1.6.0, a create whose body has arrived only in part, for example
over a slow connection, answers #cmd("400") with the message
#cmd("The request body is shorter than the Content-Length"), and nothing is
allocated. Send the request again.

The field #cmd("like") names an existing data set as a model. The other fields
then override the model, and none is required. The _mvsMF Reference_ describes
what mvsMF takes from the model.

== Writing a Data Set <ug-data-write>

#idx("write", "data set")#idx("replace")
A #cmd("PUT") to the name of an existing data set replaces its content. Only one
request at a time does this for a data set (@ug-data-busy). The body
is the new content. A line feed, a carriage return, or a carriage return and a
line feed together end a record. The terminator is not stored, and an empty line
is a record of blanks. mvsMF translates the text from ASCII to EBCDIC. mvsMF
does not create the data set for a #cmd("PUT"): create it first, as in the
section before. A name that is not cataloged answers #cmd("404").

#screen(raw(read("../ex/ug-data/d-put-seq.txt"), block: true))

The status is #cmd("204"), and the answer has no body. The data set now holds two
records. The old content is gone once the first new record is written. If the
request fails half way, the part that was written stays. A body that is empty
empties the data set.

A line that is longer than the record length of the data set is cut. mvsMF
writes the body and then answers #cmd("500") with the message
#cmd("Record truncated to the record length of the data set"). Check the status
of every write. The record length that counts is smaller than LRECL for the
variable formats: LRECL minus 4 for V and VB, and LRECL minus 8 for a spanned
data set. A data set is spanned if it is VBS, or if it is VB with a block size
smaller than LRECL plus 4. A VBS data set with LRECL 255 holds a line of 247
bytes at most. The line that is too long is stored cut to that length, and the
other records are kept.

*Change in mvsMF 1.4.1:* up to 1.4.0 the limit of a spanned data set was LRECL
minus 4. A line of 248 to 251 bytes on a VBS data set with LRECL 255 ended in
#cmd("500") with the message #cmd("Internal server error (abend U0002)"), and
the data set was empty afterwards.

#note[*Spanned data sets* (mvsmf\#570): a record that does not fit in the rest
of a block is split over two blocks and read back whole. Before mvsMF 1.4.1 the
tail of such a record was lost while the answer was still #cmd("204"), and a
later read of the data set failed (see the end of the next section).]

A member is written in the same way. The member is created if it does not
exist, and replaced if it does. The library must exist.

#screen(raw(read("../ex/ug-data/d-put-mbr.txt"), block: true))

A #cmd("PUT") to the name of a PDS without a member is refused with the status
#cmd("400"). The message tells to use the form with the member.

#idx("write", "refused")#idx("record mode", "write")#idx("direct access data set")
From mvsMF 1.6.0, two more writes are refused with #cmd("400"), and nothing is
changed:

- A write with the header #cmd("X-IBM-Data-Type: record"), on a data set or a
  member. The message is
  #cmd("Record mode (X-IBM-Data-Type: record) is not supported for writing; use X-IBM-Data-Type: binary or text").
  Send the data as text, or in binary mode (@ug-data-binary).
- A write to a direct access data set (#cmd("DSORG=DA") or #cmd("DAU")), in any
  mode. The message is
  #cmd("Writing to a direct access data set (DSORG=DA) is not supported").

Up to mvsMF 1.5.0 both were accepted. A write in record mode stored something
else than was sent, or left the data set empty. A write to a direct access data
set replaced its records. The _mvsMF Reference_ lists the details under
“Refused Writes”.

== A Slow Upload <ug-data-slow>

#idx("upload", "slow")#idx("slow upload")#idx("timeout", "upload")#idx("MVSMF007W")
From mvsMF 1.6.0, the time that a request waits for its body is limited. This
applies to every upload, also to a UNIX file and to a job. A request is given up
when one of three limits is reached:

- the client sends nothing for about 10 seconds,
- the client stays below about 4 KB/s and has used up about 30 seconds of
  waiting (at 2000 bytes a second that takes about a minute),
- the waiting of the request adds up to about 30 minutes.

Before mvsMF 1.6.0, only the first limit existed. Only the waiting for the
client counts, not the time that the server needs for the data. On a busy system
a cut-off can come later by the clock.

#idx("upload", "size and duration")
*mvsMF sets no upper limit on the size of a data set or member upload or on its
total duration.* The limits bound the waiting for the client only. An upload
that keeps the server busy can run longer than 30 minutes.

In the next session, the member #cmd("BIG") first gets one line. Then a loop
sends one short line every two seconds, far below 4 KB/s. The option
#cmd("-T -") makes curl send what the loop writes:

#screen(raw(read("../ex/ug-data/d-put-slow.txt"), block: true))

The answer comes after 32 seconds with the status #cmd("500"), and the server
closes the connection. curl sends the body of a pipe in chunks, and the message
says that mvsMF was waiting for the next one. For a file that is sent with its
length, the message is #cmd("Error reading data"). The console shows
#cmd("MVSMF007W RECEIVE TIMED OUT AFTER 601 RETRIES").

The old line is gone. The member holds the lines that had arrived:

#screen(raw(read("../ex/ug-data/d-put-slow-get.txt"), block: true))

- *Check the status of every upload.* After a cut-off, send the whole content
  again. Until then the data set or member is incomplete: it holds the records
  that had arrived in full, and mvsMF does not restore the old content. When not
  one record had arrived, the data set is as it was, and a new member is left
  behind empty.
- *The same happens when an upload is aborted,* because the client ends or the
  connection is closed in the middle of the body. The client gets no answer, and
  the console shows no message. Send the upload again, but not at once (see
  the note below).
- *With #cmd("If-Match"),* the #cmd("ETag") from before the upload no longer
  matches once a record has been written, and the next attempt answers 412. Read
  the data set or member again first (@ug-data-etag).
- *Send a file, not a slow pipe.* When a program produces the content slowly,
  write its output to a file first, and upload that file.
- *On a line slower than 4 KB/s,* a large upload does not get through, but a
  small one can. At 2000 bytes a second, about 100 KB arrive before the
  cut-off.

#idx("upload", "aborted")#idx("upload", "repeated after an abort")
#note[*A defect* (mvsmf\#761): after an upload was aborted by closing the
connection, the server can still be working on it. A repeat that you send at once
can answer #cmd("204") and then be overwritten by the aborted upload. The data
set or member is incomplete, and nothing reports it. Wait some seconds before you
send the content again, and check the content afterwards. Waiting alone is no
guarantee.]

The _mvsMF Reference_ gives the exact limits and the answer of every request,
under "Waiting for the Request Body".

== Uploading Several Data Sets or Members <ug-data-parallel>

#idx("upload", "parallel")#idx("parallel uploads")#idx("stall, upload")#idx("upload", "binary")#idx("timeout", "upload")
*Upload one file at a time, or give your client a generous time limit.* Uploads
into data sets and members that run at the same time are finished one after
another, also when four start at once. While one is served, another can wait.
How long was measured with mvsMF 1.6.0 on a system with one CPU, with four
uploads of the same size at once, each into a data set or library of its own:

#tab(caption: [Longest wait of one of four parallel uploads])[
  #table(columns: (1fr, 1.4in),
    [Four uploads at once], [Longest wait],
    [Text, 1 MB each, into data sets or members], [about 6 seconds],
    [Binary, 1 MB each, into data sets (#cmd("RECFM=FB"))], [about 14 seconds],
    [Binary, 4 MB each, into data sets (#cmd("RECFM=U"))], [about 22 seconds],
  )
] <ug-data-partab>

Larger files were not measured, so do not take these figures as an upper limit.

#note[*A defect* (mvsmf\#753): clients that upload again and again without a
pause are not served evenly. One upload can then take about a minute while
others finish in seconds.]

*After a time limit of your client has run out,* look at the data set or member
before you send it again, and do not send it at once. The upload can be complete,
incomplete, or still being written (@ug-data-slow).

== When Another Request Is Writing <ug-data-busy>

#idx("503", "data set in use")#idx("upload", "concurrent")#idx("concurrent uploads")
#idx("parallel uploads")#idx("lock", "data set")#idx("FTPD", "writing the same data set")
From mvsMF 1.5.0, one request at a time changes the content of a data set. This
applies to a write of a data set or a member, and to a delete or a rename of a
member. The unit is the data set and not the member: two uploads of different
members of one library also take turns. A catalog alias and the real name are
the same data set. FTPD (ftpd) takes part in the same turns from FTPD 1.4.0.

A second request waits for the first. After 10 seconds it gives up and answers
#cmd("503") with reason #cmd("14"), and nothing is changed. Send the request
again when the other write has ended.

In the next session, a first terminal uploads the member #cmd("BIG") slowly. The
loop sends one line a second for 25 seconds, and #cmd("-T -") makes curl send
what the loop writes. That stays within the limits of @ug-data-slow. The session
shows the answer, which arrives at the end:

#screen(raw(read("../ex/ug-data/d-busy-slow.txt"), block: true))

While that upload runs, a second terminal writes another member of the same
library. The answer comes after 10 seconds. The message names the data set, not
the member:

#screen(raw(read("../ex/ug-data/d-busy-put.txt"), block: true))

A read is not held up:

#screen(raw(read("../ex/ug-data/d-busy-read.txt"), block: true))

When the first upload has ended, the same write goes through:

#screen(raw(read("../ex/ug-data/d-busy-again.txt"), block: true))

- *The data set is taken as long as the write lasts*, also while the body is
  still on its way. A client that is too slow is cut off (@ug-data-slow), and
  the data set is free then. mvsMF sets no upper limit on the size of such an
  upload or on its total duration, and the data set stays taken as long as it
  runs.
- *Send many members of one library one after the other.* A script that sends
  them in parallel has to repeat the requests that get #cmd("503"). Uploads
  into different data sets do not take turns in this way (for how long they
  take, see @ug-data-parallel).
- *A request for the whole data set does not take part.* A delete or a rename of
  a data set does not wait, and no write waits for it.

*Change in mvsMF 1.5.0:* before, such requests ran at the same time. Writes into
one data set could overwrite each other, and each was still answered with
#cmd("204"): a member then held the content of another one, mixed content, or
nothing. Check data that was uploaded in parallel with an earlier mvsMF.

=== Batch Jobs and TSO Users <ug-data-busy-other>

#idx("batch job", "holding a data set")#idx("TSO", "editing a data set")
#idx("DISP=OLD")#idx("DISP=SHR")
Batch jobs and TSO editors do not take these turns. Only the allocation of MVS
keeps them apart: while mvsMF writes a sequential data set, it holds it
exclusively\; while it writes a member, it holds the library shared. A job that
needs more than that waits until the write has ended, and the console shows
#cmd("IEF099I"). A job or a user that shares a library can write into it at the
same time as mvsMF. Do not write into a library through mvsMF while a job or a
TSO user writes into it: the two can overwrite each other's members.

What a write gets when another program has the data set depends on how that
program holds it. In the next session, a batch job holds a sequential data set
exclusively (#cmd("DISP=OLD")). The write is refused with #cmd("500") and reason
#cmd("15"), and nothing is changed:

#screen(raw(read("../ex/ug-data/d-busy-old.txt"), block: true))

The same is true for a member of a library that is held this way. In the second
session, the job holds the sequential data set shared (#cmd("DISP=SHR")).
A write of a sequential data set needs it alone, so it fails after about a
second, and nothing is written:

#screen(raw(read("../ex/ug-data/d-busy-shr.txt"), block: true))

A write of a member needs the library only shared. It goes through while another
program holds the library shared, and this is the case in which both can write at
once. Repeat a refused write when the job or the user has released the data set.

== Reading a Data Set <ug-data-read>

#idx("read", "data set")#idx("read", "member")
A #cmd("GET") reads a sequential data set. The answer is the status line, the
headers, and the text of the records:

#screen(raw(read("../ex/ug-data/d-get-seq.txt"), block: true))

The content type is #cmd("text/plain"). mvsMF translates every record from
EBCDIC to ASCII and ends it with a line feed. For records of fixed length, mvsMF
removes the trailing blanks first, so the two lines come back as they were
written. The answer has no #cmd("Content-Length"): HTTPD sends it in chunks.

A member has the same request with the member in parentheses:

#screen(raw(read("../ex/ug-data/d-get-mbr.txt"), block: true))

A read of a PDS without a member is refused with the status #cmd("400"), as a
write is. A name that is not cataloged answers #cmd("404") with the message
#cmd("Dataset not found"), and a member that is not in the library answers
#cmd("404") with #cmd("PDS member not found"). The sections on deleting show
both.

#note[*A defect* (mvsmf\#715): while another job holds a library exclusively
(#cmd("DISP=OLD")), a read of a member answers #cmd("404") with #cmd("PDS member
not found"), also when the member is there. Do not take such an answer as proof
that the member is gone.]

=== A Read That Fails Part-Way <ug-data-readfail>

#idx("read", "failure")#idx("MVSMF106E")#idx("MVSMF902W")#idx("curl", "exit 18")
mvsMF sends the status line and the headers before it reads the first record.
When the read fails after that, by an I/O error on the volume or by an abend,
the status cannot change any more. mvsMF closes the connection in the middle of
the body, without the last chunk. The client sees a failed transfer and never a
#cmd("200") that ends cleanly and looks complete. curl exits with 18 and the
message #cmd("transfer closed with outstanding read data remaining"). There is
no error report, because the body has begun already.

The records that mvsMF sent before the failure have been received, and a client
that writes the body to a file keeps them. Do not use that file. The operator
gets #cmd("MVSMF106E") for an I/O error, and #cmd("MVSMF901E") followed by
#cmd("MVSMF902W") for an abend. A client that does not check for the last
chunk, for example an HTTP/1.0 client, cannot tell the failed read from a
complete one.

== Listing Data Sets and Members <ug-data-list>

#idx("list", "data sets")#idx("dslevel")#idx("list", "members")
=== Data Sets by Level <ug-data-list-ds>

A #cmd("GET") to #cmd("MVSMF_URL/zosmf/restfiles/ds") with the parameter
#cmd("dslevel") lists the cataloged data sets that match a level. The level
#cmd("MVSMF_USER.DEMO") lists the three data sets of this chapter:

#screen(raw(read("../ex/ug-data/d-list-ds.txt"), block: true))

The answer is a JSON object. The field #cmd("items") holds one object for each
data set, in EBCDIC order of the names, so #cmd("DEMO.BIN") comes before
#cmd("DEMO.PDS") and #cmd("DEMO.SEQ"). Each object has the fields
#cmd("dsname"), #cmd("vol"), #cmd("dsorg"), #cmd("recfm"), #cmd("lrecl"),
#cmd("blksz") and others. All values are strings. The field #cmd("returnedRows")
counts the items. A level that matches nothing gives the status #cmd("200") and
an empty #cmd("items"). The level may hold letters, digits, #cmd("$ # @"),
#cmd("-"), periods, #cmd("*"), #cmd("?") and #cmd("%"). Another character
answers #cmd("400") with #cmd("Dataset level contains an invalid character").
The characters #cmd("*"), #cmd("?") and #cmd("%") are wildcards: #cmd("*")
stands for a run of characters, #cmd("?") and #cmd("%") each for exactly one. In
a URL, #cmd("%") is written #cmd("%25"). #cmd("%") is a wildcard from mvsMF
1.5.0\; an earlier version takes only #cmd("*") and #cmd("?"). A wildcard in the
first qualifier gives an empty list. The _mvsMF Reference_ describes the
wildcards and lists every field.

mvsMF makes no RAKF check for this request. A user sees every data set that the
catalog holds for the level.

The header #cmd("X-IBM-Max-Items") limits the number of items. This request asks
for one:

#screen(raw(read("../ex/ug-data/d-list-ds-page.txt"), block: true))

The status is still #cmd("200"). The field #cmd("moreRows") with the value
#cmd("true") says that more data sets follow. When there are no more, the field
is not in the answer. The answer holds no cursor and does not name the next data
set. To read the next page, send the name of its first data set in the parameter
#cmd("start"). The list begins with that name: it is included. This request
continues at #cmd("DEMO.PDS"), the data set after the first page in the full
list above:

#screen(raw(read("../ex/ug-data/d-list-ds-next.txt"), block: true))

The page has one item again, and #cmd("moreRows") is still #cmd("true"), because
#cmd("DEMO.SEQ") follows. The parameter #cmd("volser") is read and ignored.

A server searches the catalog for one list at a time. When several clients ask
for a list together, the lists run one after the other, so each of them can take
longer than a single list does. None is refused and none fails because of it.
A client that lists while others do may need a longer timeout. The list of
members does not wait for the lists of data sets. The _mvsMF Reference_ names
the lock.

*Change from mvsMF 1.3.0:* when mvsMF could not get the storage for the list, it
did not look for the cause and answered #cmd("200") with the list that it had,
which could be empty. It answers #cmd("500") with the message
#cmd("Storage for the list could not be obtained") now, and writes the message
#cmd("MVSMF006E") on the console. An empty level is still a #cmd("200") with no
items.

*Change from mvsMF 1.3.0:* the field #cmd("dev") names the device of the volume
from the track capacity in its format-4 DSCB: #cmd("3330"), #cmd("3350"),
#cmd("3375"), #cmd("3380") or #cmd("3390"). A volume of another capacity, and a
volume whose DSCB cannot be read, give #cmd("????"). Version 1.3.0 took the number
of tracks per cylinder, which a 3380 and a 3390 share, and listed a 3380 as
#cmd("3390").

=== Members of a PDS <ug-data-list-mbr>

The address of the member list is the name of the PDS followed by
#cmd("/member"):

#screen(raw(read("../ex/ug-data/d-list-mbr.txt"), block: true))

The answer has the same form as the list of data sets. Each item has one field,
#cmd("member"), unless the request asks for the ISPF statistics (below). The members come in the order of the directory, which is the
EBCDIC order of the names. The parameter #cmd("pattern") selects names. A
#cmd("*") stands for any run of characters and a #cmd("%") for one character.
With #cmd("X-IBM-Max-Items") the list pages as above:

#screen(raw(read("../ex/ug-data/d-list-mbr-page.txt"), block: true))

The next page begins with the name in #cmd("start"):

#screen(raw(read("../ex/ug-data/d-list-mbr-next.txt"), block: true))

The request header #cmd("X-IBM-Attributes: base") adds the ISPF statistics of
each member to its item: the version and modification level, the dates of
creation and last change, the record counts, the time and the userid of the
last change, and whether SCLM made it. Zowe CLI sends the header for
#cmd("zowe files list all-members") with #cmd("--attributes"). A member that has
no ISPF statistics is listed with its name alone. That is the case for a member
of a load library, for a member that mvsMF wrote, and for a member whose
statistics are in the extended form of 40 bytes, which mvsMF does not decode.
The fields are in the _mvsMF Reference_.

*Change from mvsMF 1.4.0:* version 1.4.0 ignored the header and listed every
member by name.

The member list needs READ access to the library. A data set that is not a PDS
gives the status #cmd("400"), and a name that is not cataloged gives
#cmd("404").

== Text, Binary and the Two Codepages <ug-data-type>

#idx("X-IBM-Data-Type")#idx("binary")#idx("codepage")#idx("IBM-037")
#idx("IBM-1047")#idx("fileEncoding")
=== Binary Data <ug-data-binary>

The request header #cmd("X-IBM-Data-Type") chooses how mvsMF treats the bytes.
Without it the type is #cmd("text"), and mvsMF translates between ASCII and
EBCDIC. With #cmd("binary") the bytes are moved as they are, with no
translation. This session writes six bytes into the data set
#cmd("DEMO.BIN"), which has records of 80 bytes. The bytes include #cmd("00") and
#cmd("FF"), which no text translation keeps:

#screen(raw(read("../ex/ug-data/d-put-bin.txt"), block: true))

mvsMF cuts the bytes into records of the record length. In a spanned data set
(@ug-data-write) a record holds LRECL minus 8 bytes. A body of 250 bytes on a
VBS data set with LRECL 255 is two records of 247 bytes, and a binary read
returns 494 bytes. The
last record, which is
not full, is filled with X'00' to the full length, except in a sequential data
set of record format U. A member is always filled. The six bytes are one record of 80 bytes. The read in binary
mode returns the records one after another, as they are stored:

#screen(raw(read("../ex/ug-data/d-get-bin.txt"), block: true))

The first six bytes of the output are #cmd("41 42 43 00 01 ff"), the bytes that
were written. The 26 bytes after them, which the session shows, are X'00': the
padding of the record. The command pipes the answer to #cmd("od") and keeps its
first two lines, 32 bytes, because the bytes are not text. The answer has the
content type #cmd("application/octet-stream"). The _mvsMF Reference_ describes
the third type, #cmd("record"), which puts a length of four bytes before each
record. It is for reading only (@ug-data-write).

*Change from mvsMF 1.3.0:* a read with the type #cmd("record") of a data set or
member of the record format V, VB, VS or VBS is refused with #cmd("400"). Version
1.3.0 answered #cmd("200") with data that did not match the records. Read such
data with the type #cmd("text") or #cmd("binary"). The formats F and FB are not
affected.

*Change from mvsMF 1.3.0:* a binary read of a fixed-block data set, and the
ETag, stop at the last block that holds data. mvsMF works out that block count
from the position of the last block and from the number of blocks that fit on a
track. Version 1.3.0 used one formula for every device. Version 1.4.0 takes the
formula from the device type in the format-4 DSCB of the volume: bytes per block
for the devices that count a track in bytes (such as the 3350 in the sessions),
and cells for the 3380, which the old formula did not fit. For a device that it
does not know, a 3390 among them, mvsMF makes no estimate and reads to the end
of the data set.

=== Two Codepages <ug-data-codepage>

Text in a data set is EBCDIC, and there are two EBCDIC tables in use. mvsMF
translates a data set with CP037 (the name #cmd("IBM-037") in the header) unless
the request names IBM-1047. The two tables give different bytes for a few
characters, among them the square brackets and the circumflex. This session
writes the line #cmd("A[B]^") with the default table and reads it back in three
ways. The write:

#screen(raw(read("../ex/ug-data/d-enc-put.txt"), block: true))

The default read uses the same table and returns the line as it was written:

#screen(raw(read("../ex/ug-data/d-enc-get.txt"), block: true))

The same stored bytes read with IBM-1047 are other characters. The session pipes
the answer to #cmd("od"), because the bytes are not all ASCII:

#screen(raw(read("../ex/ug-data/d-enc-get1047.txt"), block: true))

The bytes #cmd("41") and #cmd("42") are #cmd("A") and #cmd("B"), and #cmd("0a")
is the line feed. The three characters between them did not come back. CP037
stored #cmd("[") as X'BA', #cmd("]") as X'BB' and #cmd("^") as X'B0'. IBM-1047
has no square bracket or circumflex at those places. Its table turns the bytes
into the bytes #cmd("dd"), #cmd("a8") and #cmd("ac") of the dump. In ISO 8859-1
these are a capital Y with an acute accent, a diaeresis and a not sign. In
IBM-1047 the characters themselves are X'AD', X'BD' and X'5F'. So
all three characters change, not two.

The rule is: read a data set with the table that wrote it. Pass
#cmd("text;fileEncoding=IBM-1047") on a write as well as on a read when the
other program that uses the data set works in IBM-1047. The accepted values are
#cmd("IBM-037"), #cmd("037"), #cmd("IBM-1047") and #cmd("1047"). Do not put a
blank after the semicolon: mvsMF takes #cmd("text; fileEncoding=IBM-1047") as
text with the default table. Any other value is refused:

#screen(raw(read("../ex/ug-data/d-enc-bad.txt"), block: true))

The status is #cmd("500"). The report has the return code #cmd("121"), the
category #cmd("16") and the message #cmd("iconv_open() failed."), and its detail
names the value and the two tables that are supported. A binary request ignores
the encoding.

#note[*The UNIX side has its own default.* The files below
#cmd("/zosmf/restfiles/fs") use IBM-1047 unless the request says otherwise. The
data sets use CP037. See @ug-uss.]

== Updating a Data Set Safely with an ETag <ug-data-etag>

#idx("ETag")#idx("If-Match")#idx("If-None-Match")#idx("X-IBM-Return-Etag")
Two users can read the same data set, change it, and write it back. The second
write replaces the first. An ETag prevents this. The ETag is a short value that
mvsMF computes from the records of the data set. It changes when the content
changes. It has 16 hexadecimal digits. The first eight are a CRC-32 checksum of
the records, in which the length of every record is part of the sum. The last
eight are the number of bytes in the records, in hexadecimal. The ETags in the
sessions end in #cmd("00000050"), which is 80: one record of 80 bytes, the
record length of the data set. The sum covers the record as it is stored, with
its trailing blanks.

Ask for the ETag with the header #cmd("X-IBM-Return-Etag: true") on a read:

#screen(raw(read("../ex/ug-data/d-etag-get.txt"), block: true))

The answer carries the header #cmd("ETag"). Keep the value in the variable
#cmd("ETAG"). Send it back on the write in the header #cmd("If-Match"), and ask
for the new ETag in the same request:

#screen(raw(read("../ex/ug-data/d-etag-put.txt"), block: true))

The write goes through, because the data set has not changed since the read. The
status is #cmd("204"), and the answer carries the ETag of the data set after the
write. Keep it for the next update. This value is read from the data set again
after the write. It is not a value of the body that was sent.

Now the data set has changed, and the old ETag is stale. In the next session
#cmd("ETAG") still holds the old value, the one of the first read. A write with
it is refused before mvsMF touches the data set:

#screen(raw(read("../ex/ug-data/d-etag-stale.txt"), block: true))

The status is #cmd("412"), the reason is #cmd("10") and the message is
#cmd("The resource was modified since the supplied ETag was created"). The data
set keeps its content. Read the data set again, merge the change, and write with
the new ETag. A member that does not exist, or that mvsMF cannot read, gives the
same #cmd("412") for an #cmd("If-Match"), and a data set that does not exist
gives #cmd("404").

The header #cmd("If-None-Match") works for a read. Send the ETag that you hold;
in the next session #cmd("ETAG") holds the new value from the write.
If the data set has not changed, the answer is #cmd("304") with no body. It
carries the ETag again, and you do not transfer the content again:

#screen(raw(read("../ex/ug-data/d-etag-304.txt"), block: true))

If the data set has changed, the answer is the normal #cmd("200") with the
content, and it carries the new ETag. The value in the header may be written
with quotes or with the prefix #cmd("W/"), and a list of values separated by
commas is allowed. The ETag does not depend on the type of the read: text and
binary reads of a data set give the same value.

#note[*An ETag guards a write that carries it.* A client that sends no
#cmd("If-Match") overwrites the data set at once. The ETag is a check that the
client chooses to make.]

From mvsMF 1.5.0, the comparison and the write happen in one turn
(@ug-data-busy). Of two writes that send the same ETag, when the first one
changes the content, the second gets #cmd("412"), or #cmd("503") if it does not
get its turn in time.

== Renaming a Member <ug-data-rename>

#idx("rename")
A rename is a #cmd("PUT") with a JSON body. In the form for a member, the
address names the new member. The body names the old one in the object
#cmd("from-dataset"). The body must say #cmd("\"request\":\"rename\""), and the
header #cmd("Content-Type") must be #cmd("application/json"). That header makes
mvsMF treat the request as a rename and not as a write of data.

#screen(raw(read("../ex/ug-data/d-rename-mbr.txt"), block: true))

The status is #cmd("204"), and the answer has no body. The member #cmd("HOLA")
is now #cmd("ADIOS"). For a member, mvsMF takes the library from the address
and the old member name from the field #cmd("member") of the body. If the new
name exists, the answer is #cmd("400") with the message
#cmd("Rename target already exists"). If the old member does not exist, the
answer is #cmd("404") with the message #cmd("PDS member not found"). A data set
is renamed in the same way: the address names the new name, and the field
#cmd("dsn") of #cmd("from-dataset") holds the old name, with no field
#cmd("member"). If the old data set is not cataloged, the answer is #cmd("404")
with the message #cmd("Dataset not found"). Any other failure of the rename of a
data set answers #cmd("500") with the message #cmd("Rename operation failed").

#idx("rename", "new name without a profile")
From mvsMF 1.6.0, the new name of a data set rename must be permitted by RAKF
outright. A name that no profile covers is refused, for an administrator too,
unless its first qualifier is the user ID of the caller. The answer is the one of
any refusal (@ug-data-denied): #cmd("500") with the message
#cmd("LMOPEN error"). Nothing is changed, and nothing is written to the console.
To rename a data set to such a name, define a profile that covers it and gives
the caller ALTER (@ug-security). As delivered, TK5 Update 6 and MVS/CE have the
profile #cmd("*"), which covers every name.

#note[*mvsMF 1.5.0* does not make this refusal, and a rename to a name that no
profile covers does not work. On TK5 the answer is #cmd("500") with the message
#cmd("Rename operation failed"), and nothing is changed. On MVS/CE the answer is
#cmd("204") and the data set has the new name, but an ordinary data set can then
no longer be opened, by an administrator either, until a profile covers the new
name.]

#idx("rename", "to another catalog")#idx("catalog alias", "rename")
The first qualifier of a name decides which catalog holds it: the user catalog
that it is a catalog alias of, or else the master catalog. A rename can move a
data set to a name of another catalog. You then need ALTER access to the new
name, as for every rename of a data set, and also UPDATE access to the catalog
of the new name. As delivered, TK5 Update 6 and MVS/CE give an ordinary user no
update access to the master catalog, and normally no ALTER access to a name that
belongs there. So such a user cannot rename a data set from a user catalog to a
name whose first qualifier has no catalog alias.

A missing access is answered with #cmd("500") and the message
#cmd("LMOPEN error"), and the field #cmd("details") tells which one it is. The
access to the new name is checked first. Without ALTER access to it, the detail
is #cmd("Authorization failed - You may not use this protected data set.")
(@ug-data-denied). This is what an ordinary user normally gets on a system as
delivered. From mvsMF 1.6.0, a user who has ALTER access to the new name, but
may not update its catalog, gets a detail that says that you are not authorized
to update the catalog.

Some data sets cannot be moved to another catalog by anyone: for example VSAM
data sets, data sets with aliases and generations of a generation data group.
Their rename to another catalog answers #cmd("500") with the message
#cmd("Rename operation failed"), and #cmd("details") gives the cause. In all
these refusals nothing is changed, and the data set keeps its old name. The
_mvsMF Reference_ (chapter "Data Set Services", section "A New Name in Another
Catalog") lists the cases.

#note[*mvsMF 1.5.0* checks neither the catalog of the new name nor whether the
data set can be moved there. A rename to another catalog can answer #cmd("204")
and leave the data set reachable under neither the old name nor the new one. So
with 1.5.0, as an ordinary user, do not rename a data set from a user catalog to
a name whose first qualifier has no catalog alias. With any authority, do not
use 1.5.0 to rename a data set that cannot be moved, for example a VSAM data
set, a data set with aliases or a generation, to a name of another catalog.]

== Deleting a Member and a Data Set <ug-data-delete>

#idx("delete", "member")#idx("delete", "data set")#idx("scratch")
A #cmd("DELETE") with the name of a member removes the member from the library:

#screen(raw(read("../ex/ug-data/d-del-mbr.txt"), block: true))

The status is #cmd("204"), and the answer has no body. A read of the member
shows that it is gone. The status is #cmd("404"), and the message is
#cmd("PDS member not found"):

#screen(raw(read("../ex/ug-data/d-del-mbr-gone.txt"), block: true))

A #cmd("DELETE") with the name of a data set removes the data set:

#screen(raw(read("../ex/ug-data/d-del-ds.txt"), block: true))

mvsMF asks for no confirmation, and the data set is scratched and uncataloged.
An expiration date does not protect a sequential or partitioned data set. A read
now says that the data set is not cataloged. The status is #cmd("404"), and the
message is #cmd("Dataset not found"):

#screen(raw(read("../ex/ug-data/d-del-ds-gone.txt"), block: true))

A delete of a data set needs a higher access than a write. See the next section.

#idx("IDCAMS", "delete and rename")#idx("server", "hang after a rename")
#idx("restriction", "delete and rename")
#note[*A restriction*: to delete or rename an ordinary data set (cataloged,
non-VSAM, on one volume), mvsMF 1.5.0 no longer runs IDCAMS #cmd("DELETE") or
#cmd("ALTER") inside the server. In some cases it still does. While other
requests allocate or open data sets, such a request can fail, or it can stop the
whole server: no request is then answered any more, and #cmd("CANCEL") has no
effect. This applies to

- VSAM and ISAM data sets,
- data sets on more than one volume,
- password-protected data sets,
- alias names, and for a rename also data sets that have aliases,
- for a delete, data sets that the HTTPD address space has allocated, for
  example through a DD statement of its procedure,
- catalog entries whose data set is not on the volume that the entry names,
- for a rename, generation names (#cmd("GnnnnVnn")),
- for a rename within one catalog, a user who may not update that catalog. As
  delivered, TK5 Update 6 and MVS/CE give an ordinary user no update access to
  the master catalog.

Delete or rename such a data set when the server has no other work, or do it
with a batch job. The _mvsMF Reference_ (chapter "Data Set Services", section
"Data Sets That Still Go Through IDCAMS") lists the cases one by one.]

== A Data Set on a Volume That Is Not Mounted <ug-data-mounted>

#idx("volume", "not mounted")#idx("offline volume")#idx("mount")
The catalog can hold a data set whose volume is not there: the disk is offline,
or it is not mounted. From mvsMF 1.6.0, such a request is refused at once. In
this session the operator has varied offline the disk that holds the sequential
data set #cmd("MVSMF_USER.DEMO.OFF"):

#screen(raw(read("../ex/ug-data/d-vol-offline.txt"), block: true))

The same answer comes for a read, a write, a delete and a rename of the data set
or of one of its members. A submit from it is refused with the same message and
the reason 17. Nothing is changed.

Ask the operator to mount the volume or to vary it online, and send the request
again. Here the operator has varied the disk online, and the same request now
reads the data set:

#screen(raw(read("../ex/ug-data/d-vol-online.txt"), block: true))

#idx("tape")
#note[*A restriction*: mvsMF 1.6.0 refuses every data set that is cataloged on
tape, also when the tape is mounted. The message then says that a volume is not
mounted, although it is. Use a batch job for such a data set.]

#note[*mvsMF 1.5.0* does not refuse these requests. There such a request can
wait until the operator replies to the mount message, and the server answers no
other request until then.]

The _mvsMF Reference_ (chapter "Data Set Services", section "A Volume That Is
Not Mounted") gives the details, also what the list of data sets shows for such
an entry.

== What an Unauthorized User Sees <ug-data-denied>

#idx("authorization", "data sets")#idx("RAKF")#idx("403")
mvsMF asks RAKF for every request that reads, writes, renames or deletes, and
asks it before it looks at the catalog. The class is #cmd("DATASET"). The access
needed is READ to read a data set or a member and to list members, UPDATE to
write, to rename a member and to delete a member, and ALTER to delete or rename
a data set. A rename of a data set checks the old name and the new name. A list
of data sets is not checked by mvsMF. For the check of a create, see
@ug-data-create.

#idx("data set", "without a profile")
*A name that no profile covers.* TK5 Update 6 and MVS/CE come with the profile
#cmd("*") in the class #cmd("DATASET"), which covers every name. Without a
covering profile, the check of mvsMF still lets a read, a write, a delete and
the old name of a rename through. That is not access to the data. Outside the
first qualifier of the caller, the system itself then refuses an existing data
set, for an administrator too:

- A read, a write, a list of members and a delete of a member answer
  #cmd("500") with #cmd("LMOPEN error"), and the detail ends with
  #cmd("Open 913 abend").
- A rename of a member answers #cmd("500") with
  #cmd("Rename operation failed"). So does a rename of the data set, when mvsMF
  accepts the new name (@ug-data-rename).
- A delete of the data set answers #cmd("500") with
  #cmd("Dataset delete failed") for an ordinary user. For the administrator of
  the system as delivered, #cmd("HERC01") or #cmd("IBMUSER"), it succeeds, and
  the data set is gone.

To use data sets outside your own qualifier, define a profile that covers them
(@ug-security). For a create, mvsMF 1.5.0 and later refuse such a name
themselves, and the answer is #cmd("Dynamic allocation Error")
(@ug-data-create). As the new name of a data set rename, mvsMF 1.6.0 and later
refuse it too, and the answer is the report below (@ug-data-rename).

A refusal is not a #cmd("403").
It is a #cmd("500") with the message #cmd("LMOPEN error") and the detail
#cmd("Authorization failed - You may not use this protected data set."). The
caller who is refused sees this on a write and on a delete:

#screen(raw(read("../ex/ug-data/d-denied-put.txt"), block: true))

#screen(raw(read("../ex/ug-data/d-denied-del.txt"), block: true))

The sessions were taken by a second user ID that has no right to the name. Both
sessions name a data set that does not exist. A caller who has no access to
the name is refused with the report above. A caller for whom no profile covers
the name gets #cmd("404") with #cmd("Dataset not found") instead. Because the
check comes first, a refused caller learns nothing about whether the data set
exists. The profiles that protect data sets are set up as described in
@ug-security.
