#!/bin/bash
#
# tests/load-674.sh -- concurrent writes into one PDS (#674)
#
# Requests that wrote members into the same partitioned data set at the same
# time overwrote each other's blocks: members ended up with another member's
# content, mixed, empty or missing, and the upload was answered 204. Writers of
# one data set now take turns. This run checks, against a PDS of its own:
#
#   overlap   ROUNDS times an upload that opens its data set only after an
#             earlier, overlapping upload into another library has ended: both
#             204
#   parallel  CLIENTS writers at once, MEMBERS members each, new and existing
#             ones, half of the writers through a catalog alias of the library;
#             then every member is read back and compared, and the members
#             nobody wrote must be unchanged
#   busy      one upload that takes longer than the wait: the other writers of
#             the library get 503 and change nothing; readers and writers of
#             another library do not wait
#   ifmatch   two conditional writes based on one ETag: 204 and 412
#   dirops    member delete and rename while an upload is running
#   log       RAKF names the user it refuses: no refusal for the server's own
#             user in the hardcopy log, so every call that checks authority ran
#             under the user of its request
#
# Run by name only, in a throwaway container:
#
#   eval "$(mvsce-target up)"
#   mbt run rest-tests --target env -- load-674
#   mvsce-target down "$MVSCE_TARGET_NAME"; mvsce-target list
#
# Knobs (environment), defaults in brackets:
#   CLIENTS [5]   MEMBERS [25]   LINES [150]   ROUNDS [10]
#   SERVER_USER [HTTPD]  the user the server runs under
#
# Any error reply fails the run, an S913 abend included.
#
# Run through mbt: the connection and the session token come from the target
# (tests/lib/conn.sh). The alias needs the authority to DEFINE ALIAS for the
# target user's data sets; without it the writers all use the real name and the
# run says so.

set -u

cd "$(dirname "$0")/.." || exit 1
. tests/lib/conn.sh

CLIENTS="${CLIENTS:-5}"
MEMBERS="${MEMBERS:-25}"
LINES="${LINES:-150}"
ROUNDS="${ROUNDS:-10}"
SERVER_USER="${SERVER_USER:-HTTPD}"
case "$CLIENTS$MEMBERS$LINES$ROUNDS" in
	*[!0-9]*) echo "ERROR: CLIENTS, MEMBERS, LINES and ROUNDS must be numbers" >&2; exit 1 ;;
esac

WORK="${MVSMF_CONN_DIR}/load674"
mkdir -p "$WORK" || exit 1

# 44 characters, the longest name there is: the 503 message must hold it
PDS="${MVSMF_USER}.LOAD674"
while [ "${#PDS}" -lt 35 ]; do PDS="${PDS}.PPPPPPPP"; done
if [ "${#PDS}" -lt 43 ]; then
	q=PPPPPPPP
	PDS="${PDS}.${q:0:$((43 - ${#PDS}))}"
fi
OTHER="${MVSMF_USER}.LOAD674.OTHER"
ALIAS="${MVSMF_USER}.LOAD674.ALIAS"
DS_URL="${BASE_URL}/zosmf/restfiles/ds"
BYSTANDERS=10

STARTED=$SECONDS
PASSED=0
FAILED=0
pass() { PASSED=$((PASSED + 1)); echo "  PASS: $1"; }
fail() {
	FAILED=$((FAILED + 1)); echo "  FAIL: $1"
	[ -n "${2:-}" ] && echo "        $2"
}
check() {	# DESCRIPTION EXPECTED ACTUAL
	if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected $2, got $3"; fi
}

req() { curl -s -K "$MVSMF_CURLRC" -H 'X-CSRF-ZOSMF-HEADER: 1' "$@"; }

# content MEMBER TAG FILE -- every line carries the member name, so a wrong
# member tells whose content it holds; TAG tells old from new.
content() {
	awk -v m="$1" -v t="$2" -v n="$LINES" 'BEGIN {
		for (i = 1; i <= n; i++) printf "%-8s LINE %04d OF %04d %s\n", m, i, n, t
	}' > "$3"
}

# put DSN MEMBER FILE OUT -- prints the status; OUT receives the reply
put() {
	req -o "$4" -w '%{http_code}' -X PUT -H 'Content-Type: text/plain' \
		--data-binary "@$3" "${DS_URL}/$1($2)"
}

# same DSN MEMBER FILE -- the member holds exactly the lines of FILE
same() {
	local code
	code=$(req -o "$WORK/got" -w '%{http_code}' "${DS_URL}/$1($2)")
	[ "$code" = 200 ] || return 1
	sed 's/ *$//' "$WORK/got" | cmp -s - "$3"
}

member_list() {
	req "${DS_URL}/${PDS}/member" | jq -r '.items[].member' | tr '\n' ' '
}

allocate() {	# DSN
	req -o /dev/null -X DELETE "${DS_URL}/$1"
	req -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
		-d '{"dsorg":"PO","recfm":"FB","lrecl":80,"blksize":3120,"primary":300,"secondary":100,"dirblk":60,"alcunit":"TRK"}' \
		"${DS_URL}/$1"
}

idcams() {	# COMMAND -- runs it as a job, prints the return code
	local reply url rc i
	reply=$(printf '%s\n' \
		"//LOAD674I JOB (ACCT),'LOAD674',CLASS=A,MSGCLASS=H" \
		'//S       EXEC PGM=IDCAMS' \
		'//SYSPRINT DD SYSOUT=*' \
		'//SYSIN    DD *' \
		" $1" \
		'/*' \
		'//' | req -X PUT -H 'Content-Type: text/plain' --data-binary @- \
		"${BASE_URL}/zosmf/restjobs/jobs")
	url=$(printf '%s' "$reply" | jq -r '.url // empty')
	[ -n "$url" ] || { echo "not submitted"; return; }
	for i in $(seq 60); do
		reply=$(req "$url")
		if [ "$(printf '%s' "$reply" | jq -r '.status // empty')" = OUTPUT ]; then
			rc=$(printf '%s' "$reply" | jq -r '.retcode // empty')
			echo "$rc"
			return
		fi
		sleep 2
	done
	echo "not finished"
}

cleanup() {
	idcams "DELETE ${ALIAS} ALIAS" >/dev/null
	req -o /dev/null -X DELETE "${DS_URL}/${PDS}"
	req -o /dev/null -X DELETE "${DS_URL}/${OTHER}"
}

check "allocate ${PDS}" 201 "$(allocate "$PDS")"
check "allocate ${OTHER}" 201 "$(allocate "$OTHER")"
mvsmf_on_exit cleanup

# ------------------------------------------------------------------- overlap
echo "=== an upload opens after an earlier, overlapping one has ended ==="

content ID NEW "$WORK/new.ID"
content ID OLD "$WORK/old.ID"
check "write ${PDS}(ID)" 204 "$(put "$PDS" ID "$WORK/old.ID" "$WORK/reply")"
check "write ${OTHER}(ID)" 204 "$(put "$OTHER" ID "$WORK/old.ID" "$WORK/reply")"

# piped_put DSN OUT -- uploads standard input into DSN(ID), as it arrives
piped_put() {
	req -o "$2" -w '%{http_code}' -X PUT -H 'Content-Type: text/plain' \
		-H 'Expect:' -T - "${DS_URL}/$1(ID)"
}

# B arrives while A is running and ends after it. It sends a few bytes at once
# -- no complete record, but curl does not send the request before the first of
# them -- and the rest after A has ended, so the data set of B is opened for
# output only then. Two libraries, so no write lock orders the two.
good=0
for i in $(seq "$ROUNDS"); do
	{ head -n 50 "$WORK/new.ID"; sleep 2; tail -n +51 "$WORK/new.ID"; } |
		piped_put "$PDS" "$WORK/reply.A" > "$WORK/code.A" &
	a=$!
	sleep 1
	b=$({ head -c 8 "$WORK/new.ID"; sleep 3; tail -c +9 "$WORK/new.ID"; } |
		piped_put "$OTHER" "$WORK/reply.B")
	wait "$a"
	if [ "$(cat "$WORK/code.A") $b" = "204 204" ]; then
		good=$((good + 1))
	else
		echo "    round $i: A $(cat "$WORK/code.A"), B $b $(head -c 200 "$WORK/reply.B")"
	fi
done
check "both uploads succeed in every round" "$ROUNDS" "$good"
if same "$OTHER" ID "$WORK/new.ID"; then pass "the later upload holds what was sent"
else fail "the later upload holds what was sent"; fi

# ------------------------------------------------------------------ parallel
echo "=== ${CLIENTS} writers, ${MEMBERS} members each, one PDS ==="

idcams "DELETE ${ALIAS} ALIAS" >/dev/null
# two cards: with a 44 character name the command would pass column 72
rc=$(idcams "DEFINE ALIAS (NAME(${ALIAS}) -
   RELATE(${PDS}))")
have_alias=1
if [ "$rc" != "CC 0000" ]; then
	have_alias=0
	echo "  SKIP: no alias (IDCAMS: $rc), every writer uses the real name"
fi

# Sequentially, before the run: the members nobody will touch, and the old
# content of every second member a writer will replace.
prefill_bad=0
for i in $(seq "$BYSTANDERS"); do
	m=$(printf 'BY%03d' "$i")
	content "$m" OLD "$WORK/old.$m"
	[ "$(put "$PDS" "$m" "$WORK/old.$m" "$WORK/reply")" = 204 ] || prefill_bad=1
done
for c in $(seq "$CLIENTS"); do
	for i in $(seq "$MEMBERS"); do
		m=$(printf 'W%dM%03d' "$c" "$i")
		content "$m" NEW "$WORK/new.$m"
		if [ $((i % 2)) = 0 ]; then
			content "$m" OLD "$WORK/old.$m"
			[ "$(put "$PDS" "$m" "$WORK/old.$m" "$WORK/reply")" = 204 ] || prefill_bad=1
		fi
	done
done
check "members written one at a time before the run" 0 "$prefill_bad"

writer() {	# CLIENT
	local c="$1" dsn="$PDS" i m code
	[ "$have_alias" = 1 ] && [ $((c % 2)) = 0 ] && dsn="$ALIAS"
	for i in $(seq "$MEMBERS"); do
		m=$(printf 'W%dM%03d' "$c" "$i")
		code=$(put "$dsn" "$m" "$WORK/new.$m" "$WORK/reply.$m")
		echo "$m $code" >> "$WORK/codes.$c"
	done
}

for c in $(seq "$CLIENTS"); do writer "$c" & done
wait

total=0; acked=0; right=0; errors=0; kept=0; lost=""
while read -r m code; do
	total=$((total + 1))
	if [ "$code" = 204 ]; then
		acked=$((acked + 1))
		if same "$PDS" "$m" "$WORK/new.$m"; then right=$((right + 1)); else lost="$lost $m"; fi
		continue
	fi
	errors=$((errors + 1))
	echo "    $m: $code $(head -c 200 "$WORK/reply.$m")"
	# refused: the old content, or no member at all
	if [ -f "$WORK/old.$m" ]; then
		same "$PDS" "$m" "$WORK/old.$m" && kept=$((kept + 1))
	else
		[ "$(req -o /dev/null -w '%{http_code}' "${DS_URL}/${PDS}($m)")" = 404 ] && kept=$((kept + 1))
	fi
done < <(cat "$WORK"/codes.*)

echo "  writes $total, answered 204 $acked, errors $errors"
check "every write was answered" $((CLIENTS * MEMBERS)) "$total"
check "no error reply" 0 "$errors"
check "every member answered 204 holds what was sent${lost:+ (wrong:$lost)}" "$acked" "$right"
check "every refused member is as it was before" $((total - acked)) "$kept"
intact=0
for i in $(seq "$BYSTANDERS"); do
	m=$(printf 'BY%03d' "$i")
	same "$PDS" "$m" "$WORK/old.$m" && intact=$((intact + 1))
done
check "members nobody wrote are unchanged" "$BYSTANDERS" "$intact"

# ---------------------------------------------------------------------- busy
echo "=== a long upload and the writers behind it ==="

content KEEP OLD "$WORK/old.KEEP"
content KEEP NEW "$WORK/new.KEEP"
content SLOW NEW "$WORK/new.SLOW"
check "write KEEP" 204 "$(put "$PDS" KEEP "$WORK/old.KEEP" "$WORK/reply")"

# slow_put SECONDS [HEADER] -- uploads SLOW with a pause in the middle of the
# body. A line every two seconds keeps the server's ten second receive limit
# away.
slow_put() {
	{
		head -n 50 "$WORK/new.SLOW"
		local i=51
		while [ "$i" -le $((50 + $1 / 2)) ]; do
			sleep 2
			sed -n "${i}p" "$WORK/new.SLOW"
			i=$((i + 1))
		done
		tail -n +"$i" "$WORK/new.SLOW"
	} | req -o "$WORK/reply.SLOW" -w '%{http_code}' -X PUT \
		-H 'Content-Type: text/plain' -H 'Expect:' ${2:+-H "$2"} -T - \
		"${DS_URL}/${PDS}(SLOW)" > "$WORK/code.SLOW"
}

slow_put 24 &
slow=$!
sleep 2

started=$(date +%s)
check "a second writer of the library gets 503" 503 \
	"$(put "$PDS" KEEP "$WORK/new.KEEP" "$WORK/reply")"
waited=$(($(date +%s) - started))
if [ "$waited" -ge 9 ]; then pass "after waiting (${waited}s)"; else fail "after waiting" "${waited}s"; fi
if grep -qF "Data set ${PDS} is in use by another write request; try again later" "$WORK/reply"
then pass "the message names the data set (${#PDS} characters) and is complete"
else fail "the message names the data set and is complete" "$(head -c 250 "$WORK/reply")"; fi
if same "$PDS" KEEP "$WORK/old.KEEP"; then pass "the member is unchanged, and reading it does not wait"
else fail "the member is unchanged, and reading it does not wait"; fi
check "a writer of another library does not wait" 204 \
	"$(put "$OTHER" KEEP "$WORK/new.KEEP" "$WORK/reply")"
wait "$slow"
check "the long upload succeeds" 204 "$(cat "$WORK/code.SLOW")"
if same "$PDS" SLOW "$WORK/new.SLOW"; then pass "and holds what was sent"
else fail "and holds what was sent"; fi
check "afterwards the second writer succeeds" 204 \
	"$(put "$PDS" KEEP "$WORK/new.KEEP" "$WORK/reply")"

# ------------------------------------------------------------------- ifmatch
echo "=== two conditional writes based on one ETag ==="

content SLOW OLD "$WORK/old.SLOW"
content SLOW TWO "$WORK/two.SLOW"
check "write SLOW" 204 "$(put "$PDS" SLOW "$WORK/old.SLOW" "$WORK/reply")"
etag=$(req -D - -o /dev/null -H 'X-IBM-Return-Etag: true' "${DS_URL}/${PDS}(SLOW)" |
	tr -d '\r' | awk 'tolower($1) == "etag:" { print $2 }')
if [ -n "$etag" ]; then pass "read the ETag"; else fail "read the ETag"; fi

# the second starts while the first is inside its body: without the lock both
# compare the ETag before anything has changed, and both are answered 204
slow_put 4 "If-Match: ${etag}" &
slow=$!
sleep 1
second=$(req -o "$WORK/reply" -w '%{http_code}' -X PUT -H 'Content-Type: text/plain' \
	-H "If-Match: ${etag}" --data-binary "@$WORK/two.SLOW" "${DS_URL}/${PDS}(SLOW)")
wait "$slow"
check "the first conditional write succeeds" 204 "$(cat "$WORK/code.SLOW")"
check "the second is refused" 412 "$second"
if same "$PDS" SLOW "$WORK/new.SLOW"; then pass "the member holds the first write"
else fail "the member holds the first write"; fi

# -------------------------------------------------------------------- dirops
echo "=== delete and rename while an upload is running ==="

content GONE OLD "$WORK/old.GONE"
content MOVE OLD "$WORK/old.MOVE"
check "write GONE" 204 "$(put "$PDS" GONE "$WORK/old.GONE" "$WORK/reply")"
check "write MOVE" 204 "$(put "$PDS" MOVE "$WORK/old.MOVE" "$WORK/reply")"

slow_put 4 &
slow=$!
sleep 1
req -o "$WORK/reply.del" -w '%{http_code}' -X DELETE "${DS_URL}/${PDS}(GONE)" > "$WORK/code.del" &
del=$!
req -o "$WORK/reply.ren" -w '%{http_code}' -X PUT -H 'Content-Type: application/json' \
	-d "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${PDS}\",\"member\":\"MOVE\"}}" \
	"${DS_URL}/${PDS}(MOVED)" > "$WORK/code.ren" &
ren=$!
wait "$slow" "$del" "$ren"

check "the upload succeeds" 204 "$(cat "$WORK/code.SLOW")"
check "the delete succeeds" 204 "$(cat "$WORK/code.del")"
check "the rename succeeds" 204 "$(cat "$WORK/code.ren")"
if same "$PDS" SLOW "$WORK/new.SLOW"; then pass "the uploaded member is intact"
else fail "the uploaded member is intact"; fi
if same "$PDS" MOVED "$WORK/old.MOVE"; then pass "the renamed member is intact"
else fail "the renamed member is intact"; fi
list=" $(member_list)"
case "$list" in
	*" GONE "*|*" MOVE "*) fail "the deleted and the old name are gone" "$list" ;;
	*) pass "the deleted and the old name are gone" ;;
esac

# ----------------------------------------------------------------------- log
echo "=== no refusal for the server's own user ==="

# only what was written since this run started; 999s is the most the service takes
since=$((SECONDS - STARTED + 1))
[ "$since" -le 999 ] || since=999
log=$(req "${BASE_URL}/zosmf/restconsoles/v1/log?timeRange=${since}s")
if printf '%s' "$log" | grep -q 'IEF\|HTTPD\|MVSMF\|JOB'; then
	check "no RAKF000A for ${SERVER_USER}" 0 \
		"$(printf '%s' "$log" | grep -o "RAKF000A *${SERVER_USER} " | wc -l | tr -d ' ')"
else
	echo "  SKIP: the hardcopy log could not be read"
fi

echo
echo "=== load-674: $PASSED passed, $FAILED failed ==="
[ "$FAILED" = 0 ]
