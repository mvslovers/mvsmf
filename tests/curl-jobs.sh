#!/bin/bash
# =========================================================================
# mvsMF Jobs REST API - curl test suite
#
# Tests all job endpoints:
#   1. PUT  /zosmf/restjobs/jobs              (submit inline JCL)
#   2. PUT  /zosmf/restjobs/jobs              (submit from dataset)
#   3. GET  /zosmf/restjobs/jobs              (list jobs)
#   4. GET  /zosmf/restjobs/jobs/{name}/{id}  (job status)
#   5. GET  /zosmf/restjobs/jobs/{name}/{id}/files          (spool files)
#   6. GET  /zosmf/restjobs/jobs/{name}/{id}/files/{ddid}/records (records)
#   7. DELETE /zosmf/restjobs/jobs/{name}/{id}  (purge, also of a job whose
#      output a device holds)
#   8. PUT  /zosmf/restjobs/jobs/{name}/{id}  (cancel)
#
# Prerequisites:
#   - Run through mbt (see Usage), which hands over the target's
#     connection (tests/lib/conn.sh)
#   - curl and jq must be installed
#
# Usage:
#   mbt run rest-tests -- curl-jobs [--setup] [--cleanup]
#     --setup    Create test PDS and upload JCL member (for dataset submit)
#     --cleanup  Delete test PDS after tests
#
# test_submit_requires_read (#541) needs a further user test2
# (MVSMF_CURLRC2, tests/lib/conn.sh) and CHANGES the system under test: it
# writes SYS1.SECURE.CNTL(PROFILES) and reloads it with RAKFPROF, then puts
# the member back the way it found it. It does nothing unless
# MVSMF_SUBMIT_AUTH_WRITE_PROFILES=yes is set -- use a throwaway container,
# never a real system.
# =========================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${SCRIPT_DIR}/lib/conn.sh"
. "${SCRIPT_DIR}/lib/body.sh"

# mvsMF reads the userid from the ACEE, where RACF keeps it canonical (upper
# case). conn.sh folds MVSMF_USER already; this copy keeps the comparisons
# readable on their own.
MVSMF_USER_UC=$(printf '%s' "${MVSMF_USER}" | tr '[:lower:]' '[:upper:]')
JCL_DIR="${SCRIPT_DIR}/jcl"
TEST_PDS="${MVSMF_USER}.MVSMF.TESTJCL"

# --- state ---
PASSED=0
FAILED=0
SKIPPED=0
TOTAL=0
SUBMIT_JOBNAME=""
SUBMIT_JOBID=""
DO_SETUP=0
DO_CLEANUP=0
SETUP_DONE=0

for arg in "$@"; do
	case "$arg" in
		--setup)   DO_SETUP=1 ;;
		--cleanup) DO_CLEANUP=1 ;;
	esac
done

# When a skip is right, and when it is a failure wearing a disguise
# ---------------------------------------------------------------------------
# A skip is right when the precondition is something this suite did not create
# and cannot: other jobs on the system, a data set that only exists on one
# stand, an ACTIVE started task, a client capability (python3, a Zowe CLI flag),
# or a defect with a ticket behind it.
#
# A skip is wrong -- and reports a broken run as green -- when the precondition
# is something this suite created through the very API under test, or was
# explicitly asked to create with --setup. Its absence then means that API
# misbehaved, and that has to be red. This is #304: the dataset-submit path went
# unexercised for months behind exactly such a skip.
#
# Downstream skips ("no submitted job") are fine as they are: they only fire
# after an assertion has already failed, so the run is red regardless.
# =========================================================================
# Helpers
# =========================================================================

pass() {
	PASSED=$((PASSED + 1))
	TOTAL=$((TOTAL + 1))
	echo "  PASS: $1"
}

fail() {
	FAILED=$((FAILED + 1))
	TOTAL=$((TOTAL + 1))
	echo "  FAIL: $1"
	if [ -n "${2:-}" ]; then
		echo "        $2"
	fi
}

skip() {
	SKIPPED=$((SKIPPED + 1))
	TOTAL=$((TOTAL + 1))
	echo "  SKIP: $1"
}

# A precondition that --setup was supposed to establish is a failure when
# --setup was requested, and only a skip when it was not. Reporting it as a skip
# either way is what let a broken setup look green (#304).
missing_precondition() {
	local label="$1" reason="$2"
	if [ "$DO_SETUP" -eq 1 ]; then
		fail "$label" "$reason (--setup was requested)"
	else
		skip "$label ($reason)"
	fi
}

assert_http_status() {
	local expected="$1"
	local actual="$2"
	local label="$3"
	if [ "$actual" = "$expected" ]; then
		pass "$label (HTTP $actual)"
	else
		fail "$label" "expected HTTP $expected, got $actual"
	fi
}

assert_json_field() {
	local json="$1"
	local field="$2"
	local expected="$3"
	local label="$4"
	local actual
	actual=$(echo "$json" | jq -r "$field" 2>/dev/null) || actual=""
	if [ "$actual" = "$expected" ]; then
		pass "$label ($field=$actual)"
	else
		fail "$label" "$field: expected '$expected', got '$actual'"
	fi
}

assert_json_field_exists() {
	local json="$1"
	local field="$2"
	local label="$3"
	local val rc=0
	val=$(echo "$json" | jq -e "$field" 2>/dev/null) || rc=$?
	if [ $rc -eq 0 ] && [ "$val" != "null" ]; then
		pass "$label ($field present)"
	else
		fail "$label" "$field missing or null"
	fi
}

assert_json_array_nonempty() {
	local json="$1"
	local label="$2"
	local len
	len=$(echo "$json" | jq 'length' 2>/dev/null) || len=0
	if [ "$len" -gt 0 ] 2>/dev/null; then
		pass "$label (array length=$len)"
	else
		fail "$label" "expected non-empty array"
	fi
}

# Does the test PDS exist? The dataset-submit tests gated on "--setup ran in
# this invocation", so they skipped whenever the PDS was already there from an
# earlier run -- which is most of the time.
have_test_pds() {
	local resp
	resp=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds?dslevel=${TEST_PDS}")
	local body status
	status=$(echo "$resp" | tail -n1)
	body=$(echo "$resp" | sed '$d')
	[ "$status" = "200" ] || return 1
	[ "$(echo "$body" | jq -r '.returnedRows' 2>/dev/null)" != "0" ]
}

# curl wrapper: returns "HTTP_STATUS\nBODY"
do_curl() {
	local method="$1"
	shift
	curl -s -w '\n%{http_code}' -X "$method" -K "$MVSMF_CURLRC" "$@"
}

# Split curl output into STATUS and BODY
split_response() {
	local response="$1"
	HTTP_STATUS=$(echo "$response" | tail -n1)
	BODY=$(echo "$response" | sed '$d')
}

wait_for_output() {
	local jobname="$1"
	local jobid="$2"
	local max_attempts=30
	local attempt=0
	local status=""

	while [ $attempt -lt $max_attempts ]; do
		local resp
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}")
		split_response "$resp"
		status=$(echo "$BODY" | jq -r '.status' 2>/dev/null)
		if [ "$status" = "OUTPUT" ]; then
			return 0
		fi
		sleep 1
		attempt=$((attempt + 1))
	done
	echo "  WARN: job ${jobname}/${jobid} did not reach OUTPUT status"
	return 1
}

# =========================================================================
# Setup: create test PDS and upload JCL member
# =========================================================================

setup_test_pds() {
	echo ""
	echo "=== SETUP: Creating test PDS ==="

	# Allocate the PDS through the datasets API rather than by submitting
	# allocation JCL. The JCL named a UNIT/VOLUME pair, so it JCL-errored on any
	# stand that does not have it -- setup then returned 1, SETUP_DONE stayed 0,
	# and every dataset-submit test skipped while the suite still reported green.
	local resp
	if have_test_pds; then
		echo "  ${TEST_PDS} already exists, reusing it"
	else
		resp=$(do_curl POST \
			-H "Content-Type: application/json" \
			-d '{"dsorg":"PO","alcunit":"TRK","primary":1,"secondary":1,"dirblk":5,"recfm":"FB","blksize":800,"lrecl":80}' \
			"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}")
		split_response "$resp"

		if [ "$HTTP_STATUS" != "201" ] && [ "$HTTP_STATUS" != "200" ]; then
			echo "  WARN: PDS allocation failed (HTTP $HTTP_STATUS)"
			echo "  $BODY"
			return 1
		fi
		echo "  Allocated ${TEST_PDS}"
	fi

	local member
	for member in IEFBR14 NONOTFY; do
		local src
		case "$member" in
			IEFBR14) src="${JCL_DIR}/iefbr14.jcl" ;;
			NONOTFY) src="${JCL_DIR}/nonotify.jcl" ;;
		esac

		resp=$(do_curl PUT \
			-H "Content-Type: text/plain" \
			-H "Content-Length: $(wc -c < "$src")" \
			--data-binary @"$src" \
			"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(${member})")
		split_response "$resp"

		if [ "$HTTP_STATUS" != "204" ] && [ "$HTTP_STATUS" != "200" ]; then
			echo "  WARN: Failed to upload ${member} (HTTP $HTTP_STATUS)"
			echo "  $BODY"
			return 1
		fi
		echo "  Uploaded ${member} to ${TEST_PDS}"
	done

	SETUP_DONE=1
}

cleanup_test_pds() {
	echo ""
	echo "=== CLEANUP: Deleting test PDS ==="

	# Delete the members first, then the PDS
	local resp member
	for member in IEFBR14 NONOTFY; do
		resp=$(do_curl DELETE "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(${member})")
		split_response "$resp"
		echo "  Delete member ${member}: HTTP $HTTP_STATUS"
	done

	resp=$(do_curl DELETE "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}")
	split_response "$resp"
	echo "  Delete PDS ${TEST_PDS}: HTTP $HTTP_STATUS"
}

# =========================================================================
# Tests
# =========================================================================

test_submit_inline_jcl() {
	echo ""
	echo "--- Submit Job: inline JCL ---"

	local jcl
	jcl=$(cat "${JCL_DIR}/iefbr14.jcl")

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit inline JCL"
	assert_json_field_exists "$BODY" '.jobname' "submit response has jobname"
	assert_json_field_exists "$BODY" '.jobid' "submit response has jobid"
	assert_json_field "$BODY" '.subsystem' "JES2" "submit response subsystem"
	assert_json_field "$BODY" '.type' "JOB" "submit response type"
	# The value, not just the key (#210). JES2 has not written JCTUSEID this
	# early, so mvsMF answers from the USER= it injected -- an empty owner here
	# is the regression, and a present-but-empty key passes an exists check.
	assert_json_field "$BODY" '.owner' "$MVSMF_USER_UC" "submit response owner"
	assert_json_field_exists "$BODY" '.class' "submit response has class"
	assert_json_field_exists "$BODY" '.url' "submit response has url"
	assert_json_field_exists "$BODY" '.["files-url"]' "submit response has files-url"
	assert_json_field_exists "$BODY" '.status' "submit response has status"

	SUBMIT_JOBNAME=$(echo "$BODY" | jq -r '.jobname')
	SUBMIT_JOBID=$(echo "$BODY" | jq -r '.jobid')
	echo "  Submitted: ${SUBMIT_JOBNAME}/${SUBMIT_JOBID}"
}

test_submit_inline_jcl_with_intrdr_headers() {
	echo ""
	echo "--- Submit Job: inline JCL with X-IBM-Intrdr headers ---"

	local jcl
	jcl=$(cat "${JCL_DIR}/iefbr14.jcl")

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		-H "X-IBM-Intrdr-Mode: TEXT" \
		-H "X-IBM-Intrdr-Lrecl: 80" \
		-H "X-IBM-Intrdr-Recfm: F" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit with intrdr headers"

	# Purge this job to avoid clutter
	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" != "null" ] && [ "$ji" != "null" ]; then
		wait_for_output "$jn" "$ji" || true
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
	fi
}

test_submit_notify_sysuid_trailing_param() {
	echo ""
	echo "--- Submit Job: NOTIFY=&SYSUID followed by another parameter (issue #130) ---"

	# Regression for #130: VS Code submits fixed RECFM=F LRECL=80 records, so each
	# line is padded with trailing blanks to column 80. When NOTIFY=&SYSUID was NOT
	# the last parameter on the job card, the &SYSUID->userid rebuild carried those
	# trailing blanks into the 72-byte job card buffer and overflowed
	# ("MVSMF22E Buffer overflow in snprintf" -> "Failed to analyze job card" -> 400).
	# Build 80-column-padded lines with printf to reproduce the exact condition.
	local jcl
	jcl=$(printf '%-80s\n%-80s\n%-80s\n' \
		'//RGNJOB   JOB CLASS=A,MSGCLASS=H,NOTIFY=&SYSUID,REGION=8M' \
		'//STEP1    EXEC PGM=IEFBR14' \
		'//')

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		-H "X-IBM-Intrdr-Mode: TEXT" \
		-H "X-IBM-Intrdr-Lrecl: 80" \
		-H "X-IBM-Intrdr-Recfm: F" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit NOTIFY=&SYSUID with trailing REGION param"

	# Purge this job to avoid clutter
	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" != "null" ] && [ "$ji" != "null" ]; then
		wait_for_output "$jn" "$ji" || true
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
	fi
}

test_submit_padded_null_statement() {
	echo ""
	echo "--- Submit Job: blank-padded null statement in the deck (issue #353) ---"

	# get_operation() right-trimmed with `for (i--; i >= 0; i--)` on a size_t, so
	# an empty operation field wrapped i to SIZE_MAX and the trim wrote below its
	# own five-byte buffer, zeroing every blank it met in the caller's frame. A
	# "//" card padded to column 80 is exactly that case -- and it is what a fixed
	# RECFM=F deck looks like, so it ran on ordinary submits, this suite's own #130
	# test included. The corruption is silent, so this is a regression guard rather
	# than a reproduction: it asserts the deck still parses and the job card is
	# still found, which a lost card would answer 400.
	local jcl
	jcl=$(printf '%-80s\n%-80s\n%-80s\n' \
		'//NULLST   JOB CLASS=A,MSGCLASS=H' \
		'//STEP1    EXEC PGM=IEFBR14' \
		'//')

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		-H "X-IBM-Intrdr-Mode: TEXT" \
		-H "X-IBM-Intrdr-Lrecl: 80" \
		-H "X-IBM-Intrdr-Recfm: F" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit deck with padded null statement"
	assert_json_field "$BODY" '.jobname' "NULLST" "job card found despite padded null statement"

	# Purge this job to avoid clutter
	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" != "null" ] && [ "$ji" != "null" ]; then
		wait_for_output "$jn" "$ji" || true
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
	fi
}

test_submit_without_notify_gets_retcode() {
	echo ""
	echo "--- Submit Job: card without NOTIFY still reports a retcode (issue #307) ---"

	# HASPSSSM gates every write to JCTCNVRC/JCTJTFLG/JCTJTCC on "CLI JCTTSUAF,0",
	# so a job whose card carries no NOTIFY used to record no completion code at
	# all and answered "retcode": null however it ended. mvsMF now injects
	# NOTIFY=<caller> onto the continuation card it already generates for
	# USER=/PASSWORD=. The fixture ends CC 0012, so a plain non-null assertion
	# would not be enough -- the value itself has to arrive.
	local jcl
	jcl=$(cat "${JCL_DIR}/nonotify.jcl")

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit JCL without NOTIFY"

	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" = "null" ] || [ "$ji" = "null" ]; then
		skip "retcode for job submitted without NOTIFY (no jobid)"
		return
	fi

	if wait_for_output "$jn" "$ji"; then
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
		split_response "$resp"
		assert_json_field "$BODY" '.retcode' "CC 0012" \
			"retcode for job submitted without NOTIFY"

		# The notify must name the placeholder, not the caller. A real userid
		# queues one SYS1.BRODCAST record per job until it next logs on, and
		# that pool fills in an afternoon -- after which every notify on the
		# system is discarded, including those from real TSO sessions.
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}/files/3/records")
		split_response "$resp"
		case "$BODY" in
			*'NOTIFY=$MVSMF'*) pass "injected NOTIFY names the placeholder" ;;
			*) fail "injected NOTIFY names the placeholder" \
			        "no NOTIFY=\$MVSMF in JESJCL" ;;
		esac
		case "$BODY" in
			*"NOTIFY=${MVSMF_USER}"*) fail "injected NOTIFY must not name the caller" \
			        "JESJCL carries NOTIFY=${MVSMF_USER}" ;;
			*) pass "injected NOTIFY does not name the caller" ;;
		esac
	else
		skip "retcode for job submitted without NOTIFY (job never reached OUTPUT)"
	fi

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

test_submit_literal_notify_not_duplicated() {
	echo ""
	echo "--- Submit Job: card with a literal NOTIFY keeps exactly one (issue #307) ---"

	# The failure mode of the injection: a card that already names a userid must
	# not get a second NOTIFY, or JES2 rejects the statement with a duplicate
	# keyword and the job never runs. The existing fixtures all write
	# NOTIFY=&SYSUID, which takes the rewrite branch instead of the presence
	# test, so this is the only case that exercises the flag.
	#
	# MSGCLASS=H holds the output. A printed class lets the job be purged
	# before its return code is read, and the check is then skipped (#625).
	local jcl
	jcl=$(printf '%s\n%s\n' \
		"//DUPNOTF  JOB (ACCT),'DUP NOTIFY',CLASS=A,MSGCLASS=H,NOTIFY=${MVSMF_USER}" \
		'//STEP1    EXEC PGM=IEFBR14')

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit card with a literal NOTIFY"

	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" = "null" ] || [ "$ji" = "null" ]; then
		skip "literal NOTIFY not duplicated (no jobid)"
		return
	fi

	if wait_for_output "$jn" "$ji"; then
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
		split_response "$resp"
		# A second NOTIFY would show up here as "JCL ERROR", not "CC 0000".
		assert_json_field "$BODY" '.retcode' "CC 0000" \
			"literal NOTIFY not duplicated"
	else
		skip "literal NOTIFY not duplicated (job never reached OUTPUT)"
	fi

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

test_submit_user_on_card_is_overwritten() {
	echo ""
	echo "--- Submit Job: a USER= on the card is overwritten, not duplicated (issue #365) ---"

	# mvsMF injects USER=/PASSWORD= on every submit, and used to do it whatever
	# the card already said. A caller who wrote their own USER= therefore got
	# two operands and the job never ran:
	#   IEF452I JOBFAIL  JOB NOT RUN - JCL ERROR
	#   IEF652I MUTUALLY EXCLUSIVE KEYWORDS
	# A JCL ERROR here is that regression; CC 0000 is the fix.
	#
	# It also proves the PASSWORD= is right on a token. This suite runs on mbt's
	# session token, not Basic auth (#400), so the password mvsMF injects comes
	# from the session's own copy of the credential (httpd#289). Without that
	# copy there is no password to inject, and the job does not run (#164).
	local jcl
	jcl=$(printf '%s\n%s\n%s\n' \
		"//USRCARD  JOB (ACCT),'USER ON CARD',CLASS=A,MSGCLASS=H," \
		"//         USER=${MVSMF_USER}" \
		'//STEP1    EXEC PGM=IEFBR14')

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit card carrying USER="

	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" = "null" ] || [ "$ji" = "null" ]; then
		skip "USER= on card overwritten (no jobid)"
		return
	fi

	if wait_for_output "$jn" "$ji"; then
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
		split_response "$resp"
		assert_json_field "$BODY" '.retcode' "CC 0000" \
			"card with USER= converts and runs"
		# The identity must be the authenticated one, which is what the
		# injection puts on the card -- not whatever the caller wrote.
		assert_json_field "$BODY" '.owner' "${MVSMF_USER}" \
			"job runs under the authenticated userid"
	else
		skip "USER= on card overwritten (job never reached OUTPUT)"
	fi

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

test_submit_notify_inside_programmer_name() {
	echo ""
	echo "--- Submit Job: NOTIFY inside the quoted programmer name (issue #307) ---"

	# The case find_notify_operand() exists for. A plain strstr() finds "NOTIFY"
	# in the programmer name and the following strchr() finds the '=' of
	# CLASS=A, so the card reads as carrying a NOTIFY it does not have -- and
	# the injection is then skipped for a card that needs it. The step runs
	# clean, so a retcode of CC 0000 means the NOTIFY went in; null means the
	# quoted text was mistaken for one.
	local jcl
	jcl=$(printf '%s\n%s\n' \
		"//NOTFYQ   JOB (ACCT),'NOTIFY ME',CLASS=A,MSGCLASS=H" \
		'//STEP1    EXEC PGM=IEFBR14')

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit with NOTIFY in the programmer name"

	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" = "null" ] || [ "$ji" = "null" ]; then
		skip "NOTIFY in programmer name not mistaken for an operand (no jobid)"
		return
	fi

	if wait_for_output "$jn" "$ji"; then
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
		split_response "$resp"
		assert_json_field "$BODY" '.retcode' "CC 0000" \
			"NOTIFY in programmer name not mistaken for an operand"
	else
		skip "NOTIFY in programmer name (job never reached OUTPUT)"
	fi

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

test_submit_missing_programmer_name_retcode() {
	echo ""
	echo "--- Submit Job: job flushed on job select reports JCL ERROR (issue #332) ---"

	# The second of the two IEF452I shapes, and the one that shares no field
	# value with the first. A card whose only positional operand is accounting
	# information has no programmer name, so it converts cleanly (JCTCNVRC stays
	# 0) and is then flushed by IEF633I after an initiator selected it. No step
	# runs, so SYZJ2001 never stamps the 0x77 form either -- JES2's JF bit is the
	# whole signal, and reading it only inside the 0x77 arm reported null here.
	# tests/jcl/noprogmn.jcl is the same card as a fixture.
	local jcl
	jcl=$(printf '%s\n%s\n' \
		"//NOPROGMN JOB 'ACCOUNTING ONLY',CLASS=A,MSGCLASS=H" \
		'//STEP1    EXEC PGM=IEFBR14')

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	# The submit itself succeeds -- the reference accepts this card too and lets
	# JES2 flush it. Only the reporting afterwards is under test.
	assert_http_status "200" "$HTTP_STATUS" "submit card without a programmer name"

	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" = "null" ] || [ "$ji" = "null" ]; then
		skip "flushed job reports JCL ERROR (no jobid)"
		return
	fi

	if wait_for_output "$jn" "$ji"; then
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
		split_response "$resp"
		# null is the regression; CC 0000 would mean the job actually ran, which
		# would mean this stand does not require a programmer name and the test
		# is measuring nothing.
		assert_json_field "$BODY" '.retcode' "JCL ERROR" \
			"job flushed on job select reports JCL ERROR"
	else
		skip "flushed job reports JCL ERROR (job never reached OUTPUT)"
	fi

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

# Submit a one-step job whose JOB card is $2 and check that it is accepted,
# runs to CC 0000 and reaches JES with $3 on the card (a text the card must
# still carry after mvsMF has continued it). $1 names the case.
submit_card_expect_accepted() {
	local what="$1" card="$2" must_carry="$3"
	local jcl resp jn ji

	jcl=$(printf '%s\n%s\n' "$card" '//STEP1    EXEC PGM=IEFBR14')
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit $what"

	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" = "null" ] || [ "$ji" = "null" ]; then
		skip "$what runs and keeps its card (no jobid)"
		return
	fi

	if wait_for_output "$jn" "$ji"; then
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
		split_response "$resp"
		assert_json_field "$BODY" '.retcode' "CC 0000" "$what runs to CC 0000"

		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}/files/3/records")
		split_response "$resp"
		case "$BODY" in
			*"$must_carry"*) pass "$what: JESJCL carries $must_carry" ;;
			*)               fail "$what: JESJCL carries $must_carry" "not found in JESJCL" ;;
		esac
	else
		skip "$what runs and keeps its card (job never reached OUTPUT)"
	fi

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

test_submit_jobcard_full_line() {
	echo ""
	echo "--- Submit Job: JOB card whose last line leaves no room for mvsMF's operands (issue #395) ---"

	# mvsMF continues the card onto a card of its own for NOTIFY/USER/PASSWORD.
	# That needs a comma behind the last operand, and a comma is data only up
	# to column 71. Until #395 a card ending in column 70 or 71 was refused
	# with reason 12 although z/OSMF accepts it.

	# Ends in column 71: the comma does not fit, so the last operand moves to a
	# continuation card of its own. The card of the issue, measured on mvsdev.
	local card='//JC395A  JOB (1),'"'"'ENQ PROBE CLEANUP'"'"',CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1)'
	if [ "${#card}" -ne 71 ]; then
		fail "column-71 JOB card fixture" "built a ${#card}-column card, expected 71"
		return
	fi
	submit_card_expect_accepted "JOB card ending in column 71" "$card" 'MSGLEVEL=(1,1),'

	# Ends in column 70: the comma fits in column 71 and nothing moves.
	card='//JC395B JOB (1),'"'"'ENQ PROBE CLEANUP'"'"',CLASS=A,MSGCLASS=H,MSGLEVEL=(1,1)'
	if [ "${#card}" -ne 70 ]; then
		fail "column-70 JOB card fixture" "built a ${#card}-column card, expected 70"
		return
	fi
	submit_card_expect_accepted "JOB card ending in column 70" "$card" 'MSGLEVEL=(1,1),'
}

test_submit_jobcard_too_long() {
	echo ""
	echo "--- Submit Job: JOB card that cannot be continued (issue #130) ---"

	# What stays refused: a line ending in column 71 with no operand separator
	# to cut at, so the comma cannot be placed and nothing can move. That used
	# to be reported as "No valid JOB card found in submitted JCL", which sends
	# people looking for a missing card; it has its own message and reason 12.
	local head="//OVRFLOW  JOB '"
	local tail="'"
	local pad=$((71 - ${#head} - ${#tail}))
	local name
	name=$(printf '%*s' "$pad" '' | tr ' ' 'X')

	local card="${head}${name}${tail}"
	if [ "${#card}" -ne 71 ]; then
		fail "JOB card too long fixture" "built a ${#card}-column card, expected 71"
		return
	fi

	local jcl
	jcl=$(printf '%s\n%s\n' "$card" '//STEP1    EXEC PGM=IEFBR14')

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "400" "$HTTP_STATUS" "submit JOB card that cannot be continued"
	assert_json_field "$BODY" '.reason' "12" "JOB card too long reason code"

	local msg
	msg=$(echo "$BODY" | jq -r '.message' 2>/dev/null) || msg=""
	case "$msg" in
		*"cannot be continued"*) pass "JOB card too long message (\"$msg\")" ;;
		*)                       fail "JOB card too long message" "got '$msg'" ;;
	esac
}

test_submit_invalid_intrdr_header() {
	echo ""
	echo "--- Submit Job: invalid X-IBM-Intrdr-Mode header ---"

	local jcl
	jcl=$(cat "${JCL_DIR}/iefbr14.jcl")

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		-H "X-IBM-Intrdr-Mode: BINARY" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "400" "$HTTP_STATUS" "submit with invalid intrdr mode"
}

test_submit_invalid_content_type() {
	echo ""
	echo "--- Submit Job: invalid Content-Type ---"

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: application/xml" \
		-d "<jcl/>" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "400" "$HTTP_STATUS" "submit with invalid content-type"
}

test_submit_from_dataset() {
	echo ""
	echo "--- Submit Job: from dataset ---"

	if ! have_test_pds; then
		missing_precondition "submit from dataset" "no ${TEST_PDS}"
		return
	fi

	# The reference is //'DSN(MEMBER)' -- apostrophes around the name, inside the
	# slashes. The form this test used, '//DSN(MEMBER)', is rejected with 400
	# "Cannot open dataset", so it was asserting nothing even on a stand where
	# the PDS existed.
	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d "{\"file\":\"//'${TEST_PDS}(IEFBR14)'\"}" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit from dataset"
	assert_json_field_exists "$BODY" '.jobid' "dataset submit has jobid"

	# Purge this job
	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" != "null" ] && [ "$ji" != "null" ]; then
		wait_for_output "$jn" "$ji" || true
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
	fi
}

# --- X'00' in the JCL (mvsmf#699) ----------------------------------------
# A card goes to the internal reader as a C string, so a X'00' used to cut the
# JCL there and the shorter job was answered 200. It is refused now.

# A deck with one "~" in the in-stream data, line 7; the tests turn it into
# X'00'. Cut there, the job loses the rest of the card and, when the JCL comes
# inline, STEP2 as well.
nul_deck() {
	printf '%s\n' \
		"//$1 JOB (1),'NUL BYTE',CLASS=A,MSGCLASS=H" \
		'//STEP1    EXEC PGM=IEBGENER' \
		'//SYSPRINT DD SYSOUT=*' \
		'//SYSIN    DD DUMMY' \
		'//SYSUT2   DD SYSOUT=*' \
		'//SYSUT1   DD *' \
		'KEEP~LOST' \
		'/*' \
		'//STEP2    EXEC PGM=IEFBR14'
}

# Number of jobs with this name, nothing if the list cannot be read
count_jobs() {
	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?owner=*&prefix=$1")
	[ "$(echo "$resp" | tail -n1)" = "200" ] || return 0
	echo "$resp" | sed '$d' | jq 'length' 2>/dev/null
}

# Purge the job of a submit response, if it names one
purge_submitted() {
	local jn ji
	jn=$(echo "$1" | jq -r '.jobname // empty' 2>/dev/null)
	ji=$(echo "$1" | jq -r '.jobid // empty' 2>/dev/null)
	[ -n "$jn" ] && [ -n "$ji" ] || return 0
	wait_for_output "$jn" "$ji" || true
	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

# Check the answer in HTTP_STATUS/BODY and that no job $1 was added to $2
expect_nul_refused() {
	local jobname="$1" before="$2" what="$3"
	local after

	assert_http_status "400" "$HTTP_STATUS" "$what is refused"
	assert_json_field "$BODY" '.reason' "16" "$what: reason"
	assert_json_field "$BODY" '.message' \
		"JCL line 7 holds a X'00' byte; the job was not submitted" \
		"$what: message names the line"

	# count before the purge, or a job that was created is gone again
	sleep 2
	after=$(count_jobs "$jobname")
	if [ -n "$before" ] && [ "$after" = "$before" ]; then
		pass "$what creates no job ($before before, $after after)"
	else
		fail "$what creates no job" "jobs ${jobname}: '$before' before, '$after' after"
	fi
	purge_submitted "$BODY"
}

# Write the EBCDIC records in file $2 to member $1 and read them back: a test
# whose X'00' never reached the data set would prove nothing.
put_binary_member() {
	local member="$1" file="$2"
	local url="${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(${member})"
	local back status

	status=$(curl -s -o /dev/null -w '%{http_code}' -X PUT -K "$MVSMF_CURLRC" \
		-H "X-IBM-Data-Type: binary" \
		-H "Content-Type: application/octet-stream" \
		--data-binary @"$file" "$url")
	case "$status" in
		200|201|204) ;;
		*) fail "upload ${member}" "HTTP $status"; return 1 ;;
	esac

	back=$(mktemp)
	curl -s -o "$back" -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: binary" "$url"
	if cmp -s "$file" "$back"; then
		pass "member ${member} holds the bytes that were sent"
		rm -f "$back"
		return 0
	fi
	rm -f "$back"
	fail "member ${member} holds the bytes that were sent" "read back differs"
	return 1
}

test_submit_inline_jcl_nul() {
	echo ""
	echo "--- Submit Job: X'00' in inline JCL (mvsmf#699) ---"

	local f before resp
	f=$(mktemp)
	nul_deck NULINL | tr '~' '\000' > "$f"

	before=$(count_jobs NULINL)
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary @"$f" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	rm -f "$f"

	expect_nul_refused NULINL "$before" "inline JCL with X'00'"
}

test_submit_dataset_nul() {
	echo ""
	echo "--- Submit Job: X'00' in a data set record (mvsmf#699) ---"

	if ! have_test_pds; then
		missing_precondition "submit a record with X'00'" "no ${TEST_PDS}"
		return
	fi

	local f line before resp
	f=$(mktemp)
	nul_deck NULDSN | while IFS= read -r line; do
		printf '%-80s' "$line"
	done | tr '~' '\000' | iconv -f ISO-8859-1 -t IBM037 > "$f"

	if put_binary_member NULREC "$f"; then
		before=$(count_jobs NULDSN)
		resp=$(do_curl PUT \
			-H "Content-Type: application/json" \
			-d "{\"file\":\"//'${TEST_PDS}(NULREC)'\"}" \
			"${BASE_URL}/zosmf/restjobs/jobs")
		split_response "$resp"

		expect_nul_refused NULDSN "$before" "data set record with X'00'"
	fi

	rm -f "$f"
	do_curl DELETE "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(NULREC)" >/dev/null 2>&1 || true
}

# X'00' only at the end of a record is padding, which LIBC/370 removes on the
# read: such a data set must still be submitted, with all its cards.
test_submit_dataset_nul_padded() {
	echo ""
	echo "--- Submit Job: records padded with X'00' (mvsmf#699) ---"

	if ! have_test_pds; then
		missing_precondition "submit records padded with X'00'" "no ${TEST_PDS}"
		return
	fi

	local f line resp jn ji ddid jcl
	f=$(mktemp)
	nul_deck NULPAD | tr -d '~' | while IFS= read -r line; do
		printf '%s' "$line"
		head -c $((80 - ${#line})) /dev/zero
	done | iconv -f ISO-8859-1 -t IBM037 > "$f"

	if put_binary_member NULPAD "$f"; then
		resp=$(do_curl PUT \
			-H "Content-Type: application/json" \
			-d "{\"file\":\"//'${TEST_PDS}(NULPAD)'\"}" \
			"${BASE_URL}/zosmf/restjobs/jobs")
		split_response "$resp"
		assert_http_status "200" "$HTTP_STATUS" "submit records padded with X'00'"

		jn=$(echo "$BODY" | jq -r '.jobname')
		ji=$(echo "$BODY" | jq -r '.jobid')
		if [ "$jn" != "null" ] && [ "$ji" != "null" ] && wait_for_output "$jn" "$ji"; then
			resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
			split_response "$resp"
			assert_json_field "$BODY" '.retcode' "CC 0000" "padded job runs"

			resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}/files")
			split_response "$resp"
			ddid=$(echo "$BODY" | jq -r '.[] | select(.ddname == "JESJCL") | .id')
			jcl=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}/files/${ddid}/records")
			# JESJCL puts the statement number in front of each card
			if echo "$jcl" | grep -q '//STEP2 '; then
				pass "padded job has all its cards (STEP2 in JESJCL)"
			else
				fail "padded job has all its cards" "no STEP2 in JESJCL"
			fi

			do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
		else
			fail "padded job reaches the output queue" "jobname=$jn jobid=$ji"
		fi
	fi

	rm -f "$f"
	do_curl DELETE "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(NULPAD)" >/dev/null 2>&1 || true
}

# The records of nul_deck in FB/80, with one record that is 80 times the byte $2
# (an argument for tr) in place of line 7, and "KEEP" behind it
record_deck() {
	local line
	nul_deck "$1" | while IFS= read -r line; do
		if [ "$line" = 'KEEP~LOST' ]; then
			head -c 80 /dev/zero | tr '\000' "$2"
			printf '%-80s' 'KEEP'
		else
			printf '%-80s' "$line"
		fi
	done | iconv -f ISO-8859-1 -t IBM037
}

# LIBC/370 hands a FB record of nothing but X'00' over as an empty line, which
# used to be skipped: the job ran one card short.
test_submit_dataset_nul_record() {
	echo ""
	echo "--- Submit Job: a record of X'00' only (mvsmf#699) ---"

	if ! have_test_pds; then
		missing_precondition "submit a record of X'00' only" "no ${TEST_PDS}"
		return
	fi

	local f before resp
	f=$(mktemp)
	record_deck NULALL '\000' > "$f"

	if put_binary_member NULALL "$f"; then
		before=$(count_jobs NULALL)
		resp=$(do_curl PUT \
			-H "Content-Type: application/json" \
			-d "{\"file\":\"//'${TEST_PDS}(NULALL)'\"}" \
			"${BASE_URL}/zosmf/restjobs/jobs")
		split_response "$resp"

		expect_nul_refused NULALL "$before" "FB record of X'00' only"
	fi

	rm -f "$f"
	do_curl DELETE "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(NULALL)" >/dev/null 2>&1 || true
}

# A record of blanks arrives with its blanks. It is a card like any other.
test_submit_dataset_blank_record() {
	echo ""
	echo "--- Submit Job: a record of blanks (mvsmf#699) ---"

	if ! have_test_pds; then
		missing_precondition "submit a record of blanks" "no ${TEST_PDS}"
		return
	fi

	local f resp jn ji ddid out
	f=$(mktemp)
	record_deck BLKREC ' ' > "$f"

	if put_binary_member BLKREC "$f"; then
		resp=$(do_curl PUT \
			-H "Content-Type: application/json" \
			-d "{\"file\":\"//'${TEST_PDS}(BLKREC)'\"}" \
			"${BASE_URL}/zosmf/restjobs/jobs")
		split_response "$resp"
		assert_http_status "200" "$HTTP_STATUS" "submit a record of blanks"

		jn=$(echo "$BODY" | jq -r '.jobname')
		ji=$(echo "$BODY" | jq -r '.jobid')
		if [ "$jn" != "null" ] && [ "$ji" != "null" ] && wait_for_output "$jn" "$ji"; then
			resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}/files")
			split_response "$resp"
			ddid=$(echo "$BODY" | jq -r '.[] | select(.ddname == "SYSUT2") | .id')
			out=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}/files/${ddid}/records" |
				tr -d '\r')
			# IEBGENER copies the in-stream data: the blank card, then KEEP
			if echo "$out" | sed -n '1p' | grep -q '^ *$' &&
			   echo "$out" | sed -n '2p' | grep -q '^KEEP *$'; then
				pass "the blank card reaches the program"
			else
				fail "the blank card reaches the program" "SYSUT2: $(echo "$out" | head -3)"
			fi

			do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
		else
			fail "job with a blank card reaches the output queue" "jobname=$jn jobid=$ji"
		fi
	fi

	rm -f "$f"
	do_curl DELETE "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(BLKREC)" >/dev/null 2>&1 || true
}

test_submit_large_jcl() {
	echo ""
	echo "--- Submit Job: large JCL (>2500 lines, issue #39) ---"

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary @"${JCL_DIR}/largejcl.jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit large JCL"
	assert_json_field_exists "$BODY" '.jobid' "large JCL submit has jobid"

	# Purge this job
	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" != "null" ] && [ "$ji" != "null" ]; then
		echo "  Submitted: ${jn}/${ji} (2609 lines)"
		wait_for_output "$jn" "$ji" || true
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
	fi
}

test_submit_body_length_errors() {
	echo ""
	echo "--- Submit Job: Content-Length it cannot hold or parse (issue #412) ---"

	# No body is sent in either case, so nothing is left unread on the socket
	# and the answer cannot be reset away -- the status is what is tested.
	# 16 MB is all of 24-bit storage: answered 413 before a byte is read.
	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		-H "Content-Length: 16777216" \
		--data-binary '' \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "413" "$HTTP_STATUS" "submit with a 16 MB Content-Length"

	# It used to be read as an empty body.
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		-H "Content-Length: abc" \
		--data-binary '' \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "400" "$HTTP_STATUS" "submit with a malformed Content-Length"
}

test_body_limit() {
	echo ""
	echo "--- Jobs: a JSON control body is limited to 64 KB, JCL is not ---"

	local f te
	f=$(mktemp)
	local job="${BASE_URL}/zosmf/restjobs/jobs/NOSUCH/JOB09999"
	local jobs="${BASE_URL}/zosmf/restjobs/jobs"

	for te in length chunked; do
		pad_json "$f" 65536 '"request":"cancel"'
		assert_http_status "404" \
			"$(send_body PUT "$job" application/json "$f" "$te")" \
			"cancel with 65536 bytes is read ($te)"
		pad_json "$f" 65537 '"request":"cancel"'
		assert_http_status "413" \
			"$(send_body PUT "$job" application/json "$f" "$te")" \
			"cancel with 65537 bytes ($te)"

		pad_json "$f" 65536 "\"file\":\"//'${MVSMF_USER}.NOSUCH.DS'\""
		assert_http_status "404" \
			"$(send_body PUT "$jobs" application/json "$f" "$te")" \
			"submit by reference with 65536 bytes is read ($te)"
		pad_json "$f" 65537 "\"file\":\"//'${MVSMF_USER}.NOSUCH.DS'\""
		assert_http_status "413" \
			"$(send_body PUT "$jobs" application/json "$f" "$te")" \
			"submit by reference with 65537 bytes ($te)"

		# still answered when the body is far past the limit
		pad_json "$f" 1000000 '"request":"cancel"'
		assert_http_status "413" \
			"$(send_body PUT "$job" application/json "$f" "$te")" \
			"cancel with 1000000 bytes ($te)"
	done

	# a Content-Type job submit does not take is still answered, body and all
	for te in length chunked; do
		assert_http_status "400" \
			"$(send_body PUT "$jobs" application/xml "${JCL_DIR}/largejcl.jcl" "$te")" \
			"unsupported Content-Type with a large body ($te)"
	done

	# inline JCL past 64 KB, sent in chunks (with a length: issue #39 above)
	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		-H "Transfer-Encoding: chunked" \
		--data-binary @"${JCL_DIR}/largejcl.jcl" \
		"$jobs")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "submit large JCL, chunked"

	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [[ "$jn" != "null" && "$ji" != "null" ]]; then
		wait_for_output "$jn" "$ji" || true
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
	fi

	rm -f "$f"
}

test_submit_from_dataset_without_notify() {
	echo ""
	echo "--- Submit Job: from dataset, card without NOTIFY (issue #307) ---"

	# submit_file() is a separate caller of process_jobcard() from the inline
	# path, so the injection has to be shown on this one too.
	if ! have_test_pds; then
		missing_precondition "dataset submit without NOTIFY" "no ${TEST_PDS}"
		return
	fi

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d "{\"file\":\"//'${TEST_PDS}(NONOTFY)'\"}" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "dataset submit without NOTIFY"

	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" = "null" ] || [ "$ji" = "null" ]; then
		skip "retcode for dataset submit without NOTIFY (no jobid)"
		return
	fi

	if wait_for_output "$jn" "$ji"; then
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
		split_response "$resp"
		assert_json_field "$BODY" '.retcode' "CC 0012" \
			"retcode for dataset submit without NOTIFY"
	else
		skip "retcode for dataset submit without NOTIFY (job never reached OUTPUT)"
	fi

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

# A data set on a volume that is not mounted (#707): the submit used to wait
# for the operator, and the server with it. The entries are catalog entries
# only, on NOVOL1 (tests/jcl/novol.jcl). The request has a time limit: a server
# that waits answers nothing more until somebody replies CANCEL.
test_submit_dataset_not_mounted() {
	echo ""
	echo "--- Submit Job: volume not mounted (#707) ---"

	local seq="${MVSMF_USER}.CURL.NOVOLJ" pds="${MVSMF_USER}.CURL.NOVOLJP"
	local two="${MVSMF_USER}.CURL.NOVOLJ2"
	local resp jn ji ref vol dev

	# the first volume of the entry on two is one that is there
	resp=$(do_curl GET -H "X-IBM-Attributes: base" \
		"${BASE_URL}/zosmf/restfiles/ds?dslevel=SYS1.MACLIB")
	split_response "$resp"
	vol=$(echo "$BODY" | jq -r '.items[] | select(.dsname == "SYS1.MACLIB") | .vol // empty')
	dev=$(echo "$BODY" | jq -r '.items[] | select(.dsname == "SYS1.MACLIB") | .dev // empty')
	case "$dev" in
		33[0-9][0-9]) ;;
		*) dev=3350 ;;
	esac
	local names=(-e "s/@SEQ@/${seq}/g" -e "s/@PDS@/${pds}/g" -e "s/@TWO@/${two}/g"
		-e "s/@VOL@/${vol}/g" -e "s/@DEV@/${dev}/g")

	resp=$(do_curl PUT -H "Content-Type: text/plain" \
		--data-binary "$(sed "${names[@]}" "${JCL_DIR}/novol.jcl")" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	jn=$(echo "$BODY" | jq -r '.jobname // empty')
	ji=$(echo "$BODY" | jq -r '.jobid // empty')
	if [ -z "$ji" ] || ! wait_for_output "$jn" "$ji"; then
		fail "submit, volume not mounted" "the job that defines the catalog entries did not run"
		return
	fi

	for ref in "$seq" "${pds}(MEM)" "$two"; do
		resp=$(do_curl PUT --max-time 30 \
			-H "Content-Type: application/json" \
			-d "{\"file\":\"//'${ref}'\"}" \
			"${BASE_URL}/zosmf/restjobs/jobs")
		split_response "$resp"
		if [ "$HTTP_STATUS" = "000" ]; then
			fail "submit from ${ref}" \
				"no answer in 30 s: the server waits for the volume, reply CANCEL on the console"
			return
		fi
		assert_http_status "500" "$HTTP_STATUS" "submit from ${ref}, volume not mounted"
		assert_json_field "$BODY" '.reason' "17" "submit from ${ref}: reason 17"
		assert_json_field "$BODY" '.jobid' "null" "submit from ${ref}: no job"
	done

	do_curl PUT -H "Content-Type: text/plain" \
		--data-binary "$(sed "${names[@]}" "${JCL_DIR}/novoldel.jcl")" \
		"${BASE_URL}/zosmf/restjobs/jobs" >/dev/null
}

test_submit_dataset_missing_file_field() {
	echo ""
	echo "--- Submit Job: dataset submit missing 'file' field ---"

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d '{"bad":"field"}' \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "400" "$HTTP_STATUS" "submit dataset missing file field"
}

test_submit_dataset_name_too_long() {
	echo ""
	echo "--- Submit Job: dataset name over 44 characters (issue #477) ---"

	# 44 is the longest name; the 45th used to run past a stack buffer in
	# submit_file(). Same 400 as a name without //'...'.
	local name resp
	name=$(printf 'A%.0s' $(seq 1 45))
	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d "{\"file\":\"//'${name}'\"}" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "400" "$HTTP_STATUS" "submit dataset name of 45 characters"

	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d '{"file":"MY.JCL"}' \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "400" "$HTTP_STATUS" "submit dataset name without //'...'"

	# a name with a member within both limits gets past the name check: 404,
	# not 400, as the data set does not exist
	name="AAAAAAAA.AAAAAAAA.AAAAAAAA.AAAAAAA.A"
	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d "{\"file\":\"//'${name}(MEMBER01)'\"}" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "404" "$HTTP_STATUS" "submit 36-character name with a member is looked up"

	name=$(printf 'A%.0s' $(seq 1 45))
	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d "{\"file\":\"//'${name}(MEMBER01)'\"}" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "400" "$HTTP_STATUS" "submit 45-character name with a member"

	# Zowe CLI wraps a name the user already quoted (#493): //''DSN(MEMBER)''.
	# It passes the name check and is looked up: 404, not 400.
	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d '{"file":"//'"''"'NO.SUCH.DATASET(MEMBER01)'"''"'"}' \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "404" "$HTTP_STATUS" "submit doubly quoted name is looked up"

	return 0
}

test_submit_dataset_name_characters() {
	echo ""
	echo "--- Submit Job: dataset name alphabet (#541) ---"

	# The name is checked for its characters before the data set is opened.
	local resp

	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d '{"file":"//'"'"'MY:BAD.DSN'"'"'"}' \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "400" "$HTTP_STATUS" "submit with a colon in the data set name"

	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d '{"file":"//'"'"'MY_DSN'"'"'"}' \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "400" "$HTTP_STATUS" "submit with an underscore in the data set name"

	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d '{"file":"//'"'"'MY.DSN(BAD-MEM)'"'"'"}' \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "400" "$HTTP_STATUS" "submit with a hyphen in the member"

	return 0
}

test_submit_dataset_not_found() {
	echo ""
	echo "--- Submit Job: dataset not found ---"

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: application/json" \
		-d "{\"file\":\"'NONEXIST.DATASET(MEMBER)'\"}" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	# Should be 404 or 400
	if [ "$HTTP_STATUS" = "404" ] || [ "$HTTP_STATUS" = "400" ]; then
		pass "submit dataset not found (HTTP $HTTP_STATUS)"
	else
		fail "submit dataset not found" "expected HTTP 404 or 400, got $HTTP_STATUS"
	fi
}

# Submit from a dataset now authorizes it the same way a GET would (#541):
# without READ on the named dataset the submit is refused, with READ it goes
# through. RAKF's generic default (DATASET * READ) grants READ to everyone, so
# a refusal can only be demonstrated by writing a temporary profile for the
# target qualifier and restoring it afterwards -- the same pattern
# curl-jesspool.sh uses for the JESSPOOL class, applied here to DATASET. It
# CHANGES the system under test, so it needs an explicit opt-in on top of the
# second user, and runs only in a throwaway container.
test_submit_requires_read() {
	echo ""
	echo "--- Submit Job: requires READ on the dataset (#541) ---"

	if [ "${MVSMF_SUBMIT_AUTH_WRITE_PROFILES:-}" != yes ]; then
		skip "submit auth: rewrites SYS1.SECURE.CNTL(PROFILES); set MVSMF_SUBMIT_AUTH_WRITE_PROFILES=yes for a throwaway container"
		return
	fi
	if [ -z "${MVSMF_CURLRC2:-}" ]; then
		skip "submit auth: needs a further user test2 in the mbt target"
		return
	fi

	local prof="SYS1.SECURE.CNTL(PROFILES)"
	local qual="${MVSMF_USER_UC}.CURL541"
	local dsn="${qual}.JCL"
	local other="${MVSMF_USER2}"
	other=$(printf '%s' "$other" | tr '[:lower:]' '[:upper:]')
	local resp orig_profiles

	resp=$(do_curl GET "${BASE_URL}/zosmf/restfiles/ds/${prof}")
	split_response "$resp"
	if [ "$HTTP_STATUS" != "200" ]; then
		skip "submit auth: ${prof} cannot be read as ${MVSMF_USER} (HTTP ${HTTP_STATUS}): the target user must be a RAKF administrator"
		return
	fi
	orig_profiles="$BODY"
	if printf '%s\n' "$orig_profiles" | grep -q "^DATASET ${qual}"; then
		fail "submit auth" "PROFILES already has a line for ${qual}; the suite needs a clean container"
		return
	fi

	resp=$(do_curl POST \
		-H "Content-Type: application/json" \
		-d '{"dsorg":"PS","alcunit":"TRK","primary":1,"secondary":1,"recfm":"FB","lrecl":80,"blksize":800}' \
		"${BASE_URL}/zosmf/restfiles/ds/${dsn}")
	split_response "$resp"
	if [ "$HTTP_STATUS" != "201" ]; then
		fail "submit auth: setup" "could not create ${dsn} (HTTP ${HTTP_STATUS})"
		return
	fi
	resp=$(do_curl PUT -H "Content-Type: text/plain" \
		--data-binary "//CURL541 JOB (ACCT),'#541',CLASS=A,MSGCLASS=H
//S1 EXEC PGM=IEFBR14" \
		"${BASE_URL}/zosmf/restfiles/ds/${dsn}")
	split_response "$resp"
	if [ "$HTTP_STATUS" != "204" ] && [ "$HTTP_STATUS" != "200" ]; then
		fail "submit auth: setup" "could not write ${dsn} (HTTP ${HTTP_STATUS})"
		do_curl DELETE "${BASE_URL}/zosmf/restfiles/ds/${dsn}" >/dev/null 2>&1
		return
	fi

	# Reload the in-core RAKF tables and return whether it reported success.
	# The loader sorts PROFILES itself, so the new lines can simply be
	# appended (docs/jesspool.md, "The order of the lines ... does not
	# matter").
	_submit_auth_reload() {
		local r jn id out="" fid
		r=$(do_curl PUT -H "Content-Type: text/plain" --data-binary \
			"//CURL541P JOB (ACCT),'#541',CLASS=A,MSGCLASS=H,GROUP=RAKFADM
//RAKFPROF EXEC RAKFPROF" \
			"${BASE_URL}/zosmf/restjobs/jobs")
		split_response "$r"
		jn=$(echo "$BODY" | jq -r '.jobname' 2>/dev/null)
		id=$(echo "$BODY" | jq -r '.jobid' 2>/dev/null)
		[ -n "$id" ] && [ "$id" != "null" ] || return 1
		wait_for_output "$jn" "$id" || true
		r=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${id}/files")
		split_response "$r"
		for fid in $(echo "$BODY" | jq -r '.[].id' 2>/dev/null); do
			r=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${id}/files/${fid}/records")
			split_response "$r"
			out="${out}${BODY}"
		done
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${id}" >/dev/null 2>&1
		echo "$out" | grep -q 'RAKFPROF7  RAKF PROFILES UPDATED'
	}

	_submit_auth_putprof() {
		do_curl PUT -H "Content-Type: text/plain" --data-binary "$1" \
			"${BASE_URL}/zosmf/restfiles/ds/${prof}" >/dev/null
	}

	# Submit as the other user, both as given and folded to upper case --
	# the check runs after the fold (#334).
	_submit_auth_try() {   # label want_status
		local r st
		r=$(curl -s -w '\n%{http_code}' -X PUT -K "$MVSMF_CURLRC2" \
			-H "Content-Type: application/json" \
			-d "{\"file\":\"//'${dsn}'\"}" \
			"${BASE_URL}/zosmf/restjobs/jobs")
		st=$(echo "$r" | tail -n1)
		assert_http_status "$2" "$st" "submit auth: $1 (upper case)"
		r=$(curl -s -w '\n%{http_code}' -X PUT -K "$MVSMF_CURLRC2" \
			-H "Content-Type: application/json" \
			-d "{\"file\":\"//'$(printf '%s' "$dsn" | tr '[:upper:]' '[:lower:]')'\"}" \
			"${BASE_URL}/zosmf/restjobs/jobs")
		st=$(echo "$r" | tail -n1)
		local body; body=$(echo "$r" | sed '$d')
		if [ "$st" = "$2" ]; then
			pass "submit auth: $1 (lower case name, same result)"
		else
			fail "submit auth: $1 (lower case name, same result)" "expected HTTP $2, got $st"
		fi
		if [ "$st" = "200" ]; then
			local jn id; jn=$(echo "$body" | jq -r '.jobname' 2>/dev/null)
			id=$(echo "$body" | jq -r '.jobid' 2>/dev/null)
			if [ -n "$id" ] && [ "$id" != "null" ]; then
				sleep 5		# the job is test2's: wait_for_output cannot see it
				curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC2" \
					"${BASE_URL}/zosmf/restjobs/jobs/${jn}/${id}"
			fi
		fi
	}

	local deny_line grant_line
	deny_line=$(printf '%-8s%-44s%-8s%s' "DATASET" "${qual}.*" "" "NONE")
	grant_line=$(printf '%-8s%-44s%-8s%s' "DATASET" "${qual}.*" "$other" "READ")

	local ok=1
	_submit_auth_putprof "${orig_profiles}
${deny_line}"
	if ! _submit_auth_reload; then
		fail "submit auth: deny profile" "the reload (RAKFPROF) did not report RAKFPROF7"
		ok=0
	else
		_submit_auth_try "refused without READ" "500"
	fi

	if [ "$ok" = 1 ]; then
		_submit_auth_putprof "${orig_profiles}
${deny_line}
${grant_line}"
		if ! _submit_auth_reload; then
			fail "submit auth: grant profile" "the reload (RAKFPROF) did not report RAKFPROF7"
			ok=0
		else
			_submit_auth_try "succeeds with READ" "200"
		fi
	fi

	_submit_auth_putprof "${orig_profiles}"
	if _submit_auth_reload; then
		local now
		now=$(do_curl GET "${BASE_URL}/zosmf/restfiles/ds/${prof}")
		split_response "$now"
		if [ "$BODY" = "$orig_profiles" ]; then
			pass "submit auth: PROFILES is restored"
		else
			fail "submit auth: PROFILES is restored" "restore ${prof} by hand and run RAKFPROF"
		fi
	else
		fail "submit auth: PROFILES is restored" "the restore reload (RAKFPROF) did not report RAKFPROF7"
	fi

	do_curl DELETE "${BASE_URL}/zosmf/restfiles/ds/${dsn}" >/dev/null 2>&1
	unset -f _submit_auth_reload _submit_auth_putprof _submit_auth_try
}

test_list_jobs() {
	echo ""
	echo "--- List Jobs ---"

	# List own jobs (default)
	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "list own jobs"
	assert_json_array_nonempty "$BODY" "list own jobs returns results"
}

test_list_jobs_with_owner() {
	echo ""
	echo "--- List Jobs: with owner=* ---"

	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?owner=*")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "list jobs owner=*"
	assert_json_array_nonempty "$BODY" "list all owners returns results"
}

test_list_jobs_with_prefix() {
	echo ""
	echo "--- List Jobs: with prefix filter ---"

	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?prefix=TESTJOB*&owner=*")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "list jobs with prefix"
}

test_list_jobs_with_jobid() {
	echo ""
	echo "--- List Jobs: with jobid filter ---"

	if [ -z "$SUBMIT_JOBID" ]; then
		skip "list jobs by jobid (no submitted job)"
		return
	fi

	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?jobid=${SUBMIT_JOBID}&owner=*")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "list jobs by jobid"
	assert_json_array_nonempty "$BODY" "list by jobid returns results"
}

# every element of the array must carry the requested status.  An empty array
# is a pass: status=ACTIVE legitimately matches nothing on a quiet system.
assert_all_status() {
	local json="$1"
	local want="$2"
	local label="$3"
	local len others
	len=$(echo "$json" | jq 'length' 2>/dev/null) || len=0
	others=$(echo "$json" | jq --arg s "$want" '[.[] | select(.status != $s)] | length' 2>/dev/null) || others="?"
	if [ "$others" = "0" ]; then
		pass "$label ($len jobs, all $want)"
	else
		fail "$label" "$others of $len jobs have a status other than $want"
	fi
}

test_list_jobs_with_status() {
	echo ""
	echo "--- List Jobs: with status filter ---"

	local resp all_len out_len

	# '*' means no filter, so it can only ever return a superset. Listed first
	# on purpose: the two counts come from separate requests, and a job purged
	# in between can only shrink the later one, never break the comparison.
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?status=*&owner=*")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "list jobs status=*"
	all_len=$(echo "$BODY" | jq 'length' 2>/dev/null) || all_len=0

	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?status=OUTPUT&owner=*")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "list jobs status=OUTPUT"
	assert_all_status "$BODY" "OUTPUT" "status=OUTPUT excludes other statuses"
	out_len=$(echo "$BODY" | jq 'length' 2>/dev/null) || out_len=0

	if [ "$all_len" -ge "$out_len" ] 2>/dev/null; then
		pass "status=* is a superset of status=OUTPUT ($all_len >= $out_len)"
	else
		fail "status=* returned fewer jobs than status=OUTPUT" "$all_len < $out_len"
	fi

	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?status=ACTIVE&owner=*")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "list jobs status=ACTIVE"
	assert_all_status "$BODY" "ACTIVE" "status=ACTIVE excludes OUTPUT jobs"

	# the filter is case insensitive
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?status=output&owner=*")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "list jobs status=output (lower case)"
	assert_all_status "$BODY" "OUTPUT" "lower case status filters the same way"

	# an unknown status matches nothing - 200 with an empty array, not an error
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?status=NOSUCH&owner=*")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "list jobs status=NOSUCH"
	local len
	len=$(echo "$BODY" | jq 'length' 2>/dev/null) || len="?"
	if [ "$len" = "0" ]; then
		pass "unknown status returns an empty array"
	else
		fail "unknown status returned jobs" "got $len results"
	fi
}

test_list_jobs_with_max() {
	echo ""
	echo "--- List Jobs: with max-jobs ---"

	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?owner=*&max-jobs=2")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "list jobs max-jobs=2"

	local len
	len=$(echo "$BODY" | jq 'length' 2>/dev/null)
	if [ "$len" -le 2 ] 2>/dev/null; then
		pass "max-jobs=2 respected (got $len)"
	else
		fail "max-jobs=2 not respected" "got $len results"
	fi

	# max-jobs caps the jobs returned, not the queue entries scanned: combined
	# with a filter it must still fill up to the limit
	local out_total out_capped
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?owner=*&status=OUTPUT")
	split_response "$resp"
	out_total=$(echo "$BODY" | jq 'length' 2>/dev/null) || out_total=0

	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?owner=*&status=OUTPUT&max-jobs=1")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "list jobs status=OUTPUT&max-jobs=1"
	out_capped=$(echo "$BODY" | jq 'length' 2>/dev/null) || out_capped=0

	if [ "$out_total" -eq 0 ] 2>/dev/null; then
		skip "max-jobs with status filter (no OUTPUT jobs on the system)"
	elif [ "$out_capped" -eq 1 ] 2>/dev/null; then
		pass "max-jobs=1 with status=OUTPUT returned 1 job (of $out_total)"
	else
		fail "max-jobs limits the scan, not the result" "got $out_capped of $out_total"
	fi
}

# An ISO 8601 instant in UTC with a millisecond fraction, the shape z/OSMF uses:
# 2026-08-07T18:57:10.000Z.  JES2 has second resolution, so .000 is expected.
assert_iso8601_utc() {
	local value="$1"
	local label="$2"

	if [[ "$value" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$ ]]; then
		pass "$label ($value)"
	else
		fail "$label" "not an ISO 8601 UTC instant: '$value'"
	fi
}

test_list_jobs_exec_data() {
	echo ""
	echo "--- List Jobs: exec-data ---"

	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?owner=*&exec-data=Y")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "list jobs exec-data=Y"

	# jq's `all` is true for an empty array, so every has()-assertion below would
	# pass vacuously on an empty spool.  Anchor them on a non-empty result first.
	assert_json_array_nonempty "$BODY" "exec-data=Y returned jobs"

	# has_key, not a value test: a job that has not started carries null, which
	# is a correct answer and must not be confused with the field being absent.
	assert_json_field "$BODY" '[.[] | has("exec-started")] | all' "true" \
		"exec-data=Y: every job has exec-started"
	assert_json_field "$BODY" '[.[] | has("exec-ended")] | all' "true" \
		"exec-data=Y: every job has exec-ended"

	# exec-system / exec-member (#209): a job object carries them whether or not
	# the job ran, and the value is the system id of the one system there is, so
	# it is never null or blank.
	assert_json_field "$BODY" '[.[] | has("exec-system")] | all' "true" \
		"exec-data=Y: every job has exec-system"
	assert_json_field "$BODY" '[.[] | has("exec-member")] | all' "true" \
		"exec-data=Y: every job has exec-member"
	assert_json_field "$BODY" \
		'[.[] | .["exec-system"] | type == "string" and length > 0] | all' "true" \
		"exec-data=Y: exec-system is a non-empty string"
	assert_json_field "$BODY" \
		'[.[] | .["exec-member"] | type == "string" and length > 0] | all' "true" \
		"exec-data=Y: exec-member is a non-empty string"

	# any non-null exec-started must be a well-formed UTC instant
	local started
	started=$(echo "$BODY" | jq -r '[.[] | .["exec-started"] | select(. != null)] | first // ""' 2>/dev/null)
	if [ -n "$started" ]; then
		assert_iso8601_utc "$started" "exec-started format"
	else
		skip "exec-started format (no job has started)"
	fi

	# an ACTIVE job has started but not ended -- exec-ended must be null, not a
	# placeholder date.
	#
	# Count first, and never funnel the value through jq's `//`: that operator
	# fires on null as well as on absence, so `[null] | first // "none"` yields
	# "none" and the check would skip itself in exactly the case it exists to
	# verify.
	local active_count
	active_count=$(echo "$BODY" | jq '[.[] | select(.status == "ACTIVE")] | length' 2>/dev/null) || active_count=0

	if [ "$active_count" -eq 0 ] 2>/dev/null; then
		skip "exec-ended null while active (no ACTIVE job on the system)"
	else
		local all_null
		all_null=$(echo "$BODY" | jq -r \
			'[.[] | select(.status == "ACTIVE") | .["exec-ended"] == null] | all' 2>/dev/null)
		if [ "$all_null" = "true" ]; then
			pass "exec-ended is null for all $active_count ACTIVE job(s)"
		else
			fail "exec-ended null while active" \
				"an ACTIVE job carries a non-null exec-ended"
		fi

		# the counterpart: an ACTIVE job has started, so exec-started must be set
		local started_set
		started_set=$(echo "$BODY" | jq -r \
			'[.[] | select(.status == "ACTIVE") | .["exec-started"] != null] | all' 2>/dev/null)
		if [ "$started_set" = "true" ]; then
			pass "exec-started is set for all $active_count ACTIVE job(s)"
		else
			fail "exec-started set while active" \
				"an ACTIVE job carries a null exec-started"
		fi
	fi
}

test_list_jobs_without_exec_data() {
	echo ""
	echo "--- List Jobs: exec-data absent ---"

	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?owner=*")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "list jobs without exec-data"

	# without the parameter the object keeps its previous shape
	assert_json_field "$BODY" '[.[] | has("exec-started")] | any' "false" \
		"no exec-started without exec-data"
	assert_json_field "$BODY" '[.[] | has("exec-ended")] | any' "false" \
		"no exec-ended without exec-data"
}

test_job_status() {
	echo ""
	echo "--- Job Status ---"

	if [ -z "$SUBMIT_JOBNAME" ] || [ -z "$SUBMIT_JOBID" ]; then
		skip "job status (no submitted job)"
		return
	fi

	wait_for_output "$SUBMIT_JOBNAME" "$SUBMIT_JOBID" || true

	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${SUBMIT_JOBNAME}/${SUBMIT_JOBID}")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "get job status"
	assert_json_field "$BODY" '.jobname' "$SUBMIT_JOBNAME" "status jobname matches"
	assert_json_field "$BODY" '.jobid' "$SUBMIT_JOBID" "status jobid matches"
	assert_json_field "$BODY" '.subsystem' "JES2" "status subsystem"
	assert_json_field_exists "$BODY" '.owner' "status has owner"
	assert_json_field_exists "$BODY" '.type' "status has type"
	assert_json_field_exists "$BODY" '.class' "status has class"
	assert_json_field_exists "$BODY" '.url' "status has url"
	assert_json_field_exists "$BODY" '.["files-url"]' "status has files-url"
	assert_json_field_exists "$BODY" '.status' "status has status"
}

test_job_status_exec_data() {
	echo ""
	echo "--- Job Status: exec-data ---"

	if [ -z "$SUBMIT_JOBNAME" ] || [ -z "$SUBMIT_JOBID" ]; then
		skip "job status exec-data (no submitted job)"
		return
	fi

	wait_for_output "$SUBMIT_JOBNAME" "$SUBMIT_JOBID" || true

	local resp
	resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${SUBMIT_JOBNAME}/${SUBMIT_JOBID}?exec-data=Y")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "job status exec-data=Y"
	assert_json_field "$BODY" 'has("exec-started")' "true" "status has exec-started"
	assert_json_field "$BODY" 'has("exec-ended")' "true" "status has exec-ended"

	# the job ran to completion, so both instants must be present and well-formed
	local started ended
	started=$(echo "$BODY" | jq -r '.["exec-started"] // ""' 2>/dev/null)
	ended=$(echo "$BODY" | jq -r '.["exec-ended"] // ""' 2>/dev/null)

	if [ -n "$started" ]; then
		assert_iso8601_utc "$started" "status exec-started format"
	else
		fail "status exec-started" "null for a completed job"
	fi

	if [ -n "$ended" ]; then
		assert_iso8601_utc "$ended" "status exec-ended format"
	else
		fail "status exec-ended" "null for a completed job"
	fi

	# exec-submitted is not implemented yet (#481) -- assert it stays absent
	# so the gap is visible if someone adds a placeholder
	assert_json_field "$BODY" 'has("exec-submitted")' "false" \
		"exec-submitted absent (#481)"
}

test_job_status_not_found() {
	echo ""
	echo "--- Job Status: not found ---"

	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/NOSUCHJB/JOB99999")
	split_response "$resp"

	assert_http_status "404" "$HTTP_STATUS" "job status not found"
}

test_spool_files() {
	echo ""
	echo "--- Spool Files ---"

	if [ -z "$SUBMIT_JOBNAME" ] || [ -z "$SUBMIT_JOBID" ]; then
		skip "spool files (no submitted job)"
		return
	fi

	local resp
	resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${SUBMIT_JOBNAME}/${SUBMIT_JOBID}/files")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "list spool files"
	assert_json_array_nonempty "$BODY" "spool files list not empty"

	# Verify spool file object structure
	local first
	first=$(echo "$BODY" | jq '.[0]')
	assert_json_field_exists "$first" '.jobname' "spool file has jobname"
	assert_json_field_exists "$first" '.jobid' "spool file has jobid"
	assert_json_field_exists "$first" '.ddname' "spool file has ddname"
	assert_json_field_exists "$first" '.id' "spool file has id"
	assert_json_field_exists "$first" '.stepname' "spool file has stepname"
	assert_json_field_exists "$first" '.recfm' "spool file has recfm"
	assert_json_field_exists "$first" '.lrecl' "spool file has lrecl"
	assert_json_field_exists "$first" '.class' "spool file has class"
	assert_json_field_exists "$first" '.["records-url"]' "spool file has records-url"
}

test_spool_files_not_found() {
	echo ""
	echo "--- Spool Files: job not found ---"

	local resp
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/NOSUCHJB/JOB99999/files")
	split_response "$resp"

	assert_http_status "404" "$HTTP_STATUS" "spool files job not found"
}

test_spool_records() {
	echo ""
	echo "--- Spool File Records ---"

	if [ -z "$SUBMIT_JOBNAME" ] || [ -z "$SUBMIT_JOBID" ]; then
		skip "spool records (no submitted job)"
		return
	fi

	# Get first spool file ID
	local files_resp
	files_resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${SUBMIT_JOBNAME}/${SUBMIT_JOBID}/files")
	split_response "$files_resp"

	local ddid
	ddid=$(echo "$BODY" | jq '.[0].id' 2>/dev/null)

	if [ -z "$ddid" ] || [ "$ddid" = "null" ]; then
		skip "spool records (no spool files found)"
		return
	fi

	local resp
	resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${SUBMIT_JOBNAME}/${SUBMIT_JOBID}/files/${ddid}/records")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "read spool records"

	if [ -n "$BODY" ]; then
		pass "spool records body not empty"
	else
		fail "spool records body empty"
	fi
}

test_spool_records_exact_count() {
	echo ""
	echo "--- Spool File Records: exact record count (issue #158) ---"

	if [ -z "$SUBMIT_JOBNAME" ] || [ -z "$SUBMIT_JOBID" ]; then
		skip "spool records exact count (no submitted job)"
		return
	fi

	# JESJCLIN is a SYSIN dataset: its PDDB record count is final, and the
	# JES2 pre-built deletion line sits in the chain right behind it.
	local files_resp
	files_resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${SUBMIT_JOBNAME}/${SUBMIT_JOBID}/files")
	split_response "$files_resp"

	local ddid reccount
	ddid=$(echo "$BODY" | jq '[.[] | select(.ddname | startswith("JESJCLIN"))][0].id' 2>/dev/null)
	reccount=$(echo "$BODY" | jq '[.[] | select(.ddname | startswith("JESJCLIN"))][0]["record-count"]' 2>/dev/null)

	if [ -z "$ddid" ] || [ "$ddid" = "null" ]; then
		skip "spool records exact count (no JESJCLIN)"
		return
	fi

	local resp
	resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${SUBMIT_JOBNAME}/${SUBMIT_JOBID}/files/${ddid}/records")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "read JESJCLIN records"

	local lines
	lines=$(printf '%s' "$BODY" | grep -c '' 2>/dev/null)
	if [ "$lines" = "$reccount" ]; then
		pass "JESJCLIN line count equals record-count ($reccount)"
	else
		fail "JESJCLIN line count equals record-count" "expected $reccount, got $lines"
	fi

	if printf '%s' "$BODY" | grep -q 'JOB DELETED BY JES2'; then
		fail "no JES2 deletion tombstone in output" "tombstone line present"
	else
		pass "no JES2 deletion tombstone in output"
	fi

	if printf '%s' "$BODY" | grep -q '^- - - - '; then
		fail "no trailing dashed separator" "separator line present"
	else
		pass "no trailing dashed separator"
	fi
}

test_spool_records_instream_jclin() {
	echo ""
	echo "--- Spool File Records: JESJCLIN with in-stream data (issue #314) ---"

	# JES2 writes a 9-byte pointer record into the JCL data set behind every
	# in-stream DD * card (header flags 0x0C, carrying the DSID and the MTTR of
	# the SYSIN data set that card opened). The PDDB record count does not
	# include them, so the #158 cap used to spend one slot per pointer and the
	# listing lost one real card off its tail per in-stream DD -- measured: a
	# 7-statement deck with three in-stream DDs answered 5 cards plus 2 binary
	# records, with //IN3 DD * and //LAST DD DUMMY missing entirely.
	#
	# The deck submitted here is the reproducer: three in-stream DDs and a card
	# AFTER the last of them, so truncation cannot hide behind the cap. The
	# assertion that matters is the LAST line -- that is what truncation takes.
	# test_spool_records_exact_count above cannot see this: iefbr14.jcl has no
	# in-stream data, so it never produces a pointer record.

	local jcl
	jcl=$(cat "${JCL_DIR}/instream3.jcl")

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit in-stream JCL"

	local jobname jobid
	jobname=$(echo "$BODY" | jq -r '.jobname' 2>/dev/null)
	jobid=$(echo "$BODY" | jq -r '.jobid' 2>/dev/null)

	if [ -z "$jobid" ] || [ "$jobid" = "null" ]; then
		fail "in-stream JCL submitted" "no jobid in response"
		skip "JESJCLIN in-stream assertions (nothing submitted)"
		return
	fi

	wait_for_output "$jobname" "$jobid"

	local files_resp reccount
	files_resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}/files")
	split_response "$files_resp"
	reccount=$(echo "$BODY" | jq '[.[] | select(.ddname == "JESJCLIN")][0]["record-count"]' 2>/dev/null)

	# The in-stream data sets must be there as spool files of their own -- if
	# they are not, this deck did not do what the test assumes and every
	# assertion below would pass for the wrong reason.
	local instream
	instream=$(echo "$BODY" | jq '[.[] | select(.id >= 101)] | length' 2>/dev/null)
	if [ "$instream" = "3" ]; then
		pass "three in-stream data sets on the spool"
	else
		fail "three in-stream data sets on the spool" "got ${instream}"
	fi

	resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}/files/1/records")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "read JESJCLIN with in-stream data"

	local lines last
	lines=$(printf '%s' "$BODY" | grep -c '' 2>/dev/null)
	last=$(printf '%s' "$BODY" | tr -d '\r' | tail -n1)

	if [ "$lines" = "$reccount" ]; then
		pass "JESJCLIN line count equals record-count ($reccount)"
	else
		fail "JESJCLIN line count equals record-count" "expected $reccount, got $lines"
	fi

	if [ "$last" = "//LAST     DD DUMMY" ]; then
		pass "JESJCLIN keeps the card after the last in-stream DD"
	else
		fail "JESJCLIN keeps the card after the last in-stream DD" \
			"last line is '${last}'"
	fi

	# Every JCL statement starts with '/'; in-stream data lives in its own
	# SYSIN data set and never here. Anything else is a JES2 record that
	# escaped.
	if printf '%s' "$BODY" | tr -d '\r' | grep -qv '^/'; then
		fail "no JES2 pointer record in JESJCLIN" \
			"a line does not start with '/'"
	else
		pass "no JES2 pointer record in JESJCLIN"
	fi
}

test_spool_records_stale_checkpoint() {
	echo ""
	echo "--- Spool File Records: stale checkpoint entry (issue #187) ---"

	# A spool data set JES2 has printed and purged stays in the checkpointed
	# PDDB, record count and all, while its tracks are reallocated. Reading it
	# lands on a foreign block and yields nothing. Before #187 that came back
	# as an empty 200, indistinguishable from an empty data set; it must now be
	# a 404 carrying reason 10 (REASON_SPOOL_GONE). It was 410 Gone between
	# #187 and #250, where the status was aligned to the z/OSMF list and the
	# distinction moved into the error report.
	#
	# A purge cannot be provoked from the API (purging the job removes it from
	# the checkpoint entirely, which is a 404), so this walks whatever the
	# system currently holds. Stale entries collect on long-lived started
	# tasks: SYSLOG spins its log to a SYSOUT class, a printer drains and
	# purges it, and the checkpointed PDDB keeps advertising it. The invariant
	# asserted for every spool file that advertises records is: never an empty
	# 200 - either the records come back, or the loss is reported as a 404 with
	# reason 10.
	#
	# The job list does not return STCs, so SYSLOG is located through the
	# internal /zosmf/test?fn=syslog probe (jobid + dsid/record-count per DD)
	# and read through the records endpoint directly by name and id. Falls
	# back to the job this suite submitted when the probe is unavailable.

	local jobname jobid ids probe
	jobname="SYSLOG"
	# the probe writes HTTP text lines: strip CR or the $ anchors never match
	probe=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=syslog&step=4" 2>/dev/null | tr -d '\r')
	jobid=$(printf '%s\n' "$probe" | sed -n 's/.*jobid=\([A-Z0-9]*\).*/\1/p' | head -1)

	if [ -n "$jobid" ]; then
		# dsids the probe reports with a non-zero record count
		ids=$(printf '%s\n' "$probe" \
			| sed -n 's/^step4 .*dsid=\([0-9]*\) .*records=\([1-9][0-9]*\)$/\1/p')
	fi

	if [ -z "$jobid" ] || [ -z "$ids" ]; then
		# fall back to the job this suite submitted
		jobname="$SUBMIT_JOBNAME"
		jobid="$SUBMIT_JOBID"

		if [ -z "$jobname" ] || [ -z "$jobid" ]; then
			skip "stale checkpoint (no job to inspect)"
			return
		fi

		local files_resp
		files_resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}/files")
		split_response "$files_resp"

		if [ "$HTTP_STATUS" != "200" ]; then
			skip "stale checkpoint (spool files returned HTTP $HTTP_STATUS)"
			return
		fi

		ids=$(echo "$BODY" | jq -r '.[] | select(.["record-count"] > 0) | .id' 2>/dev/null)
	fi

	if [ -z "$ids" ]; then
		skip "stale checkpoint (${jobname}(${jobid}) has no spool file with records)"
		return
	fi

	local checked=0 gone=0 bad=0 detail=""
	local id resp
	for id in $ids; do
		resp=$(do_curl GET \
			"${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}/files/${id}/records")
		split_response "$resp"
		checked=$((checked + 1))

		case "$HTTP_STATUS" in
			200)
				if [ -z "$BODY" ]; then
					bad=$((bad + 1))
					detail="${detail} id=${id}:empty-200"
				fi
				;;
			404)
				# 404, not the 410 this used to be (#250). The status no
				# longer says "this was a loss", so the reason code has to:
				# REASON_SPOOL_GONE is 10, and without it a 404 here would
				# be indistinguishable from an ordinary wrong-DD miss --
				# which is exactly the information the status used to carry.
				gone=$((gone + 1))
				local cat rsn
				cat=$(echo "$BODY" | jq -r '.category // empty' 2>/dev/null)
				rsn=$(echo "$BODY" | jq -r '.reason // empty' 2>/dev/null)
				if [ -z "$cat" ]; then
					bad=$((bad + 1))
					detail="${detail} id=${id}:404-without-error-body"
				elif [ "$rsn" != "10" ]; then
					bad=$((bad + 1))
					detail="${detail} id=${id}:404-reason-${rsn}-not-SPOOL_GONE"
				fi
				;;
			*)
				bad=$((bad + 1))
				detail="${detail} id=${id}:HTTP-${HTTP_STATUS}"
				;;
		esac
	done

	if [ "$bad" -eq 0 ]; then
		pass "${jobname}(${jobid}): ${checked} spool file(s) with records, none empty-200 (${gone} reported purged)"
	else
		fail "${jobname}(${jobid}): spool files with records must never be an empty 200" \
			"${detail# }"
	fi
}

test_spool_records_empty_dd_reused_mttr() {
	echo ""
	echo "--- Spool File Records: empty data set whose first record was reused (issue #376) ---"

	# A SYSOUT data set is given its first record address when it is opened.
	# When it is closed without a single record written and then unallocated,
	# JES2 hands that unwritten record to the next data set the job allocates:
	# both PDDBs carry the same MTTR, and the empty one's "first block" is the
	# next data set's first block -- same jobkey, different dsid. jesprint()
	# reports that as JESPR_DSID, and until #376 mvsMF answered it 500 with
	# "first spool block belongs to another data set", for a data set that
	# simply holds nothing.
	#
	# Static DDs do not show it: their unwritten record stays unused until the
	# step ends, so it reads back as zeros (JESPR_FOREIGN, already an empty
	# 200). It takes a dynamic FREE between the two allocations, which is what
	# emptydd.jcl does in TSO batch -- the same shape as the BREXX/370
	# 3.0.0-dev build, which allocates and frees its own SYSOUT data sets
	# instead of writing to the JCL's STDOUT/STDERR, and surfaced it.

	local jcl
	jcl=$(cat "${JCL_DIR}/emptydd.jcl")

	local resp
	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit empty-DD JCL"

	local jobname jobid
	jobname=$(echo "$BODY" | jq -r '.jobname' 2>/dev/null)
	jobid=$(echo "$BODY" | jq -r '.jobid' 2>/dev/null)

	if [ -z "$jobid" ] || [ "$jobid" = "null" ]; then
		fail "empty-DD JCL submitted" "no jobid in response"
		skip "empty data set assertions (nothing submitted)"
		return
	fi

	if ! wait_for_output "$jobname" "$jobid"; then
		fail "empty-DD job reached OUTPUT" "${jobname}(${jobid})"
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}" >/dev/null 2>&1 || true
		return
	fi

	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}/files")
	split_response "$resp"

	# The two dynamically allocated data sets are the ones JES2 names UNKnnnn:
	# the first is the empty one, the second is written. If the shape is not
	# that, the job did not do what this test assumes and a green result
	# below would mean nothing.
	local empty_id empty_n next_id next_n
	empty_id=$(echo "$BODY" | jq '[.[] | select(.ddname | startswith("UNK"))][0].id' 2>/dev/null)
	empty_n=$(echo "$BODY" | jq '[.[] | select(.ddname | startswith("UNK"))][0]["record-count"]' 2>/dev/null)
	next_id=$(echo "$BODY" | jq '[.[] | select(.ddname | startswith("UNK"))][1].id' 2>/dev/null)
	next_n=$(echo "$BODY" | jq '[.[] | select(.ddname | startswith("UNK"))][1]["record-count"]' 2>/dev/null)

	if [ "$empty_n" = "0" ] && [ -n "$next_n" ] && [ "$next_n" != "null" ] && [ "$next_n" -gt 0 ]; then
		pass "empty dynamic data set followed by a written one (ids ${empty_id}, ${next_id})"
	else
		fail "empty dynamic data set followed by a written one" \
			"ids ${empty_id}/${next_id}, record-count ${empty_n}/${next_n}"
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}" >/dev/null 2>&1 || true
		return
	fi

	resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}/files/${empty_id}/records")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "read empty data set whose first record was reused"
	if [ -z "$BODY" ]; then
		pass "empty data set reads as an empty body"
	else
		fail "empty data set reads as an empty body" "got: $(printf '%s' "$BODY" | head -c 160)"
	fi

	# The neighbour owns the shared record and must still read in full.
	resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}/files/${next_id}/records")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "read the data set that took over the record"
	local lines
	lines=$(printf '%s' "$BODY" | grep -c '' 2>/dev/null)
	if [ "$lines" = "$next_n" ]; then
		pass "that data set's line count equals record-count ($next_n)"
	else
		fail "that data set's line count equals record-count" "expected $next_n, got $lines"
	fi

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}" >/dev/null 2>&1 || true
}

test_spool_records_invalid_ddid() {
	echo ""
	echo "--- Spool File Records: invalid DDID ---"

	if [ -z "$SUBMIT_JOBNAME" ] || [ -z "$SUBMIT_JOBID" ]; then
		skip "spool records invalid ddid (no submitted job)"
		return
	fi

	local resp
	resp=$(do_curl GET \
		"${BASE_URL}/zosmf/restjobs/jobs/${SUBMIT_JOBNAME}/${SUBMIT_JOBID}/files/999/records")
	split_response "$resp"

	assert_http_status "400" "$HTTP_STATUS" "spool records invalid ddid"
}

# A deck of N IEBGENER steps; each step leaves three spool data sets (SYSPRINT
# and SYSUT2 as SYSOUT=*, SYSUT1 in-stream).
many_steps_jcl() {
	local n="$1" i
	printf '//MANYSTP  JOB (ACCT),'"'"'MVSMF MANY STEPS'"'"',CLASS=A,MSGCLASS=H\n'
	for ((i = 1; i <= n; i++)); do
		printf '//S%04d   EXEC PGM=IEBGENER\n' "$i"
		printf '//SYSPRINT DD SYSOUT=*\n'
		printf '//SYSIN    DD DUMMY\n'
		printf '//SYSUT2   DD SYSOUT=*\n'
		printf '//SYSUT1   DD *\n'
		printf 'STEP %04d\n' "$i"
		printf '/*\n'
	done
}

test_spool_files_many_steps() {
	echo ""
	echo "--- Spool Files: job with many steps (issue #374) ---"

	# 89 steps was where a build with an older jesjob() answered 500 for the
	# whole list; 200 needs more than one IOT of the spool. MVSMF_MANY_STEPS
	# overrides the counts, e.g. "87 88 89 120 200".
	local n
	for n in ${MVSMF_MANY_STEPS:-89 200}; do
		local jcl resp jobname jobid
		jcl=$(many_steps_jcl "$n")
		resp=$(do_curl PUT \
			-H "Content-Type: text/plain" \
			--data-binary "$jcl" \
			"${BASE_URL}/zosmf/restjobs/jobs")
		split_response "$resp"
		assert_http_status "200" "$HTTP_STATUS" "submit job with $n steps"

		jobname=$(echo "$BODY" | jq -r '.jobname' 2>/dev/null)
		jobid=$(echo "$BODY" | jq -r '.jobid' 2>/dev/null)
		if [ -z "$jobid" ] || [ "$jobid" = "null" ]; then
			fail "$n-step job submitted" "no jobid in response"
			continue
		fi

		local attempt=0 status=""
		while [ $attempt -lt 180 ]; do
			resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}")
			split_response "$resp"
			status=$(echo "$BODY" | jq -r '.status' 2>/dev/null)
			[ "$status" = "OUTPUT" ] && break
			sleep 1
			attempt=$((attempt + 1))
		done
		if [ "$status" != "OUTPUT" ]; then
			fail "$n-step job reaches OUTPUT" "status '${status}' after ${attempt}s"
			continue
		fi
		assert_json_field "$BODY" '.retcode' "CC 0000" "$n-step job retcode"

		resp=$(do_curl GET \
			"${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}/files")
		split_response "$resp"
		assert_http_status "200" "$HTTP_STATUS" "list spool files of the $n-step job"

		# Three data sets per step plus the job's own (JESMSGLG, JESJCL,
		# JESYSMSG at least); the last step is the one a truncated list loses.
		local count sysout last
		count=$(echo "$BODY" | jq 'length' 2>/dev/null)
		sysout=$(echo "$BODY" | jq '[.[] | select(.ddname == "SYSPRINT" or .ddname == "SYSUT2")] | length' 2>/dev/null)
		last=$(echo "$BODY" | jq -r "[.[] | select(.stepname == \"S$(printf '%04d' "$n")\")] | length" 2>/dev/null)
		if [ "${count:-0}" -ge $((3 * n + 3)) ] 2>/dev/null; then
			pass "$n-step job lists all its spool files ($count entries)"
		else
			fail "$n-step job lists all its spool files" "expected at least $((3 * n + 3)) entries, got '${count}'"
		fi
		if [ "$sysout" = "$((2 * n))" ]; then
			pass "$n-step job: $((2 * n)) SYSOUT data sets listed"
		else
			fail "$n-step job: SYSOUT data sets listed" "expected $((2 * n)), got '${sysout}'"
		fi
		if [ "$last" = "3" ]; then
			pass "$n-step job: the last step's three data sets are listed"
		else
			fail "$n-step job: the last step's three data sets are listed" "got '${last}'"
		fi

		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jobname}/${jobid}" > /dev/null
	done
}

test_purge_job() {
	echo ""
	echo "--- Purge Job ---"

	if [ -z "$SUBMIT_JOBNAME" ] || [ -z "$SUBMIT_JOBID" ]; then
		skip "purge job (no submitted job)"
		return
	fi

	local resp
	resp=$(do_curl DELETE \
		"${BASE_URL}/zosmf/restjobs/jobs/${SUBMIT_JOBNAME}/${SUBMIT_JOBID}")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "purge job"
	assert_json_field "$BODY" '.jobname' "$SUBMIT_JOBNAME" "purge jobname matches"
	assert_json_field "$BODY" '.jobid' "$SUBMIT_JOBID" "purge jobid matches"
	assert_json_field_exists "$BODY" '.owner' "purge has owner"
	assert_json_field "$BODY" '.status' "0" "purge status is 0"
	assert_json_field_exists "$BODY" '.message' "purge has message"

	# Clear so subsequent tests don't try to use this job
	SUBMIT_JOBNAME=""
	SUBMIT_JOBID=""
}

test_purge_not_found() {
	echo ""
	echo "--- Purge Job: not found ---"

	# Three shapes an unknown job can take, all of which must answer 404 the
	# way GET /jobs/{name}/{id} does (issue #190). Only the first is a plain
	# "no such job": JES2 on 3.8j accepts JOB00001-JOB09999, so JOB99999 and
	# a non-conforming string come back from jescanj() as CANJ_SYNTX, which
	# used to fall through to a 500.
	local jid resp
	for jid in JOB09999 JOB99999 NOTAJOBID; do
		resp=$(do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/NOSUCHJB/${jid}")
		split_response "$resp"

		assert_http_status "404" "$HTTP_STATUS" "purge job not found (${jid})"
		assert_json_field "$BODY" '.reason' "2" "purge not found: reason 2 (${jid})"
	done
}

# Issue an operator command through the console API; prints the response text.
console_cmd() {
	local resp
	resp=$(do_curl PUT -H "Content-Type: application/json" \
		-d "{\"cmd\":\"$1\"}" \
		"${BASE_URL}/zosmf/restconsoles/consoles/defcn")
	split_response "$resp"
	echo "$BODY" | jq -r '."cmd-response" // empty' 2>/dev/null
}

test_purge_held_output() {
	echo ""
	echo "--- Purge Job: output held by a device (issue #426) ---"

	# JES2 takes a purge for a job whose output a device has selected, but only
	# marks the job; it stays on the queue until that output is released. The
	# answer must not say "Request was successful." while the job is still
	# listed -- a client reads that as "the spool is free".
	#
	# The hold is made on purpose: PUNCH1 is started and idle, the job's punch
	# output asks for forms ZMF1, the device has others, so it selects the job
	# and halts for setup. $C PUNCH1 at the end releases it.
	local dev
	dev=$(console_cmd '$DU,PUN1')
	if ! printf '%s' "$dev" | grep -q 'PUNCH1 .*\(INACTIVE\|DRAINED\)'; then
		skip "purge with held output (PUNCH1 is missing or busy: ${dev:-no answer})"
		return
	fi
	local drained=0
	if printf '%s' "$dev" | grep -q 'DRAINED'; then
		drained=1
		console_cmd '$S PUNCH1' >/dev/null
	fi

	local jcl resp jn ji
	jcl=$(cat "${JCL_DIR}/heldpun.jcl")
	resp=$(do_curl PUT -H "Content-Type: text/plain" --data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	jn=$(echo "$BODY" | jq -r '.jobname')
	ji=$(echo "$BODY" | jq -r '.jobid')
	if [ "$jn" = "null" ] || [ "$ji" = "null" ]; then
		fail "purge with held output: submit the job" "HTTP $HTTP_STATUS"
		return
	fi
	wait_for_output "$jn" "$ji" || true

	# the device has the job once it shows as "(JOB nn NAME)"
	local held=0 i num=$((10#${ji#JOB}))
	for i in 1 2 3 4 5 6 7 8 9 10; do
		dev=$(console_cmd '$DU,PUN1')
		if printf '%s' "$dev" | grep -q "(JOB  *${num} ${jn})"; then
			held=1
			break
		fi
		sleep 1
	done

	resp=$(do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "purge a job with held output"
	local msg
	msg=$(echo "$BODY" | jq -r '.message')

	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
	split_response "$resp"
	if [ "$HTTP_STATUS" = "200" ]; then
		if [ "$msg" = "Request was successful." ]; then
			fail "purge with held output: the answer admits the job is still queued" \
				"the job is still listed, the message says '$msg'"
		else
			pass "purge with held output: job still queued, the answer says so ($msg)"
		fi
	elif [ "$held" -eq 1 ]; then
		fail "purge with held output: the job a device holds is gone" \
			"expected it to stay queued, got HTTP $HTTP_STATUS"
	else
		skip "purge with held output (the device never took the job)"
	fi

	# Release the output: the pending purge completes.
	console_cmd '$C PUNCH1' >/dev/null
	local gone=0
	for i in 1 2 3 4 5 6 7 8 9 10; do
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
		split_response "$resp"
		if [ "$HTTP_STATUS" = "404" ]; then
			gone=1
			break
		fi
		sleep 1
	done
	if [ "$gone" -eq 1 ]; then
		pass "purge with held output: the job is gone once the output is released"
	else
		fail "purge with held output: the job is gone once the output is released" \
			"still listed (HTTP $HTTP_STATUS) 10 s after \$C PUNCH1"
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
	fi

	if [ "$drained" -eq 1 ]; then
		console_cmd '$P PUNCH1' >/dev/null
	fi
}

test_purge_started_task() {
	echo ""
	echo "--- Purge Job: a started task is refused (issue #250) ---"

	# Asking to purge a running STC must answer 400 with REASON_STC_PURGE (5).
	# It was 403 until #250; 403 is not a z/OSMF status, and the refusal is
	# about what was asked for rather than about who asked.
	#
	# Aiming this at the live server looks reckless and is not: the refusal
	# does not come from mvsMF. jescanj() reports CANJ_ICAN because JES2 itself
	# holds the STC non-cancelable -- measured directly, "$C S<id>" answers
	# "$HASP000 HTTPD NON-CANCELABLE". mvsMF only maps that rc to a status, so
	# a regression in the mapping cannot turn this request into a real purge.
	local resp jobid
	jobid=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?owner=*&prefix=HTTPD*" \
		| sed '$d' \
		| jq -r 'map(select(.status == "ACTIVE")) | .[0].jobid // empty' 2>/dev/null)

	if [ -z "$jobid" ]; then
		skip "purge a started task (no ACTIVE HTTPD STC to aim at)"
		return
	fi

	resp=$(do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/HTTPD/${jobid}")
	split_response "$resp"

	assert_http_status "400" "$HTTP_STATUS" "purge a started task is refused (${jobid})"
	assert_json_field "$BODY" '.reason' "5" "purge STC: reason 5 (REASON_STC_PURGE)"
}

# Submits a job that JES2 holds before execution (TYPRUN=HOLD): it can be
# cancelled without a long-running step, and without racing a job that is about
# to finish. Sets CANCEL_JOBNAME / CANCEL_JOBID, empty on failure.
submit_held_job() {
	local name="$1" jcl resp
	CANCEL_JOBNAME=""
	CANCEL_JOBID=""

	jcl=$(printf '%s\n%s\n' \
		"//${name} JOB CLASS=A,MSGCLASS=H,TYPRUN=HOLD" \
		'//STEP1    EXEC PGM=IEFBR14')

	resp=$(do_curl PUT \
		-H "Content-Type: text/plain" \
		-H "X-IBM-Intrdr-Mode: TEXT" \
		--data-binary "$jcl" \
		"${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "submit a held job (${name})"
	CANCEL_JOBNAME=$(echo "$BODY" | jq -r '.jobname // empty')
	CANCEL_JOBID=$(echo "$BODY" | jq -r '.jobid // empty')
}

cancel_request() {
	local jn="$1" ji="$2" body="$3"
	do_curl PUT -H "Content-Type: application/json" --data "$body" \
		"${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}"
}

test_cancel_job() {
	echo ""
	echo "--- Cancel Job (issue #417) ---"

	submit_held_job CANCEL1
	if [ -z "$CANCEL_JOBNAME" ] || [ -z "$CANCEL_JOBID" ]; then
		skip "cancel job (no submitted job)"
		return
	fi
	local jn="$CANCEL_JOBNAME" ji="$CANCEL_JOBID" resp

	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
	split_response "$resp"
	# a held job waits on the execution queue, which is what ACTIVE means here
	assert_json_field "$BODY" '.status' "ACTIVE" "the held job waits for execution"

	resp=$(cancel_request "$jn" "$ji" '{"request":"cancel","version":"2.0"}')
	split_response "$resp"

	assert_http_status "200" "$HTTP_STATUS" "cancel job"
	assert_json_field "$BODY" '.jobname' "$jn" "cancel jobname matches"
	assert_json_field "$BODY" '.jobid' "$ji" "cancel jobid matches"
	assert_json_field "$BODY" '.["original-jobid"]' "$ji" "cancel original-jobid matches"
	assert_json_field "$BODY" '.owner' "$MVSMF_USER_UC" "cancel owner is the submitter"
	assert_json_field "$BODY" '.status' "0" "cancel status is 0"
	assert_json_field "$BODY" '.message' "Request was successful." "cancel message is not the purge-pending text"

	# the point of a cancel as against a purge: the job stays
	wait_for_output "$jn" "$ji" || true
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "the cancelled job is still known"
	assert_json_field "$BODY" '.status' "OUTPUT" "the cancelled job is on the output queue"

	# nothing is running any more: a second cancel has nothing to stop
	resp=$(cancel_request "$jn" "$ji" '{"request":"cancel"}')
	split_response "$resp"
	assert_http_status "400" "$HTTP_STATUS" "cancel of a job on the output queue is refused"
	assert_json_field "$BODY" '.reason' "14" "cancel of a finished job: reason 14 (REASON_JOB_ON_OUTPUT_QUEUE)"

	resp=$(do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "purge the cancelled job"
}

test_cancel_running_job() {
	echo ""
	echo "--- Cancel Job: a job that is executing (issue #417) ---"

	# The case a client needs: a job that does not end. Assemble and run a
	# branch-to-self; ASMFCG is the assemble-and-go procedure of the stock
	# system. JES2 ends the job with S222 and leaves its output on the spool,
	# which is what separates a cancel from a purge.
	local jcl
	jcl=$(printf '%s\n' \
		"//CANCEL3  JOB (1),'SPIN',CLASS=A,MSGCLASS=H" \
		'//ASM      EXEC ASMFCG' \
		'//ASM.SYSIN DD *' \
		'SPIN     CSECT' \
		'         USING SPIN,15' \
		'LOOP     B     LOOP' \
		'         END' \
		'/*')

	local resp
	resp=$(do_curl PUT -H "Content-Type: text/plain" -H "X-IBM-Intrdr-Mode: TEXT" \
		--data-binary "$jcl" "${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "submit a job that does not end"

	local jn ji
	jn=$(echo "$BODY" | jq -r '.jobname // empty')
	ji=$(echo "$BODY" | jq -r '.jobid // empty')
	if [ -z "$jn" ] || [ -z "$ji" ]; then
		skip "cancel a running job (no submitted job)"
		return
	fi

	# the go step has started once it owns a spool file (the procedure step GO
	# is the procstep of that file, the stepname is the job step, ASM); a
	# system without ASMFCG ends in a JCL error instead and never gets there
	local attempt=0 running=0 status
	while [ $attempt -lt 60 ]; do
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}/files")
		split_response "$resp"
		if echo "$BODY" | jq -e 'any(.[]?; .procstep == "GO")' >/dev/null 2>&1; then
			running=1
			break
		fi
		resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
		split_response "$resp"
		status=$(echo "$BODY" | jq -r '.status // empty')
		if [ "$status" = "OUTPUT" ]; then
			break
		fi
		sleep 1
		attempt=$((attempt + 1))
	done

	if [ "$running" -ne 1 ]; then
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
		skip "cancel a running job (the job never reached its go step; is ASMFCG available?)"
		return
	fi

	resp=$(cancel_request "$jn" "$ji" '{"request":"cancel","version":"2.0"}')
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "cancel an executing job"
	assert_json_field "$BODY" '.status' "0" "cancel of an executing job: status 0"

	wait_for_output "$jn" "$ji" || true
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
	split_response "$resp"
	assert_json_field "$BODY" '.status' "OUTPUT" "the cancelled job has ended"
	assert_json_field "$BODY" '.retcode' "ABEND S222" "JES2 ended it with S222 (job cancelled)"

	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}/files")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "the output of the cancelled job is listed"
	assert_json_field "$(echo "$BODY" | jq '[.[] | select(.ddname == "JESMSGLG")] | length')" '.' "1" "its job log is still on the spool"

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

test_spool_files_proc_step() {
	echo ""
	echo "--- Spool Files: a step in a procedure (libc370#758) ---"

	# stepname is the step of the JOB, procstep the step inside the procedure
	# (z/OSMF; libc370 up to 2.28 returned the procedure step as stepname and
	# the procedure name as procstep)
	local jcl
	jcl=$(printf '%s\n' \
		"//QAPROC   JOB (1),'PROC STEP',CLASS=A,MSGCLASS=H" \
		'//STEPONE  EXEC ASMFCG' \
		'//ASM.SYSIN DD *' \
		'TRIV     CSECT' \
		'         USING TRIV,15' \
		'         SR    15,15' \
		'         BR    14' \
		'         END' \
		'/*')

	local resp jn ji
	resp=$(do_curl PUT -H "Content-Type: text/plain" -H "X-IBM-Intrdr-Mode: TEXT" \
		--data-binary "$jcl" "${BASE_URL}/zosmf/restjobs/jobs")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "submit a job with a procedure step"
	jn=$(echo "$BODY" | jq -r '.jobname // empty')
	ji=$(echo "$BODY" | jq -r '.jobid // empty')
	if [ -z "$jn" ] || [ -z "$ji" ]; then
		skip "proc step names (no submitted job)"
		return
	fi

	wait_for_output "$jn" "$ji" || true
	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}/files")
	split_response "$resp"
	assert_http_status "200" "$HTTP_STATUS" "list the spool files of the procedure job"
	if ! echo "$BODY" | jq -e 'any(.[]?; .ddname == "SYSLOUT")' >/dev/null 2>&1; then
		do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
		skip "proc step names (the job has no SYSLOUT: is ASMFCG available?)"
		return
	fi
	assert_json_field "$(echo "$BODY" | jq '[.[] | select(.ddname == "SYSLOUT")][0].stepname')" '.' "STEPONE" "GO step: stepname is the job step"
	assert_json_field "$(echo "$BODY" | jq '[.[] | select(.ddname == "SYSLOUT")][0].procstep')" '.' "GO" "GO step: procstep is the procedure step"
	assert_json_field "$(echo "$BODY" | jq '[.[] | select(.ddname == "SYSPRINT")][0].stepname')" '.' "STEPONE" "ASM step: stepname is the job step"
	assert_json_field "$(echo "$BODY" | jq '[.[] | select(.ddname == "SYSPRINT")][0].procstep')" '.' "ASM" "ASM step: procstep is the procedure step"
	assert_json_field "$(echo "$BODY" | jq '[.[] | select(.ddname == "JESMSGLG")][0].procstep')" '.' "null" "a JES2 data set has no procstep"

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

test_cancel_request_errors() {
	echo ""
	echo "--- Cancel Job: the body decides (issue #417) ---"

	submit_held_job CANCEL2
	if [ -z "$CANCEL_JOBNAME" ] || [ -z "$CANCEL_JOBID" ]; then
		skip "cancel request errors (no submitted job)"
		return
	fi
	local jn="$CANCEL_JOBNAME" ji="$CANCEL_JOBID" resp

	# every one of these must leave the job exactly where it is
	local body
	for body in '{"request":"hold"}' '{"request":"release"}'; do
		resp=$(cancel_request "$jn" "$ji" "$body")
		split_response "$resp"
		assert_http_status "400" "$HTTP_STATUS" "${body} is not implemented"
		assert_json_field "$BODY" '.reason' "15" "${body}: reason 15 (REASON_JOB_REQUEST_NOT_IMPLEMENTED)"
	done

	for body in '{"request":"purge"}' '{"request":"CANCEL"}' '{"request":null}'; do
		resp=$(cancel_request "$jn" "$ji" "$body")
		split_response "$resp"
		assert_http_status "400" "$HTTP_STATUS" "${body} is an unknown request"
		assert_json_field "$BODY" '.reason' "4" "${body}: reason 4 (REASON_INVALID_REQUEST)"
	done

	for body in '{}' '{"version":"2.0"}' 'request=cancel' '{"request":"cancel"' '[]'; do
		resp=$(cancel_request "$jn" "$ji" "$body")
		split_response "$resp"
		assert_http_status "400" "$HTTP_STATUS" "${body} carries no request"
		assert_json_field "$BODY" '.reason' "4" "${body}: reason 4 (REASON_INVALID_REQUEST)"
	done

	resp=$(do_curl PUT "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" -H "Content-Length: 0")
	split_response "$resp"
	assert_http_status "400" "$HTTP_STATUS" "an empty body carries no request"

	resp=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}")
	split_response "$resp"
	assert_json_field "$BODY" '.status' "ACTIVE" "the refused requests left the job waiting"

	do_curl DELETE "${BASE_URL}/zosmf/restjobs/jobs/${jn}/${ji}" >/dev/null 2>&1 || true
}

test_cancel_not_found() {
	echo ""
	echo "--- Cancel Job: not found (issue #417) ---"

	# the same three shapes as the purge: an absent job, a jobid JES2 rejects
	# as malformed (CANJ_SYNTX), and a string that is no jobid at all
	local jid resp
	for jid in JOB09999 JOB99999 NOTAJOBID; do
		resp=$(cancel_request NOSUCHJB "$jid" '{"request":"cancel"}')
		split_response "$resp"

		assert_http_status "404" "$HTTP_STATUS" "cancel job not found (${jid})"
		assert_json_field "$BODY" '.reason' "2" "cancel not found: reason 2 (${jid})"
	done
}

test_cancel_started_task() {
	echo ""
	echo "--- Cancel Job: a started task is refused (issue #417) ---"

	# Aimed at the live server and safe for the reason the purge test gives:
	# the refusal is JES2's (CANJ_ICAN), mvsMF only maps it to a status.
	local resp jobid
	jobid=$(do_curl GET "${BASE_URL}/zosmf/restjobs/jobs?owner=*&prefix=HTTPD*" \
		| sed '$d' \
		| jq -r 'map(select(.status == "ACTIVE")) | .[0].jobid // empty' 2>/dev/null)

	if [ -z "$jobid" ]; then
		skip "cancel a started task (no ACTIVE HTTPD STC to aim at)"
		return
	fi

	resp=$(cancel_request HTTPD "$jobid" '{"request":"cancel"}')
	split_response "$resp"

	assert_http_status "400" "$HTTP_STATUS" "cancel a started task is refused (${jobid})"
	assert_json_field "$BODY" '.reason' "13" "cancel STC: reason 13 (REASON_STC_CANCEL)"
}

# =========================================================================
# Main
# =========================================================================

echo "========================================"
echo " mvsMF Jobs API - curl test suite"
echo " Host: ${MVSMF_HOST}:${MVSMF_PORT}"
echo " User: ${MVSMF_USER}"
echo "========================================"

# Optional setup
if [ "$DO_SETUP" -eq 1 ]; then
	# A setup that was explicitly asked for and then failed is a failure. It used
	# to be swallowed here, after which every test depending on it took its skip
	# branch and the run still reported green -- which is how the dataset-submit
	# path went unexercised for months (#304).
	if ! setup_test_pds; then
		fail "setup: create the test PDS" "--setup was requested and setup failed"
	fi
fi

# Submit tests
test_submit_inline_jcl
test_submit_inline_jcl_with_intrdr_headers
test_submit_notify_sysuid_trailing_param
test_submit_padded_null_statement
test_submit_without_notify_gets_retcode
test_submit_literal_notify_not_duplicated
test_submit_user_on_card_is_overwritten
test_submit_notify_inside_programmer_name
test_submit_missing_programmer_name_retcode
test_submit_jobcard_full_line
test_submit_jobcard_too_long
test_submit_invalid_intrdr_header
test_submit_invalid_content_type
test_submit_large_jcl
test_submit_body_length_errors
test_body_limit
test_submit_from_dataset
test_submit_from_dataset_without_notify
test_submit_dataset_missing_file_field
test_submit_dataset_name_too_long
test_submit_dataset_name_characters
test_submit_dataset_not_found
test_submit_inline_jcl_nul
test_submit_dataset_nul
test_submit_dataset_nul_padded
test_submit_dataset_nul_record
test_submit_dataset_blank_record
test_submit_requires_read

# List tests
test_list_jobs
test_list_jobs_with_owner
test_list_jobs_with_prefix
test_list_jobs_with_jobid
test_list_jobs_with_status
test_list_jobs_with_max
test_list_jobs_exec_data
test_list_jobs_without_exec_data

# Status tests
test_job_status
test_job_status_exec_data
test_job_status_not_found

# Spool file tests
test_spool_files
test_spool_files_not_found

# Spool records tests
test_spool_records
test_spool_records_exact_count
test_spool_records_instream_jclin
test_spool_records_stale_checkpoint
test_spool_records_empty_dd_reused_mttr
test_spool_records_invalid_ddid
test_spool_files_many_steps

# Purge tests (last, since it removes the test job)
test_purge_job
test_purge_not_found
test_purge_held_output
test_purge_started_task

# Spool files of a step in a procedure (submits and removes a job of its own)
test_spool_files_proc_step

# Cancel tests (each submits and removes a job of its own)
test_cancel_job
test_cancel_running_job
test_cancel_request_errors
test_cancel_not_found
test_cancel_started_task

# Last: without the fix of #707 the server answers nothing after this one
# until the operator replies.
test_submit_dataset_not_mounted

# Optional cleanup
if [ "$DO_CLEANUP" -eq 1 ] && [ "$SETUP_DONE" -eq 1 ]; then
	cleanup_test_pds
fi

# Summary
echo ""
echo "========================================"
echo " Results: ${PASSED} passed, ${FAILED} failed, ${SKIPPED} skipped (${TOTAL} total)"
echo "========================================"

if [ "$FAILED" -gt 0 ]; then
	exit 1
fi
