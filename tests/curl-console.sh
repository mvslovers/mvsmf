#!/bin/bash
# =========================================================================
# mvsMF Console services REST API - curl test suite
#
# Tests the console "issue command" endpoint (endpoint 1):
#   PUT /zosmf/restconsoles/consoles/{console-name}
#
# Covers: synchronous + asynchronous issue, single- and multi-line (MLWTO)
# responses, solicited-keyword detection, and the error cases.
#
# Prerequisites:
#   - Run through mbt (see Usage), which hands over the target's
#     connection (tests/lib/conn.sh)
#   - curl and jq must be installed
#
# Usage:
#   mbt run rest-tests -- curl-console
# =========================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${SCRIPT_DIR}/lib/conn.sh"
. "${SCRIPT_DIR}/lib/body.sh"

CONSOLE="${BASE_URL}/zosmf/restconsoles/consoles/defcn"

# --- state ---
PASSED=0
FAILED=0
SKIPPED=0
TOTAL=0

pass() { PASSED=$((PASSED + 1)); TOTAL=$((TOTAL + 1)); echo "  PASS: $1"; }
fail() {
	FAILED=$((FAILED + 1)); TOTAL=$((TOTAL + 1)); echo "  FAIL: $1"
	[ -n "${2:-}" ] && echo "        $2"
}
# SKIPPED was counted in the summary but had no way to be incremented
skip() { SKIPPED=$((SKIPPED + 1)); TOTAL=$((TOTAL + 1)); echo "  SKIP: $1"; }

assert_http_status() {
	if [ "$2" = "$1" ]; then pass "$3 (HTTP $2)"
	else fail "$3" "expected HTTP $1, got $2"; fi
}

assert_json_field() {
	local actual
	actual=$(echo "$1" | jq -r "$2" 2>/dev/null) || actual=""
	if [ "$actual" = "$3" ]; then pass "$4 ($2=$actual)"
	else fail "$4" "$2: expected '$3', got '$actual'"; fi
}

assert_json_exists() {
	local val rc=0
	val=$(echo "$1" | jq -e "$2" 2>/dev/null) || rc=$?
	if [ $rc -eq 0 ] && [ "$val" != "null" ]; then pass "$3 ($2 present)"
	else fail "$3" "$2 missing or null"; fi
}

assert_json_absent() {
	local val rc=0
	val=$(echo "$1" | jq -e "$2" 2>/dev/null) || rc=$?
	if [ $rc -ne 0 ] || [ "$val" = "null" ]; then pass "$3 ($2 absent)"
	else fail "$3" "$2 unexpectedly present: $val"; fi
}

assert_contains() {
	# $1=json $2=jq-field $3=substring $4=label
	local actual
	actual=$(echo "$1" | jq -r "$2" 2>/dev/null) || actual=""
	case "$actual" in
		*"$3"*) pass "$4 ($2 contains '$3')" ;;
		*)      fail "$4" "$2 does not contain '$3': '$actual'" ;;
	esac
}

# PUT a command body, echo "BODY\nHTTP_CODE"
issue() {
	# $1 = json body, $2 = console url (optional, default $CONSOLE)
	curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" -X PUT \
		-H "Content-Type: application/json" \
		-d "$1" "${2:-$CONSOLE}"
}

echo ""
echo "========================================"
echo " mvsMF Console API - curl test suite"
echo " Host: ${MVSMF_HOST}:${MVSMF_PORT}"
echo " User: ${MVSMF_USER}"
echo "========================================"

# =========================================================================
# 1. Synchronous, single-line response (D T -> IEE136I)
# =========================================================================
echo ""
echo "--- sync: D T ---"
RESP=$(issue '{"cmd":"D T"}')
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "200" "$CODE" "issue D T"
assert_json_exists  "$BODY" '.["cmd-response"]'     "D T: cmd-response present"
assert_contains     "$BODY" '.["cmd-response"]' "IEE136I" "D T: response has IEE136I"
assert_json_exists  "$BODY" '.["cmd-response-key"]' "D T: key present"
assert_json_exists  "$BODY" '.["cmd-response-url"]' "D T: url present"
assert_json_exists  "$BODY" '.["cmd-response-uri"]' "D T: uri present"

# =========================================================================
# 1b. MODIFY to a started task OTHER than HTTPD (issue #174)
#
# correlate_once() anchors on the command echo and used to keep only entries
# carrying THAT source -- the issuer, i.e. mvsMF's own worker. A MODIFY reply is
# written by the target started task under its own source, so it was dropped and
# cmd-response came back empty for every F to anything but HTTPD itself.
#
# "F HTTPD,..." cannot catch this: there the issuer IS the target, which is why
# it worked all along. The test needs a different address space, so it is run
# against a known-safe target and skipped where none is up. Even a rejection
# ("unknown command") proves the point -- it is a reply from the target.
# =========================================================================
echo ""
echo "--- sync: MODIFY to another started task (issue #174) ---"

# which started tasks are up? D A,L lists them.
ACTIVE_RESP=$(issue '{"cmd":"D A,L"}')
ACTIVE_LIST=$(echo "$ACTIVE_RESP" | sed '$d' | jq -r '.["cmd-response"] // ""' 2>/dev/null | tr '\r' '\n')

MODIFY_TARGET=""
for cand in UFSD FTPD; do
	if echo "$ACTIVE_LIST" | grep -q "$cand"; then MODIFY_TARGET="$cand"; break; fi
done

if [ -z "$MODIFY_TARGET" ]; then
	skip "MODIFY to another STC (neither UFSD nor FTPD is active)"
else
	RESP=$(issue "{\"cmd\":\"F ${MODIFY_TARGET},STATUS\"}")
	CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
	assert_http_status "200" "$CODE" "issue F ${MODIFY_TARGET},STATUS"

	MLINES=$(echo "$BODY" | jq -r '.["cmd-response"] // ""' 2>/dev/null | tr '\r' '\n' | grep -c .)
	if [ "${MLINES:-0}" -ge 1 ]; then
		pass "F ${MODIFY_TARGET},STATUS: target's reply is correlated (${MLINES} lines)"
	else
		fail "F ${MODIFY_TARGET},STATUS: cmd-response is empty" \
			"the target's reply was dropped -- #174 has regressed"
	fi

	# the reply must come from the target, not be an echo of our own command
	if echo "$BODY" | jq -r '.["cmd-response"] // ""' 2>/dev/null | grep -q "$MODIFY_TARGET"; then
		pass "F ${MODIFY_TARGET},STATUS: reply text names the target"
	else
		fail "F ${MODIFY_TARGET},STATUS: reply text does not name the target" \
			"correlated the wrong block?"
	fi
fi

# =========================================================================
# 2. Synchronous, multi-line MLWTO response (D A,L -> IEE102I + continuations)
# =========================================================================
echo ""
echo "--- sync: D A,L (multi-line) ---"
RESP=$(issue '{"cmd":"D A,L"}')
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "200" "$CODE" "issue D A,L"
assert_contains    "$BODY" '.["cmd-response"]' "IEE102I" "D A,L: response has IEE102I header"
# the response should span more than one line (\r separators)
LINES=$(echo "$BODY" | jq -r '.["cmd-response"]' 2>/dev/null | tr '\r' '\n' | grep -c .)
if [ "${LINES:-0}" -ge 2 ]; then pass "D A,L: multi-line (${LINES} lines)"
else fail "D A,L: multi-line" "got ${LINES} line(s)"; fi

# =========================================================================
# 3. Asynchronous issue (no cmd-response, key returned)
# =========================================================================
echo ""
echo "--- async: D T ---"
RESP=$(issue '{"cmd":"D T","async":"Y"}')
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "200" "$CODE" "issue D T async"
assert_json_exists "$BODY" '.["cmd-response-key"]' "async: key present"
assert_json_absent "$BODY" '.["cmd-response"]'     "async: no cmd-response"

# =========================================================================
# 3b. Serialization: concurrent commands must not mix (#214)
# =========================================================================
echo ""
echo "--- concurrency: no cross-request contamination ---"

# Two background clients loop a DIFFERENT command while the foreground issues
# D T. Before #214 this returned 5 of 12 responses carrying the other client's
# lines; the block is only well defined while one command is in flight.
#
# The assertion is on CONTENT, not on a status: every response must contain its
# own IEE136I and nothing belonging to F HTTPD,D P. A 429 is a legitimate
# outcome here (the acquire budget is finite) and is not a failure -- it is a
# refusal to issue, which is the point.
cons_bg() {
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		curl -s -o /dev/null -m 30 -K "$MVSMF_CURLRC" -X PUT \
			-H 'Content-Type: application/json' \
			-d '{"cmd":"F HTTPD,D P"}' "$CONSOLE" || true
	done
}
cons_bg & CONS_BG1=$!
cons_bg & CONS_BG2=$!
sleep 1

CONC_BAD=0; CONC_OK=0; CONC_429=0
for _ in 1 2 3 4 5 6 7 8; do
	RESP=$(issue '{"cmd":"D T"}')
	CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
	if [ "$CODE" = "429" ]; then
		CONC_429=$((CONC_429 + 1))
		continue
	fi
	CR=$(echo "$BODY" | jq -r '.["cmd-response"] // ""' 2>/dev/null)
	case "$CR" in
		*HTTPD100I*|*HTTPD102I*|*"F HTTPD"*) CONC_BAD=$((CONC_BAD + 1)) ;;
		*IEE136I*)                           CONC_OK=$((CONC_OK + 1))  ;;
		*)                                   CONC_BAD=$((CONC_BAD + 1)) ;;
	esac
done
wait $CONS_BG1 $CONS_BG2 2>/dev/null || true

if [ "$CONC_BAD" -eq 0 ]; then
	pass "concurrency: no foreign lines in any response ($CONC_OK clean, $CONC_429 refused 429)"
else
	fail "concurrency: foreign lines leaked into a response" \
		"$CONC_BAD of 8 contaminated ($CONC_OK clean, $CONC_429 refused 429)"
fi

# =========================================================================
# 4. Solicited keyword detection
# =========================================================================
echo ""
echo "--- sol-key ---"
RESP=$(issue '{"cmd":"D T","sol-key":"DATE"}')
BODY=$(echo "$RESP" | sed '$d')
assert_json_field "$BODY" '.["sol-key-detected"]' "true"  "sol-key DATE detected"
RESP=$(issue '{"cmd":"D T","sol-key":"ZZNOMATCH"}')
BODY=$(echo "$RESP" | sed '$d')
assert_json_field "$BODY" '.["sol-key-detected"]' "false" "sol-key ZZNOMATCH not detected"

# =========================================================================
# 5. Collect (async issue -> poll deltas -> empty when done)
# =========================================================================
echo ""
echo "--- collect ---"

# async issue D A,L (no cmd-response in the issue reply); grab the key
RESP=$(issue '{"cmd":"D A,L","async":"Y"}')
BODY=$(echo "$RESP" | sed '$d')
KEY=$(echo "$BODY" | jq -r '.["cmd-response-key"]' 2>/dev/null)

if [ -n "$KEY" ] && [ "$KEY" != "null" ]; then
	sleep 5   # let the multi-line response land in the trace table
	# first collect: the full response block
	RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" "${CONSOLE}/solmsgs/${KEY}")
	CODE=$(echo "$RESP" | tail -1); CBODY=$(echo "$RESP" | sed '$d')
	assert_http_status "200" "$CODE" "collect #1"
	assert_contains "$CBODY" '.["cmd-response"]' "IEE102I" "collect #1: returns the response"
	# second collect: empty (cursor advanced -> done)
	CBODY=$(curl -s -K "$MVSMF_CURLRC" "${CONSOLE}/solmsgs/${KEY}")
	assert_json_field "$CBODY" '.["cmd-response"]' "" "collect #2: empty (done)"
else
	fail "async issue returned no cmd-response-key"
fi

# sync issue already delivered its response -> its first collect is empty
RESP=$(issue '{"cmd":"D T"}')
BODY=$(echo "$RESP" | sed '$d')
KEY=$(echo "$BODY" | jq -r '.["cmd-response-key"]' 2>/dev/null)
CBODY=$(curl -s -K "$MVSMF_CURLRC" "${CONSOLE}/solmsgs/${KEY}")
assert_json_field "$CBODY" '.["cmd-response"]' "" "collect after sync issue: empty"

# unknown / stale key -> empty, HTTP 200 (not an error)
RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" "${CONSOLE}/solmsgs/DEADBEEFCAFE0000")
CODE=$(echo "$RESP" | tail -1); CBODY=$(echo "$RESP" | sed '$d')
assert_http_status "200" "$CODE" "collect bogus key"
assert_json_field "$CBODY" '.["cmd-response"]' "" "collect bogus: empty"

# ---- the anchor stays on the block the key was issued for (issue #214) ----
#
# A cursor for "D A", then an ordinary "D A,L" before the collect. The stored
# text is a SUBSTRING of the later command's echo, which is how the anchor used
# to move: the search took the newest MTT entry CONTAINING the command text, so
# the "D A" key came back with the "D A,L" block.
#
# The discriminator is the content, not a line count: a plain "D A" answers a
# four-line activity summary and never lists address spaces, so an IEFPROC line
# can only have come from the "D A,L" block.  tests/repro-214-collect.sh is the
# fuller version of this, including the same-command-twice case.
RESP=$(issue '{"cmd":"D A","async":"Y"}')
BODY=$(echo "$RESP" | sed '$d')
KEY=$(echo "$BODY" | jq -r '.["cmd-response-key"]' 2>/dev/null)
if [ -n "$KEY" ] && [ "$KEY" != "null" ]; then
	sleep 2
	issue '{"cmd":"D A,L"}' >/dev/null
	sleep 1
	CBODY=$(curl -s -K "$MVSMF_CURLRC" "${CONSOLE}/solmsgs/${KEY}")
	CRESP=$(echo "$CBODY" | jq -r '.["cmd-response"] // ""' 2>/dev/null)
	case "$CRESP" in
		*IEFPROC*) fail "collect: the 'D A' key kept its own block" \
		                "returned the 'D A,L' block (IEFPROC lines present)" ;;
		*IEE102I*) pass "collect: the 'D A' key kept its own block" ;;
		*)         skip "collect: the 'D A' key kept its own block (block no longer in the trace table)" ;;
	esac
else
	fail "collect anchor: async 'D A' returned no cmd-response-key"
fi

# =========================================================================
# 6. Unsolicited keyword detection
# =========================================================================
echo ""
echo "--- detection ---"

# async DETECTED: the detection is armed with an anchor on the end of the
# table, taken right after the command is issued.  The command's own IEE136I
# can land on either side of that anchor, so the first D T alone may already
# report "detected"; the second D T, issued after the anchor, makes sure a
# fresh IEE136I exists whichever it was (#195).  What must never happen is
# "waiting" while an IEE136I newer than the anchor is in the table -- which a
# match COUNT against a baseline did whenever older matches left the wrapping
# MTT window in between.
RESP=$(issue '{"cmd":"D T","unsol-key":"IEE136I"}')
BODY=$(echo "$RESP" | sed '$d')
DKEY=$(echo "$BODY" | jq -r '.["detection-key"]' 2>/dev/null)
assert_json_exists "$BODY" '.["detection-key"]' "async detect: detection-key present"
assert_json_exists "$BODY" '.["detection-url"]' "async detect: detection-url present"
if [ -n "$DKEY" ] && [ "$DKEY" != "null" ]; then
	issue '{"cmd":"D T"}' >/dev/null         # fresh IEE136I, after the baseline
	RESP=$(curl -s -K "$MVSMF_CURLRC" "${CONSOLE}/detections/${DKEY}")
	assert_json_field "$RESP" '.status' "detected" "detection: detected after new IEE136I"
	assert_contains   "$RESP" '.msg' "IEE136I" "detection: msg has IEE136I"
fi

# async WAITING: a keyword that will not appear, long window
RESP=$(issue '{"cmd":"D T","unsol-key":"ZZNOMATCH99","detect-time":"60"}')
BODY=$(echo "$RESP" | sed '$d')
DKEY=$(echo "$BODY" | jq -r '.["detection-key"]' 2>/dev/null)
if [ -n "$DKEY" ] && [ "$DKEY" != "null" ]; then
	RESP=$(curl -s -K "$MVSMF_CURLRC" "${CONSOLE}/detections/${DKEY}")
	assert_json_field "$RESP" '.status' "waiting" "detection: waiting (no match yet)"
fi

# async EXPIRED: short window, keyword never appears -> expired after the window
RESP=$(issue '{"cmd":"D T","unsol-key":"ZZNOMATCH99","detect-time":"1"}')
BODY=$(echo "$RESP" | sed '$d')
DKEY=$(echo "$BODY" | jq -r '.["detection-key"]' 2>/dev/null)
if [ -n "$DKEY" ] && [ "$DKEY" != "null" ]; then
	sleep 3
	RESP=$(curl -s -K "$MVSMF_CURLRC" "${CONSOLE}/detections/${DKEY}")
	assert_json_field "$RESP" '.status' "expired" "detection: expired after window"
fi

# unknown detection key -> 500 / 5 / 9
RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" "${CONSOLE}/detections/DBADBAD0")
CODE=$(echo "$RESP" | tail -1); CBODY=$(echo "$RESP" | sed '$d')
assert_http_status "500" "$CODE" "detection unknown key"
assert_json_field  "$CBODY" '.["reason-code"]' "9" "unknown detection: reason-code 9"

# sync TIMEOUT: keyword never appears -> blocks for the timeout, status=timeout
RESP=$(issue '{"cmd":"D T","unsol-key":"ZZNOMATCH99","unsol-detect-sync":"Y","unsol-detect-timeout":"3"}')
BODY=$(echo "$RESP" | sed '$d')
assert_json_field "$BODY" '.status' "timeout" "sync detect: timeout (no match)"

# regex unsol-key not supported -> 400 / 1 / 25
RESP=$(issue '{"cmd":"D T","unsol-key":"IEE.*","unsolKeyReg":"Y"}')
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "400" "$CODE" "unsol regex rejected"
assert_json_field  "$BODY" '.["reason-code"]' "25" "unsol regex: reason-code 25"

# Real UNSOLICITED detection via a started task.  Opt-in: it STOPS then STARTS
# FTPD (the P/S pair leaves it running), so it briefly disrupts the FTP service.
# Set RUN_FTPD_TESTS=1 to enable; off by default.
if [ "${RUN_FTPD_TESTS:-0}" = "1" ]; then
	echo "--- detection: real unsolicited (P/S FTPD) ---"
	# P FTPD -> async detect "FTPD" -> $HASP395 FTPD ENDED (unsolicited)
	RESP=$(issue '{"cmd":"P FTPD","unsol-key":"FTPD"}')
	BODY=$(echo "$RESP" | sed '$d')
	DKEY=$(echo "$BODY" | jq -r '.["detection-key"]' 2>/dev/null)
	# The same issue call feeds the completion-path check below. Keep both
	# values here: a second P FTPD is not available to that test -- FTPD is
	# down by then -- and stopping the service twice to test it would be worse.
	SYNC_RESP=$(echo "$BODY" | jq -r '.["cmd-response"] // ""' 2>/dev/null)
	CKEY=$(echo "$BODY" | jq -r '.["cmd-response-key"]' 2>/dev/null)
	if [ -n "$DKEY" ] && [ "$DKEY" != "null" ]; then
		sleep 3
		RESP=$(curl -s -K "$MVSMF_CURLRC" "${CONSOLE}/detections/${DKEY}")
		assert_json_field "$RESP" '.status' "detected" "P FTPD: ENDED detected (async)"
		assert_contains   "$RESP" '.msg' "FTPD" "P FTPD: msg mentions FTPD"
	fi

	# ---- collect completes a truncated sync capture (issue #346) ----
	#
	# P FTPD is the reported case: its reply pauses ~2 s mid-stream, the sync
	# capture converges after 0.3 s of quiet, and the issue call returns
	# FTPD098I while FTPD099I, IEF404I and $HASP395 arrive later. collect is
	# the documented way to the rest -- what Zowe's --wait-to-collect drives.
	#
	# The property under test is NOT a line count. "More lines with collect
	# than without" goes green on a stand fast enough to catch the whole block
	# in one window, which makes a passing run say nothing. So assert the
	# union first -- issue + collect carry the terminal $HASP395 -- and only
	# then the difference, and only when this run actually truncated.
	if [ -n "$CKEY" ] && [ "$CKEY" != "null" ]; then
		COLLECTED=""
		for _ in 1 2 3; do
			MORE=$(curl -s -K "$MVSMF_CURLRC" "${CONSOLE}/solmsgs/${CKEY}" |
				jq -r '.["cmd-response"] // ""' 2>/dev/null)
			[ -n "$MORE" ] && COLLECTED="${COLLECTED}${MORE}"
			sleep 1
		done
		SYNC_N=$(printf '%s' "$SYNC_RESP" | tr '\r' '\n' | grep -c .)
		COLL_N=$(printf '%s' "$COLLECTED" | tr '\r' '\n' | grep -c .)

		case "${SYNC_RESP}${COLLECTED}" in
			*'$HASP395'*)
				pass "P FTPD: issue+collect carry the whole block (${SYNC_N}+${COLL_N} lines)" ;;
			*)
				fail "P FTPD: issue+collect carry the whole block" \
				     "no \$HASP395 in ${SYNC_N} captured + ${COLL_N} collected lines" ;;
		esac

		case "$SYNC_RESP" in
			*'$HASP395'*)
				skip "P FTPD: collect adds lines (this run captured the whole block)" ;;
			*)
				if [ "$COLL_N" -gt 0 ]; then
					pass "P FTPD: collect supplied what the capture missed (${SYNC_N} -> $((SYNC_N + COLL_N)) lines)"
				else
					fail "P FTPD: collect supplied what the capture missed" \
					     "the capture returned ${SYNC_N} line(s) without \$HASP395 and collect returned none"
				fi ;;
		esac
	fi
	# S FTPD -> sync detect "FTPD" -> startup message; also restarts FTPD.
	# This is the "start and wait until ready" pattern in one call.
	RESP=$(issue '{"cmd":"S FTPD","unsol-key":"FTPD","unsol-detect-sync":"Y","unsol-detect-timeout":"20"}')
	BODY=$(echo "$RESP" | sed '$d')
	assert_json_field "$BODY" '.status' "detected" "S FTPD: startup detected (sync)"
	assert_contains   "$BODY" '.msg' "FTPD" "S FTPD: msg mentions FTPD"
else
	echo "  (skipped P/S FTPD detection; set RUN_FTPD_TESTS=1 to enable)"
fi

# =========================================================================
# 7. Hardcopy log (GET /restconsoles/v1/log)
# =========================================================================
echo ""
echo "--- hardcopy log ---"

LOG="${BASE_URL}/zosmf/restconsoles/v1/log"

# default-ish window -> 200 with the expected envelope
RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" "$LOG?timeRange=5m")
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "200" "$CODE" "log 5m"
assert_json_field  "$BODY" '.source' "SYSLOG" "log: source SYSLOG"
assert_json_exists "$BODY" '.timezone'      "log: timezone present"
assert_json_exists "$BODY" '.totalitems'    "log: totalitems present"
assert_json_exists "$BODY" '.nextTimestamp' "log: nextTimestamp present"
assert_json_exists "$BODY" '.items'         "log: items present"

# the window actually moves: 600m must return >= the 5m count
N5=$(curl -s -K "$MVSMF_CURLRC" "$LOG?timeRange=5m"   | jq -r '.totalitems' 2>/dev/null)
N600=$(curl -s -K "$MVSMF_CURLRC" "$LOG?timeRange=600m" | jq -r '.totalitems' 2>/dev/null)
if [ -n "$N5" ] && [ -n "$N600" ] && [ "$N600" -ge "$N5" ] 2>/dev/null; then
	pass "log: wider window returns >= items (5m=$N5 600m=$N600)"
else
	fail "log: window not honoured (5m=$N5 600m=$N600)"
fi

# items carry the expected per-message fields
FIRST=$(curl -s -K "$MVSMF_CURLRC" "$LOG?timeRange=600m" | jq -c '.items[0]' 2>/dev/null)
if [ -n "$FIRST" ] && [ "$FIRST" != "null" ]; then
	assert_json_exists "$FIRST" '.message'   "log item: message"
	assert_json_exists "$FIRST" '.time'      "log item: time"
	assert_json_exists "$FIRST" '.timestamp' "log item: timestamp"
	assert_json_field  "$FIRST" '.type' "HARDCOPY" "log item: type HARDCOPY"
fi

# hardcopy=operlog falls back to SYSLOG (no OPERLOG on 3.8j)
RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" "$LOG?timeRange=2m&hardcopy=operlog")
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "200" "$CODE" "log hardcopy=operlog"
assert_json_field  "$BODY" '.source' "SYSLOG" "log operlog: falls back to SYSLOG"

# invalid params
RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" "$LOG?timeRange=xyz")
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "400" "$CODE" "log bad timeRange"
assert_json_field  "$BODY" '.["reason-code"]' "22" "log bad timeRange: reason 22"

RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" "$LOG?sysName=TOOLONGNAME")
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "400" "$CODE" "log sysName too long"
assert_json_field  "$BODY" '.["reason-code"]' "24" "log sysName: reason 24"

RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" "$LOG?direction=sideways")
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "400" "$CODE" "log bad direction"
assert_json_field  "$BODY" '.["reason-code"]' "22" "log bad direction: reason 22"

# =========================================================================
# 8. Error cases
# =========================================================================
echo ""
echo "--- errors ---"

# missing cmd -> 400 / 1 / 13
RESP=$(issue '{}')
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "400" "$CODE" "missing cmd"
assert_json_field  "$BODY" '.["return-code"]' "1"  "missing cmd: return-code 1"
assert_json_field  "$BODY" '.["reason-code"]' "13" "missing cmd: reason-code 13"

# bad Content-Type -> 400 / 1 / 6
RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" -X PUT \
	-H "Content-Type: text/plain" -d '{"cmd":"D T"}' "$CONSOLE")
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "400" "$CODE" "bad content-type"
assert_json_field  "$BODY" '.["reason-code"]' "6" "bad content-type: reason-code 6"

# console name too short -> 400 / 1 / 14
RESP=$(issue '{"cmd":"D T"}' "${BASE_URL}/zosmf/restconsoles/consoles/x")
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "400" "$CODE" "console name too short"
assert_json_field  "$BODY" '.["reason-code"]' "14" "short name: reason-code 14"

# command too long (>126) -> 400 / 1 / 17
LONGCMD=$(printf 'D %0.s' $(seq 1 130))
RESP=$(issue "{\"cmd\":\"${LONGCMD}\"}")
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "400" "$CODE" "command too long"
assert_json_field  "$BODY" '.["reason-code"]' "17" "long cmd: reason-code 17"

# foreign system -> 400 / 1 / 5
RESP=$(issue '{"cmd":"D T","system":"NOTASYS"}')
CODE=$(echo "$RESP" | tail -1); BODY=$(echo "$RESP" | sed '$d')
assert_http_status "400" "$CODE" "foreign system"
assert_json_field  "$BODY" '.["reason-code"]' "5" "foreign system: reason-code 5"

# the body is limited to 64 KB
BODY_FILE=$(mktemp)
for TE in length chunked; do
	pad_json "$BODY_FILE" 65536 '"cmd":"D T"'
	assert_http_status "200" \
		"$(send_body PUT "$CONSOLE" application/json "$BODY_FILE" "$TE")" \
		"command body of 65536 bytes ($TE)"
	pad_json "$BODY_FILE" 65537 '"cmd":"D T"'
	assert_http_status "413" \
		"$(send_body PUT "$CONSOLE" application/json "$BODY_FILE" "$TE")" \
		"command body of 65537 bytes ($TE)"
done
rm -f "$BODY_FILE"

# =========================================================================
# Summary
# =========================================================================
echo ""
echo "========================================"
echo " Total: ${TOTAL}  Passed: ${PASSED}  Failed: ${FAILED}  Skipped: ${SKIPPED}"
echo "========================================"
[ "$FAILED" -eq 0 ]
