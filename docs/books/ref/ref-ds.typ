#import "../bookmaster/bookmaster.typ": *

= Data Set Services <ref-ds>

#idx("data sets", "REST services")#idx("restfiles/ds")
This chapter lists every request that mvsMF answers below
#cmd("/zosmf/restfiles/ds"): the requests that list, read, write, create,
rename and delete data sets and PDS members. For each request it gives the
method, the path, the query parameters, the request headers, the body, the
response, and the statuses and error reports. The conventions that hold for all
services are in @ref-conv. The access that RAKF must give is in @ref-ds-auth,
and the operator messages that these requests write are in @ref-ds-msgs. The
_mvsMF User's Guide_ shows each task with a session.

mvsMF is a clone of the z/OSMF data set service. This chapter describes what
mvsMF 1.6.0 does.

#idx("two CPUs")#idx("CPUs, two")#idx("server", "stops answering")
#note[*A defect* (mvsmf\#709): Known limitation: on a system with two CPUs the
server can stop answering while several data set requests run in parallel. The
cause is a defect in MVS 3.8j, not in mvsMF: with two CPUs, MVS can lose track
of a task that is ready to run. 1.4.1 behaves the same way. To avoid it, run
the system with one CPU; in the tests run so far it did not happen there.]

== Request Summary <ref-ds-sum>

#tab(caption: [Data set requests])[
  #table(columns: (0.7in, 2.45in, 1fr),
    [Method], [Path], [Function],
    [GET], [#cmd("/zosmf/restfiles/ds")], [List data sets (@ref-ds-list).],
    [GET], [#cmd("/zosmf/restfiles/ds/{dataset-name}/member")],
      [List the members of a PDS (@ref-ds-members).],
    [GET], [#cmd("/zosmf/restfiles/ds/{dataset-name}")],
      [Read a sequential data set (@ref-ds-read).],
    [GET], [#cmd("/zosmf/restfiles/ds/{dataset-name}({member-name})")],
      [Read a PDS member (@ref-ds-read).],
    [PUT], [#cmd("/zosmf/restfiles/ds/{dataset-name}")],
      [Replace the content of a sequential data set (@ref-ds-write), or rename
      a data set when the body is a rename request (@ref-ds-rename).],
    [PUT], [#cmd("/zosmf/restfiles/ds/{dataset-name}({member-name})")],
      [Replace or create a PDS member (@ref-ds-write), or rename a member
      (@ref-ds-rename).],
    [POST], [#cmd("/zosmf/restfiles/ds/{dataset-name}")],
      [Create a data set or a PDS (@ref-ds-create).],
    [DELETE], [#cmd("/zosmf/restfiles/ds/{dataset-name}")],
      [Delete a data set (@ref-ds-delete).],
    [DELETE], [#cmd("/zosmf/restfiles/ds/{dataset-name}({member-name})")],
      [Delete a PDS member (@ref-ds-delete).],
  )
]

No other method and path pair is routed. A request for one of the nine paths
with a method that the path does not offer (a POST to a member, a PUT to the
member list) gets #cmd("405") with the report #cmd("Http method POST is not supported by this URL") (category 6, rc 4, reason 7). A request that matches
none of the paths (a GET below #cmd("/member")) gets #cmd("404") with the
report #cmd("Not Found") (category 6, rc 4, reason 7). An HTTP method that
mvsMF does not know at all gets #cmd("405") with no body.

Seven of the paths also exist with a volume serial in front of the data set
name (@ref-ds-volume).

== Addressing by Volume Serial <ref-ds-volume>

#idx("volume serial")#idx("-(VOLSER)")
The seven paths have the form
#cmd("/zosmf/restfiles/ds/-(VOLSER)/{dataset-name}"). They are GET, PUT and
DELETE of a data set, the member list, and GET, PUT and DELETE of a member. The
create request has no such path. A rename takes the prefix too:
the volume applies to the data set that exists, which is the old name of a data
set rename and the library of a member rename.

mvsMF reaches a data set through the catalog only. The volume serial is
therefore a check and not another way to the data. The request is served as the
cataloged form when the catalog entry of the data set is on that volume. The
check comes after the check of the access (@ref-ds-auth), so the answer does not
tell a caller without access where a data set lives. A refused request reads,
writes and deletes nothing.

#tab(caption: [Answers to a request with a volume serial])[
  #table(columns: (0.6in, 0.6in, 1.9in, 1fr),
    [Status], [Reason], [Message], [Cause],
    [any], [], [], [The catalog entry is on that volume: the answer of the cataloged form.],
    [404], [13], [#cmd("Dataset not found on the requested volume")], [The data set is cataloged, but on another volume.],
    [404], [4], [#cmd("Dataset not found")], [The catalog has no entry for the name: the answer of the route without a volume. A data set that is on a volume but not in the catalog cannot be reached.],
    [400], [1], [#cmd("Invalid volume serial")], [The volume serial is empty, longer than six characters, or has a character other than a letter, a digit, #cmd("$"), #cmd("#") or #cmd("@").],
  )
]

The category is 6 and the rc is 8 in the three reports. A volume serial that
no volume carries is the same case as a wrong one and gets reason 13. The volume serial is
folded to upper case. The catalog lookup returns one volume serial, and the path
is compared with that one: a request that names any other volume of a
multi-volume data set gets reason 13. The query parameter #cmd("volser") of the
list (@ref-ds-list) has nothing to do with the volume serial in the path.

A path with a volume serial that matches the catalog entry goes on to the check
of the next section.

*Change from mvsMF 1.3.0:* a path with a volume serial was not routed and got
#cmd("404") with the report #cmd("Not Found") (@ref-ds-sum). It is served as
this section says now.

== A Volume That Is Not Mounted <ref-ds-mounted>

#idx("volume", "not mounted")#idx("offline volume")#idx("mount")
#idx("IEF238D")#idx("server", "waits for a mount")
Before mvsMF opens, deletes or renames a cataloged data set, and before it
submits a job from one, it looks for every volume of the catalog entry. This
applies to data sets and members, with and without a volume serial in the path.
If a volume is not mounted, the request is refused. This check comes with mvsMF
1.6.0.

#tab(caption: [Answers when a volume is not mounted])[
  #table(columns: (1.6fr, 0.5in, 0.5in, 0.55in),
    [Request], [Status], [Cat/rc], [Reason],
    [A request for a data set or a member], [500], [6/8], [18],
    [A submit from a data set (@ref-jobs-submiterr)], [500], [6/8], [17],
  )
]

The message is #cmd("A volume of the data set is not mounted"). Nothing is
changed, and nothing is written to the console. When the operator has mounted
the volume or varied it online, the client can send the request again.

A disk that was just varied online needs nothing more. Before mvsMF reports a
disk as not mounted, it allocates the data set once without allowing a mount,
frees it, and looks again.

- A data set on more than one volume needs all of them.
- The check comes after the check of the access (@ref-ds-auth), so a caller
  without access gets the usual refusal and learns nothing about the volume.
- The body of a refused write is read up to 1 MB and thrown away before the
  answer. With a longer body the client can see the connection reset instead of
  the #cmd("500").
- A volume that is taken offline between this check and the open is not caught.

#idx("tape")#idx("restriction", "data set on tape")
#note[*A restriction*: mvsMF 1.6.0 refuses every data set that is cataloged on
tape, also when the tape is mounted. The message then says that a volume is not
mounted, although it is. Use a batch job for such a data set.]

The list of data sets does not refuse such an entry (@ref-ds-list). A level
above the name lists it with its volume serial, but without its attributes:
#cmd("dev") is #cmd("????"), and the record format and the organization are
empty. A #cmd("dslevel") that is the full name of the data set does not list
it.

#note[*mvsMF 1.5.0* does not make this check. There such a request can wait
until the operator replies to the mount message, and the server answers no other
request until then.]

== Names and Case <ref-ds-names>

#idx("data set name")#idx("member name")#idx("case")
HTTPD percent-decodes the path once before it is matched. A client may send the
parentheses of a member name as #cmd("%28") and #cmd("%29"). The value of
#var("dataset-name") ends at a slash and at a parenthesis.

mvsMF folds a data set name, a member name and the value of #cmd("dslevel") to
upper case before it asks RAKF and before it looks at the catalog. The names in
the body of a rename request and the field #cmd("like") of a create request are
folded in the same way.

#idx("name rules")#idx("invalid character")
The folded name must be an MVS name. mvsMF checks it before it asks RAKF and
before it looks at the catalog. A name of another form answers #cmd("400").

#tab(caption: [Name rules])[
  #table(columns: (1.2in, 1fr, 1.5in),
    [Value], [Rule], [Message of the #cmd("400")],
    [Data set name], [At most 44 characters. One or more qualifiers, separated
      by periods. A qualifier has 1 to 8 characters: the first is a letter or
      #cmd("$ # @"), the others are letters, digits, #cmd("$ # @") or
      #cmd("-").], [#cmd("Dataset name contains an invalid character")],
    [Member name], [1 to 8 characters: the first is a letter or #cmd("$ # @"),
      the others are letters, digits, #cmd("$ # @") or #cmd("{").],
      [#cmd("Member name contains an invalid character")],
    [#cmd("dslevel")], [A pattern, not a name: letters, digits, #cmd("$ # @"),
      #cmd("-"), periods, #cmd("*"), #cmd("?") and #cmd("%"). The rules for
      qualifiers do not apply.],
      [#cmd("Dataset level contains an invalid character")],
  )
]

The report of a name in the path or in #cmd("dslevel") has category 6, rc 8,
reason 1. The member list takes
#cmd("*") and #cmd("%") in its parameter #cmd("pattern"), and #cmd("start") is a
name without wildcards. _Change from mvsMF 1.4.1:_ a data set name with a
qualifier of more than 8 characters answered #cmd("404") or #cmd("500") before.

#tab(caption: [Name limits])[
  #table(columns: (1.6in, 0.6in, 1fr),
    [Name], [Limit], [Answer for a longer name],
    [Data set name, #cmd("dslevel")], [44], [#cmd("400"), category 6, rc 8, reason 1, #cmd("Dataset name is too long") (for #cmd("dslevel"): #cmd("Dataset level is too long")).],
    [Member name], [8], [#cmd("400"), reason 1, #cmd("Member name is too long").],
    [Member pattern], [44], [#cmd("400"), reason 9, #cmd("Member pattern is too long") (a pattern of 45 characters or more).],
  )
]

== Headers and Common Response Fields <ref-ds-common>

#idx("headers", "request")#idx("headers", "response")
All requests need the user that HTTPD has authenticated. A request with no
resolved user gets #cmd("401") with no body. The data set services read these
request headers:

#tab(caption: [Request headers of the data set services])[
  #table(columns: (1.7in, 1fr),
    [Header], [Used by],
    [#cmd("X-IBM-Max-Items")], [The two lists (@ref-ds-list, @ref-ds-members).],
    [#cmd("X-IBM-Attributes")], [The member list (@ref-ds-members).],
    [#cmd("X-IBM-Data-Type")], [Read and write (@ref-ds-type).],
    [#cmd("X-IBM-Return-Etag")], [Read and write (@ref-ds-etag).],
    [#cmd("If-None-Match")], [Read (@ref-ds-etag).],
    [#cmd("If-Match")], [Write (@ref-ds-etag).],
    [#cmd("Content-Type")], [A value that contains #cmd("application/json") makes a PUT a rename request (@ref-ds-rename).],
    [#cmd("Content-Length"), #cmd("Transfer-Encoding")], [Write: one of the two is required (@ref-ds-write).],
  )
]

mvsMF does not need #cmd("X-CSRF-ZOSMF-HEADER") and does not read it.
#cmd("X-IBM-Attributes") is read by the member list only.

Every response carries #cmd("Cache-Control: no-store"), #cmd("Pragma: no-cache"),
#cmd("X-Content-Type-Options: nosniff") and #cmd("Content-Language: en"). A
response to a request with an #cmd("Authorization") header also carries the
session cookie when HTTPD has a token for the user.

The framing of a reply depends on the request. A reply that reads (a list, a
member list, a read) has no #cmd("Content-Length")\; HTTPD sends it in chunks.
The success of a create is #cmd("201") with the content type
#cmd("application/json") and no body; it is chunked and has no
#cmd("Content-Length"). The success of a write, a delete and a rename is
#cmd("204") with the content type #cmd("application/json") and no
#cmd("Content-Length"). The answer #cmd("304") has neither #cmd("Content-Type")
nor #cmd("Content-Length"). An error report has the content type
#cmd("application/json") and a #cmd("Content-Length").

== List Data Sets <ref-ds-list>

#idx("list", "data sets")#idx("dslevel")#idx("catalog", "listing")
#cmd("GET /zosmf/restfiles/ds?dslevel=LEVEL")

The request lists the cataloged non-VSAM data sets that match a level. mvsMF
makes no RAKF check for this request (@ref-ds-auth).

#tab(caption: [Query parameters and header of the data set list])[
  #table(columns: (1.35in, 1fr),
    [Name], [Meaning],
    [#cmd("dslevel")], [The level or pattern (@ref-ds-level). More than 44
      characters gives #cmd("400") (@ref-ds-names).],
    [#cmd("start")], [A data set name. The list begins with this name if it
      exists, or with the next name in the order of the list. Trailing blanks
      are dropped and the value is folded to upper case. A value longer than 44
      characters is cut, and the list then begins after the cut name instead of
      at it.],
    [#cmd("volser")], [Read and ignored. The list is not restricted to a
      volume.],
    [#cmd("X-IBM-Max-Items")], [Header. The largest number of items to
      return. 0, no value, or a value that is not a number means no limit.],
  )
]

=== The Level <ref-ds-level>

#idx("dslevel", "wildcards")
The level may hold the characters of @ref-ds-names. Another character answers
#cmd("400") with #cmd("Dataset level contains an invalid character"). Some of
these characters are wildcards:

#tab(caption: [Wildcards in #cmd("dslevel")])[
  #table(columns: (0.9in, 1fr),
    [Character], [Stands for],
    [#cmd("*"), #cmd("**")], [A run of characters, across qualifiers: none or
      more at the end of the level, at least one when more of the level
      follows.],
    [#cmd("%"), #cmd("?")], [Exactly one character. It may be the period between
      two qualifiers.],
  )
]

#cmd("SYS1.MACLI%") lists #cmd("SYS1.MACLIB")\; #cmd("SYS1.MACLIB%") does not.
#cmd("USER.TEST%DATA") lists #cmd("USER.TEST.DATA"). In a URL, #cmd("%") is
written #cmd("%25"): #cmd("dslevel=SYS1.MACLI%25"). _Change from mvsMF 1.4.2:_
#cmd("%") was not a wildcard, and a level that held it gave an empty list.

The catalog is searched below the qualifiers in front of the first wildcard. A
level with a wildcard in its first qualifier (#cmd("SYS%.MACLIB"),
#cmd("SYS*")) has none, and answers #cmd("200") with an empty list. The
level #cmd("HLQ.**") gives the same list as the bare level #cmd("HLQ"). A level
with a dot and no wildcard lists the data set of exactly that name, if it is
cataloged and mvsMF can read its entry on the volume, and every data set below
it (@ref-ds-mounted).

=== The Response <ref-ds-list-resp>

The list is sorted by name in EBCDIC order, and the page is cut from the sorted
list. The status is #cmd("200"), also when #cmd("X-IBM-Max-Items") cut the
list and when nothing matches. The body is a JSON object:

#tab(caption: [Fields of the data set list])[
  #table(columns: (1.35in, 0.9in, 1fr),
    [Field], [Type], [Value],
    [#cmd("items")], [array], [One object for each data set (below). The array is empty when nothing matches.],
    [#cmd("returnedRows")], [number], [The number of objects in #cmd("items").],
    [#cmd("moreRows")], [boolean], [Present, with the value #cmd("true"), only when more data sets follow the page. Absent otherwise.],
    [#cmd("JSONversion")], [number], [Always #cmd("1").],
  )
]

mvsMF does not send #cmd("totalRows").

#idx("list", "incomplete")#idx("catalog", "1453 entries")
#note[*A defect* (mvsmf\#673): the list of a level with more than 1453 catalog
entries can be incomplete, and the response does not say so. All entry types
count: data sets, VSAM clusters, GDG bases and aliases. So the list can be short
also with fewer than 1453 data sets under the level.]

#tab(caption: [Fields of an item, in the order mvsMF writes them])[
  #table(columns: (0.85in, 1fr),
    [Field], [Value (all are strings)],
    [#cmd("dsname")], [The data set name.],
    [#cmd("blksz")], [The block size.],
    [#cmd("catnm")], [Always the empty string.],
    [#cmd("cdate")], [The creation date as #cmd("YYYY/MM/DD").],
    [#cmd("dev")], [The device type of the volume, named from the track capacity in bytes
      that its format-4 DSCB reports: 13165 gives #cmd("3330"), 19254 gives #cmd("3350"),
      36000 gives #cmd("3375"), 47968 gives #cmd("3380"), 58786 gives #cmd("3390").
      Any other capacity, and a volume whose format-4 DSCB cannot be read, give
      #cmd("????"): mvsMF does not guess a device. The number of tracks per
      cylinder does not decide it, because a 3380 and a 3390 both have 15.
      Before 1.4.0 the name came from that number, and a 3380 was listed as
      #cmd("3390").],
    [#cmd("dsntp")], [#cmd("PDS") for organization #cmd("PO"), #cmd("BASIC") for #cmd("PS"), #cmd("UNKNOWN") for any other.],
    [#cmd("dsorg")], [The data set organization.],
    [#cmd("edate")], [Always #cmd("***None***").],
    [#cmd("extx")], [The number of extents of the data set on its volume, all of them.],
    [#cmd("lrecl")], [The logical record length.],
    [#cmd("migr")], [Always #cmd("NO").],
    [#cmd("mvol")], [Always #cmd("N").],
    [#cmd("ovf")], [Always #cmd("NO").],
    [#cmd("rdate")], [The reference date as #cmd("YYYY/MM/DD").],
    [#cmd("recfm")], [The record format, for example #cmd("FB").],
    [#cmd("sizex")], [The number of allocated tracks, whatever the value of #cmd("spacu") is. The sum covers every extent. The disk label holds three extents of a data set, and a data set with more has the rest in a further label on the volume, which mvsMF reads. If mvsMF cannot read it, the value is the string #cmd("?").],
    [#cmd("spacu")], [#cmd("CYLINDERS") or #cmd("TRACKS"), the unit of the allocation.],
    [#cmd("used")], [The share of the allocated tracks that the data set uses, in percent. The count goes up to the track that holds the last block written, so a new data set that is empty already uses one track. The value is #cmd("?") whenever #cmd("sizex") is #cmd("?"), and 0 when no track is allocated.],
    [#cmd("vol")], [The volume serial.],
    [#cmd("vols")], [The volume serials.],
  )
]

#idx("device type", "data set list")

=== Errors <ref-ds-list-err>

The list has two error answers. A level of more than 44 characters answers
#cmd("400") with reason 1. A storage shortage while the list is built answers
#cmd("500") with the report #cmd("Storage for the list could not be obtained")
(category 7, rc 16, reason 0) and writes #cmd("MVSMF006E") (@ref-ds-msgs). A
level that matches nothing is a #cmd("200") with an empty #cmd("items").

*Change from mvsMF 1.3.0:* a storage shortage answered #cmd("200") with an
empty list. It answers #cmd("500") now.

=== Lists Take Turns <ref-ds-list-turns>

#idx("lock", "data set list")#idx("list", "parallel requests")
#idx("MVSMF915I")#idx("MVSMF916W")
mvsMF runs the catalog search of one data set list at a time in a server. The
search has IDCAMS write the catalog entries into a temporary data set, and two
searches must not use the same one. The search takes an exclusive lock, an ENQ
with the resource name #cmd("MVSMF.LISTDS") and the scope of the job step, and
gives it up when the search is done.

- A list that arrives while another search runs waits for it and is then
  served. No list is refused. The wait has no limit in mvsMF.
- The lock covers the catalog search only. The answer is sent after the lock is
  released.
- #cmd("GET /zosmf/test?fn=listds") (@ref-test-listds), which only a
  development build has, takes the same lock. The
  list of members (@ref-ds-members) and the other requests do not.
- The status and the body of a list are the same with or without a wait.
- When a list abends while it holds the lock, the recovery releases it and
  writes MVSMF915I. When that release abends in turn, the recovery writes
  MVSMF916W, and every later list waits (@apx-messages).

*Change from mvsMF 1.3.0:* the lists did not take turns. With the C library
that mvsMF 1.4.0 is built against, two lists that ran at the same time could
use the same temporary data set. One of them then abended with S213-04, and the
client got status 500 with the message MVSMF901E on the console.

== List the Members of a PDS <ref-ds-members>

#idx("list", "members")#idx("member list")#idx("pattern, member")
#cmd("GET /zosmf/restfiles/ds/{dataset-name}/member")

The request needs READ access to the library (@ref-ds-auth).

#tab(caption: [Query parameters and header of the member list])[
  #table(columns: (1.35in, 1fr),
    [Name], [Meaning],
    [#cmd("start")], [A member name. The list begins with this name if it
      exists, or with the next name in directory order. Trailing blanks are
      dropped and the value is folded to upper case. A value longer than 8
      characters is cut, and the list then begins after the cut name instead of
      at it.],
    [#cmd("pattern")], [A pattern. #cmd("*") stands for any run of characters,
      also none, and #cmd("%") for exactly one character. 45 or more
      characters give #cmd("400"), reason 9.],
    [#cmd("X-IBM-Max-Items")], [Header. The largest number of items to return.
      0, no value, or a value that is not a number means no limit.],
    [#cmd("X-IBM-Attributes")], [Header. The value #cmd("base"), in any case,
      alone or followed by a comma and more text (#cmd("base,total")), adds the
      ISPF statistics of the member to its item. Any other value,
      #cmd("member") included, and no header give the member name alone. The
      option #cmd("total") is not implemented: the body has no
      #cmd("totalRows").],
  )
]

The directory is read in its own order, which is the EBCDIC order of the names.
mvsMF writes the list while it reads the directory, and it looks one matching
member past the end of the page to know whether more follow. The body has the
fields #cmd("items"), #cmd("returnedRows"), #cmd("moreRows") and
#cmd("JSONversion") of @ref-ds-list-resp, with the same rules. Each item is an
object. Without the header it has one field:

#tab(caption: [Item of the member list])[
  #table(columns: (1.35in, 1fr),
    [Field], [Value],
    [#cmd("member")], [The member name. A quotation mark is written as
      #cmd("\\\""), a backslash as #cmd("\\\\"). Every other character that is
      not a printable ASCII character (below U+0020 or above U+007E) is written as
      a #cmd("\\u00XX") escape that names its code point, as the client sees it
      after the translation of the response (@ref-conv-json). A
      member name made of letters, digits, #cmd("@"), #cmd("#") and #cmd("$") is
      not changed.],
  )
]

With #cmd("X-IBM-Attributes: base") an item of a member that has ISPF
statistics carries these fields as well, after #cmd("member"), in this order:

#tab(caption: [ISPF statistics in an item of the member list])[
  #table(columns: (1.35in, 1fr),
    [Field], [Value],
    [#cmd("vers"), #cmd("mod")], [Version and modification level, numbers.],
    [#cmd("c4date"), #cmd("m4date")], [The creation date and the date of the
      last change, as a string #cmd("yyyy/mm/dd").],
    [#cmd("cnorc"), #cmd("inorc"), #cmd("mnorc")], [The current and the initial
      number of records and the number of modified records, numbers.],
    [#cmd("mtime"), #cmd("msec")], [The time of the last change, the strings
      #cmd("hh:mm") and #cmd("ss").],
    [#cmd("user")], [The userid of the last change, escaped like a member name.],
    [#cmd("sclm")], [#cmd("\"Y\"") if the member was last edited under SCLM,
      otherwise #cmd("\"N\"").],
  )
]

The statistics are read from the user data of the directory entry. A member
without them is listed with #cmd("member") alone, with the same status and no
error: a member of a load library, a member whose user data another tool wrote,
a member stowed without user data, and a member with the extended 40-byte
statistics, which mvsMF does not decode. Each field is checked, so user data
that only has the length of the statistics is not reported as statistics. The
list, its order and the paging (@ref-ds-members) do not depend on the header.

*Change from mvsMF 1.4.0:* the header was ignored and every item had the member
name alone.

mvsMF checks in this order: the length of the names, READ access, the length of
the pattern, and the data set. A data set that is not cataloged answers
#cmd("404") (category 6, rc 8, reason 4, #cmd("Dataset not found")). A data set
that is not partitioned answers #cmd("400") (reason 1). A directory that cannot
be opened after these checks answers #cmd("404") with the same message in
category 7 (category 7, rc 8, reason 4).

== Read a Data Set or a Member <ref-ds-read>

#idx("read", "data set")#idx("read", "member")
#cmd("GET /zosmf/restfiles/ds/{dataset-name}")

#cmd("GET /zosmf/restfiles/ds/{dataset-name}({member-name})")

Both requests need READ access, a member request on the library
(@ref-ds-auth). The data type header chooses how the records are sent
(@ref-ds-type). The ETag headers are in @ref-ds-etag.

mvsMF checks in this order: the length of the names (#cmd("400")), READ access
(#cmd("500"), @ref-ds-denied), the volume serial of the path if there is one
(@ref-ds-volume), whether the volumes of the data set are mounted (#cmd("500"),
reason 18, @ref-ds-mounted), for a sequential request whether the data set is
a PDS (#cmd("400"), reason 1, #cmd("Dataset is a partitioned dataset (PDS). Use /ds/{dataset-name}({member-name}) to access members")),
the data type header (#cmd("500"), @ref-ds-type), the ETag headers
(@ref-ds-etag), and then the open and the read.

An open that fails is explained by looking at the catalog:

#tab(caption: [Statuses of a failed open])[
  #table(columns: (0.6in, 0.45in, 2.0in, 1fr),
    [Status], [Reason], [Report], [Cause],
    [404], [4], [#cmd("Dataset not found")], [The name is not in the catalog.],
    [404], [5], [#cmd("PDS member not found")], [The library has no such member.],
    [400], [1], [#cmd("Dataset is not partitioned (use the dataset endpoint instead)")], [A member request for a data set that is not a PDS.],
    [500], [0], [#cmd("Storage for the list could not be obtained") (category 7, rc 16)], [The check for the member found no storage. Writes #cmd("MVSMF006E").],
    [500], [3], [#cmd("Cannot open dataset") or #cmd("Cannot open dataset member")], [Any other failure of the open.],
  )
]

#note[*A defect* (mvsmf\#715): while another job holds a library exclusively
(#cmd("DISP=OLD")), a read of a member answers #cmd("404"), reason 5, also when
the member is there.]

*Change from mvsMF 1.3.0:* a storage shortage in this check answered
#cmd("404"), #cmd("PDS member not found"). It answers #cmd("500") now.

The response is #cmd("200"). The content type and the body depend on the data
type (@ref-ds-type). When the read meets an I/O error after the status has gone
out, mvsMF writes #cmd("MVSMF106E") and aborts the response. When the handler
abends after the status has gone out, for example on a block that libc370 cannot make sense of, mvsMF writes #cmd("MVSMF901E") and
#cmd("MVSMF902W") and aborts the response in the same way. To abort means that
mvsMF closes the connection in the middle of the body, without the last chunk
and without keep-alive. The client sees a failed transfer (curl exits with 18)
and never a #cmd("200") that ends cleanly. The records sent before the failure
are valid, and the rest is missing. Before 1.4.1 an abend left the last chunk
in place, so the body looked complete.

== The Data Type Header <ref-ds-type>

#idx("X-IBM-Data-Type")#idx("binary")#idx("record mode")#idx("codepage")
#idx("IBM-037")#idx("IBM-1047")#idx("fileEncoding")
The request header #cmd("X-IBM-Data-Type") chooses the type of the transfer and,
for text, the code page. The text before the first semicolon is the type:
#cmd("text"), #cmd("binary") or #cmd("record"), in any case. Any other value,
and no header, means text. The type must be the whole text before the
semicolon: a blank around the word makes it text.

#tab(caption: [Data types])[
  #table(columns: (0.8in, 1.5in, 1fr),
    [Type], [Content type of a read], [Transfer],
    [#cmd("text")], [#cmd("text/plain")], [Read: one line for each record, translated from EBCDIC to ASCII with the chosen table. For F and FB records the trailing blanks are removed first, and each line ends with a line feed. Records of other formats keep their blanks. Write: see @ref-ds-write.],
    [#cmd("binary")], [#cmd("application/octet-stream")], [Read: the records as they are, one after another, with no separator and no translation. Write: the bytes are cut into records (@ref-ds-write).],
    [#cmd("record")], [#cmd("application/octet-stream")], [Read: each record is preceded by four bytes, a big-endian binary length. A read is possible for the record formats F and FB only. A data set or member of the format V, VB, VS or VBS is refused (@ref-ds-record). Write: refused with #cmd("400") (@ref-ds-refused). Use #cmd("text") or #cmd("binary").],
  )
]

For text, the parameter #cmd("fileEncoding=NAME") after a semicolon chooses the
table. The name of the parameter is not case sensitive. mvsMF does not trim
blanks, so #cmd("text; fileEncoding=IBM-1047") has no encoding and means the
default.

#tab(caption: [Values of fileEncoding])[
  #table(columns: (1.8in, 1fr),
    [Value], [Table],
    [#cmd("IBM-037"), #cmd("037")], [CP037.],
    [#cmd("IBM-1047"), #cmd("1047")], [IBM-1047.],
    [no parameter, #cmd("fileEncoding=") with no value, another parameter], [CP037, the default for data sets.],
    [any other value], [Error. #cmd("500"), category 16, rc 121, reason -1037303780, #cmd("iconv_open() failed."), with the detail #cmd("Unsupported encoding in X-IBM-Data-Type 'VALUE': IBM-037 and IBM-1047 are supported."). VALUE is cut at 64 characters.],
  )
]

The values of the encoding are not case sensitive. CP037 and IBM-1047 give
different bytes for some characters, among them #cmd("[") #cmd("]") and
#cmd("^"). For #cmd("binary") and #cmd("record") the encoding is not looked at,
so a value after the semicolon is not checked. A request with an encoding that
is refused ends before the data set is opened for output, so nothing is
truncated.

=== Record Mode and Variable Records <ref-ds-record>

#idx("record mode")#idx("RECFM=V")
A read with the type #cmd("record") of a data set or a member with the record
format V, VB, VS or VBS answers #cmd("400") with category 6, return code 8 and
reason code 12, and the message #cmd("Record mode (X-IBM-Data-Type: record) is not supported for RECFM=V data sets; use X-IBM-Data-Type: binary or text").
mvsMF checks this before the headers go out and before the first record is
read, so no data is sent. Before 1.4.0 such a
read answered #cmd("200") with chunks of the length LRECL that ran across the
record boundaries, each with a length prefix that matched no record. Text and
binary reads of the same data set are not affected, and neither are the formats
F and FB. A record mode for variable records is not available yet.

A write with the type #cmd("record") is refused for every record format, on a
data set and on a member (@ref-ds-refused). So the body of a read in record mode
cannot be sent back as it is. To copy the records of an F or FB data set without
translation, read and write them with the type #cmd("binary").

=== The End of a Sequential Data Set <ref-ds-eod>

#idx("end of data")#idx("blocks per track")#idx("3380")
A binary or record read of a sequential data set, and the ETag of a sequential
data set (@ref-ds-etag), stop at the last record that the VTOC reports. mvsMF
estimates the number of records from the last-used track and block, the blocks
per track of the device, and the number of records in a block. It makes the
estimate for fixed-block (FB) data sets without keys. The blocks per track follow
the device of the volume: bytes on a 3350, and cells of 32 bytes on a 3380. For
any other record format, and for a device that mvsMF does not know (a 3390 is
not known), there is no estimate and the read goes to the end of the data set.
A text read has no estimate. A member read has none either and goes to the end
of the member.

*Change from mvsMF 1.3.0:* the estimate used one byte formula for every device.
On a 3380 it put 15 blocks of 3120 bytes on a track where 13 fit, so a data set
of 26 blocks counted as 28.

== Write a Data Set or a Member <ref-ds-write>

#idx("write", "data set")#idx("write", "member")#idx("replace")
#cmd("PUT /zosmf/restfiles/ds/{dataset-name}")

#cmd("PUT /zosmf/restfiles/ds/{dataset-name}({member-name})")

The request replaces the content of an existing sequential data set, and it
replaces or creates a member of an existing PDS. It needs UPDATE access, a
member request on the library (@ref-ds-auth). The data set must exist: mvsMF
does not allocate a data set for a PUT (@ref-ds-create). A request whose
#cmd("Content-Type") contains #cmd("application/json") is not a write but a
rename (@ref-ds-rename).

The request headers are #cmd("X-IBM-Data-Type") (@ref-ds-type), #cmd("If-Match")
and #cmd("X-IBM-Return-Etag") (@ref-ds-etag), and one of
#cmd("Content-Length") and #cmd("Transfer-Encoding: chunked"). With neither,
the answer is #cmd("400") (reason 1, #cmd("Missing Content-Length or Transfer-Encoding header")).

mvsMF checks a sequential write in this order: the length of the name
(#cmd("400")), the JSON type (rename), UPDATE access (#cmd("500")), the volume
serial of the path if there is one (@ref-ds-volume), whether the volumes of the
data set are mounted (#cmd("500"), reason 18, @ref-ds-mounted), whether the data
set is a
PDS (#cmd("400"), reason 1), whether it is a direct access data set
(#cmd("400"), reason 17), the data type header (#cmd("500")), record mode
(#cmd("400"), reason 16), the length header (#cmd("400")), whether the data set
exists (#cmd("404"), reason 4), the write lock (#cmd("503") or #cmd("500"),
@ref-ds-lock), #cmd("If-Match") (#cmd("412")), and then the body.

A member write checks the length of the names, the JSON type, UPDATE access,
the volume serial, whether the volumes of the library are mounted
(#cmd("500"), reason 18), the length header, the data type header, record mode
(#cmd("400"), reason 16), whether the library is cataloged (#cmd("404"),
reason 4), the write lock, #cmd("If-Match"), and then the body.

=== Refused Writes <ref-ds-refused>

#idx("write", "refused")#idx("record mode", "write")#idx("DSORG=DA")
#idx("DSORG=DAU")#idx("direct access data set")
mvsMF refuses two kinds of write. Both are answered #cmd("400") with category 6
and return code 8. The data set or member is not changed, and no member is
created. Nothing is written to the console.

#tab(caption: [Writes that mvsMF refuses])[
  #table(columns: (1.6in, 0.5in, 1fr),
    [Write], [Reason], [Message],
    [The data type #cmd("record"), on a data set or a member], [16],
      [#cmd("Record mode (X-IBM-Data-Type: record) is not supported for writing; use X-IBM-Data-Type: binary or text")],
    [A data set of the organization #cmd("DA") or #cmd("DAU"), with any data type], [17],
      [#cmd("Writing to a direct access data set (DSORG=DA) is not supported")],
  )
]

Both refusals come after the check of the access, so a caller without UPDATE
access gets the answer of a refusal (@ref-ds-denied) and learns nothing about
the data set. They come before the write lock and before the data set is opened.
The refusal of record mode also comes before the check that the data set is
cataloged, and before #cmd("If-Match"). So a #cmd("PUT") with the type #cmd("record") to a name that
is not cataloged answers #cmd("400"), reason 16, not #cmd("404"), and with an
#cmd("If-Match") that no longer matches it answers #cmd("400"), not
#cmd("412"). On a path with a volume serial, the check of the volume serial
comes first (@ref-ds-volume). So does the check that the volumes are mounted
(@ref-ds-mounted).

Before it answers, mvsMF reads a body of up to 1 MB to its end. With a longer
body the client can see the connection reset instead of the #cmd("400")
(@ref-conv-limits).

Reason 17 is an answer of the data set path only. A write to a member path of a
data set that is not partitioned, sequential or direct access, answers
#cmd("500") (reason 3, #cmd("Cannot open dataset member for writing")), and the
data set is not changed. A read of such a member path answers #cmd("400")
(@ref-ds-read).

*Change from mvsMF 1.5.0:* both writes were accepted. A write in record mode
answered #cmd("204") and stored something else than was sent, or answered
#cmd("500") and left the data set empty. A write to a direct access data set
replaced its records and answered #cmd("204")\; with a body that did not fit,
it wrote a part of the body and answered #cmd("500").

=== The Body <ref-ds-write-body>

The records come from the body. mvsMF opens the data set for output when the
first record is complete, not before. From that moment on the old content is
gone. mvsMF does not stage the new content, so a request that fails after the
first record leaves the part that was written.

#tab(caption: [How the body becomes records])[
  #table(columns: (0.8in, 1fr),
    [Type], [Rule],
    [text], [A line feed, a carriage return, or a carriage return and a line
      feed ends a record. A blank line is a record. A last line with no line
      end is a record. A body that ends with a line end adds no empty record.
      The bytes are translated from ASCII to EBCDIC with the chosen table. A
      line that is longer than the record is cut: to LRECL for F, to LRECL minus
      4 for V, to LRECL minus 8 for a spanned data set (see below), to BLKSIZE
      for U.],
    [binary], [The bytes are cut into records of LRECL bytes, with no
      translation. For V each record gets its four-byte record descriptor. On a
      spanned data set (see below) the records hold LRECL minus 8 bytes. A
      last record that is not full is filled with X'00' to the full length. The
      write of a sequential data set does not fill a record of format U. The
      write of a member does.],
  )
]

An empty body empties the data set or the member. A data set whose record
length is 0 answers #cmd("500") (reason 3, #cmd("Dataset has zero record length")).
When a line was cut, mvsMF writes the body and then answers #cmd("500")
(reason 3, #cmd("Record truncated to the record length of the data set")).
The body of that answer is #cmd("{\"rc\":8,\"category\":6,\"reason\":3,\"message\":\"Record truncated to the record length of the data set\"}").

#idx("spanned records")#idx("RECFM=VBS")
A data set is spanned when its record format is VBS, or when it is VB and the
block size is smaller than LRECL plus 4: the open makes such a data set spanned.
A record of a spanned data set holds at most LRECL minus 8 bytes of data. This
is the limit for a text line and for a piece of binary data. On a VBS data set
with LRECL 255 it is 247 bytes. Other variable data sets keep LRECL minus 4 for
text, and fixed data sets keep LRECL.

In binary mode mvsMF cuts the body into pieces of LRECL minus 8 bytes on a
spanned data set, and fills the last piece with X'00' to the full length of a
piece. A body of 250 bytes written to a VBS data set with LRECL 255 is two
pieces of 247 bytes, so a binary read returns 494 bytes: the 250 bytes and 244
bytes of X'00'.

A text line of 248 to 251 bytes on a VBS data set with LRECL 255 is cut to 247
bytes. The answer is the #cmd("500") above, the other records are kept, and the
cut line is stored. *Change in mvsMF 1.4.1:* up to 1.4.0 the limit was LRECL
minus 4. A longer line made the write abend with the user abend U0002, the
answer was #cmd("Internal server error (abend U0002)"), and the data set was
left empty.

#note[*Spanned data sets* (mvsmf\#570): a record that does not fit in the space
left in the current block is split over two blocks and read back whole. 100
lines of 200 bytes written to a VBS data set and to a VB data set, both with
LRECL 255 and block size 6233, and four lines of 79, 80, 81 and 10 bytes written
to VB data sets with LRECL 255 and block sizes 255 (the 81-byte record is the one
that is split) and 259, came back intact. Before mvsMF 1.4.1 the tail of such a record was lost, the answer was still
#cmd("204"), and a later read of the data set ended in an abend of the libc370
read routine (user abend U1234) at that record, which the client sees as a
failed transfer (@ref-ds-read). The measurements are on sequential data sets; a
member is written by the same access method code.]

mvsMF writes each record to the access method at once. If the data set runs out
of space, the answer is #cmd("500") (reason 3) and the operator message is
#cmd("MVSMF107E") (@ref-ds-msgs). A failure to open the data set for output is
explained like a failed read (@ref-ds-read), with the messages
#cmd("Cannot open dataset for writing") and
#cmd("Cannot open dataset member for writing") in the last row, and writes
#cmd("MVSMF101E"). These two texts are the answer for an empty body and, for the
second, for a member that does not exist yet. When the open fails after the body
has begun to arrive, the text is #cmd("Error writing record") or
#cmd("Error writing final record"). A data set that cannot be allocated for
writing gives the same answers, with #cmd("MVSMF114E") (@ref-ds-lock). Other failures while the body is read or written answer
#cmd("500") (reason 3) with a text such as #cmd("Error reading data"),
#cmd("Error writing record"), #cmd("Error writing final record") or
#cmd("Error writing the last block"). A failure to get storage answers
#cmd("500") (reason 2, #cmd("Memory allocation failed")).

=== A Body That Is Cut Off <ref-ds-write-cut>

#idx("upload", "cut off")#idx("upload", "slow")
A write whose body does not arrive, because the connection is lost or a limit of
@ref-conv-bodywait is reached, answers #cmd("500") (reason 3). If not one record
had arrived, the data set or member is as it was, and a member that did not
exist before is left behind empty. Otherwise it holds the records that had
arrived in full, and the previous content is gone. A line, or in a binary write
a record, that had arrived only in part is not written. This is the same for a
text and a binary write, with a #cmd("Content-Length") or in chunks.

mvsMF does not restore the old content. The client sends the whole body again.
An #cmd("ETag") from before a write that replaced the content no longer
matches: #cmd("If-Match") with it answers 412 (@ref-ds-etag).

A client that closes the connection gets no answer, and mvsMF writes no
#cmd("MVSMF007W"). The data set or member is left in the same way.

#idx("upload", "aborted")#idx("upload", "repeated after an abort")
#note[*A defect* (mvsmf\#761): after a client has closed the connection, the
server can still be working on the aborted write. A repeat that is sent at once
can answer #cmd("204") and then be overwritten by the aborted write. The data set
or member is incomplete, and nothing reports it. Wait some seconds before you
send the body again, and check the content afterwards. Waiting alone is no
guarantee.]

=== The Response <ref-ds-write-resp>

The success is #cmd("204") with the content type #cmd("application/json") and no
body. With #cmd("X-IBM-Return-Etag: true") the response carries #cmd("ETag"),
the value of the data set after the write, read from the data set again
(@ref-ds-etag). If a member does not exist, the request creates it. A create
that fails can leave an empty member.

=== Several Writes at Once <ref-ds-write-parallel>

#idx("upload", "parallel")#idx("parallel uploads")#idx("stall, upload")#idx("upload", "binary")
Writes of data sets and members that run at the same time share the server, and
they are finished one after another, also when four start at once. From mvsMF
1.6.0, mvsMF reads the body in blocks. A text write also pauses 10 ms after every
4 KB received (@ref-conv-bodywait). A binary write does not pause: a single one
would take clearly longer with the pause, and several would not be finished
sooner.

The following table shows the longest time for which one body was left unread.
It was measured on a system with one CPU, with four writes of the same size at
once, each into a data set or library of its own:

#tab(caption: [Longest time unread with four parallel writes, mvsMF 1.6.0])[
  #table(columns: (1fr, 1.4in),
    [Four writes at once], [Longest time unread],
    [Text, 1 MB each, data sets or members], [about 6 seconds],
    [Binary, 1 MB each, data sets (#cmd("RECFM=FB"))], [about 14 seconds],
    [Binary, 4 MB each, data sets (#cmd("RECFM=U"))], [about 22 seconds],
  )
] <ref-ds-partab>

Larger bodies were not measured. Send binary writes one after the other, or give
the client a generous time limit.

#note[*A defect* (mvsmf\#753): clients that write again and again without a
pause are not served evenly. One request can then take about a minute while
others finish in seconds.]

== One Writer for a Data Set <ref-ds-lock>

#idx("lock", "data set")#idx("ENQ")#idx("MVSLDSW")#idx("503", "data set in use")
#idx("upload", "concurrent")#idx("alias", "write lock")
From mvsMF 1.5.0, these requests run one at a time for each data set: a write of
a sequential data set, a write of a member, a delete of a member, and a rename
of a member.

- The unit is the data set. All members of a library share one lock. A catalog
  alias and the real name are the same data set.
- Reads, lists, a create, and a delete or rename of a whole data set take no
  lock.
- A request takes the lock after the checks of access, volume and existence,
  and before #cmd("If-Match") and the first open for output. It holds it while
  it receives the body and writes, and releases it after the data set is closed.
  A successful request releases it before the #cmd("204") is sent.
- A request that finds the data set taken asks again every 100 ms for up to 10
  seconds. Requests that wait in mvsMF for one data set get it in the order in
  which they arrived\; mvsMF keeps this order for up to 32 waiting writers over
  all data sets. There is no order between mvsMF and another program.
- A waiting request occupies a worker of HTTPD.
- A slow upload holds up every other writer of the data set. A client that is
  too slow is cut off (@ref-conv-bodywait, #cmd("MVSMF007W")), and the lock is
  free then.
- mvsMF sets no upper limit on the size of a data set or member upload or on its
  total duration. The lock is held as long as the upload runs.
- A lost connection or an abend of the request releases the lock
  (#cmd("MVSMF917I") after an abend).

#tab(caption: [Answers of a request that does not get the data set])[
  #table(columns: (1.6in, 1fr),
    [Answer], [When],
    [#cmd("503"), reason 14, #cmd("Data set NAME is in use by another write request; try again later")],
    [The data set was still taken after 10 seconds, or HTTPD is stopping.
      #cmd("NAME") is the name of the request. Nothing was changed. There is no
      console message.],
    [#cmd("500"), reason 15, #cmd("The data set could not be locked for writing; nothing was changed")],
    [A program that takes no lock holds the data set exclusively
      (#cmd("MVSMF108E"))\; a catalog alias was redefined while the request
      waited (#cmd("MVSMF113E"))\; or the lock cannot be requested
      (#cmd("MVSMF109E"), #cmd("MVSMF112E")). Nothing was changed.],
    [#cmd("500"), reason 3, #cmd("Error writing record") or a related text],
    [The request has the lock, but the data set cannot be allocated for output
      within about a second (#cmd("MVSMF114E")). A sequential data set is
      allocated exclusively, so a program that holds it shared is enough. A
      member is written with the library shared. Nothing was written.],
  )
]

A program that takes the data set exclusively while a member write waits for its
turn makes that write answer with #cmd("500"), reason 3,
#cmd("Cannot open dataset member for writing") instead of reason 15.

*Other programs.* The lock keeps away only programs that request it. Batch jobs
and TSO editors do not. A member write needs the library only shared, so it can
run while such a program writes into the same library, and the two can overwrite
each other's members. A program that is to take turns with mvsMF uses the same
ENQ:

#tab(caption: [The ENQ of a data set that mvsMF writes])[
  #table(columns: (1.2in, 1fr),
    [Item], [Value],
    [QNAME], [#cmd("MVSLDSW ") (8 characters, the last one a blank)],
    [RNAME], [44 characters: the real data set name, upper case, padded with
      blanks, without a member],
    [Kind], [Exclusive, scope SYSTEM],
    [Wait], [#cmd("RET=USE") only, every 100 ms, for at most 10 seconds. A
      program does not queue for the ENQ.],
  )
]

The scope is one system. A second system that shares the disk is not kept away.

#idx("FTPD", "write lock")
FTPD (ftpd) takes this lock from FTPD 1.4.0 for #cmd("STOR"), #cmd("APPE"), and
for #cmd("DELE") and #cmd("RNTO") of a member (_FTPD Reference_, "One Writer for
a Data Set"). An earlier FTPD takes no lock: do not write one data set through
it and through mvsMF at the same time.

*Change from mvsMF 1.4.2:* there was no lock. Writes into one data set that ran
at the same time could overwrite each other and were still answered with
#cmd("204").

== ETag and Conditional Requests <ref-ds-etag>

#idx("ETag")#idx("If-Match")#idx("If-None-Match")#idx("X-IBM-Return-Etag")
#idx("412")#idx("304")
An ETag identifies the records of a data set or a member. It is 16 hexadecimal
digits: eight for a 32-bit check value over the records and eight for the total
number of data bytes, in hexadecimal. The check value takes in the length of each
record as well as its bytes. A response sends the ETag without quotes. The value
does not depend on the data type of the read. For a sequential data set it
covers the records up to the estimate of @ref-ds-eod. For a member it covers all
records.

#tab(caption: [Headers that use the ETag])[
  #table(columns: (1.45in, 0.75in, 1fr),
    [Header], [Request], [Effect],
    [#cmd("X-IBM-Return-Etag: true")], [GET, PUT], [Return #cmd("ETag"). The value #cmd("true") is not case sensitive and blanks around it are allowed. On a PUT the ETag is the one of the data set after the write, not of the body.],
    [#cmd("If-None-Match")], [GET], [mvsMF computes the ETag. If the header matches, the answer is #cmd("304") with the headers of every response and #cmd("ETag"), and no body. If not, the read goes on and the response carries #cmd("ETag") as well.],
    [#cmd("If-Match")], [PUT], [mvsMF computes the ETag before it opens the data set for output. If the header does not match, the answer is #cmd("412") (category 6, rc 8, reason 10, #cmd("The resource was modified since the supplied ETag was created")), and nothing is written. From mvsMF 1.5.0, the comparison and the write happen under the write lock (@ref-ds-lock). A member that does not exist, or that cannot be read, gives #cmd("412") as well. A data set that does not exist gives #cmd("404").],
  )
]

A header value matches when one of its entries equals the ETag. The entries are
separated by commas. An entry may carry the prefix #cmd("W/") and quotes. The
comparison does not distinguish upper and lower case in the hexadecimal digits.
The entry #cmd("*") matches always. An ETag that cannot be computed, because the
read failed, is left out of the response.

== Create a Data Set <ref-ds-create>

#idx("create", "data set")#idx("allocation")#idx("DCB")#idx("like")
#cmd("POST /zosmf/restfiles/ds/{dataset-name}")

The request allocates and catalogs a data set. mvsMF passes no access level to
the security check for it (@ref-ds-auth), but the allocation passes two RAKF
checks of its own (@ref-ds-create-rakf). The body is a JSON object. mvsMF finds the fields by
a plain text search for the name of the field: a field name inside a string
value can be found by mistake, and a numeric field must be a number, not a
string. The body has at most 65,536 bytes; @ref-conv-limits also names the lower
limit of HTTPD before 4.5.0.

#tab(caption: [Fields of the create body])[
  #table(columns: (0.95in, 0.7in, 1fr),
    [Field], [Type], [Meaning],
    [#cmd("dsorg")], [string], [The organization, for example #cmd("PS") or #cmd("PO"). Required without #cmd("like").],
    [#cmd("recfm")], [string], [The record format, for example #cmd("FB"). Required without #cmd("like").],
    [#cmd("lrecl")], [number], [Required without #cmd("like").],
    [#cmd("blksize")], [number], [Required without #cmd("like").],
    [#cmd("primary")], [number], [The primary quantity. Required without #cmd("like").],
    [#cmd("secondary")], [number], [The secondary quantity. Default 0.],
    [#cmd("dirblk")], [number], [The directory blocks. Default 0. With #cmd("like") and a target of organization #cmd("PO"), the default is 20. The target is #cmd("PO") when the body gives #cmd("dsorg") with the value #cmd("PO") or #cmd("POU"), or, when the body gives no #cmd("dsorg"), when the model is partitioned.],
    [#cmd("alcunit")], [string], [The space unit. Default #cmd("TRK").],
    [#cmd("like")], [string], [The name of a cataloged data set that serves as a model. The other fields are then overrides and none is required.],
  )
]

From mvsMF 1.5.0, #cmd("dsorg"), #cmd("recfm") and #cmd("alcunit") take only
the values of the next table, in upper or lower case, with and without
#cmd("like").

#tab(caption: [Accepted values of the create body])[
  #table(columns: (0.95in, 1fr),
    [Field], [Accepted values],
    [#cmd("dsorg")], [#cmd("PS"), #cmd("PSU"), #cmd("PO"), #cmd("POU"), #cmd("DA") or #cmd("DAU").],
    [#cmd("recfm")], [#cmd("F"), #cmd("V") or #cmd("U"), followed by any of #cmd("B"), #cmd("S"), #cmd("T"), #cmd("A") and #cmd("M"). Each letter occurs at most once, and #cmd("A") and #cmd("M") do not occur together.],
    [#cmd("alcunit")], [#cmd("TRK") or #cmd("CYL").],
  )
]

Any other value answers #cmd("400"), and nothing is allocated. A longer value is
refused, not shortened. An empty #cmd("alcunit") counts as not given, so the
unit is #cmd("TRK"). An empty #cmd("dsorg") or #cmd("recfm") is not passed to
the allocation.

A data set of the organization #cmd("DA") or #cmd("DAU") can be created, but
from mvsMF 1.6.0 a PUT does not write it (@ref-ds-refused).

Other fields are not read. With #cmd("like"), the data set takes the
attributes of the model and the fields override them. When the body has no
#cmd("primary"), the primary quantity comes from the extents of the model, in
tracks over all extents of the model, and the unit is then #cmd("TRK"). A
secondary quantity that the body does not give is derived in the same way, but
only when the unit in force is #cmd("TRK"). With #cmd("like"), a primary
quantity that is still 0 or less becomes 1.

If mvsMF cannot read the extents of the model, it derives no space. The
request is not refused: the allocation uses the quantities and the unit of the
body, and for a primary quantity that the body does not give, 1 in the unit in force. The new
data set can then be much smaller than the model. A client that needs the size
of the model sends #cmd("primary") and #cmd("secondary") itself.

mvsMF builds one allocation request from the fields:
#cmd("DSN=name;DISP=(NEW,CATLG,DELETE)"), then #cmd("DCBDSN=") for a model, the
attributes that were given, and #cmd("SPACE=unit(primary,secondary,dirblk)").

#tab(caption: [Statuses of the create request])[
  #table(columns: (0.6in, 0.5in, 1fr),
    [Status], [Reason], [Cause],
    [201], [], [The data set is allocated and cataloged. Content type #cmd("application/json"), no body, no #cmd("Content-Length") (chunked).],
    [400], [3], [#cmd("Invalid or missing allocation parameters"): the body is empty or cannot be read, a required field is missing or is not of the right type, the value of #cmd("dsorg"), #cmd("recfm") or #cmd("alcunit") is not accepted (from mvsMF 1.5.0), or the name of the model is too long or breaks the name rules. A name of the new data set that is too long or breaks the name rules gives reason 1.],
    [400], [3], [From mvsMF 1.6.0, #cmd("The request body is shorter than the Content-Length"): only part of the body has arrived (@ref-conv-shortbody). Nothing is allocated.],
    [404], [4], [The model of #cmd("like") is not cataloged: #cmd("Dataset not found").],
    [413], [0], [Category 6, rc 8: #cmd("The request body is too large"). The body is longer than 65,536 bytes.],
    [500], [0], [Category 7, rc 16: #cmd("Storage for the request body could not be obtained"). Writes #cmd("MVSMF006E").],
    [500], [7], [Category 8, rc 900: #cmd("Dynamic allocation Error"). The allocation failed.],
  )
]

The last report covers every failure of the allocation. It does not tell a
refusal by RAKF, a lack of space, and any other cause apart. mvsMF writes no
operator message for it.

=== The Two RAKF Checks of a Create <ref-ds-create-rakf>

#idx("create", "RAKF checks")#idx("master catalog")#idx("catalog alias")
Two checks of the class #cmd("DATASET") apply to a create, in this order. From
mvsMF 1.5.0, mvsMF makes the first one itself, before the allocation, and the
operating system makes the second one during the allocation. Before 1.5.0, the
system makes both.

#tab(caption: [The checks of a create])[
  #table(columns: (0.4in, 1fr),
    [Step], [Check],
    [1], [ALTER access to the resource of the new name. RAKF permits a name whose first qualifier is the ID of the user. Under any other first qualifier the user needs the access through a profile, and a name that no profile covers is refused. After a refusal nothing is allocated.],
    [2], [When the first qualifier of the name has no catalog alias, so that the data set is cataloged in the master catalog: UPDATE access to the master catalog. The resource is the name of the catalog, #cmd("SYS1.VSAM.MASTER.CATALOG") on MVS/CE and #cmd("SYS1.MCAT.TK5") on TK5 Update 6.],
  )
]

A refusal of either check, and any other failure of the allocation, has the same
answer: #cmd("500") with the report #cmd("{\"rc\":900,\"category\":8,\"reason\":7,\"message\":\"Dynamic allocation Error\"}").
The answer does not say which check refused. The console tells only a part of
it:

#idx("RAKF000A")#idx("IEC331I")#idx("S130")#idx("abend S130")
#tab(caption: [What a refused create writes to the console])[
  #table(columns: (1.7in, 1fr),
    [Refusal], [Console],
    [The new name, from mvsMF 1.5.0], [Nothing. An empty console therefore does not rule out a missing authority.],
    [The master catalog], [#cmd("RAKF0005"), #cmd("RAKF000A") with the master catalog, and #cmd("IEC331I"). #cmd("RAKF000A") shows #cmd("SYS1.VSAM.MASTER.CAT") on MVS/CE and #cmd("SYS1.MCAT.") on TK5 Update 6.],
    [The new name, refused by a profile, before mvsMF 1.5.0], [#cmd("RAKF0005") and #cmd("RAKF000A") with the new name.],
  )
]

Before mvsMF 1.5.0, a create that is refused for the new name ends on TK5
Update 6 in an abend and not in the answer above: #cmd("500") with the message
#cmd("Internal server error (abend S130)"), and #cmd("MVSMF901E") on the
console. A name that no profile covers, outside the qualifier of the user, is
refused too: before 1.5.0 the answer is the allocation error on MVS/CE and this
abend on TK5. The profiles are described in “Setting Up Security” in the _mvsMF
User's Guide_.

== Delete a Data Set or a Member <ref-ds-delete>

#idx("delete", "data set")#idx("delete", "member")#idx("scratch")
#cmd("DELETE /zosmf/restfiles/ds/{dataset-name}")

#cmd("DELETE /zosmf/restfiles/ds/{dataset-name}({member-name})")

A data set delete needs ALTER access to the data set. A member delete needs
UPDATE access to the library, and it takes the write lock of the library
(@ref-ds-lock). The check of the access comes first, then the check
that the volumes are mounted (@ref-ds-mounted). For a data set, mvsMF then
looks the name up in the catalog (#cmd("404"), reason 4) and removes it. For a
member, mvsMF opens the member (#cmd("404"), reason 5,
#cmd("PDS member not found")) and removes the entry from the directory. The open
fails, and so the answer is the same, for a missing member and for a library
that does not exist. When the system refuses to open the library, the open ends
in an abend S913, and the answer is a refusal (@ref-ds-denied). The
success is #cmd("204") with the content type #cmd("application/json") and no
body. A removal that fails answers #cmd("500") (category 6, rc 8, reason 11,
#cmd("Dataset delete failed")) and writes #cmd("MVSMF103E").

#note[*A defect* (mvsmf\#713): a member delete can answer #cmd("404") (reason
5) for a member that exists, when a program that takes no lock holds the library
exclusively for just a moment. Nothing is deleted.]

#idx("expiration date")#idx("EXPDT")#idx("RETPD")
An expiration date does not protect a sequential or partitioned data set from
this request. A delete of such a data set with #cmd("EXPDT") or #cmd("RETPD")
answers #cmd("204"), and the data set is gone.

#note[*A restriction*: not every delete of a data set is safe next to other
requests. See @ref-ds-idcams.]

== Rename a Data Set or a Member <ref-ds-rename>

#idx("rename")#idx("rename request")
#cmd("PUT /zosmf/restfiles/ds/{new-dataset-name}")

#cmd("PUT /zosmf/restfiles/ds/{dataset-name}({new-member-name})")

A PUT whose #cmd("Content-Type") contains #cmd("application/json") is a rename
request, whatever the body is. A body of more than 65,536 bytes answers #cmd("413")
(category 6, rc 8, reason 0, #cmd("The request body is too large")). A storage
shortage while mvsMF reads the body answers #cmd("500") (category 7, rc 16,
reason 0, #cmd("Storage for the request body could not be obtained")).

#tab(caption: [Fields of the rename body])[
  #table(columns: (1.6in, 1fr),
    [Field], [Meaning],
    [#cmd("request")], [Must be #cmd("rename"). Any other value gives #cmd("400"), reason 6, #cmd("Unsupported request; only 'rename' is supported").],
    [#cmd("from-dataset") with #cmd("dsn")], [Data set rename: the old name. The URL names the new name.],
    [#cmd("from-dataset") with #cmd("member")], [Member rename: the old member name. The URL names the new member in the library of the URL. The #cmd("dsn") of the body is not read.],
  )
]

A body without the field that the form needs, or with a name that is too long or
breaks the name rules, answers #cmd("400") with reason 6. A data set rename
needs ALTER access to both names, checked before the catalog. A member rename
needs UPDATE access to the library, and it takes the write lock of the library
(@ref-ds-lock). A data set rename takes no lock. After the check of the access,
mvsMF checks that the volumes of the old data set, or of the library, are
mounted (@ref-ds-mounted).

#idx("rename", "new name without a profile")
From mvsMF 1.6.0, the check of the new name of a data set rename is stricter than
that of the old name: mvsMF renames only when RAKF permits ALTER access to the
new name outright. A name that no profile covers is refused, for every user, an
administrator included, unless its first qualifier is the ID of the user. The
answer is that of a refusal (@ref-ds-denied): #cmd("500"), category 4, rc 8,
reason 0, #cmd("LMOPEN error"). Nothing is changed, and nothing is written to the
console. The check comes before the catalog lookup, so the answer is the same
when the old name is not cataloged. A member rename is not affected. As
delivered, TK5 Update 6 and MVS/CE have the profile #cmd("*") in the class
#cmd("DATASET"), which covers every name.

#note[*mvsMF 1.5.0* does not make this refusal, and a rename to a name that no
profile covers does not work:

- On TK5 the answer is #cmd("500") (reason 8), nothing is changed, and mvsMF
  writes #cmd("MVSMF104E").
- On MVS/CE the answer is #cmd("204"), and the data set has the new name. But an
  ordinary data set can then no longer be opened, by an administrator either: a
  read ends in #cmd("500") after an abend S913. The data set can be read again
  once a profile covers the new name.]

#tab(caption: [Statuses of the rename request])[
  #table(columns: (0.6in, 0.5in, 1fr),
    [Status], [Reason], [Cause],
    [204], [], [The name is changed. No body.],
    [404], [4], [Data set rename: the old name is not cataloged.],
    [404], [5], [Member rename: the old member does not exist.],
    [400], [7], [Member rename: the new member exists: #cmd("Rename target already exists").],
    [500], [0], [Access is refused: category 4, #cmd("LMOPEN error") (@ref-ds-denied). From mvsMF 1.6.0 also a data set rename to a new name that no profile covers, or to a name of another catalog that the caller may not update (@ref-ds-rename-catalog).],
    [500], [8], [Any other failure: #cmd("Rename operation failed"). Writes #cmd("MVSMF104E") for a data set and #cmd("MVSMF105E") for a member. From mvsMF 1.6.0 also the two refusals of @ref-ds-rename-catalog with this reason, which write no message.],
  )
]

=== A New Name in Another Catalog <ref-ds-rename-catalog>

#idx("rename", "to another catalog")#idx("catalog alias", "rename")
The first qualifier of a name decides which catalog holds it: the user catalog
that it is a catalog alias of, or else the master catalog. A data set rename to
a name of another catalog catalogs the data set in the catalog of the new name
and removes the old entry. From mvsMF 1.6.0, where that cannot be done, the
request is refused with #cmd("500") before anything is changed, and the data set
keeps its old name. Nothing is written to the console for these refusals.

#tab(caption: [Refusals of a rename to another catalog])[
  #table(columns: (1.4fr, 0.9fr, 1.7fr),
    [Cause], [Category, reason, message], [Detail],
    [The caller may not update the catalog of the new name.], [4, 0, #cmd("LMOPEN error")], [#cmd("The new name belongs to a catalog that you are not authorized to update")],
    [The data set cannot be moved to another catalog.], [6, 8, #cmd("Rename operation failed")], [#cmd("The new name belongs to another catalog, and this data set cannot be moved there")],
    [A catalog cannot be determined.], [6, 8, #cmd("Rename operation failed")], [#cmd("The catalog of the old or the new name cannot be determined")],
  )
]

The caller needs ALTER access to the new name and UPDATE access to the catalog
of the new name, both in the class #cmd("DATASET"). The access to the name is
checked first, and without it the request is refused as in @ref-ds-denied, with
the detail of that refusal. A catalog that no profile covers needs no authority.
As delivered, TK5 Update 6 and MVS/CE give an ordinary user no update access to
the master catalog, and normally no ALTER access to a name that belongs there.
So on these systems such a user cannot rename a data set from a user catalog to
a name whose first qualifier has no catalog alias.

#idx("restriction", "rename to another catalog")
A data set cannot be moved to another catalog in these cases, by an
administrator either:

- a VSAM or ISAM data set;
- a data set on more than one volume;
- a password-protected data set;
- a data set that has aliases, or a rename by an alias name;
- a generation name (#cmd("GnnnnVnn")) as the old or the new name;
- a catalog entry whose data set is not on the volume that the entry names.

Within one catalog such a data set is renamed as before (@ref-ds-idcams).

#note[*mvsMF 1.5.0* does not make the refusals of this table. There a rename to
a name of another catalog can answer #cmd("204") and leave the data set
reachable under neither name: it is on the volume under the new name, and its catalog entry is
in the catalog of the old name. This happens when the caller may not update the
catalog of the new name, and in cases of the list above. Before 1.5.0 this was
so for every data set, or the rename failed. A later release does not repair
a data set that was renamed in this way.]

=== Data Sets That Still Go Through IDCAMS <ref-ds-idcams>

#idx("IDCAMS", "delete and rename")#idx("server", "hang after a rename")
#idx("VSAM", "delete and rename")#idx("restriction", "delete and rename")
mvsMF 1.5.0 deletes and renames an ordinary data set (cataloged, non-VSAM, on
one volume) with the volume and catalog services of MVS, without IDCAMS
#cmd("DELETE") and #cmd("ALTER"). So it no longer has the failures that these two
commands have next to other requests. The cases of the table below still run
IDCAMS #cmd("DELETE") or #cmd("ALTER") inside the server, as every data set did
before 1.5.0.

#note[*A restriction*: while other requests allocate or open data sets, a
delete or rename that runs one of these commands can fail, or it can stop the
whole server. No request is then answered any more, #cmd("CANCEL") has no
effect, and the catalog resource #cmd("SYSIGGV2") stays held for the whole
system.]

#tab(caption: [Cases that run IDCAMS DELETE or ALTER])[
  #table(columns: (1fr, 0.6in, 0.6in),
    [Case], [Delete], [Rename],
    [A VSAM or ISAM data set], [yes], [yes],
    [A data set on more than one volume], [yes], [yes],
    [A password-protected data set], [yes], [yes],
    [A catalog entry whose data set is not on the volume that the entry names], [yes], [yes],
    [An alias name], [yes], [yes],
    [A data set that the HTTPD address space has allocated, for example through a DD statement of its procedure], [yes], [no],
    [A data set that has aliases], [no], [yes],
    [A generation name (#cmd("GnnnnVnn")) as the old or the new name], [no], [yes],
    [A user who may not update the catalog, when both names are in it], [no], [yes],
  )
]

A data set on a volume that is not mounted does not come this far: from mvsMF
1.6.0 it is refused before (@ref-ds-mounted).

A delete of a data set that the address space has allocated runs IDCAMS because
IDCAMS also gives up the allocation. The name can then be created again. This
does not hold for the second or a later data set of a concatenated DD: it is
deleted, but it stays allocated, and its name cannot be created again while the
concatenation exists.

#idx("master catalog", "rename")
As delivered, TK5 Update 6 and MVS/CE give an ordinary user no update access to
the master catalog. So on these systems the last case applies to a rename where
the first qualifier of neither name has a catalog alias, because both names then
belong to the master catalog. Such a rename by an ordinary user runs IDCAMS
#cmd("ALTER"). It also writes the security messages #cmd("RAKF000A") and
#cmd("IEC331I 056-006") to the console. A name under a catalog alias belongs to
a user catalog. For such names, the access to that catalog decides. A new name
in another catalog that the caller may not update is refused
(@ref-ds-rename-catalog).

Delete or rename a data set of these cases when the server has no other work,
or do it with a batch job.

=== Repair After a Failed Delete or Rename <ref-ds-repair>

#idx("catalog", "repair")#idx("NOSCRATCH")
For an ordinary data set, a delete removes the data set from the volume first
and its catalog entry second. A rename catalogs the new name first, then renames
the data set on the volume, and removes the old entry last. When a step fails and
the steps before it cannot be undone, or the server ends between two steps, the
catalog and the volume no longer agree. Check the names with IDCAMS
#cmd("LISTCAT") and look at the volume. Then repair the catalog with IDCAMS in a
batch job:

#tab(caption: [Repair of the catalog])[
  #table(columns: (1.6fr, 1fr),
    [State], [Repair],
    [A delete removed the data set, and its catalog entry is still there.], [#cmd("DELETE ")#var("name")#cmd(" NOSCRATCH")],
    [A rename left the data set under the old name, and the new name is cataloged too.], [#cmd("DELETE ")#var("newname")#cmd(" NOSCRATCH")],
    [The data set has the new name on the volume, and the old name is still cataloged too.], [#cmd("DELETE ")#var("oldname")#cmd(" NOSCRATCH")],
  )
]

== Authorization <ref-ds-auth>

#idx("authorization", "data sets")#idx("RAKF")#idx("DATASET class")
mvsMF asks the security product through HTTPD for the class #cmd("DATASET"),
with the folded name of the data set. For a member, the name is the library.
The check comes before the catalog lookup, so the answer does not tell whether a
data set exists. The check of a volume serial (@ref-ds-volume) comes after it.

#tab(caption: [Access needed])[
  #table(columns: (1.1in, 1fr),
    [Access], [Requests],
    [READ], [Read a data set\; read a member\; list the members.],
    [UPDATE], [Write a data set\; write a member\; rename a member\; delete a member.],
    [ALTER], [Delete a data set\; rename a data set (the old and the new name)\; create a data set (from mvsMF 1.5.0).],
    [none], [List data sets. Before mvsMF 1.5.0 also create a data set: mvsMF asks nothing, and the allocation makes the check.],
  )
]

For a read, a write, a delete and the old name of a rename, the check of mvsMF
permits a name that no profile covers. That is not access to the data set
(@ref-ds-uncovered). A create is permitted only when RAKF allows the name: a
name that no profile covers is refused, unless its first qualifier is the ID of
the user. A create also passes a second check, at the master catalog
(@ref-ds-create-rakf). From mvsMF 1.6.0, a name that no profile covers is also
refused as the new name of a data set rename (@ref-ds-rename), and a rename to
another catalog needs UPDATE access to that catalog
(@ref-ds-rename-catalog). The profiles
themselves are described in “Setting Up Security” in the _mvsMF User's Guide_.

=== A Data Set That No Profile Covers <ref-ds-uncovered>

#idx("data set", "without a profile")
The system makes its own check after that of mvsMF. On TK5 Update 6 and MVS/CE
it refuses an existing data set outside the first qualifier of the user that no
profile covers, for an administrator too. As delivered, both systems have the
profile #cmd("*") in the class #cmd("DATASET"), which covers every name.

#tab(caption: [Answers for an existing data set that no profile covers])[
  #table(columns: (1.8in, 1fr),
    [Request], [Answer],
    [Read or write a data set or a member, list the members, delete a member], [#cmd("500"), category 4, rc 8, reason 0, #cmd("LMOPEN error"). The detail ends with #cmd("Open 913 abend").],
    [Rename a member, or rename the data set to a new name that mvsMF accepts (@ref-ds-rename)], [#cmd("500"), category 6, rc 8, reason 8, #cmd("Rename operation failed").],
    [Delete the data set, ordinary user], [#cmd("500"), category 6, rc 8, reason 11, #cmd("Dataset delete failed").],
    [Delete the data set, #cmd("HERC01") on TK5 or #cmd("IBMUSER") on MVS/CE], [#cmd("204"). The data set is deleted.],
  )
]

=== A Refusal <ref-ds-denied>

A refusal is #cmd("500"), not #cmd("403"). The report is category 4, rc 8,
reason 0, with the message #cmd("LMOPEN error") and one detail:
#cmd("Authorization failed - You may not use this protected data set."). When the
refusal comes as an abend S913 from the open, the detail ends with
#cmd("Open 913 abend."). The refusal of a rename to another catalog has its own
detail (@ref-ds-rename-catalog).

A refused create does not answer with this report. It answers like every other
failed allocation (@ref-ds-create-rakf).

== Error Reports <ref-ds-err>

#idx("error report")#idx("category")#idx("reason code")
An error report is a JSON object with the numbers #cmd("rc"), #cmd("category")
and #cmd("reason"), the string #cmd("message"), and sometimes the array
#cmd("details") of strings. The table lists every report of this chapter. The
column "Cat/rc" gives category and rc.

#tab(caption: [Error reports of the data set services])[
  #table(columns: (0.5in, 0.5in, 0.55in, 1.85in, 1fr),
    [Status], [Cat/rc], [Reason], [Message], [Cause],
    [400], [6/8], [1], [#cmd("Dataset is a partitioned dataset (PDS). Use /ds/{dataset-name}({member-name}) to access members")], [A sequential request for a PDS.],
    [400], [6/8], [1], [#cmd("Dataset is not partitioned (use the dataset endpoint instead)")], [A member read for a data set that is not a PDS. For a write, see @ref-ds-refused.],
    [400], [6/8], [1], [#cmd("Dataset name is too long"), #cmd("Member name is too long"), #cmd("Dataset level is too long")], [A name over the limit (@ref-ds-names).],
    [400], [6/8], [1], [#cmd("Dataset name contains an invalid character"), #cmd("Member name contains an invalid character"), #cmd("Dataset level contains an invalid character")], [A name or a level that breaks the rules (@ref-ds-names).],
    [400], [6/8], [1], [#cmd("Missing Content-Length or Transfer-Encoding header")], [A write with neither header.],
    [400], [6/8], [1], [#cmd("Invalid volume serial")], [A path with a malformed volume serial (@ref-ds-volume).],
    [400], [6/8], [3], [#cmd("Invalid or missing allocation parameters")], [@ref-ds-create.],
    [400], [6/8], [3], [#cmd("The request body is shorter than the Content-Length")], [A create whose body has arrived only in part (@ref-conv-shortbody). From mvsMF 1.6.0.],
    [400], [6/8], [12], [#cmd("Record mode (X-IBM-Data-Type: record) is not supported for RECFM=V data sets; use X-IBM-Data-Type: binary or text")], [A record read of a V, VB, VS or VBS data set or member (@ref-ds-record).],
    [400], [6/8], [16], [#cmd("Record mode (X-IBM-Data-Type: record) is not supported for writing; use X-IBM-Data-Type: binary or text")], [A write in record mode (@ref-ds-refused). From mvsMF 1.6.0.],
    [400], [6/8], [17], [#cmd("Writing to a direct access data set (DSORG=DA) is not supported")], [A write to a DA or DAU data set (@ref-ds-refused). From mvsMF 1.6.0.],
    [400], [6/8], [6], [#cmd("Unsupported request; only 'rename' is supported")], [@ref-ds-rename.],
    [400], [6/8], [7], [#cmd("Rename target already exists")], [A member rename.],
    [400], [6/8], [9], [#cmd("Member pattern is too long")], [The member list.],
    [401], [none], [none], [no body], [HTTPD has not resolved a user.],
    [404], [6/8], [4], [#cmd("Dataset not found")], [The data set is not cataloged (also on a path with a volume serial, @ref-ds-volume), or the model of a create.],
    [404], [6/8], [5], [#cmd("PDS member not found")], [The library has no such member.],
    [404], [6/8], [13], [#cmd("Dataset not found on the requested volume")], [A path with a volume serial, and the data set is cataloged on another volume (@ref-ds-volume).],
    [404], [7/8], [4], [#cmd("Dataset not found")], [The directory for a member list could not be opened.],
    [404], [6/4], [7], [#cmd("Not Found")], [No route (@ref-ds-sum).],
    [412], [6/8], [10], [#cmd("The resource was modified since the supplied ETag was created")], [@ref-ds-etag.],
    [413], [6/8], [0], [#cmd("The request body is too large")], [A create or rename body of more than 65,536 bytes.],
    [500], [4/8], [0], [#cmd("LMOPEN error")], [A refusal (@ref-ds-denied, @ref-ds-rename-catalog).],
    [500], [6/8], [15], [#cmd("The data set could not be locked for writing; nothing was changed")], [@ref-ds-lock.],
    [503], [6/8], [14], [#cmd("Data set NAME is in use by another write request; try again later")], [@ref-ds-lock.],
    [500], [6/8], [2], [#cmd("Memory allocation failed")], [A read or write could not get storage.],
    [500], [6/8], [3], [various (@ref-ds-write)], [An I/O error, a cut record, a data set with record length 0.],
    [500], [6/8], [8], [#cmd("Rename operation failed")], [@ref-ds-rename, @ref-ds-rename-catalog.],
    [500], [6/8], [11], [#cmd("Dataset delete failed")], [@ref-ds-delete.],
    [500], [6/8], [18], [#cmd("A volume of the data set is not mounted")], [@ref-ds-mounted. From mvsMF 1.6.0.],
    [500], [6/8], [99], [#cmd("Internal server error (abend Sxxx)")], [An abend in the service.],
    [500], [7/16], [0], [#cmd("Storage for the list could not be obtained")], [The data set list or the diagnosis of a failed open found no storage.],
    [500], [7/16], [0], [#cmd("Storage for the request body could not be obtained")], [A create or rename body found no storage.],
    [500], [8/900], [7], [#cmd("Dynamic allocation Error")], [A failed create.],
    [500], [16/121], [-1037303780], [#cmd("iconv_open() failed.")], [An encoding that is not supported (@ref-ds-type).],
  )
]

== Operator Messages <ref-ds-msgs>

#idx("messages", "data set services")#idx("MVSMF006E")#idx("MVSMF101E")
#idx("MVSMF103E")#idx("MVSMF104E")#idx("MVSMF105E")#idx("MVSMF106E")#idx("MVSMF107E")
#idx("MVSMF108E")#idx("MVSMF109E")#idx("MVSMF110E")#idx("MVSMF111W")
#idx("MVSMF112E")#idx("MVSMF113E")#idx("MVSMF114E")
The data set services write these messages to the console. The text of each
message is in @apx-messages.

#tab(caption: [Messages of the data set services])[
  #table(columns: (1.0in, 1fr),
    [Message], [When],
    [#cmd("MVSMF006E")], [No storage for the data set list, for the check of a failed open, or for the body of a create or a rename.],
    [#cmd("MVSMF101E")], [The open of a data set or member for output failed.],
    [#cmd("MVSMF103E")], [A delete failed.],
    [#cmd("MVSMF104E")], [A data set rename failed.],
    [#cmd("MVSMF105E")], [A member rename failed.],
    [#cmd("MVSMF106E")], [An I/O error while a data set was read.],
    [#cmd("MVSMF107E")], [A data set filled up during a write\; records were lost.],
    [#cmd("MVSMF108E")], [A data set could not be allocated to take its write lock.],
    [#cmd("MVSMF109E")], [The request for a write lock failed.],
    [#cmd("MVSMF110E")], [A write lock could not be released.],
    [#cmd("MVSMF111W")], [An allocation of the server could not be freed.],
    [#cmd("MVSMF112E")], [The allocation for a write lock left no data set name.],
    [#cmd("MVSMF113E")], [A name stood for another data set after the wait.],
    [#cmd("MVSMF114E")], [A data set could not be allocated for output.],
  )
]

A fault of the client (a wrong name, a missing data set, a refusal) writes no
message.
