# Issue Command

Issues an MVS operator command and returns the captured command response. Part of the z/OSMF Console services (`/zosmf/restconsoles`).

> **Authorization: READ on `FACILITY MVSMF.CONSOLE`, checked by mvsMF in the
> handler. Read this before exposing the endpoint.**
>
> Every console request (command, response, detection, log) and every
> `/zosmf/test` request starts with that check, fail-closed: it permits only
> when RAKF answers "permitted". A user without READ, and **every user while
> the profile is not defined**, gets `500` with category 4 (Authorization) and
> the detail "Authorization failed - You may not use this service." (the same
> report a refused data set open gets, `"message": "LMOPEN error"`); a request
> without a resolved user gets `401`. No operator message is written for a
> refusal. The HTTPD route
> `MOD=MVSMF /zosmf/restconsoles/* AUTH=TOKEN RES=FACILITY:MVSMF.CONSOLE`
> in `samplib/mvsmfprm` (listed before `/zosmf/*`) is an additional first
> layer: it requires READ, and a user without it gets a plain-text `403` from
> HTTPD before mvsMF is reached. Measured on MVS/CE with RAKF: a userid in
> group `USER` was refused (`403`) with Basic and with a token, a userid in
> `ADMIN` with READ ran `D T`, and the other `/zosmf/` endpoints stayed open to
> both. Set up, with the traps: [Who may use the console service](../../installation.md#who-may-use-the-console-service-and-zosmftest).
>
> **It gates who may issue commands, not which.** There is no per-command
> policy and no console authority level. The command goes out by SVC 34 with the
> MCS console field left zero, which is **console 0**: no console entered it, so
> no `UCMAUTH` authority group applies and nothing is filtered. A user with
> READ can run `$P JES2`, `V xxx,OFFLINE` and `P`/`S` of any started task. MVS
> 3.8j has no mechanism to delegate a per-command policy to (measured — the
> authority machinery hangs off the UCM entry of the console a command was
> entered at, and MGCR from a program has none), and a display-only allow-list
> would break `P FTPD` / `S FTPD`, which are group-1 SYS commands in normal use.
>
> The same check covers collect, detect, the hardcopy log and the diagnostic
> endpoint `/zosmf/test`, with the one profile. Tracked as
> [#347](https://github.com/mvslovers/mvsmf/issues/347) and
> [#460](https://github.com/mvslovers/mvsmf/issues/460).

## HTTP Method
PUT

## URL Path
`/zosmf/restconsoles/consoles/{console-name}`

## Path Parameters
- `console-name`: 2–8 chars (first alpha or `# $ @`). One logical console; echoed in the returned URLs.

## Request Headers
- `Content-Type`: `application/json` (required)

## Request Body

```json
{
    "cmd": "D T",
    "async": "N",
    "sol-key": "string",
    "unsol-key": "string",
    "unsol-detect-sync": "N",
    "unsol-detect-timeout": "20",
    "detect-time": "30"
}
```

| Field | Required | Description |
|-------|----------|-------------|
| `cmd` | yes | Command text, issued via SVC 34 (MGCR). Max 126 chars. |
| `async` | no | `Y`/`N` (default `N`). Changes the response shape. |
| `sol-key` | no | Plain substring; sets `sol-key-detected` if found in the response. |
| `solKeyReg` | no | `Y` → 400 (regex not supported). |
| `unsol-key` | no | Arm unsolicited-message detection — see [Detect Unsolicited Message](detections.md). |
| `unsol-detect-sync` | no | `Y` → block inline up to `unsol-detect-timeout`, return `status`/`msg`; else async. |
| `unsol-detect-timeout` | no | Sync poll bound in seconds (default 20, max 60). |
| `detect-time` | no | Async detection window in seconds (default 30). |
| `unsolKeyReg` | no | `Y` → 400 (regex not supported). |
| `system` | no | If set and not the local system → 400. |

## Response

### Synchronous (`async` omitted or `N`) — HTTP 200
After issuing, the MTT is polled until the response block stops growing: the
capture ends ~0.3 s after the line count last changed (three 0.10 s polls with
no new line), and in any case after ~3 s. A lone `D T` takes about 0.39 s —
four polls, which is the earliest the loop can return.

```json
{
    "cmd-response": "lines captured before the reply went quiet, joined by \\r (\"\" if none in time)",
    "cmd-response-key": "opaque key",
    "cmd-response-url": "http://host:port/zosmf/restconsoles/consoles/{name}/solmsgs/{key}",
    "cmd-response-uri": "/zosmf/restconsoles/consoles/{name}/solmsgs/{key}",
    "sol-key-detected": false
}
```

`sol-key-detected` is present only when `sol-key` was supplied.

**`cmd-response` holds what had arrived before the reply went quiet, and nothing
in the response says whether that was all of it.** A command whose reply pauses
mid-stream is cut at the pause. `P FTPD` returns `FTPD098I` alone; the
`FTPD099I`, `IEF404I` and `$HASP395` lines that follow about 2 s later are not
in it. HTTP 200, and nothing in the response marks it short. An empty
`cmd-response` is the extreme case of the same thing, not a separate one.

`cmd-response-key` / `-url` / `-uri` are the completion path: poll
[Collect Command Response](collect.md) for whatever arrived after the capture
converged. Real z/OSMF carries no "incomplete" flag either — the response key
is the affordance both offer instead.

Clients have to ask. Zowe CLI collects only when told to: `zowe zos-console
issue command` prints exactly what the sync capture returned unless
`--wait-to-collect <seconds>` is given, and with it `P FTPD` returns all four
lines. Completeness costs wall clock — 12.3 s against 0.4 s for the plain call,
measured — which is why it is opt-in on both sides.

**The window is deliberate and does not change** (issue #346). About 0.3 s of a
lone `D T`'s 0.39 s *is* the stability poll, so a 1 s quiet window would roughly
triple every console call — and it still would not have caught `P FTPD`, whose
reply pauses 2 s mid-stream. Nor is it free elsewhere: the #214 lock spans MGCR
through convergence, so every millisecond added here comes off the ~2.2
commands/s ceiling.

`cmd-response-url` (and `detection-url`, where present) take their host from the request's
`Host` header and their scheme from `X-Forwarded-Proto` — `https` when a reverse proxy
reports it, `http` otherwise. mvsMF itself only ever sees plain HTTP behind a
TLS-terminating proxy, so the header is the only source for the client's scheme.

### Asynchronous (`async` = `Y`) — HTTP 200
Returns without `cmd-response` (the `cmd-response-key`/`-url`/`-uri` only).

**It is not faster than the synchronous form, and deliberately so.** Since #214
the server still waits for the response block to settle before replying, because
an async command writes its echo and reply lines into the Master Trace Table
exactly like a synchronous one — returning early would let its lines land inside
another request's open block. What `async` saves is the payload, not the wait.
The cursor still starts at zero, so a later `collect` returns the whole block.

### With `unsol-key` (unsolicited detection)
Adds detection fields on top of the keys above:
- **async** (default): `detection-key`, `detection-url`, `detection-uri` — poll the URL for `waiting`/`detected`/`expired`.
- **sync** (`unsol-detect-sync=Y`): blocks up to `unsol-detect-timeout`, then returns `status` (`detected`/`timeout`) and `msg`.

See [Detect Unsolicited Message](detections.md).

## Error Responses
Console services use a `return-code`/`reason-code`/`reason` body (not `category`/`rc`/`message`), with one exception: the authorization refusal (first two rows of the table) uses the `category`/`rc`/`message`/`details` body of the data set and job services.

```json
{ "return-code": 1, "reason-code": 13, "reason": "..." }
```

| HTTP | return-code | reason-code | Cause |
|------|-------------|-------------|-------|
| 401 | | | No resolved user. Body in the `category`/`rc`/`message` form; the command was **not** issued. |
| 500 | | | No READ on `FACILITY MVSMF.CONSOLE`, or the profile is not defined (`category` 4, `rc` 8, `reason` 0, `details` "Authorization failed - You may not use this service."). The command was **not** issued; nothing is written to the operator console. |
| 400 | 1 | 6 | Content-Type not `application/json` |
| 400 | 1 | 12 | Body not valid JSON |
| 400 | 1 | 13 | `cmd` missing or empty |
| 400 | 1 | 14 | Bad console name (length/format) |
| 400 | 1 | 17 | Command length > 126 |
| 400 | 1 | 25 | Regex `sol-key`/`unsol-key` not supported |
| 400 | 1 | 5  | `system` is not the local system |
| 413 | 1 | 12 | Body longer than 65536 bytes (see [Request body size](../README.md#request-body-size)). Shares 1 / 12 with the 400 above: both are a body that cannot be used, and the status tells them apart. |
| 429 | 8 | 16 | Another console command is in progress; the command was **not** issued. |
| 500 | 8 | 1  | No storage for the request body; the command was **not** issued. The body is read to its end first, so the answer reaches the client (#412). |
| 500 | 8 | 14 | Command **was issued**, but its response could not be read: no storage for the response buffer, or the copy of the Master Trace Table could not be made (on the capture, on the anchor for `unsol-key`, or at the end of a synchronous `unsol-key` wait). A failed read is never answered as an empty `200`. |
| 503 | 8 | 15 | Command **was issued**; response/detection poll abandoned (server quiescing). |
| 503 | 8 | 17 | Server quiescing; the command was **not** issued. Checked before the command goes out, whether or not another command is in progress. |

> **`429 / 8 / 16` and `503 / 8 / 17` are safe to retry; `503 / 8 / 15` is not.**
> The first two are refusals *before* SVC 34 — nothing executed. Only `8 / 15`
> means the command already ran. The distinction is the whole reason they are
> separate reason codes: it decides whether an operator may re-send an `S`, `V`
> or `$P`.

> **`500 / 8 / 14` is post-issue as well.** The command ran; what failed is
> reading the table afterwards, so a blind retry re-issues it exactly as after
> `8 / 15`. It differs from `8 / 15` in the cause: the server could not make
> the copy it reads from, not a server that is going down. No key is returned,
> so there is nothing to collect.
> A single poll that cannot copy the table is skipped and the next one tried;
> the error is answered only when no poll of the capture got a copy, when the
> `unsol-key` anchor could not be taken (without one, every message already
> in the table would be reported as new), or when the last look of a synchronous
> `unsol-key` wait failed (`timeout` would claim the keyword did not appear).

> **`503 / 8 / 15` is a post-issue outcome, not a pre-issue failure.** The command
> has already executed (SVC 34 / MGCR) when the server begins quiescing; only the
> synchronous response capture or unsolicited-message detection is abandoned. A
> blind retry **re-issues the command** — harmless for a display (`D T`) but not
> for a state-changing command (`S`, `V`, `$P`). Treat it as "issued, result
> unavailable," not "not issued."

> **`P HTTPD` through this endpoint normally ends in `503 / 8 / 15` with a
> body.** The command stops the server that is answering it, so the response
> capture is abandoned and the report above is what comes back: status 503 and
> the `{return-code, reason-code, reason}` body. If the response is complete
> before the server notices the command, the answer is the ordinary `200`.
> (Until [#398](https://github.com/mvslovers/mvsmf/issues/398) the body was
> lost: the status line and headers went out, the body was refused because the
> server was already quiescing, and the client saw a 503 with an empty body.) A
> client reads the 503 as "the command ran; the server is going away" and does
> not send it again.
>
> **Ordering.** The answer carries `Connection: close`, so the connection is not
> reused. That is httpd's rule for a request whose body the server did not read,
> not an effect of the quiesce: the answers measured, a `D T` included, all
> carry it. A console command sent while the server is stopping is never
> answered `200` after the `P` has been answered. Measured in one run, a `P HTTPD`
> and seven `D T` sent in parallel 20 to 300 ms later: the two earliest were
> executed and answered `200`, three in the middle were refused `503 / 8 / 17`
> with a body (not issued), and the two latest were issued and answered
> `503 / 8 / 15`. Which one a request gets depends on when it arrives. A request
> sent after the answer to the `P` is reset (curl exit 56) and never reaches
> the handler; the command did not run.

## Implementation (MVS 3.8j)
mvsMF has no EMCS consoles or TSO address spaces. The command is issued with **SVC 34 (MGCR)**. Only around that call, mvsMF sets the authenticated user's ACEE in the address space (`ASXBSENV`), then puts the server's own user back; mvsMF checks READ on `FACILITY MVSMF.CONSOLE` before it reads the request (see the notice at the top), and the httpd route is an additional first layer, but there is no per-command check; the response is read from the **Master Trace Table (MTT)** via `clibmtt`, correlating the command echo and its responses by jobid + command text + MLWTO number. EMCS OPERPARM fields (`auth`, `routcode`, `mscope`, `storage`, `auto`) are accepted but ignored.

### One command at a time (#214)

Commands are serialized. The bracket runs from just before SVC 34 to the end of
convergence, so **at most one mvsMF response block is open in the MTT at a time**
— which is what makes a block a block, since every worker writes under the
address space's one source and MVS interleaves the table line by line rather than
block by block.

The acquire is conditional with a ~5 s budget; past that the request is refused
`429 / 8 / 16` rather than parking a worker. Measured ceiling for issued commands
is roughly **2.2/s**, and a command whose reply is slow holds the lock for the
whole poll window (2.1–3.1 s).

**Only the issuing path takes it.** `collect`, `detections` and the hardcopy log
write nothing to the table and run unserialized, so polling clients stay fully
parallel — the cost lands on the command rate, not the request rate.

Two things it does **not** cover, both by construction:

- **A command issued outside mvsMF** — an operator at a console, a TSO user with
  OPER, an automation task. Those cannot be locked against, and their lines can
  still end or contaminate a block.
- **`collect`**, which re-correlates long afterwards and outside the lock. It
  needs no lock: since #214 it asks the table for the echo it was handed out for,
  by the second recorded at issue, rather than for whatever matches now. What it
  still shares with the issuing path is the block *walk* — a foreign line
  carrying our source, or a blank source, is taken into the block here too.

On an httpd without the `cgictx` service there is no context to lock on and
requests proceed **unserialized** — the same graceful degradation the cursor
store makes.

### How the response block is identified

The **echo** is an MTT entry whose message text *is* the command — an exact
match after trailing blanks, not a substring. That distinction is load-bearing:
`strstr` over the formatted line also matches ordinary reply text (a `D A` cursor
matches `RAKF0004 INVALI`**`D A`**`TTEMPT TO ACCESS SYSTEM`, measured) and any
later command containing it (`D A,L`), and the search takes the newest match. At
issue time the newest echo is taken; `collect` takes the one carrying the second
recorded in its cursor (see [Collect](collect.md)).

**Known race, not closed:** the first poll runs immediately after SVC 34, before
the echo is guaranteed to be in the table, so a *previous* identical command
still in the window can be anchored on — converging on its stale block and
returning the previous response. Two closures were tried on target and both
measured worse than the race: by issue timestamp (MTT entries carry `hh.mm.ss`
and back-to-back requests land in the same second routinely, so it resolved to
the previous command's echo), and by a match count taken before issuing (a count
over a *wrapping* window — after any burst of one command its oldest echoes sit
at the aging edge, each new entry evicts one as ours is added, the count never
grows, and every capture returns empty). Closing it needs a stable position in
the MTT, and there is none across snapshots. Tracked in #214.

The echo's source field (`"STC  nnn"`) seeds the block, and following entries are
kept while they carry that source, a blank source (an MLWTO header such as
`IEE102I`), or a matching MLWTO continuation number. **Two things end the block:**
a differently attributed originator, and **the next command echo carrying our own
source** — a command echo starts a new block, so everything from it on, its reply
lines included, belongs to that command. A command with a *blank* source (JES2's
`SE '$HASP165 … ENDED'` on every job end that notifies a user, a timer's
`S ZTIMER`) is skipped rather than ending the block: it is no evidence that a new
block from our source has started, and taking it returned it as one of *our*
response lines.

"Command" here is a shape, not a field, and the field was looked for first: the
`MTENTRY` header `IEEZB806` documents as *flags set by caller* / *identifies
caller* (`mtentflg`, `mtenttag`, `mtentimm`) was read on this system for exactly
this question and does not separate an echo from a message — over 317 live entries
every one reads `0000` / `0001`, a `D T` echo and the `IEE136I` answering it
alike. What is used instead is the first token: an MVS message id carries a digit
(`IEE136I`, `$HASP395`, `RAKF0004`), an operator command does not (`D T`,
`P FTPD`, `V 500,ONLINE`). It is applied only to lines the walk would otherwise
take into the block, which is what bounds the cost of it being a heuristic —
`IEFACTRT` job accounting reads as command-shaped but carries a JOB source and
ends the block one test later anyway. `/zosmf/test?fn=mtt&hdr=1` dumps the header
if the question ever comes back.

**A command routed to another address space is the exception.** The echo carries
the *issuer's* source — mvsMF's own worker — while the reply to `F <stc>,...` is
written by the *target* started task under its own source. So while the block has
produced no line yet, the first differently attributed originator is adopted as
the block's source, once, provided it falls in the echo's own second. Without
that, every `MODIFY` to anything but HTTPD itself returned an empty
`cmd-response` (issue #174); `D T` and `F HTTPD,...` were unaffected only because
there the issuer *is* the target.

The same-second requirement is what keeps an unrelated message written between
the echo and the reply from hijacking the block. MTT timestamps are
second-granular, so that is as tight as correlation gets here.

**Historical:** before #214 every mvsMF worker shared one source with no
serialization, so two concurrent console requests picked up each other's lines —
measured at 5 of 12 responses contaminated under two competing clients. See
*One command at a time* above.

## Examples

### Using curl
```bash
curl -u USER:PASS -X PUT -H 'Content-Type: application/json' \
  -d '{"cmd":"D T"}' \
  http://mvs:1080/zosmf/restconsoles/consoles/defcn
```
