#!/bin/bash
# =========================================================================
# mvsMF USS endpoints without a usable UFSD - curl test suite
#
# Every request under /zosmf/restfiles/fs has to answer 503 with
#
#   {"rc":8,"category":1,"reason":1,
#    "message":"UFSD not reachable or a different level"}
#
# when no UFSD of the line mvsMF is built against can be reached, and
# everything else has to go on working.
#
# THIS SUITE STOPS UFSD (P UFSD) and starts it again (S UFSD), so it is not
# part of a full run and belongs in a throwaway container (mvsce-target).
# While UFSD is down no client has its files. After an interrupted run
# (Ctrl-C, kill) UFSD may still be stopped: check it, and start it with
# S UFSD if it is not running.
#
# If the USS endpoints already answer 503 at the start, the suite checks the
# answers as they are and neither stops nor starts anything. That is the way
# to test a UFSD of another line: start that UFSD, then run the suite.
#
# Prerequisites:
#   - Run through mbt (see Usage), which hands over the target's
#     connection (tests/lib/conn.sh)
#   - the user may issue console commands (READ on FACILITY MVSMF.CONSOLE)
#   - curl and jq must be installed
#
# Usage:
#   mbt run rest-tests -- curl-noufsd
# =========================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${SCRIPT_DIR}/lib/conn.sh"

FS_URL="${BASE_URL}/zosmf/restfiles/fs"
CONSOLE_URL="${BASE_URL}/zosmf/restconsoles/consoles/defcn"
WANT_MSG="UFSD not reachable or a different level"
JSON="Content-Type: application/json"
TEST_FILE="/tmp/curl-noufsd.$$"
WAIT_SECONDS=60

BODY_FILE=$(mktemp)
mvsmf_on_exit "rm -f $(printf '%q' "$BODY_FILE")"

PASSED=0
FAILED=0
TOTAL=0

pass() { PASSED=$((PASSED + 1)); TOTAL=$((TOTAL + 1)); echo "  PASS: $1"; }
fail() {
	FAILED=$((FAILED + 1)); TOTAL=$((TOTAL + 1)); echo "  FAIL: $1"
	[[ -n "${2:-}" ]] && echo "        $2"
	return 0
}

# request METHOD URL [curl arguments] -> HTTP code; the body is in BODY_FILE
request() {
	local method="$1" url="$2"
	shift 2
	curl -s --max-time 30 -o "$BODY_FILE" -w '%{http_code}' \
		-K "$MVSMF_CURLRC" -X "$method" "$@" "$url"
}

list_root() { request GET "${FS_URL}?path=/"; }

# operator CMD: issue an operator command, without waiting for its messages
operator() {
	local cmd="$1"
	request PUT "$CONSOLE_URL" -H "$JSON" -H 'X-CSRF-ZOSMF-HEADER: 1' \
		-d "{\"cmd\":\"${cmd}\"}"
}

# wait_list CODE: 0 once GET ?path=/ answers CODE
wait_list() {
	local want="$1" i
	for ((i = 0; i < WAIT_SECONDS; i++)); do
		[[ "$(list_root)" = "$want" ]] && return 0
		sleep 1
	done
	return 1
}

# neutral LABEL METHOD URL [curl arguments]: the 503 and its whole report
neutral() {
	local label="$1" code report
	shift
	code=$(request "$@")
	report=$(jq -r '"\(.rc) \(.category) \(.reason) \(.message)"' \
		"$BODY_FILE" 2>/dev/null)
	if [[ "$code" = "503" && "$report" = "8 1 1 ${WANT_MSG}" ]]; then
		pass "${label}: 503 ${WANT_MSG}"
	else
		fail "${label}: the neutral 503" "HTTP ${code}: $(head -c 200 "$BODY_FILE")"
	fi
}

works() {	# works LABEL URL
	local label="$1" url="$2" code
	code=$(request GET "$url")
	if [[ "$code" = "200" ]]; then
		pass "${label} (HTTP 200)"
	else
		fail "$label" "HTTP ${code}: $(head -c 200 "$BODY_FILE")"
	fi
}

echo ""
echo "========================================"
echo " mvsMF USS endpoints without UFSD - curl"
echo " Host: ${MVSMF_HOST}:${MVSMF_PORT}"
echo " User: ${MVSMF_USER}"
echo "========================================"

echo ""
echo "--- before ---"
STOPPED=0
CODE=$(list_root)
case "$CODE" in
200)
	pass "a UFSD answers"
	operator "P UFSD" > /dev/null
	STOPPED=1
	# Try to start UFSD again on any exit. After an interrupted run (Ctrl-C,
	# kill) this can fail: check whether UFSD is running, else S UFSD.
	mvsmf_on_exit '[[ "$STOPPED" = 0 ]] || operator "S UFSD" > /dev/null'
	if wait_list 503; then
		pass "UFSD is stopped"
	else
		fail "P UFSD stops UFSD" "still HTTP $(list_root) after ${WAIT_SECONDS} s"
	fi
	;;
503)
	echo "  No usable UFSD: checking the answers as they are"
	;;
*)
	fail "GET ?path=/ answers 200 or 503" "HTTP ${CODE}: $(head -c 200 "$BODY_FILE")"
	;;
esac

echo ""
echo "--- every USS request gives the neutral answer ---"
neutral "list a directory" GET "${FS_URL}?path=/tmp"
neutral "read a file" GET "${FS_URL}${TEST_FILE}"
neutral "write a file" PUT "${FS_URL}${TEST_FILE}" -H 'Content-Type: text/plain' -d 'x'
neutral "create a file" POST "${FS_URL}${TEST_FILE}" -H "$JSON" -d '{"type":"file"}'
neutral "create a directory with a mode" POST "${FS_URL}${TEST_FILE}" -H "$JSON" \
	-d '{"type":"directory","mode":"rwx------"}'
neutral "delete" DELETE "${FS_URL}${TEST_FILE}"

echo ""
echo "--- everything else works ---"
works "data set list" "${BASE_URL}/zosmf/restfiles/ds?dslevel=SYS1.PARMLIB"
works "job list" "${BASE_URL}/zosmf/restjobs/jobs"

if [[ "$STOPPED" = 1 ]]; then
	echo ""
	echo "--- after S UFSD ---"
	operator "S UFSD" > /dev/null
	if wait_list 200; then
		STOPPED=0
		pass "the USS endpoints answer again, without a restart of HTTPD"
	else
		fail "the USS endpoints answer again" "HTTP $(list_root) after ${WAIT_SECONDS} s"
	fi
fi

echo ""
echo "========================================"
echo " Results: ${PASSED} passed, ${FAILED} failed (${TOTAL} total)"
echo "========================================"

[[ "$FAILED" -eq 0 ]]
