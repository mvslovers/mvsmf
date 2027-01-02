#import "../bookmaster/bookmaster.typ": *

= Typical Errors and What They Mean <ug-errors>

#idx("errors")
#idx("status codes", "errors")
This chapter lists the answers a client meets most often when something does
not work. Every error report quoted here was returned by a real mvsMF in a
session of this book, except the report of a JOB card that cannot be continued, which
the text takes from the source of mvsMF. The chapter gives the meaning in a few words and points
to the chapter that explains the task. The _mvsMF Reference_ lists every status
code and every error report in full.

An error report is a JSON object. The services for data sets, files and jobs
return the fields #cmd("rc"), #cmd("category"), #cmd("reason") and
#cmd("message"), and sometimes #cmd("details"). The authentication service
returns #cmd("returnCode"), #cmd("reasonCode") and #cmd("message"). The console
service returns #cmd("return-code"), #cmd("reason-code") and #cmd("reason").
Some answers have no body at all.

== Answers Without a Report <ug-errors-bare>

#tab(caption: [Answers with no error report])[
#table(
  columns: (1.3fr, 1.6fr, 1fr),
  [*Status*], [*What it means*], [*See*],
  [#cmd("401")], [The request has no valid credentials: it carries none, or
    the token has ended, after a logout for example. A failed login returns
    a report, see the next section.], [@ug-first],
  [#cmd("403")], [HTTPD refused the route before mvsMF ran. The user has no
    READ access to the RAKF resource that protects the route. The body is
    plain text, not JSON. A user may use some routes and be refused on
    others, because the routes are protected separately.], [@ug-security],
)
]

== Authentication <ug-errors-auth>

#tab(caption: [Errors of the login])[
#table(
  columns: (1.3fr, 1.6fr, 1fr),
  [*Status and report*], [*What it means*], [*See*],
  [#cmd("401"), #cmd("returnCode") 8, #cmd("reasonCode") 1], [The login
    failed. The message asks to check the user ID and the password, and that
    the user ID has the SAF permissions mvsMF needs. If it happens to every
    user, also with a right password, the console of HTTPD shows
    #cmd("HTTPD042W") from the last start.], [@ug-first, @ug-security-open],
)
]

== Data Sets <ug-errors-ds>

#tab(caption: [Errors of the data set services])[
#table(
  columns: (1.3fr, 1.6fr, 1fr),
  [*Status and report*], [*What it means*], [*See*],
  [#cmd("400"), #cmd("category") 6, #cmd("reason") 3, “Invalid or missing
    allocation parameters”], [The create request lacks an attribute the
    allocation needs, or an attribute has an invalid value.], [@ug-data],
  [#cmd("400"), #cmd("category") 6, #cmd("reason") 3, “The request body is
    shorter than the Content-Length”], [Only part of the body of a create
    request arrived. Nothing was allocated. Send the request again.],
    [@ug-data-create],
  [#cmd("400"), #cmd("category") 6, “Dataset name contains an invalid
    character”, “Member name contains an invalid character”, “Dataset level
    contains an invalid character”], [The name or the level in the request is
    not one that MVS accepts.], [@ug-data],
  [#cmd("400"), #cmd("reason") 16, “Record mode (X-IBM-Data-Type: record) is not
    supported for writing …”], [A write of a data set or member used the data
    type #cmd("record"). Nothing was changed. Write text or binary data.],
    [@ug-data-write],
  [#cmd("400"), #cmd("reason") 17, “Writing to a direct access data set
    (DSORG=DA) is not supported”], [The target of the write is a direct access
    data set. Nothing was changed.], [@ug-data-write],
  [#cmd("413"), “The request body is too large”], [The body of a create or a
    rename request is more than 65,536 bytes.], [@ug-data],
  [#cmd("500"), #cmd("category") 7, “Storage for the request body could not be
    obtained”], [The server had no storage for the body.], [@ug-data],
  [#cmd("500"), #cmd("reason") 3, “Error reading data”, “Error reading chunk
    data” and similar], [The upload of a data set or member did not arrive: the
    client was too slow, or the connection was lost. The new content may be
    incomplete and the old content gone. Send the upload again.], [@ug-data-slow],
  [#cmd("400"), “Failed to read request body” or “Failed to read request
    content”], [The body of a file upload or of a job submit did not arrive, for
    example because the client was too slow.], [@ug-data-slow],
  [#cmd("404"), #cmd("reason") 4, “Dataset not found”], [mvsMF found no
    such data set.], [@ug-data],
  [#cmd("404"), #cmd("reason") 5, “PDS member not found”], [The data set
    exists, the member does not.], [@ug-data],
  [#cmd("412"), “The resource was modified since the supplied ETag was
    created”], [A conditional request found that the data set had changed
    since the client read it. Read it again and decide.], [@ug-data],
  [#cmd("503"), #cmd("reason") 14, “Data set … is in use by another write
    request; try again later”], [Another request wrote the data set for the
    whole wait of 10 seconds. Nothing was changed. Send the request again.],
    [@ug-data-busy],
  [#cmd("500"), #cmd("reason") 15, “The data set could not be locked for
    writing; nothing was changed”], [Typically a job holds the data set
    exclusively. The console shows the cause.], [@ug-data-busy-other],
  [#cmd("500"), #cmd("reason") 18, “A volume of the data set is not mounted”],
    [From mvsMF 1.6.0. The disk of the data set is offline or not mounted.
    Nothing was changed. Ask the operator to mount the volume or to vary it
    online, and send the request again. A data set on tape is always refused
    so: use a batch job.], [@ug-data-mounted],
  [#cmd("500"), #cmd("reason") 3, “Error writing record”], [The data set could
    not be written. One cause is another program that holds it\; the console
    then shows #cmd("MVSMF114E").], [@ug-data-busy-other],
  [#cmd("500"), #cmd("category") 4, “LMOPEN error”, detail “Authorization
    failed - You may not use this protected data set.”], [RAKF refused the
    access to the data set.], [@ug-security],
  [#cmd("500"), #cmd("category") 4, “LMOPEN error”, detail “The new name
    belongs to a catalog that you are not authorized to update”], [From mvsMF
    1.6.0. A rename to a name of another catalog needs UPDATE access to that
    catalog. Nothing was changed.], [@ug-data-rename],
  [#cmd("500"), #cmd("reason") 8, “Rename operation failed”, detail “The new
    name belongs to another catalog, and this data set cannot be moved
    there”], [From mvsMF 1.6.0. Nothing was changed. The data set can be renamed
    only within its catalog.], [@ug-data-rename],
  [#cmd("500"), #cmd("rc") 900, #cmd("category") 8, #cmd("reason") 7, “Dynamic
    allocation Error”], [The create of a data set failed. Two security checks
    give this answer, among other causes: the user has no ALTER access to the
    new name, or no UPDATE access to the master catalog. #cmd("RAKF000A") with
    the master catalog on the console shows the second. An empty console does
    not rule out the first.], [@ug-security],
  [#cmd("500"), #cmd("category") 16, “iconv_open() failed.”], [The
    #cmd("X-IBM-Data-Type") header names an encoding mvsMF does not support.
    The detail names the two that it does.], [@ug-data],
)
]

== Files <ug-errors-uss>

#tab(caption: [Errors of the file services])[
#table(
  columns: (1.3fr, 1.6fr, 1fr),
  [*Status and report*], [*What it means*], [*See*],
  [#cmd("404"), “File or directory not found”], [The path does not exist.],
    [@ug-uss],
  [#cmd("400"), “File or directory already exists”], [A create request named
    a path that is there already.], [@ug-uss],
  [#cmd("400"), #cmd("category") 2, “The request body is shorter than the
    Content-Length”], [Only part of the body of a create request arrived.
    Nothing was made. Send the request again.], [@ug-uss-make],
  [#cmd("400"), “Directory not empty”], [A delete request named a directory
    that still has entries.], [@ug-uss],
  [#cmd("400"), “Directory tree is too deep for a recursive delete”], [The tree
    has more than 24 directory levels.], [@ug-uss-delete],
  [#cmd("400"), “A file system is mounted below the directory”], [A recursive
    delete reached a mount point in the tree.], [@ug-uss-delete],
  [#cmd("500"), “Recursive delete needs UFSD 2.1.0 or later”], [The UFSD that
    runs is older. Nothing was deleted.], [@ug-uss-delete],
  [#cmd("412"), “The resource was modified since the supplied ETag was
    created”], [A conditional request found that the file had changed.],
    [@ug-uss],
  [#cmd("500"), “Permission denied” or “Operation not permitted”], [UFSD refused it:
    the permissions of a file or directory, or the #cmd("OWNER()") of a mount.],
    [@ug-uss-permissions],
  [#cmd("500"), “No space left on device”], [The file system has no room left for the write.], [@ug-uss],
)
]

A read of a file that fails after the answer has started has no status and no
report. The connection closes in the middle of the body, and curl exits with
18\. The operator gets #cmd("MVSMF301E") (@ug-uss-readfail).

An upload can also take much longer than usual, or run into the time limit of
the client. The client then has no answer from mvsMF, and the data may still be
written. This can happen when several uploads run at the same time
(@ug-uss-parallel, @ug-data-parallel).

== Jobs <ug-errors-jobs>

#tab(caption: [Errors of the job services])[
#table(
  columns: (1.3fr, 1.6fr, 1fr),
  [*Status and report*], [*What it means*], [*See*],
  [#cmd("400"), “No valid JOB card found in submitted JCL”], [The JCL does
    not start with a JOB statement.], [@ug-jobs],
  [#cmd("400"), #cmd("reason") 16, “JCL line … holds a X'00' byte; the job was
    not submitted”], [The JCL holds binary data, for example an object deck in
    an in-stream #cmd("DD *"). Put the data into a data set and name the data
    set in the JCL.], [@ug-jobs-submit],
  [#cmd("400"), #cmd("category") 6, #cmd("reason") 12, “JOB card cannot be continued: no room for the comma that joins it to the NOTIFY, USER and PASSWORD operands mvsMF adds”], [mvsMF
    cannot give the last card of the JOB statement the comma that joins it to
    the card it adds: the card has data behind column 71 and no comma at its
    end, or it ends in column 71 and has no comma outside quotes and
    parentheses to cut at, or the operand to move is longer than 59 characters.
    End the card with a comma or shorten it.], [@ug-jobs],
  [#cmd("500"), #cmd("reason") 17, “A volume of the data set is not mounted”],
    [From mvsMF 1.6.0. The data set that the submit names is on a volume that
    is not mounted, or on tape. No job was submitted. Have the volume mounted or
    varied online, and send the request again. For a data set on tape, send the
    JCL in the body or from a data set on disk.], [@ug-data-mounted],
  [#cmd("400"), “DDID not found for job”], [The job has no output file with
    that id. List the files of the job first.], [@ug-jobs],
  [#cmd("404"), “Job '…' not found”], [No job of that name and id is on the
    system, or the job exists and RAKF does not let the user see it. The
    answer is the same for both.], [@ug-jobs, @ug-security],
  [#cmd("500"), #cmd("category") 4, “LMOPEN error”, detail “Authorization
    failed - You may not purge this job.” or “... cancel this job.”], [The user
    may see the job but not change it. Cancelling and purging need UPDATE
    access to the JESSPOOL resource of the job.], [@ug-security],
  [#cmd("400"), #cmd("reason") 14, “Job '…' is on the output queue and is not
    running”], [The job to cancel has ended. To remove it, purge it.],
    [@ug-jobs],
  [#cmd("400"), #cmd("reason") 13, “Cannot cancel a started task or a TSO
    user”], [The job is a running started task or a logged-on TSO user. A cancel
    does not stop it.], [@ug-jobs],
  [#cmd("400"), #cmd("reason") 15, “Update request 'hold' is not
    implemented”], [mvsMF has no hold and no release.], [@ug-jobs],
)
]

== Console Commands <ug-errors-console>

#tab(caption: [Errors of the console service])[
#table(
  columns: (1.3fr, 1.6fr, 1fr),
  [*Status and report*], [*What it means*], [*See*],
  [#cmd("400"), #cmd("reason-code") 6, “The Content-Type cannot be
    handled”], [The request that issues a command needs
    #cmd("Content-Type: application/json").], [@ug-console],
  [#cmd("400"), #cmd("reason-code") 22, “The parameter timeRange is
    invalid”], [The #cmd("timeRange") of a hardcopy log request is not a
    number with a unit, such as #cmd("10m").], [@ug-console],
  [#cmd("500"), #cmd("category") 4, “LMOPEN error”, detail “Authorization
    failed - You may not use this service.”], [The user has no READ access to
    #cmd("MVSMF.CONSOLE"), or the profile does not exist. The report has the
    fields of the data set services, not those of the other console errors.
    The diagnostic endpoint of a development build answers the same.],
    [@ug-security-console],
)
]
