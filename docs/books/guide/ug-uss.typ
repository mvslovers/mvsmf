#import "../bookmaster/bookmaster.typ": *

= Working with Files in UFS <ug-uss>

#idx("UFS")#idx("files")#idx("directory")#idx("restfiles/fs")
Besides data sets, mvsMF (mvsmf) gives a client the files in the UFS, the Unix
file system of UFSD (ufsd). The files service lives under the path
#cmd("/zosmf/restfiles/fs"). A client lists a directory, reads and writes a
file, makes a file or a directory, and deletes either. This chapter goes
through these tasks, one session for each. The sessions run in order on one
system, and they depend on each other: the file #cmd("hello.txt") is written,
listed, read, replaced and deleted. The _mvsMF Reference_ (chapter "File
Services") lists every parameter, header, field, status code and error report.

== What mvsMF Needs from UFSD <ug-uss-ufsd>

#idx("UFSD")
mvsMF keeps no files of its own. Every request of this chapter goes to UFSD,
which must be running, and HTTPD must run with its UFS support on. That is the
default, and the HTTPD parameter #cmd("UFS=0") turns it off.

mvsMF 1.6.0 needs a UFSD of the 2.x line and HTTPD 4.7.0 or later
(@ug-install-prereq). This chapter describes that level, and its sessions ran
on UFSD 2.0.0 with HTTPD 4.7.0. When mvsMF cannot get a UFS session, every
request of this chapter answers 503 with the message
#cmd("UFSD not reachable or a different level"): UFSD is not running or is a
1.x server, HTTPD is older than 4.7.0, or its UFS support is off. It is also the
answer when UFSD does not accept the user of the request from HTTPD, which then
writes #cmd("HTTPD046E") to the console, once per start. The data sets of
@ug-data do not depend on UFSD.

#note[*mvsMF 1.5.0* needs UFSD 1.5.x instead. It answers 503 with
#cmd("UFSD subsystem not available"), and the #cmd("mode") of a create request
has no effect there. The books of the release 1.5.0 describe it.]

== The URLs and the Demo Directory <ug-uss-urls>

#idx("path", "UFS")#idx("demo directory")
A file is named by its absolute path. The URL of the file is the service path
followed by that path. For the file #cmd("/tmp/mvsmf-demo/hello.txt") the URL is
#cmd("MVSMF_URL/zosmf/restfiles/fs/tmp/mvsmf-demo/hello.txt"). Listing a
directory is the exception: it names the directory in the query parameter
#cmd("path"), as in #cmd("MVSMF_URL/zosmf/restfiles/fs?path=/tmp/mvsmf-demo").

A name is percent-encoded once in the URL. The server decodes the path one
time and uses the result as the name. A file with a literal percent sign in its
name, such as #cmd("a%41"), is addressed as
#cmd("MVSMF_URL/zosmf/restfiles/fs/tmp/a%2541"), and a literal plus sign is
sent as #cmd("%2B"). The URL with #cmd("a%41") names the file #cmd("aA"). The
names in the sessions of this chapter need no encoding.

#note[*Change from mvsMF 1.3.0.* Version 1.3.0 decoded the path a second time.
A percent sign in a name was read as the start of an escape, and a client could
get one through only by encoding every name twice. In 1.4.0 that client must send
the name encoded once. A name that is encoded twice is not found under the name
that the client meant. The _mvsMF Reference_ (chapter "Conventions",
section "Path decoding") has the rules.]

The sessions work in the directory #cmd("/tmp/mvsmf-demo"). Before the
sessions, the directory #cmd("/tmp") must be on a UFSD file system that is
mounted for reading and writing, and the user must be allowed to write to it,
by the mount and by the permissions of the directory (@ug-uss-permissions). On
the system of these sessions the user of the requests has a line in
#cmd("/etc/passwd") of UFSD and owns the root directory of the file system at
#cmd("/tmp"). The sessions use curl with Basic authentication and
the variables #var("MVSMF_URL"), #var("MVSMF_USER") and #var("MVSMF_PASS").

== Making a Directory and a File <ug-uss-make>

#idx("directory", "create")#idx("file", "create")#idx("mkdir")#idx("POST")
A POST request makes a file or a directory. The body is JSON. The field
#cmd("type") is required, and it is #cmd("file"), #cmd("directory") or
#cmd("dir"). The first session makes the demo directory, with the optional
field #cmd("mode"):

#screen(raw(read("../ex/ug-uss/u-mkdir.txt"), block: true))

The answer is #cmd("201") and has no body. A directory is made in an existing
directory only: a request for #cmd("/tmp/mvsmf-demo/notes/more") before
#cmd("/tmp/mvsmf-demo/notes") exists answers 404. The next two sessions make a
directory inside the demo directory, and an empty file:

#screen(raw(read("../ex/ug-uss/u-mksub.txt"), block: true))
#screen(raw(read("../ex/ug-uss/u-mkfile.txt"), block: true))

#idx("mode")#idx("permissions", "at create")
The field #cmd("mode") is optional. It is a string of nine characters, three
each for the owner, the group and the others: #cmd("r") or #cmd("-"), then
#cmd("w") or #cmd("-"), then #cmd("x") or #cmd("-"). The letters may be in
upper or lower case. UFSD applies it to what the request makes. Without #cmd("mode"), a new file gets #cmd("rw-r--r--") and a
new directory #cmd("rwxr-xr-x"). The second session asked for
#cmd("rwxr-x---"), and the listing in @ug-uss-list shows #cmd("drwxr-x---") for
that directory. mvsMF has no request that changes the permissions later.

mvsMF takes no other form of #cmd("mode"). Octal digits, as in the next
session, a leading file type as in #cmd("drwx------"), and a number or
#cmd("null") in place of the string all answer 400, and nothing is made. To get
the default permissions, leave #cmd("mode") out.

#screen(raw(read("../ex/ug-uss/u-badmode.txt"), block: true))

Making a file or directory that exists answers 400 (@ug-uss-errors).

*Long paths.* A path has at most 255 characters, for a file and a directory
alike. A request that sends a #cmd("mode") takes at most 251 characters: with
252 to 255 it answers 400 with the message
#cmd("Path name too long to set a mode"), and nothing is made. Without
#cmd("mode"), such a path is made with the default permissions.

#idx("request body", "in pieces")#idx("short body")
*A body that arrives in pieces.* A create request can reach the server in
pieces, for example over a slow connection. From mvsMF 1.6.0, when only part of
the body has arrived at the moment HTTPD reads it, the answer is #cmd("400")
with the message #cmd("The request body is shorter than the Content-Length"),
and nothing is made. Send the request again. The _mvsMF Reference_ says which
requests this concerns.

== Writing a File <ug-uss-write>

#idx("file", "write")#idx("PUT")
A PUT request writes the file. It makes the file, or it replaces the content
of a file that exists. The body is the new content, and the answer is #cmd("204")
without a body:

#screen(raw(read("../ex/ug-uss/u-write.txt"), block: true))

The request replaces the whole content. An empty body empties the file. There is
no way to append. When the file exists, the request opens it for output
first, which truncates it. What happens when the request fails after that
point is in @ug-uss-errors. @ug-uss-etag shows how to refuse a write when
the file has changed meanwhile.

The sessions send the body with the curl option #cmd("--data-binary"), which
sends the data as it is.

A request with the header #cmd("Content-Type: application/json") does not write
the file. mvsMF treats it as a utility request (the _mvsMF Reference_
describes it). Send the body of a file with another content type, or without
one.

#idx("upload", "slow")
From mvsMF 1.6.0, an upload that is too slow is cut off, with the limits of
@ug-data-slow. The answer is #cmd("400") with
#cmd("Failed to read request body"). The file is not touched: mvsMF reads the
whole body before it opens the file.

=== Uploading Several Files <ug-uss-parallel>

#idx("upload", "parallel")#idx("parallel uploads")#idx("stall, upload")#idx("timeout", "upload")
From mvsMF 1.6.0, several clients can upload files into the UFS at the same time
without long pauses. In a measurement on a system with one CPU, four clients
uploaded 631 files, three times over. The server left no upload waiting for 5
seconds or more, and the longest upload took 18 seconds. This holds for files
in the UFS. A binary upload into a data set can still wait much longer
(@ug-data-parallel).

#note[*A defect* (mvsmf\#753): clients that upload again and again without a
pause are not served evenly. One upload can then take about a minute while
others finish in seconds. This was measured with uploads into data sets\;
uploads of files in the UFS were not examined for it.]

*After a time limit of your client has run out, look at the file before you send
it again.* The file can still be written. With an earlier mvsMF, one client gave
up after more than 300 seconds, and the file was written completely afterwards.

*Change in mvsMF 1.6.0:* before, mvsMF read the body of a file byte by byte.
With two or more parallel uploads, single ones could stall, usually for 30 to 80
seconds, and in one measured case for more than 300 seconds.

== Listing a Directory <ug-uss-list>

#idx("directory", "list")#idx("list")#idx("X-IBM-Max-Items")
A GET request on the service path with the query parameter #cmd("path") lists
the directory:

#screen(raw(read("../ex/ug-uss/u-list.txt"), block: true))

The answer is #cmd("200") with a JSON body. The object has the array
#cmd("items"), the counts #cmd("returnedRows") and #cmd("totalRows"), and
#cmd("JSONversion"). Each element of #cmd("items") describes one entry of the
directory, without the entries #cmd(".") and #cmd(".."):

#tab(caption: [Fields of a listed entry])[
  #table(columns: (1.15in, 1fr),
    [Field], [Content],
    [#cmd("name")], [The name of the entry.],
    [#cmd("mode")], [Ten characters: #cmd("d") for a directory, #cmd("l") for
      a symbolic link or #cmd("-") for a file, then the permissions as three
      triples of #cmd("r"), #cmd("w"), #cmd("x") and #cmd("-").],
    [#cmd("size")], [The size in bytes.],
    [#cmd("user"), #cmd("group")], [The owner and the group of the entry, as
      numbers in a string, such as #cmd("\"1001\""). UFSD 2.0 stores numbers, not
      names (@ug-uss-permissions).],
    [#cmd("links")], [The number of links.],
    [#cmd("mtime")], [The time of the last change in UTC, as
      #cmd("YYYY-MM-DDTHH:MM:SSZ").],
    [#cmd("inode")], [The inode number.],
  )
]

The entries come in the order in which the directory holds them. mvsMF does not
sort them. A directory without entries answers #cmd("200") with an empty array.

The header #cmd("X-IBM-Max-Items") limits the number of entries. Without it the
limit is 1000. The value 0 means no limit. A listing that the limit cuts is still
a #cmd("200"). It carries #cmd("\"moreRows\": true"), and #cmd("totalRows")
holds the number of all entries:

#screen(raw(read("../ex/ug-uss/u-list-max.txt"), block: true))

When #cmd("path") names a file, the answer has one item, and its #cmd("name") is
the whole path:

#screen(raw(read("../ex/ug-uss/u-list-file.txt"), block: true))

A listing of a directory that you may not read answers #cmd("500") with the
message #cmd("Permission denied") (@ug-uss-permissions).

A path that does not exist answers 404 (@ug-uss-errors). From mvsMF 1.5.0 the
message is #cmd("File not found"), also when the directory above the name is
missing; releases before it answer #cmd("Path not found") in that case. A
request without #cmd("path") answers 400.

== Reading a File <ug-uss-read>

#idx("file", "read")#idx("GET")#idx("chunked")
A GET request on the path of the file reads it:

#screen(raw(read("../ex/ug-uss/u-read.txt"), block: true))

The answer is #cmd("200") with the content type #cmd("text/plain"). mvsMF
sends the file in pieces (#cmd("Transfer-Encoding: chunked")), so the answer has
no #cmd("Content-Length"). By default the content is text: mvsMF translates
each byte from the code page of the file to ASCII, and the EBCDIC line end of
the file becomes a line feed. The next section is about that code page.

The header #cmd("X-IBM-Data-Type: binary") sends the bytes of the file as
they are, with the content type #cmd("application/octet-stream"). A client that
stores files of any kind needs it.

A path that is a directory answers 400 with the message #cmd("Is a directory").

=== A Read That Fails Part-Way <ug-uss-readfail>

#idx("file", "read failure")#idx("MVSMF301E")#idx("curl", "exit 18")
mvsMF sends the status line and the headers before it reads the first block of
the file. When UFSD fails after that, for example because it was stopped, the
status cannot change any more. mvsMF closes the connection in the middle of the
body, without the last chunk. The client sees a failed transfer and never a
#cmd("200") that ends cleanly and looks complete. curl exits with 18 and the
message #cmd("transfer closed with outstanding read data remaining"). There is
no error report, because the body has begun already.

The bytes that mvsMF read before the failure have been sent, and a client that
writes the body to a file keeps them. Do not use that file. Read the file
again when UFSD runs again.

The operator gets the message #cmd("MVSMF301E") on the console. The session
looks for it in the hardcopy log (@ug-console) after UFSD was stopped in the
middle of a download:

#screen(raw(read("../ex/ug-uss/u-readfail-log.txt"), block: true))

The text names the absolute path of the file and the return code of the failed
read. The code #cmd("-1") means that the request to UFSD itself failed, as it
does when UFSD is not running. The other codes are those of UFSD (@ug-uss-errors
shows the ones that reach a client). A read that fails before the first byte of
the body, because the file cannot be opened, answers with an error report as
any other error does. The _mvsMF Reference_ lists the message in the appendix
“Messages”.

== IBM-1047 and IBM-037 <ug-uss-codepage>

#idx("IBM-1047")#idx("IBM-037")#idx("CP037")#idx("code page")#idx("X-IBM-Data-Type")
Text in UFS files is stored in the EBCDIC code page IBM-1047. Data sets
differ: mvsMF reads and writes them in IBM-037 unless the request says
otherwise (@ug-data). A request of this chapter that does not say otherwise
uses IBM-1047.

When mvsMF writes text, six characters get a different byte in the two code
pages. All other characters get the same byte in both:

#tab(caption: [Characters that differ between IBM-1047 and IBM-037 when written])[
  #table(columns: (1.15in, 1fr, 1fr, 1fr),
    [Character], [In Latin-1], [Byte in IBM-1047], [Byte in IBM-037],
    [#cmd("[")], [5B], [AD], [BA],
    [#cmd("]")], [5D], [BD], [BB],
    [#cmd("^")], [5E], [5F], [B0],
    [#cmd("¨")], [A8], [BB], [BD],
    [#cmd("¬")], [AC], [B0], [5F],
    [#cmd("Ý")], [DD], [BA], [AD],
  )
]

The exclamation mark does not differ: it is the byte 5A in both code pages.
The first three characters are the ones that C source uses.

When mvsMF reads text, the same six bytes differ, and a seventh does as well.
The byte #cmd("E1") becomes #cmd("÷") (the Latin-1 byte F7) under IBM-037 and
#cmd("²") (the Latin-1 byte B2) under IBM-1047. Do not rely on a count of six
characters when a file is read: the two translation tables of HTTPD differ in
seven bytes in that direction. A file that is written with one code page and
read with the other is damaged without an error: the answer is a #cmd("200") or a #cmd("204"), and the bytes are wrong.
The next sessions write a line of C with the default code page and look at the
stored bytes with #cmd("od"):

#screen(raw(read("../ex/ug-uss/u-trap-put.txt"), block: true))
#screen(raw(read("../ex/ug-uss/u-trap-stored.txt"), block: true))

The stored bytes are #cmd("81 AD F1 BD 40 7E 40 82 AD F2 BD 40 5F 40 83 15").
The last byte, #cmd("15"), is the line end of the EBCDIC file. Now the same
file is read as IBM-037. The header
#cmd("X-IBM-Data-Type: text;fileEncoding=IBM-037") asks for it:

#screen(raw(read("../ex/ug-uss/u-trap-as037.txt"), block: true))

The bytes of the answer are #cmd("61 dd 31 a8 20 3d 20 62 dd 32 a8 20 ac 20 63 0a").
The bytes #cmd("AD") and #cmd("BD") of the file became #cmd("Ý") and
#cmd("¨"), and #cmd("5F") became #cmd("¬"). Read as Latin-1,
the client got #cmd("aÝ1¨ = bÝ2¨ ¬ c") instead of #cmd("a[1] = b[2] ^ c"). The reverse is the
same: a file that is written as IBM-037 and read with the default shows
#cmd("[") as #cmd("Ý"), and the other characters of the table change as well.

Use the same code page for the write and for the read. A client that must
write IBM-037 files, for a program that expects that code page, says so with the
header on both requests:

#screen(raw(read("../ex/ug-uss/u-put-037.txt"), block: true))
#screen(raw(read("../ex/ug-uss/u-read-037.txt"), block: true))
#screen(raw(read("../ex/ug-uss/u-stored-037.txt"), block: true))

The file now holds #cmd("81 BA F1 BB 40 7E 40 82 BA F2 BB 40 B0 40 83 15"), and
the read as IBM-037 returns the line that was written. The accepted values of
#cmd("fileEncoding") are #cmd("IBM-037"), #cmd("037"), #cmd("IBM-1047") and
#cmd("1047"). Any other value, for example #cmd("IBM-37"), is an error: mvsMF
answers 500 with the message #cmd("iconv_open() failed."), and it refuses the
request before it changes the file. The value #cmd("record") of
#cmd("X-IBM-Data-Type") is refused with 400. Any other data type than
#cmd("binary") and #cmd("record") is text. With #cmd("binary"), mvsMF ignores
#cmd("fileEncoding"), because it translates nothing.

mvsMF translates byte for byte, from the code page of the request to the one
of the file. It does not decode UTF-8. A character that UTF-8 writes with more
than one byte is translated byte by byte, so the result is not that character,
and mvsMF does not report it.

#note[*A defect* (mvsmf\#234): the translation tables map the byte #cmd("85") to
the EBCDIC line end, as they do for the line feed. A UTF-8 character with the
byte #cmd("85") in it, for example #cmd("Å") (the bytes #cmd("C3 85")), turns
into a line end in a text file. This applies to the UFS as well. A client that
sends such characters sends them as #cmd("binary").]

== Replacing a File Only if It Is Unchanged <ug-uss-etag>

#idx("ETag")#idx("If-Match")#idx("X-IBM-Return-Etag")
Two clients that write the same file overwrite each other without notice. The
ETag prevents it. When a GET request has the header
#cmd("X-IBM-Return-Etag: true"), mvsMF reads the file once more and returns a
checksum in the header #cmd("ETag"):

#screen(raw(read("../ex/ug-uss/u-etag-get.txt"), block: true))

The value has sixteen hexadecimal digits. The first eight are a CRC-32 of the
content of the file, and the last eight are its length in bytes. The file in
the session has 29 bytes, and the ETag ends in #cmd("0000001D"). A PUT request with the header #cmd("If-Match") writes only when
the ETag of the file is the one given. The sessions below use the shell
variable #var("ETAG"). Set it to the value of the header before:

```
ETAG=<value of the ETag header>
```

#screen(raw(read("../ex/ug-uss/u-etag-put.txt"), block: true))

The file has changed, so the ETag that the client holds is stale now. The same
request answers 412 and does not touch the file:

#screen(raw(read("../ex/ug-uss/u-etag-stale.txt"), block: true))

mvsMF checks the ETag before it opens the file for writing. The check
applies to PUT. POST and DELETE ignore #cmd("If-Match"). A file that does not
exist never matches, also with #cmd("If-Match: *"): the answer is 412. When the
PUT carries the header #cmd("X-IBM-Return-Etag: true") as well, the answer
holds the ETag of the new content.

== Errors <ug-uss-errors>

#idx("error", "UFS")#idx("404")#idx("file size")#idx("maximum file size")
A request that fails answers with a JSON error report (see the _mvsMF
Reference_). The fields are #cmd("rc"), #cmd("category"), #cmd("reason") and
#cmd("message"). For the failures that UFSD reports, #cmd("rc") is 8 and
#cmd("reason") is 1. The status, the #cmd("category") and the
#cmd("message") depend on what UFSD reported.

*Not found.* A file or directory that does not exist answers 404:

#screen(raw(read("../ex/ug-uss/u-notfound.txt"), block: true))

The message is #cmd("File or directory not found") and the category is 6. A
missing directory in the path of a read, write, create or delete gives the
same answer.

*Exists.* A POST for a name that is taken answers 400 with the category 4 and
the message #cmd("File or directory already exists"):

#screen(raw(read("../ex/ug-uss/u-exists.txt"), block: true))

*Not allowed.* A request that UFSD refuses because of the permissions or the
owner of a mount answers 500 with the category 4 and the message
#cmd("Permission denied"). It is the status and the category of a data set that
you may not open\; z/OSMF has no status 403. Where only an owner or the user
number 0 may act, the message is #cmd("Operation not permitted"), for example
when you delete an entry in a directory with the sticky bit and own neither
the entry nor the directory.
@ug-uss-permissions shows a refusal.

*No space.* When UFSD has no free block for a write, the answer is 500 with
the category 8 and the message #cmd("No space left on device"). The next
session writes 5,000,000 bytes into a file system that has less room than
that. The empty header #cmd("Expect:") keeps curl from sending
#cmd("Expect: 100-continue"):

#screen(raw(read("../ex/ug-uss/u-toolarge.txt"), block: true))

The request has already truncated the file, so it leaves the bytes that fitted
before the error. The listing shows how many:

#screen(raw(read("../ex/ug-uss/u-big-size.txt"), block: true))

The file #cmd("big.txt") holds 4,681,728 bytes, not 5,000,000. The write stopped
because no block was free, and that is what the 500 reports.

#idx("file system", "full")#idx("empty file, after a failed upload")#idx("incomplete file")
The file that is left behind can also be empty. The next sessions run on a file
system that is full. A new file is uploaded and refused, and the file is there
with no byte in it. After #cmd("big.txt") is deleted, the same upload goes
through:

#screen(raw(read("../ex/ug-uss/u-full-empty.txt"), block: true))

- *A file that exists is no proof of an upload.* After a 500 it is empty or
  incomplete, and mvsMF does not remove it. Check the status of every upload.
- *The old content of a file is gone.* It may not be possible to write it back
  while the file system is full.
- *Free space, then send the whole file again.* If you cannot, delete the
  incomplete file. That frees only the space that it holds itself.
- *With #cmd("If-Match"),* the #cmd("ETag") from before the failed upload no
  longer matches, and the next attempt answers 412. Read the file again for a
  new #cmd("ETag") (@ug-uss-etag).

UFSD 2.0 limits a single file only by the disk and to less than 4 GB, so a
write through mvsMF meets the limit of the request first. mvsMF reads the whole
body into memory. A file content of 16,777,216 bytes (16 MiB) or more is refused
with 413 and the message #cmd("The request body is too large"). When mvsMF
cannot get the storage for a smaller body, it answers 500. That is always so
from 6,291,456 bytes (6 MiB) on, because the C library hands out no larger block.
A body in JSON, as the create and the chtag requests send it, has at most
65,536 bytes.

== Deleting Files and Directories <ug-uss-delete>

#idx("file", "delete")#idx("directory", "delete")#idx("DELETE")#idx("recursive delete")#idx("X-IBM-Option")
A DELETE request removes a file. The answer is #cmd("204") without a body:

#screen(raw(read("../ex/ug-uss/u-delete.txt"), block: true))

A directory with entries is not removed by the same request. The answer is 400
with the message #cmd("Directory not empty"):

#screen(raw(read("../ex/ug-uss/u-delete-busy.txt"), block: true))

The header #cmd("X-IBM-Option: recursive") deletes the directory with everything
in it. The value is exactly #cmd("recursive"):

#screen(raw(read("../ex/ug-uss/u-delete-dir.txt"), block: true))

A successful recursive delete answers 204 without a body, as the delete of a
file does.

#idx("UFSD 2.1.0")#idx("Recursive delete needs UFSD 2.1.0 or later")
The recursive delete needs UFSD 2.1.0 or a later 2.x level. With UFSD 2.0.0 the
request answers 500 #cmd("Recursive delete needs UFSD 2.1.0 or later") for
every directory, an empty one included, and deletes nothing. A file, and an
empty directory without the header, can be deleted with UFSD 2.0.0.

The recursive delete has no confirmation and no undo. An empty directory needs
no header. A path that does not exist answers 404.

#idx("depth", "of a recursive delete")#idx("mount point", "below a deleted directory")
A recursive delete stops at the first entry it cannot remove. What it removed
before stays removed, and the directory in the request is not removed. It stops
in these places, among others:

- At an entry that the permissions do not let you remove, with 500 and
  #cmd("Permission denied") or #cmd("Operation not permitted")
  (@ug-uss-permissions).
- In a tree of more than 24 directory levels, the directory in the request
  counted, with 400
  #cmd("Directory tree is too deep for a recursive delete"). Delete a part of
  the tree further down first, then the rest.
- At a directory on which a file system is mounted, with 400
  #cmd("A file system is mounted below the directory"). Nothing on that file
  system is deleted.

The paths of the entries in the tree may be longer than the 255 characters that
the path of a request may have.

A directory that you may not read can still be removed when it is empty, with
the header or without it, if the permissions let you change the directory above
it. When it has entries, the recursive delete answers #cmd("Permission denied").

#idx("mount point", "delete")#idx("Unknown UFSD error")
A delete of a mount point itself, with the header or without it, answers 500
#cmd("Unknown UFSD error") and deletes nothing.

== Permissions <ug-uss-permissions>

#idx("permissions", "UFS")#idx("read-only mount")#idx("nobody")#idx("/etc/passwd")
#idx("Permission denied")#idx("Operation not permitted")
For each request mvsMF tells UFSD who the caller is: the user ID and the group
of the authenticated user. UFSD takes the user number and the group numbers of
that user ID from its files #cmd("/etc/passwd") and #cmd("/etc/group"). A user
ID without a line in #cmd("/etc/passwd") is #cmd("nobody"), with the number
65534, and nothing says so: that user gets only what the permissions allow to
#cmd("nobody"), which is usually what they allow to others. How to enter users
is in the _UFSD User's Guide_, section “Who a Program Is”.

UFSD then checks three things:

- A mount that is read-only (#cmd("MODE(RO)")) refuses every change with 400,
  the category 4 and the message #cmd("Read-only file system").
- A mount with an #cmd("OWNER()") accepts changes from that user ID only.
- Each file and directory has an owner, a group and permission bits, and they
  are checked for reading as well as for writing, as on Unix.

A refusal by the second or the third check answers 500 with the category 4 and
the message #cmd("Permission denied"), or #cmd("Operation not permitted") where
only an owner or the user number 0 may act. The next sessions show it with a
second user ID, in the variables #var("MVSMF_USER2") and #var("MVSMF_PASS2"),
that has no line in #cmd("/etc/passwd"). The first user made the directory
#cmd("/tmp/mvsmf-perm") without #cmd("mode"), so it is #cmd("rwxr-xr-x"), and
now makes a file in it that only the owner may read and write:

#screen(raw(read("../ex/ug-uss/u-perm-make.txt"), block: true))

The second user cannot read the file:

#screen(raw(read("../ex/ug-uss/u-perm-read.txt"), block: true))

Nor can the second user make a file in the directory of the first:

#screen(raw(read("../ex/ug-uss/u-perm-new.txt"), block: true))

A file that a user makes belongs to the user number of that user. A file that
exists keeps its owner when another user writes it. The root directory of a new
file system belongs to one user, and only that user and the user number 0 can
make files in it, until its permissions are changed. mvsMF cannot change them.
See the _UFSD User's Guide_, section “Permissions of Files and Directories”.
