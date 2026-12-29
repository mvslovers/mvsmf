#!/bin/bash
#
# tests/load-693.sh -- concurrent writes into one sequential data set (#693)
#
# Two requests that wrote one sequential data set at the same time could both
# be answered 204 while the data set held a mix of both contents. Writers of
# one data set now take turns. This run checks, against data sets of its own:
#
#   overlap  A sends half of its body, B writes all of its, A sends the rest;
#            RUNS times with Content-Length and RUNS times chunked, B through a
#            catalog alias in every second run. The data set must hold exactly
#            the content of one write that was answered 204
#   busy     one upload that takes longer than the wait: the other writers get
#            503 and change nothing; readers and writers of another data set
#            do not wait
#   ifmatch  two conditional writes based on one ETag: 204 and 412
#   abort    a client that drops the connection leaves no lock behind
#   held     a job holds a data set and a PDS with DISP=OLD together with the
#            write lock, as another server writing them does: every write,
#            delete and rename, by the real name or an alias, gets 503
#   noenq    a job holds a data set with DISP=OLD without the lock: the write
#            fails, and not with "not found"
#
# Run by name only, in a throwaway container:
#
#   eval "$(mvsce-target up)"
#   mbt run rest-tests --target env -- load-693
#   mvsce-target down "$MVSCE_TARGET_NAME"; mvsce-target list
#
# Knobs (environment), defaults in brackets:
#   RUNS [20]   LINES [500]
#
# A write refused with an S913 abend is counted apart and does not fail the
# overlap part: it is the known loss of a request's identity when another
# request ends, not the subject here. Its write lock is released by the
# recovery, and the data set must still hold the other write.
#
# The held and noenq parts need a target user who may submit jobs that run the
# procedure ASMFCLG, and may read the hardcopy log. The alias needs the
# authority to DEFINE ALIAS; without it those checks are skipped and the run
# says so.
#
# Run through mbt: the connection and the session token come from the target
# (tests/lib/conn.sh).

set -u

cd "$(dirname "$0")/.." || exit 1
. tests/lib/conn.sh

RUNS="${RUNS:-20}"
LINES="${LINES:-500}"
case "$RUNS$LINES" in
	*[!0-9]*) echo "ERROR: RUNS and LINES must be numbers" >&2; exit 1 ;;
esac

WORK="${MVSMF_CONN_DIR}/load693"
mkdir -p "$WORK" || exit 1

SEQ="${MVSMF_USER}.LOAD693.SEQ"
OTHER="${MVSMF_USER}.LOAD693.OTHER"
BARE="${MVSMF_USER}.LOAD693.BARE"
PDS="${MVSMF_USER}.LOAD693.PDS"
ALIAS="${MVSMF_USER}.LOAD693.SEQA"
PDSALIAS="${MVSMF_USER}.LOAD693.PDSA"
DS_URL="${BASE_URL}/zosmf/restfiles/ds"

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

# content TAG FILE -- every line says whose it is
content() {
	awk -v t="$1" -v n="$LINES" 'BEGIN {
		for (i = 1; i <= n; i++) printf "%-8s LINE %04d OF %04d\n", t, i, n
	}' > "$2"
}

# put TARGET FILE OUT -- prints the status; OUT receives the reply
put() {
	req -o "$3" -w '%{http_code}' -X PUT -H 'Content-Type: text/plain' \
		--data-binary "@$2" "${DS_URL}/$1"
}

# same TARGET FILE -- the target holds exactly the lines of FILE
same() {
	local code
	code=$(req -o "$WORK/got" -w '%{http_code}' "${DS_URL}/$1")
	[ "$code" = 200 ] || return 1
	sed 's/ *$//' "$WORK/got" | cmp -s - "$2"
}

# slow_put TARGET FILE MODE SECONDS NAME [HEADER] -- uploads FILE with a pause
# of SECONDS in the middle of the body, MODE "length" or "chunked". The server
# gives a body up after ten seconds without a byte, so a long pause is made of
# single lines. NAME.code and NAME.reply receive the answer.
# With EARLY=1 in the environment the pause comes inside the first line, so the
# server has the request but no record to write yet. (curl sends its headers
# only with the first bytes of the body.)
slow_put() {
	local half=$(($(wc -l < "$2") / 2)) framing=()
	[ "$3" = length ] && framing=(-H "Content-Length: $(wc -c < "$2")" -H 'Transfer-Encoding:')
	{
		if [ -n "${EARLY:-}" ]; then
			head -c 10 "$2"
			sleep "$4"
			tail -c +11 "$2"
		else
			head -n "$half" "$2"
			local i=$((half + 1)) waited=0
			while [ "$waited" -lt "$4" ]; do
				sleep 2
				sed -n "${i}p" "$2"
				i=$((i + 1))
				waited=$((waited + 2))
			done
			tail -n +"$i" "$2"
		fi
	} | req -o "$WORK/$5.reply" -w '%{http_code}' -X PUT \
		-H 'Content-Type: text/plain' -H 'Expect:' "${framing[@]}" \
		${6:+-H "$6"} -T - "${DS_URL}/$1" > "$WORK/$5.code"
}

allocate() {	# DSN DSORG
	local dir=""
	[ "$2" = PO ] && dir=',"dirblk":10'
	req -o /dev/null -X DELETE "${DS_URL}/$1"
	req -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
		-d "{\"dsorg\":\"$2\",\"recfm\":\"FB\",\"lrecl\":80,\"blksize\":3120,\"primary\":20,\"secondary\":10,\"alcunit\":\"TRK\"${dir}}" \
		"${DS_URL}/$1"
}

submit() {	# reads the JCL, prints the job url
	req -X PUT -H 'Content-Type: text/plain' --data-binary @- \
		"${BASE_URL}/zosmf/restjobs/jobs" | jq -r '.url // empty'
}

job_rc() {	# URL -- waits for the job, prints its return code
	local reply i
	for i in $(seq 90); do
		reply=$(req "$1")
		if [ "$(printf '%s' "$reply" | jq -r '.status // empty')" = OUTPUT ]; then
			printf '%s' "$reply" | jq -r '.retcode // empty'
			return
		fi
		sleep 2
	done
	echo "not finished"
}

idcams() {	# COMMAND... -- one card per argument, prints the return code
	local url
	url=$({
		printf '%s\n' \
			"//LOAD693I JOB (ACCT),'LOAD693',CLASS=A,MSGCLASS=H" \
			'//S       EXEC PGM=IDCAMS' \
			'//SYSPRINT DD SYSOUT=*' \
			'//SYSIN    DD *'
		printf ' %s\n' "$@"
		printf '%s\n' '/*' '//'
	} | submit)
	[ -n "$url" ] || { echo "not submitted"; return; }
	job_rc "$url"
}

# hold_job TAG SECONDS LOCK DSN... -- a job that holds every DSN with DISP=OLD
# for SECONDS; with LOCK=lock it takes their write locks too. It says
# "LOAD693 TAG HELD" on the console once it has both. Prints the job url.
hold_job() {
	local tag="$1" seconds="$2" lock="$3" i=0 dsn
	shift 3
	{
		printf '%s\n' \
			"//LOAD693H JOB (ACCT),'LOAD693',CLASS=A,MSGCLASS=H" \
			'//S       EXEC ASMFCLG' \
			'//ASM.SYSIN DD *' \
			'HOLD     CSECT' \
			'         SAVE  (14,12)' \
			'         BALR  12,0' \
			'         USING *,12' \
			'         ST    13,SAVE+4' \
			'         LA    13,SAVE'
		if [ "$lock" = lock ]; then
			for dsn in "$@"; do
				i=$((i + 1))
				echo "         ENQ   (QNAME,RN${i},E,44,SYSTEM)"
			done
		fi
		printf '%s\n' \
			"         WTO   'LOAD693 ${tag} HELD'" \
			'         STIMER WAIT,BINTVL=TIME' \
			'         L     13,SAVE+4' \
			'         RETURN (14,12),RC=0' \
			"TIME     DC    F'$((seconds * 100))'" \
			'SAVE     DS    18F' \
			"QNAME    DC    CL8'MVSLDSW '"
		i=0
		for dsn in "$@"; do
			i=$((i + 1))
			echo "RN${i}      DC    CL44'${dsn}'"
		done
		printf '%s\n' '         END   HOLD' '/*'
		i=0
		for dsn in "$@"; do
			i=$((i + 1))
			echo "//GO.HOLD${i} DD DSN=${dsn},DISP=OLD"
		done
		echo '//'
	} | submit
}

held() {	# TAG -- waits until the job says it holds
	local i
	for i in $(seq 60); do
		req "${BASE_URL}/zosmf/restconsoles/v1/log?timeRange=3m" |
			grep -q "LOAD693 $1 HELD" && return 0
		sleep 2
	done
	return 1
}

cleanup() {
	idcams "DELETE ${ALIAS} ALIAS" "DELETE ${PDSALIAS} ALIAS" >/dev/null
	local d
	for d in "$SEQ" "$OTHER" "$BARE" "$PDS"; do
		req -o /dev/null -X DELETE "${DS_URL}/$d"
	done
}

check "allocate ${SEQ}" 201 "$(allocate "$SEQ" PS)"
check "allocate ${OTHER}" 201 "$(allocate "$OTHER" PS)"
check "allocate ${BARE}" 201 "$(allocate "$BARE" PS)"
check "allocate ${PDS}" 201 "$(allocate "$PDS" PO)"
mvsmf_on_exit cleanup

idcams "DELETE ${ALIAS} ALIAS" "DELETE ${PDSALIAS} ALIAS" >/dev/null
rc=$(idcams "DEFINE ALIAS (NAME(${ALIAS}) RELATE(${SEQ}))" \
	"DEFINE ALIAS (NAME(${PDSALIAS}) RELATE(${PDS}))")
have_alias=1
if [ "$rc" != "CC 0000" ]; then
	have_alias=0
	echo "  SKIP: no alias (IDCAMS: $rc), every writer uses the real name"
fi

content AAAA "$WORK/a"
content BBBB "$WORK/b"

# ------------------------------------------------------------------- overlap
for mode in length chunked; do
	echo "=== ${RUNS} overlapping writes, A ${mode} ==="
	clean=0; both=0; s913=0; codes=""
	for i in $(seq "$RUNS"); do
		dsn="$SEQ"
		[ "$have_alias" = 1 ] && [ $((i % 2)) = 0 ] && dsn="$ALIAS"
		slow_put "$SEQ" "$WORK/a" "$mode" 4 A &
		slow=$!
		sleep 1
		b=$(put "$dsn" "$WORK/b" "$WORK/B.reply")
		wait "$slow"
		a=$(cat "$WORK/A.code")
		if [ "$a $b" = "204 204" ]; then
			both=$((both + 1))
		elif { [ "$a" = 500 ] && grep -q '913' "$WORK/A.reply"; } ||
		     { [ "$b" = 500 ] && grep -q '913' "$WORK/B.reply"; }; then
			s913=$((s913 + 1))
		else
			codes="$codes $a/$b"
		fi
		if { [ "$a" = 204 ] && same "$SEQ" "$WORK/a"; } ||
		   { [ "$b" = 204 ] && same "$SEQ" "$WORK/b"; }; then
			clean=$((clean + 1))
		fi
	done
	check "${mode}: the data set holds the content of one acknowledged write" "$RUNS" "$clean"
	echo "  both 204 in $both runs, one refused with S913 in $s913"
	check "${mode}: no other answer${codes:+ (A/B:$codes)}" "$RUNS" $((both + s913))
done

# ---------------------------------------------------------------------- busy
echo "=== a long upload and the writers behind it ==="

content OLD "$WORK/old"
check "write the data set" 204 "$(put "$SEQ" "$WORK/old" "$WORK/reply")"

slow_put "$SEQ" "$WORK/a" length 24 A &
slow=$!
sleep 2

# the reader asks while the writer is inside its body
started=$(date +%s)
code=$(req -o /dev/null -w '%{http_code}' "${DS_URL}/${SEQ}")
waited=$(($(date +%s) - started))
if [ "$code" = 200 ] && [ "$waited" -lt 5 ]; then pass "a reader does not wait (${waited}s)"
else fail "a reader does not wait" "status $code after ${waited}s"; fi

started=$(date +%s)
check "a writer of another data set succeeds" 204 "$(put "$OTHER" "$WORK/b" "$WORK/reply")"
waited=$(($(date +%s) - started))
if [ "$waited" -lt 5 ]; then pass "and does not wait (${waited}s)"; else fail "and does not wait" "${waited}s"; fi

targets="$SEQ"
[ "$have_alias" = 1 ] && targets="$targets $ALIAS"
for dsn in $targets; do
	started=$(date +%s)
	check "a second writer of ${dsn} gets 503" 503 "$(put "$dsn" "$WORK/b" "$WORK/reply")"
	waited=$(($(date +%s) - started))
	if [ "$waited" -ge 9 ]; then pass "after waiting (${waited}s)"; else fail "after waiting" "${waited}s"; fi
	if grep -qF "Data set ${dsn} is in use by another write request; try again later" "$WORK/reply"
	then pass "the message names the data set"
	else fail "the message names the data set" "$(head -c 250 "$WORK/reply")"; fi
done
wait "$slow"
check "the long upload succeeds" 204 "$(cat "$WORK/A.code")"
if same "$SEQ" "$WORK/a"; then pass "and the data set holds what it sent"
else fail "and the data set holds what it sent"; fi

# ------------------------------------------------------------------- ifmatch
echo "=== two conditional writes based on one ETag ==="

check "write the data set" 204 "$(put "$SEQ" "$WORK/old" "$WORK/reply")"
etag=$(req -D - -o /dev/null -H 'X-IBM-Return-Etag: true' "${DS_URL}/${SEQ}" |
	tr -d '\r' | awk 'tolower($1) == "etag:" { print $2 }')
if [ -n "$etag" ]; then pass "read the ETag"; else fail "read the ETag"; fi

# the first pauses inside its first line, so that nothing is written yet when
# the second compares the ETag: without the lock both are answered 204
EARLY=1 slow_put "$SEQ" "$WORK/a" length 4 A "If-Match: ${etag}" &
slow=$!
sleep 1
second=$(req -o "$WORK/reply" -w '%{http_code}' -X PUT -H 'Content-Type: text/plain' \
	-H "If-Match: ${etag}" --data-binary "@$WORK/b" "${DS_URL}/${SEQ}")
wait "$slow"
check "the first conditional write succeeds" 204 "$(cat "$WORK/A.code")"
check "the second is refused" 412 "$second"
if same "$SEQ" "$WORK/a"; then pass "the data set holds the first write"
else fail "the data set holds the first write"; fi

# --------------------------------------------------------------------- abort
echo "=== a client that goes away ==="

rm -f "$WORK/A.code"
slow_put "$SEQ" "$WORK/a" length 30 A "X-Load693: abort" &
slow=$!
sleep 3
# the curl of the upload, not the shells around it
if pkill -x curl -f 'X-Load693: abort' || pkill -f '^curl .*X-Load693: abort'; then
	pass "the client dropped its upload"
else
	fail "the client dropped its upload" "no curl to kill"
fi
wait "$slow" 2>/dev/null
started=$(date +%s)
check "the next writer succeeds" 204 "$(put "$SEQ" "$WORK/b" "$WORK/reply")"
waited=$(($(date +%s) - started))
if [ "$waited" -lt 9 ]; then pass "without running into a lock (${waited}s)"
else fail "without running into a lock" "${waited}s"; fi

# ---------------------------------------------------------------------- held
echo "=== a job holds the data sets with DISP=OLD and their write locks ==="

content KEEP "$WORK/keep"
check "write the data set" 204 "$(put "$SEQ" "$WORK/old" "$WORK/reply")"
check "write member KEEP" 204 "$(put "${PDS}(KEEP)" "$WORK/keep" "$WORK/reply")"

url=$(hold_job H1 120 lock "$SEQ" "$PDS")
if [ -n "$url" ] && held H1; then
	pass "the job holds both"

	refused() {	# DESCRIPTION NAME CURL-ARGS...
		local what="$1" name="$2" code started waited
		shift 2
		started=$(date +%s)
		code=$(req -o "$WORK/reply" -w '%{http_code}' "$@")
		waited=$(($(date +%s) - started))
		check "$what gets 503" 503 "$code"
		if [ "$waited" -ge 9 ]; then pass "$what: after waiting (${waited}s)"
		else fail "$what: after waiting" "${waited}s: $(head -c 250 "$WORK/reply")"; fi
		if grep -qF "Data set ${name} is in use" "$WORK/reply"
		then pass "$what: the message names ${name}"
		else fail "$what: the message names ${name}" "$(head -c 250 "$WORK/reply")"; fi
	}

	text=(-X PUT -H 'Content-Type: text/plain' --data-binary "@$WORK/b")
	ren=(-X PUT -H 'Content-Type: application/json' -d "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${PDS}\",\"member\":\"KEEP\"}}")

	refused "PUT of the data set" "$SEQ" "${text[@]}" "${DS_URL}/${SEQ}"
	[ "$have_alias" = 1 ] &&
		refused "PUT through its alias" "$ALIAS" "${text[@]}" "${DS_URL}/${ALIAS}"
	refused "PUT of a member" "$PDS" "${text[@]}" "${DS_URL}/${PDS}(KEEP)"
	refused "DELETE of a member" "$PDS" -X DELETE "${DS_URL}/${PDS}(KEEP)"
	refused "rename of a member" "$PDS" "${ren[@]}" "${DS_URL}/${PDS}(MOVED)"
	if [ "$have_alias" = 1 ]; then
		refused "PUT of a member through the alias" "$PDSALIAS" \
			"${text[@]}" "${DS_URL}/${PDSALIAS}(KEEP)"
	fi
	# the name of a held data set comes from the catalog, through IDCAMS: ask
	# for it from several requests at once, with data set lists beside them
	if [ "$have_alias" = 1 ]; then
		for i in 1 2 3; do
			req -o /dev/null -w '%{http_code}' "${text[@]}" \
				"${DS_URL}/${ALIAS}" > "$WORK/burst.$i" &
			req -o /dev/null -w '%{http_code}' \
				"${DS_URL}?dslevel=${MVSMF_USER}.LOAD693.**" > "$WORK/list.$i" &
		done
		wait
		check "three writers through the alias at once get 503" "503503503" \
			"$(cat "$WORK"/burst.*)"
		check "data set lists beside them succeed" "200200200" "$(cat "$WORK"/list.*)"
	fi
	check "the job ended well" "CC 0000" "$(job_rc "$url")"
	if same "$SEQ" "$WORK/old"; then pass "the data set is unchanged"
	else fail "the data set is unchanged"; fi
	if same "${PDS}(KEEP)" "$WORK/keep"; then pass "the member is unchanged"
	else fail "the member is unchanged"; fi
else
	fail "the job holds both" "no 'LOAD693 H1 HELD' on the console (${url:-not submitted})"
fi

# --------------------------------------------------------------------- noenq
echo "=== a job holds a data set with DISP=OLD and no lock ==="

check "write the data set" 204 "$(put "$BARE" "$WORK/old" "$WORK/reply")"
url=$(hold_job H2 30 nolock "$BARE")
if [ -n "$url" ] && held H2; then
	pass "the job holds it"
	code=$(put "$BARE" "$WORK/b" "$WORK/reply")
	check "PUT fails with 500, not 404" 500 "$code"
	echo "        reply: $(head -c 200 "$WORK/reply")"
	check "the job ended well" "CC 0000" "$(job_rc "$url")"
	if same "$BARE" "$WORK/old"; then pass "the data set is unchanged"
	else fail "the data set is unchanged"; fi
	check "PUT succeeds once the job is gone" 204 "$(put "$BARE" "$WORK/b" "$WORK/reply")"
else
	fail "the job holds it" "no 'LOAD693 H2 HELD' on the console (${url:-not submitted})"
fi

echo
echo "=== load-693: $PASSED passed, $FAILED failed ==="
[ "$FAILED" = 0 ]
