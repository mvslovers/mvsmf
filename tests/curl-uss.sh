#!/bin/bash
# =========================================================================
# mvsMF USS File REST API - curl test suite
#
# Tests USS (Unix System Services) file endpoints:
#   1. GET    /zosmf/restfiles/fs?path=<dir>          (list directory)
#   2. GET    /zosmf/restfiles/fs/{filepath}          (read file)
#   3. PUT    /zosmf/restfiles/fs/{filepath}          (write file)
#   4. DELETE /zosmf/restfiles/fs/{filepath}          (delete file/dir)
#   5. POST   /zosmf/restfiles/fs/{filepath}          (create file/dir)
#
# Sections are ordered so that each section can clean up after itself:
# delete tests run before create tests, write tests clean up via delete.
#
# Prerequisites:
#   - Run through mbt (see Usage), which hands over the target's
#     connection (tests/lib/conn.sh)
#   - curl and jq must be installed
#   - UFSD subsystem must be running on the target MVS system
#
# Usage:
#   mbt run rest-tests -- curl-uss
# =========================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${SCRIPT_DIR}/lib/conn.sh"
. "${SCRIPT_DIR}/lib/body.sh"


# Test directory path (root of UFS filesystem)
TEST_DIR="${USS_TEST_DIR:-/}"

# The read and stat blocks need a file that is already on the target, and the
# write/create/delete blocks need a path they may have. Both come from a fixture
# this suite uploads itself, into a directory of its own that it removes again
# (#283) -- the same shape zowe-uss.sh has always had.
#
# It used to be USS_TEST_FILE from .env, pointing at whatever happened to be on
# the system. /tmp is scratch space, so that path goes away sooner or later, and
# when it did the suite skipped five blocks and still reported every remaining
# assertion green. The stat-query block was skipped that way for as long as it
# took someone to read the NOTE line.
FIXTURE_SRC="${SCRIPT_DIR}/data/uss-fixture.txt"
WORK_DIR="/tmp/curl-uss-test-$$"
TEST_FILE="${WORK_DIR}/fixture.txt"

# --- state ---
PASSED=0
FAILED=0
SKIPPED=0
TOTAL=0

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

assert_json_field_absent() {
	local json="$1"
	local expr="$2"
	local label="$3"
	local present
	# the expression is a has() test, not a value read: jq -r on an absent key
	# and on a literal null both print "null", so reading the value cannot tell
	# "omitted" from "present and null" -- and only the first is what z/OSMF does
	present=$(echo "$json" | jq -r "$expr" 2>/dev/null) || present="?"
	if [ "$present" = "false" ]; then
		pass "$label (key absent)"
	else
		fail "$label" "expected the key to be absent, got present=$present"
	fi
}

assert_json_field_gte() {
	local json="$1"
	local field="$2"
	local min="$3"
	local label="$4"
	local actual
	actual=$(echo "$json" | jq -r "$field" 2>/dev/null) || actual=""
	if [ -n "$actual" ] && [ "$actual" -ge "$min" ] 2>/dev/null; then
		pass "$label ($field=$actual >= $min)"
	else
		fail "$label" "$field: expected >= $min, got '$actual'"
	fi
}

# Silent cleanup helper — DELETE, ignoring errors
cleanup() {
	curl -s -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/fs$1" >/dev/null 2>&1 || true
}

cleanup_recursive() {
	curl -s -X DELETE -K "$MVSMF_CURLRC" \
		-H "X-IBM-Option: recursive" \
		"${BASE_URL}/zosmf/restfiles/fs$1" >/dev/null 2>&1 || true
}

# =========================================================================
# Tests
# =========================================================================

echo ""
echo "========================================"
echo " mvsMF USS File API - curl test suite"
echo " Host: ${MVSMF_HOST}:${MVSMF_PORT}"
echo " User: ${MVSMF_USER}"
echo " Test dir: ${TEST_DIR}"
echo " Work dir: ${WORK_DIR}"
echo "========================================"

# =========================================================================
# 0. Fixture — upload tests/data/uss-fixture.txt into a directory of our own
#
# Everything from here on assumes both exist, so a failure is fatal rather than
# a skip: a suite that quietly drops five blocks is what #283 is about. The
# fixture goes up in text mode, which is how the read blocks below read it back,
# so the bytes on the wire are the ones in the repo file.
# =========================================================================

mvsmf_on_exit 'cleanup_recursive "${WORK_DIR}"'

if [ ! -f "$FIXTURE_SRC" ]; then
	echo "ERROR: fixture ${FIXTURE_SRC} is missing from the repo."
	exit 1
fi

cleanup_recursive "${WORK_DIR}"

HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory","mode":"rwxr-xr-x"}' \
	"${BASE_URL}/zosmf/restfiles/fs${WORK_DIR}")
if [ "$HTTP_CODE" != "201" ]; then
	echo "ERROR: could not create ${WORK_DIR} (HTTP ${HTTP_CODE})."
	echo "The suite needs it for every file block -- is UFSD running?"
	exit 1
fi

HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' -X PUT -K "$MVSMF_CURLRC" \
	-H "Expect:" --data-binary "@${FIXTURE_SRC}" \
	"${BASE_URL}/zosmf/restfiles/fs${TEST_FILE}")
if [ "$HTTP_CODE" != "204" ]; then
	echo "ERROR: could not upload the fixture to ${TEST_FILE} (HTTP ${HTTP_CODE})."
	exit 1
fi

# =========================================================================
# 1. List directory tests (read-only, no cleanup needed)
# =========================================================================

echo ""
echo "--- List directory ---"

RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${TEST_DIR}")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')

assert_http_status "200" "$HTTP_CODE" "list directory ${TEST_DIR}"
assert_json_field_exists "$BODY" ".items" "list: items array present"
assert_json_field_exists "$BODY" ".returnedRows" "list: returnedRows present"
assert_json_field_exists "$BODY" ".totalRows" "list: totalRows present"
assert_json_field "$BODY" ".JSONversion" "1" "list: JSONversion is 1"

# Check that items have the expected fields
FIRST_ITEM=$(echo "$BODY" | jq '.items[0]' 2>/dev/null)
if [ "$FIRST_ITEM" != "null" ] && [ -n "$FIRST_ITEM" ]; then
	assert_json_field_exists "$BODY" '.items[0].name' "list: item has name"
	assert_json_field_exists "$BODY" '.items[0].mode' "list: item has mode"
	assert_json_field_exists "$BODY" '.items[0].size' "list: item has size"
	assert_json_field_exists "$BODY" '.items[0].user' "list: item has user"
	assert_json_field_exists "$BODY" '.items[0].group' "list: item has group"
	assert_json_field_exists "$BODY" '.items[0].mtime' "list: item has mtime"
	assert_json_field_exists "$BODY" '.items[0].inode' "list: item has inode"
	assert_json_field_exists "$BODY" '.items[0].links' "list: item has links"
else
	# ${TEST_DIR} is created by this suite and a directory always carries at
	# least . and .. -- an empty items array means the list under test lost
	# them, which a skip would hide (#304).
	fail "list: item field checks" "the listing of ${TEST_DIR} returned no items"
fi

echo ""
echo "--- List with X-IBM-Max-Items ---"

RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	-H "X-IBM-Max-Items: 2" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${TEST_DIR}")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')

RETURNED=$(echo "$BODY" | jq -r '.returnedRows' 2>/dev/null)
TOTAL_ROWS=$(echo "$BODY" | jq -r '.totalRows' 2>/dev/null)
if [ -n "$RETURNED" ] && [ "$RETURNED" -le 2 ] 2>/dev/null; then
	pass "list max-items: returnedRows ($RETURNED) <= 2"
else
	fail "list max-items: returnedRows" "expected <= 2, got '$RETURNED'"
fi

# The status stays 200 either way -- a truncated listing carries the fact in
# moreRows and nowhere else (#274), and a complete one carries no moreRows key
# at all (#279). What totalRows decides here is only which of the two applies.
assert_http_status "200" "$HTTP_CODE" "list with max-items=2"
if [ -n "$TOTAL_ROWS" ] && [ "$TOTAL_ROWS" -gt 2 ] 2>/dev/null; then
	assert_json_field "$BODY" ".moreRows" "true" "list max-items: moreRows is true when truncated"
else
	assert_json_field_absent "$BODY" 'has("moreRows")' \
		"list max-items: no moreRows when complete"
fi

# a limit nothing reaches is a complete listing: the header being present does
# not make moreRows appear
RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	-H "X-IBM-Max-Items: 10000" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${TEST_DIR}")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')

assert_http_status "200" "$HTTP_CODE" "list with max-items above the entry count"
assert_json_field_absent "$BODY" 'has("moreRows")' \
	"list max-items=10000: no moreRows"

echo ""
echo "--- List with X-IBM-Max-Items: 0 ---"

RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	-H "X-IBM-Max-Items: 0" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${TEST_DIR}")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')

assert_http_status "200" "$HTTP_CODE" "list with max-items=0 (unlimited)"
assert_json_field_absent "$BODY" 'has("moreRows")' \
	"list unlimited: no moreRows"

echo ""
echo "--- List error cases ---"

RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs")
HTTP_CODE=$(echo "$RESP" | tail -1)

assert_http_status "400" "$HTTP_CODE" "missing path returns 400"

RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs?path=/nonexistent/path/that/does/not/exist")
HTTP_CODE=$(echo "$RESP" | tail -1)

assert_http_status "404" "$HTTP_CODE" "non-existent path returns 404"

echo ""
echo "--- List file path (stat-like query) ---"

RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${TEST_FILE}")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')

assert_http_status "200" "$HTTP_CODE" "list file path returns 200 (stat query)"

RETURNED=$(echo "$BODY" | grep -o '"returnedRows": *[0-9]*' | grep -o '[0-9]*')
if [ "$RETURNED" = "1" ]; then
	pass "stat query: returnedRows is 1"
else
	fail "stat query: returnedRows expected 1, got ${RETURNED}"
fi

if echo "$BODY" | grep -q "\"name\": \"${TEST_FILE}\""; then
	pass "stat query: name contains full path"
else
	fail "stat query: name does not contain full path ${TEST_FILE}"
fi

# a stat reply is one row and complete by construction, so it carries no
# moreRows key either -- it used to hardcode false (#279)
assert_json_field_absent "$BODY" 'has("moreRows")' \
	"stat query: no moreRows"

# the JSON has to stay parseable after a key was dropped from the middle
# of the object: a stale comma is exactly what this would produce
if echo "$BODY" | jq -e . >/dev/null 2>&1; then
	pass "stat query: response is valid JSON"
else
	fail "stat query: response is valid JSON" "jq rejected the body"
fi

# =========================================================================
# 2. Read file tests (read-only, no cleanup needed)
# =========================================================================

echo ""
echo "--- Read file (text mode, default) ---"

TEXT_OUT=$(mktemp)
HTTP_CODE=$(curl -s -o "$TEXT_OUT" -w '%{http_code}' \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${TEST_FILE}")

assert_http_status "200" "$HTTP_CODE" "read file text mode ${TEST_FILE}"

# The fixture went up in text mode and comes back in text mode, so the bytes
# must be the repo file's -- byte for byte, not merely non-empty. Line 3 of the
# fixture is the reason: it carries [ ] ^ ! @ # $ | ~ \ { } `, the characters
# CP037 and IBM-1047 disagree about. A handler translating a USS payload with
# the dataset table corrupts exactly those and nothing else, returns 200, and
# is invisible to a length or non-empty check (see the Codepage Override in
# CLAUDE.md).
if cmp -s "$FIXTURE_SRC" "$TEXT_OUT"; then
	pass "read file: text-mode round-trip is byte-identical to the fixture"
else
	fail "read file: text-mode round-trip is byte-identical to the fixture" \
		"$(cmp "$FIXTURE_SRC" "$TEXT_OUT" 2>&1 | head -1)"
fi
rm -f "$TEXT_OUT"

echo ""
echo "--- Read file (binary mode) ---"

BIN_OUT=$(mktemp)
HTTP_CODE=$(curl -s -o "$BIN_OUT" -w '%{http_code}' \
	-K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: binary" \
	"${BASE_URL}/zosmf/restfiles/fs${TEST_FILE}")

assert_http_status "200" "$HTTP_CODE" "read file binary mode ${TEST_FILE}"

# Binary mode returns the stored bytes untranslated, so this must NOT equal the
# fixture -- the file is stored in EBCDIC. Asserting the length instead: same
# byte count, different bytes. Equality here would mean the payload was never
# translated on the way in.
FIX_LEN=$(wc -c < "$FIXTURE_SRC" | tr -d ' ')
BIN_LEN=$(wc -c < "$BIN_OUT" | tr -d ' ')
if [ "$BIN_LEN" = "$FIX_LEN" ] && ! cmp -s "$FIXTURE_SRC" "$BIN_OUT"; then
	pass "read file: binary mode returns ${BIN_LEN} untranslated bytes"
else
	fail "read file: binary mode returns the stored EBCDIC bytes" \
		"length ${BIN_LEN} vs ${FIX_LEN}, identical=$(cmp -s "$FIXTURE_SRC" "$BIN_OUT" && echo yes || echo no)"
fi
rm -f "$BIN_OUT"

echo ""
echo "--- Read file error cases ---"

RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs/nonexistent/file/path.txt")
HTTP_CODE=$(echo "$RESP" | tail -1)

assert_http_status "404" "$HTTP_CODE" "read non-existent file returns 404"

# Reading a directory as a file is asserted in the "Directory as a file
# path" block below, next to the write side of the same NULL open, rather
# than here. Aiming it at TEST_DIR was what hid issue #269 -- see the
# comment there.

# =========================================================================
# 3. Write file tests (creates temp file, cleans up via DELETE)
# =========================================================================

WRITE_FILE="${TEST_FILE}.writetest"

# Pre-cleanup in case a previous run left debris
cleanup "$WRITE_FILE"

echo ""
echo "--- Write file (text mode) ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-d "Hello from curl write test" \
	"${BASE_URL}/zosmf/restfiles/fs${WRITE_FILE}")

assert_http_status "204" "$HTTP_CODE" "write file text mode ${WRITE_FILE}"

# Read it back and verify content
RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${WRITE_FILE}")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')

assert_http_status "200" "$HTTP_CODE" "read back written file"
if echo "$BODY" | grep -q "Hello from curl write test"; then
	pass "write+read round-trip: content matches"
else
	fail "write+read round-trip" "content mismatch: '$BODY'"
fi

echo ""
echo "--- Write file (chunked transfer encoding) ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Transfer-Encoding: chunked" \
	-d "Hello from chunked transfer test" \
	"${BASE_URL}/zosmf/restfiles/fs${WRITE_FILE}")

assert_http_status "204" "$HTTP_CODE" "write file chunked mode ${WRITE_FILE}"

# Read it back and verify content
RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${WRITE_FILE}")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')

assert_http_status "200" "$HTTP_CODE" "read back chunked-written file"
if echo "$BODY" | grep -q "Hello from chunked transfer test"; then
	pass "chunked write+read round-trip: content matches"
else
	fail "chunked write+read round-trip" "content mismatch: '$BODY'"
fi

echo ""
echo "--- A control body is limited to 64 KB, file contents are not ---"

BODY_FILE=$(mktemp)
BACK_FILE=$(mktemp)
CTL_PATH="${BASE_URL}/zosmf/restfiles/fs${WORK_DIR}/body-limit"
BIG_PATH="${BASE_URL}/zosmf/restfiles/fs${WORK_DIR}/big.bin"

POST_SKIP=$(large_post_skip "$BASE_URL")

for TE in length chunked; do
	pad_json "$BODY_FILE" 65537 '"type":"file","mode":"rw-r--r--"'
	assert_http_status "413" \
		"$(send_body POST "$CTL_PATH" application/json "$BODY_FILE" "$TE")" \
		"create with 65537 bytes ($TE)"

	if [[ "$TE" == length && -n "$POST_SKIP" ]]; then
		skip "create with 65536 bytes ($TE): $POST_SKIP"
		# the utility requests below work on this file
		curl -s -o /dev/null -X POST -K "$MVSMF_CURLRC" \
			-H "Content-Type: application/json" \
			-d '{"type":"file","mode":"rw-r--r--"}' "$CTL_PATH"
	else
		pad_json "$BODY_FILE" 65536 '"type":"file","mode":"rw-r--r--"'
		assert_http_status "201" \
			"$(send_body POST "$CTL_PATH" application/json "$BODY_FILE" "$TE")" \
			"create with 65536 bytes ($TE)"
	fi

	pad_json "$BODY_FILE" 65537 '"request":"chtag","action":"list"'
	assert_http_status "413" \
		"$(send_body PUT "$CTL_PATH" application/json "$BODY_FILE" "$TE")" \
		"utility request with 65537 bytes ($TE)"

	pad_json "$BODY_FILE" 65536 '"request":"chtag","action":"list"'
	assert_http_status "200" \
		"$(send_body PUT "$CTL_PATH" application/json "$BODY_FILE" "$TE")" \
		"utility request with 65536 bytes ($TE)"
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "$CTL_PATH"

	head -c 100000 /dev/urandom > "$BODY_FILE"
	HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' -X PUT -K "$MVSMF_CURLRC" \
		-H "X-IBM-Data-Type: binary" -H "Expect:" \
		-H "Content-Type: application/octet-stream" \
		$([[ "$TE" == chunked ]] && echo '-HTransfer-Encoding:chunked') \
		--data-binary "@$BODY_FILE" "$BIG_PATH")
	assert_http_status "204" "$HTTP_CODE" "write a 100000 byte file ($TE)"
	curl -s -o "$BACK_FILE" -K "$MVSMF_CURLRC" \
		-H "X-IBM-Data-Type: binary" "$BIG_PATH"
	if cmp -s "$BODY_FILE" "$BACK_FILE"; then
		pass "100000 byte file reads back unchanged ($TE)"
	else
		fail "100000 byte file reads back unchanged ($TE)" \
			"$(wc -c < "$BACK_FILE") bytes"
	fi
done
rm -f "$BODY_FILE" "$BACK_FILE"

echo ""
echo "--- Write file (binary mode) ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: binary" \
	-d "Binary test data" \
	"${BASE_URL}/zosmf/restfiles/fs${WRITE_FILE}")

assert_http_status "204" "$HTTP_CODE" "write file binary mode"

# -----------------------------------------------------------------
# fileEncoding and data type (issue #393)
#
# USS files default to IBM-1047; X-IBM-Data-Type: text;fileEncoding=IBM-037
# selects CP037, BINARY / binary;param is binary, and record is refused 400 --
# all measured on the reference's /restfiles/fs. UFSD stores raw bytes, so a
# binary read shows exactly what a text write stored:
#
#   "INT A[2];\n" in IBM-1047 = c9d5e340 c1adf2bd 5e15
#   "INT A[2];\n" in CP037    = c9d5e340 c1baf2bb 5e15
# -----------------------------------------------------------------

ENC_FILE="${WORK_DIR}/enc.txt"
ENC_URL="${BASE_URL}/zosmf/restfiles/fs${ENC_FILE}"
ENC_TEXT=$'INT A[2];\nINT B[3];'
ENC_1047="c9d5e340c1adf2bd5e15c9d5e340c2adf3bd5e15"
ENC_037="c9d5e340c1baf2bb5e15c9d5e340c2baf3bb5e15"

uss_hex() {	# uss_hex <data-type> -> hex of the body a GET returns
	curl -s -o /tmp/curl_uss_enc.bin -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: $1" "$ENC_URL"
	od -An -tx1 /tmp/curl_uss_enc.bin | tr -d ' \n'
}

uss_enc_put() {	# uss_enc_put <data-type> -> HTTP code
	curl -s -w '%{http_code}' -o /tmp/curl_uss_enc.json \
		-X PUT -K "$MVSMF_CURLRC" -H "Expect:" \
		-H "X-IBM-Data-Type: $1" \
		--data-binary "${ENC_TEXT}"$'\n' "$ENC_URL"
}

assert_stored() {	# assert_stored <want-hex> <label>
	local got
	got=$(uss_hex binary)
	if [ "$got" = "$1" ]; then
		pass "$2"
	else
		fail "$2" "stored $got, expected $1"
	fi
}

echo ""
echo "--- fileEncoding: default is IBM-1047 (issue #393) ---"

HTTP_CODE=$(uss_enc_put "text")
assert_http_status "204" "$HTTP_CODE" "write with the default encoding"
assert_stored "$ENC_1047" "default stores the brackets as IBM-1047 (AD/BD)"

HTTP_CODE=$(uss_enc_put "text;fileEncoding=IBM-1047")
assert_http_status "204" "$HTTP_CODE" "write with fileEncoding=IBM-1047"
assert_stored "$ENC_1047" "IBM-1047 spelled out is the default"

echo ""
echo "--- fileEncoding: IBM-037 (issue #393) ---"

HTTP_CODE=$(uss_enc_put "text;fileEncoding=IBM-037")
assert_http_status "204" "$HTTP_CODE" "write with fileEncoding=IBM-037"
assert_stored "$ENC_037" "IBM-037 stores the brackets as CP037 (BA/BB)"

for V in "text;fileEncoding=IBM-037" "text;fileEncoding=037" "TEXT;fileencoding=ibm-037"; do
	CONTENT=$(curl -s -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: $V" "$ENC_URL")
	if [ "$CONTENT" = "$ENC_TEXT" ]; then
		pass "'$V' reads CP037 content back"
	else
		fail "'$V' reads CP037 content back" "got '$CONTENT'"
	fi
done

CONTENT=$(curl -s -K "$MVSMF_CURLRC" "$ENC_URL")
if [ "$CONTENT" != "$ENC_TEXT" ]; then
	pass "CP037 content read with the default is not translated as CP037"
else
	fail "CP037 content read with the default is not translated as CP037" \
		"the default read returned the CP037 text unchanged"
fi

echo ""
echo "--- fileEncoding: unsupported value (issue #393) ---"

HTTP_CODE=$(uss_enc_put "text;fileEncoding=BOGUS")
assert_http_status "500" "$HTTP_CODE" "write with an unsupported encoding"
BODY=$(cat /tmp/curl_uss_enc.json)
assert_json_field "$BODY" ".category" "16" "unsupported encoding: category"
assert_json_field "$BODY" ".rc" "121" "unsupported encoding: rc"
assert_json_field "$BODY" ".message" "iconv_open() failed." "unsupported encoding: message"
assert_stored "$ENC_037" "a refused write leaves the file untouched"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: text;fileEncoding=IBM-37" "$ENC_URL")
assert_http_status "500" "$HTTP_CODE" "read with IBM-37 (refused by the reference too)"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: text; fileEncoding=BOGUS" "$ENC_URL")
assert_http_status "200" "$HTTP_CODE" "a blank after ';' is not a fileEncoding"

echo ""
echo "--- Data type: BINARY, binary;param, record (issue #393) ---"

# BINARY and binary;param used to fall back to text -- a translated download.
for V in "BINARY" "binary;foo=bar" "binary;fileEncoding=BOGUS"; do
	GOT=$(uss_hex "$V")
	if [ "$GOT" = "$ENC_037" ]; then
		pass "'$V' is a binary read"
	else
		fail "'$V' is a binary read" "got $GOT"
	fi
done

HTTP_CODE=$(curl -s -w '%{http_code}' -o /tmp/curl_uss_enc.json -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: Record" "$ENC_URL")
assert_http_status "400" "$HTTP_CODE" "read with record is refused like the reference"
BODY=$(cat /tmp/curl_uss_enc.json)
assert_json_field "$BODY" ".category" "1" "record: category"
assert_json_field "$BODY" ".reason" "12" "record: reason"
assert_json_field "$BODY" ".message" "X-IBM-Data-Type" "record: message"

HTTP_CODE=$(uss_enc_put "record")
assert_http_status "400" "$HTTP_CODE" "write with record is refused"
assert_stored "$ENC_037" "a refused record write leaves the file untouched"

cleanup "$ENC_FILE"
rm -f /tmp/curl_uss_enc.bin /tmp/curl_uss_enc.json

echo ""
echo "--- USS utilities: chtag list ---"

RESP=$(curl -s -w '\n%{http_code}' \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"request":"chtag","action":"list"}' \
	"${BASE_URL}/zosmf/restfiles/fs${WRITE_FILE}")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')

assert_http_status "200" "$HTTP_CODE" "chtag list returns 200"
assert_json_field_exists "$BODY" ".stdout" "chtag list: stdout array present"

STDOUT_VAL=$(echo "$BODY" | jq -r '.stdout[0]' 2>/dev/null) || STDOUT_VAL=""
if echo "$STDOUT_VAL" | grep -q "untagged"; then
	pass "chtag list: stdout contains 'untagged'"
else
	fail "chtag list: stdout contains 'untagged'" "got '$STDOUT_VAL'"
fi

if echo "$STDOUT_VAL" | grep -q "T=off"; then
	pass "chtag list: stdout contains 'T=off'"
else
	fail "chtag list: stdout contains 'T=off'" "got '$STDOUT_VAL'"
fi

echo ""
echo "--- USS utilities: chtag set (no-op) ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"request":"chtag","action":"set","type":"text","codeset":"IBM-1047"}' \
	"${BASE_URL}/zosmf/restfiles/fs${WRITE_FILE}")

assert_http_status "200" "$HTTP_CODE" "chtag set returns 200 (no-op)"

echo ""
echo "--- USS utilities: chtag remove (no-op) ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"request":"chtag","action":"remove"}' \
	"${BASE_URL}/zosmf/restfiles/fs${WRITE_FILE}")

assert_http_status "200" "$HTTP_CODE" "chtag remove returns 200 (no-op)"

echo ""
echo "--- USS utilities: unimplemented utility ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"request":"chmod","action":"set","mode":"0755"}' \
	"${BASE_URL}/zosmf/restfiles/fs${WRITE_FILE}")

# 400, not 501: the service offers one utility, so naming another is an
# incorrect parameter -- and 501 is not a z/OSMF status (issue #248).
assert_http_status "400" "$HTTP_CODE" "an unsupported utility returns 400"

echo ""
echo "--- Create: the mode of what is created ---"

# Without "mode" UFSD chooses, and a file must not come out executable. A mode
# that is sent applies, "---------" included.
create_mode() {	# create_mode <name> <type> <mode or -> <want> <label>
	local name="$1" type="$2" mode="$3" want="$4" label="$5"
	local path="${WORK_DIR}/${name}" body="{\"type\":\"${type}\"}" code got

	[[ "$mode" = "-" ]] || body="{\"type\":\"${type}\",\"mode\":\"${mode}\"}"
	code=$(curl -s -w '%{http_code}' -o /dev/null \
		-X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		-d "$body" "${BASE_URL}/zosmf/restfiles/fs${path}")
	assert_http_status "201" "$code" "${label}: create"
	got=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/fs?path=${WORK_DIR}" \
		| jq -r --arg n "$name" '.items[] | select(.name == $n) | .mode')
	if [[ "$got" = "$want" ]]; then
		pass "${label}: mode $got"
	else
		fail "${label}: mode" "want ${want}, got '$got'"
	fi
	cleanup "$path"
}

DIRTYPE="directory"

create_mode "mode-f-none" "file" "-" "-rw-r--r--" "file without mode"
create_mode "mode-f-600" "file" "rw-------" "-rw-------" "file with rw-------"
create_mode "mode-f-000" "file" "---------" "----------" "file with ---------"
create_mode "mode-d-none" "$DIRTYPE" "-" "drwxr-xr-x" "directory without mode"
create_mode "mode-d-700" "$DIRTYPE" "rwx------" "drwx------" "directory with rwx------"
# The letters count in either case: IBM's file example is uppercase.
create_mode "mode-f-upper" "file" "RWXRW-RW-" "-rwxrw-rw-" "file with RWXRW-RW-"
create_mode "mode-d-upper" "$DIRTYPE" "RWXRW-RW-" "drwxrw-rw-" "directory with RWXRW-RW-"

echo ""
echo "--- Create: a mode that cannot be read ---"

# A "mode" mvsMF cannot read must create nothing (#731): until then "0600" and
# 600 made a file rw-r--r-- and nine blanks one rwxrwxrwx, all with 201.
listed_mode() {	# listed_mode <name>: the mode in WORK_DIR, or "absent"
	local name="$1"

	curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/fs?path=${WORK_DIR}" \
		| jq -r --arg n "$name" '[.items[] | select(.name == $n) | .mode][0] // "absent"'
}

create_bad() {	# create_bad <name> <type> <"mode" as JSON> <label>
	local name="$1" type="$2" mode="$3" label="${2}, mode ${4}"
	local path="${WORK_DIR}/${name}" resp code got

	resp=$(curl -s -w '\n%{http_code}' \
		-X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		-d "{\"type\":\"${type}\",\"mode\":${mode}}" \
		"${BASE_URL}/zosmf/restfiles/fs${path}")
	code="${resp##*$'\n'}"
	assert_http_status "400" "$code" "${label}"
	assert_json_field "${resp%$'\n'*}" ".message" \
		"Invalid 'mode': must be a permission string like 'rwxr-xr-x'" \
		"${label}: message"
	got=$(listed_mode "$name")
	if [[ "$got" = "absent" ]]; then
		pass "${label}: nothing created"
	else
		fail "${label}: nothing created" "listed as '$got'"
	fi
	cleanup "$path"
}

for t in file "$DIRTYPE"; do
	create_bad "bad-octal" "$t" '"0600"'        "0600"
	create_bad "bad-type"  "$t" '"drwx------"'  "drwx------"
	create_bad "bad-blank" "$t" '"         "'   "nine blanks"
	create_bad "bad-chars" "$t" '"rwsr-xr-x"'   "rwsr-xr-x"
	create_bad "bad-upper" "$t" '"WR-------"'   "WR-------"
	create_bad "bad-short" "$t" '"rw------"'    "of eight characters"
	create_bad "bad-long"  "$t" '"rw-------x"'  "of ten characters"
	create_bad "bad-huge"  "$t" '"rw-------rw-------"' "of 18 characters"
	create_bad "bad-empty" "$t" '""'            "empty"
	create_bad "bad-num"   "$t" '600'           "the number 600"
	create_bad "bad-null"  "$t" 'null'          "null"
done

# Line breaks around the colon are JSON: such a mode is read, not dropped. With a
# Content-Type httpd reads the body, without one mvsMF does, and the two
# translate a line feed differently.
create_lines() {	# create_lines <name> <Content-Type header> <mode> <status> <want> <label>
	local name="$1" header="$2" mode="$3" status="$4" want="$5" label="$6"
	local path="${WORK_DIR}/${name}" code got

	code=$(curl -s -w '%{http_code}' -o /dev/null \
		-X POST -K "$MVSMF_CURLRC" \
		-H "$header" \
		--data-binary $'{"type":"file","mode"\r\n:\r\n'"\"${mode}\""$'\r\n}' \
		"${BASE_URL}/zosmf/restfiles/fs${path}")
	assert_http_status "$status" "$code" "${label}"
	got=$(listed_mode "$name")
	if [[ "$got" = "$want" ]]; then
		pass "${label}: listed as $got"
	else
		fail "${label}: listing" "want ${want}, got '$got'"
	fi
	cleanup "$path"
}

PRIVATE="rw-------"
PRIVATE_LISTED="-rw-------"
GONE="absent"
JSON_TYPE="Content-Type: application/json"

create_lines "lines-ok"    "$JSON_TYPE"    "$PRIVATE" 201 "$PRIVATE_LISTED" "mode after a line break"
create_lines "lines-bad"   "$JSON_TYPE"    "0600"     400 "$GONE"           "unreadable mode after a line break"
create_lines "lines-ok-n"  "Content-Type:" "$PRIVATE" 201 "$PRIVATE_LISTED" "no Content-Type, line break"
create_lines "lines-bad-n" "Content-Type:" "0600"     400 "$GONE"           "no Content-Type, unreadable mode"

echo ""
echo "--- Create: a body that arrives in two pieces ---"

# HTTPD 4.7.0 passes on what its one recv() got (httpd#634). Cut before "mode",
# that was a valid request without one: 201, and a file everybody can read
# (#738).
create_split() {	# create_split <name> <type> <mode>
	local name="$1" type="$2" mode="$3" label="${2}, cut before \"mode\""
	local resp code got

	resp=$(mvsmf_split_post "/zosmf/restfiles/fs${WORK_DIR}/${name}" \
		"{\"type\":\"${type}\"," "\"mode\":\"${mode}\"}")
	code="${resp##*$'\n'}"
	assert_http_status "400" "$code" "${label}"
	assert_json_field "${resp%$'\n'*}" ".message" \
		"The request body is shorter than the Content-Length" \
		"${label}: message"
	got=$(listed_mode "$name")
	if [[ "$got" = "$GONE" ]]; then
		pass "${label}: nothing created"
	else
		fail "${label}: nothing created" "listed as '$got'"
	fi
	cleanup "${WORK_DIR}/${name}"
}

create_split "split-file" "file" "$PRIVATE"
create_split "split-dir" "$DIRTYPE" "rwx------"

echo ""
echo "--- Create: a mode and the path length ---"

# The permission bits travel beside the path, which leaves them no room from 252
# characters on (#605). Such a request must create nothing; without a mode the
# path works up to 255.
create_long() {	# create_long <length> <type> <mode or -> <want status> <want mode>
	local len="$1" type="$2" mode="$3" status="$4" want="$5"
	local label="${type} at ${len} characters, mode ${mode}"
	local body="{\"type\":\"${type}\"}" name code got

	# a name that fills WORK_DIR/<name> up to <length>
	name=$(printf '%*s' $((len - ${#WORK_DIR} - 1)) '' | tr ' ' l)
	[[ "$mode" = "-" ]] || body="{\"type\":\"${type}\",\"mode\":\"${mode}\"}"
	code=$(curl -s -w '%{http_code}' -o /dev/null \
		-X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		-d "$body" "${BASE_URL}/zosmf/restfiles/fs${WORK_DIR}/${name}")
	assert_http_status "$status" "$code" "${label}"
	got=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/fs?path=${WORK_DIR}" \
		| jq -r --arg n "$name" '[.items[] | select(.name == $n) | .mode][0] // "absent"')
	if [[ "$got" = "$want" ]]; then
		pass "${label}: listed as $got"
	else
		fail "${label}: listing" "want ${want}, got '$got'"
	fi
	cleanup "${WORK_DIR}/${name}"
}

create_long 251 "file" "rw-------" "201" "-rw-------"
create_long 251 "file" "-" "201" "-rw-r--r--"
create_long 251 "$DIRTYPE" "rwx------" "201" "drwx------"
create_long 251 "$DIRTYPE" "-" "201" "drwxr-xr-x"
create_long 252 "file" "rw-------" "400" "absent"
create_long 252 "file" "-" "201" "-rw-r--r--"
create_long 252 "$DIRTYPE" "rwx------" "400" "absent"
create_long 252 "$DIRTYPE" "-" "201" "drwxr-xr-x"

echo ""
echo "--- Write file error cases ---"

echo ""
echo "--- Directory as a file path ---"

# Its own directory, not TEST_DIR. TEST_DIR defaults to "/", which the
# wildcard captures as the empty string -- the handler's missing-path
# guard then answers 400 before ever reaching UFSD, so the assertion
# passed without testing ISDIR at all.
DIR_FIXTURE="${TEST_FILE}.dirtest"
cleanup_recursive "$DIR_FIXTURE"
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory"}' \
	"${BASE_URL}/zosmf/restfiles/fs${DIR_FIXTURE}")
assert_http_status "201" "$HTTP_CODE" "write-to-dir: create the fixture"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Length: 10" \
	-d "some data!" \
	"${BASE_URL}/zosmf/restfiles/fs${DIR_FIXTURE}")

# 400 ISDIR, the row the mapping table in CLAUDE.md always promised.
# Answered 404 until issue #269: ufs_fopen() returns NULL for a directory
# rather than a handle carrying the error, so the diagnosis has to be
# read off the session with ufs_last_rc(), not off the handle.
assert_http_status "400" "$HTTP_CODE" "write to directory returns 400 (ISDIR)"

# The GET side of the same NULL open, on the same fixture -- kept next to
# the write side so the two diagnoses of one condition stay together.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${DIR_FIXTURE}")

assert_http_status "400" "$HTTP_CODE" "read directory as file returns 400 (ISDIR)"

# Neither answer may swallow a genuine 404: a path that is simply absent
# is still not found, on both verbs.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${DIR_FIXTURE}.nosuch")

assert_http_status "404" "$HTTP_CODE" "read a missing path still returns 404"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-d "x" \
	"${BASE_URL}/zosmf/restfiles/fs${DIR_FIXTURE}.nosuch/file.txt")

assert_http_status "404" "$HTTP_CODE" "write below a missing parent still returns 404"

# The empty path is a different 400, and worth holding separately so the
# two cannot be confused again.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-d "some data!" \
	"${BASE_URL}/zosmf/restfiles/fs/")

assert_http_status "400" "$HTTP_CODE" "write to an empty path returns 400"

# Cleanup
cleanup "$WRITE_FILE"
cleanup_recursive "$DIR_FIXTURE"

# -----------------------------------------------------------------
# ETag / optimistic locking (issue #264)
#
# Its own file: the section rewrites the content several times and
# compares stamps across those writes, so sharing WRITE_FILE with the
# blocks above would make a failure here look like a write failure there.
# -----------------------------------------------------------------

echo ""
echo "--- ETag: optimistic locking (issue #264) ---"

ETAG_FILE="${TEST_FILE}.etagtest"
cleanup "$ETAG_FILE"

# Pull the ETag out of a response header dump. Case-insensitive, CR
# stripped: curl writes the header block verbatim, MVS sends CRLF.
get_etag() {
	grep -i '^ETag:' "$1" | tr -d '\r' | sed 's/^[Ee][Tt][Aa][Gg]:[ ]*//'
}

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-d "LINE ONE AND LINE TWO" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "204" "$HTTP_CODE" "etag: seed the file"

# An ETag costs an extra read pass, so it is opt-in: no header, no ETag.
curl -s -o /dev/null -D /tmp/curl_uss_h1.txt -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}"
if [ -z "$(get_etag /tmp/curl_uss_h1.txt)" ]; then
	pass "etag: a plain GET returns no ETag"
else
	fail "etag: a plain GET returns no ETag" \
		"got $(get_etag /tmp/curl_uss_h1.txt)"
fi

curl -s -o /dev/null -D /tmp/curl_uss_h1.txt -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}"
ETAG1=$(get_etag /tmp/curl_uss_h1.txt)
if [ -n "$ETAG1" ]; then
	pass "etag: X-IBM-Return-Etag returns one ($ETAG1)"
else
	fail "etag: X-IBM-Return-Etag returns one" "no ETag header in response"
fi

if echo "$ETAG1" | grep -qE '^[0-9A-F]{16}$'; then
	pass "etag: the value is 16 uppercase hex digits"
else
	fail "etag: the value is 16 uppercase hex digits" "got '$ETAG1'"
fi

# Stability: an unstable stamp 412s saves that should have succeeded.
curl -s -o /dev/null -D /tmp/curl_uss_h2.txt -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}"
ETAG2=$(get_etag /tmp/curl_uss_h2.txt)
if [ "$ETAG1" = "$ETAG2" ]; then
	pass "etag: an unchanged file stamps the same twice"
else
	fail "etag: an unchanged file stamps the same twice" "$ETAG1 vs $ETAG2"
fi

# The stamp is over the stored bytes, so the read mode cannot change it.
# Text and binary differ in the codepage translation on the way out; if
# that reached the hash, a client reading text could not write binary.
curl -s -o /dev/null -D /tmp/curl_uss_h3.txt -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	-H "X-IBM-Data-Type: binary" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}"
ETAG3=$(get_etag /tmp/curl_uss_h3.txt)
if [ "$ETAG1" = "$ETAG3" ]; then
	pass "etag: text and binary reads stamp alike"
else
	fail "etag: text and binary reads stamp alike" "$ETAG1 vs $ETAG3"
fi

# A stale If-Match must be refused, and must not have written anything.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "If-Match: 0000000000000000" \
	-d "OVERWRITTEN" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "412" "$HTTP_CODE" "etag: a stale If-Match is refused"

BODY=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
if echo "$BODY" | grep -q "LINE ONE AND LINE TWO"; then
	pass "etag: the refused write left the file untouched"
else
	fail "etag: the refused write left the file untouched" \
		"content is now '$BODY'"
fi

# The current stamp is accepted, and the PUT hands back the new one.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-D /tmp/curl_uss_h4.txt \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "If-Match: ${ETAG1}" \
	-H "X-IBM-Return-Etag: true" \
	-d "LINE ONE AND LINE TWO CHANGED" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "204" "$HTTP_CODE" "etag: a current If-Match is accepted"

ETAG4=$(get_etag /tmp/curl_uss_h4.txt)
if [ -n "$ETAG4" ] && [ "$ETAG4" != "$ETAG1" ]; then
	pass "etag: the PUT returns the new stamp ($ETAG4)"
else
	fail "etag: the PUT returns the new stamp" "got '$ETAG4', was '$ETAG1'"
fi

# The PUT stamp comes from re-reading the closed file, so it must equal
# what the next GET computes. If it did not, every second save would 412.
curl -s -o /dev/null -D /tmp/curl_uss_h5.txt -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}"
ETAG5=$(get_etag /tmp/curl_uss_h5.txt)
if [ "$ETAG4" = "$ETAG5" ]; then
	pass "etag: the PUT stamp matches the next GET stamp"
else
	fail "etag: the PUT stamp matches the next GET stamp" "$ETAG4 vs $ETAG5"
fi

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "If-Match: ${ETAG4}" \
	-d "LINE ONE AND LINE TWO" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "204" "$HTTP_CODE" \
	"etag: a second save with the returned stamp"

# The forms clients actually send: quoted and weak validators.
curl -s -o /dev/null -D /tmp/curl_uss_h6.txt -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}"
ETAG6=$(get_etag /tmp/curl_uss_h6.txt)

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "If-Match: \"${ETAG6}\"" \
	-d "QUOTED FORM" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "204" "$HTTP_CODE" "etag: a quoted If-Match is accepted"

curl -s -o /dev/null -D /tmp/curl_uss_h7.txt -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}"
ETAG7=$(get_etag /tmp/curl_uss_h7.txt)

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "If-Match: W/\"${ETAG7}\"" \
	-d "WEAK FORM" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "204" "$HTTP_CODE" "etag: a weak If-Match is accepted"

# "*" asserts only that the file exists.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "If-Match: *" \
	-d "WILDCARD FORM" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "204" "$HTTP_CODE" \
	"etag: If-Match: * on an existing file is accepted"

# ... and on a path that is not there it fails. A PUT creates, so there
# is no 404 to compete with: the precondition is the whole answer.
MISSING_FILE="${TEST_FILE}.etagmissing"
cleanup "$MISSING_FILE"
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "If-Match: *" \
	-d "SHOULD NOT BE CREATED" \
	"${BASE_URL}/zosmf/restfiles/fs${MISSING_FILE}")
assert_http_status "412" "$HTTP_CODE" \
	"etag: If-Match: * on a missing file is refused"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${MISSING_FILE}")
assert_http_status "404" "$HTTP_CODE" \
	"etag: the refused write created nothing"

# Adding If-Match must not change how a directory is answered: the same
# 400 ISDIR as the unconditional write above, not 412. Needs a real
# directory -- see the write-to-directory block for why TEST_DIR will not
# do. It was 404 on both sides before issue #269; what matters here is
# that the two stay identical, whatever the write path answers.
ETAG_DIR="${TEST_FILE}.etagdir"
cleanup_recursive "$ETAG_DIR"
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory"}' \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_DIR}")
assert_http_status "201" "$HTTP_CODE" "etag: create the directory fixture"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "If-Match: *" \
	-d "some data!" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_DIR}")
assert_http_status "400" "$HTTP_CODE" \
	"etag: If-Match on a directory answers as the plain write does"

cleanup_recursive "$ETAG_DIR"

# A write with no If-Match is unconditional, as before the feature.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-d "UNCONDITIONAL" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "204" "$HTTP_CODE" \
	"etag: a write without If-Match is unconditional"

# -----------------------------------------------------------------
# ETag: conditional reads / If-None-Match (issue #271)
#
# The read half of the same stamp. Shares ETAG_FILE with the block
# above deliberately: the value a write returns and the value a read
# compares against have to be the same one, and a section of its own
# would hide a drift between them behind a fresh fixture.
# -----------------------------------------------------------------

echo ""
echo "--- ETag: conditional reads / If-None-Match (issue #271) ---"

# One value drives every check below: the stamp the file returns right
# now. The read half computes its own stamp for the comparison, so if
# that pass ever drifted from the one behind X-IBM-Return-Etag, it would
# surface here as a 200 where a 304 was asked for -- which is why the two
# are hashed in one pass.
curl -s -D /tmp/curl_uss_c1.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}"
CETAG=$(get_etag /tmp/curl_uss_c1.txt)

HTTP_CODE=$(curl -s -w '%{http_code}' \
	-D /tmp/curl_uss_c2.txt -o /tmp/curl_uss_c2.body \
	-K "$MVSMF_CURLRC" -H "If-None-Match: ${CETAG}" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "304" "$HTTP_CODE" "cond: a current If-None-Match is 304"

# A body is the one thing the status promises not to send.
if [ ! -s /tmp/curl_uss_c2.body ]; then
	pass "cond: the 304 carries no body"
else
	fail "cond: the 304 carries no body" \
		"got $(wc -c < /tmp/curl_uss_c2.body) bytes"
fi

# The ETag rides along without X-IBM-Return-Etag being sent: a client on
# If-None-Match is already speaking the protocol, and the stamp had to be
# computed to answer at all.
if [ "$(get_etag /tmp/curl_uss_c2.txt)" = "$CETAG" ]; then
	pass "cond: the 304 carries the ETag it confirmed"
else
	fail "cond: the 304 carries the ETag it confirmed" \
		"got '$(get_etag /tmp/curl_uss_c2.txt)', expected '$CETAG'"
fi

# The forms clients send, and the wildcard. "*" fails the If-None-Match
# condition whenever a representation exists (RFC 9110 13.1.2), and a
# failed condition on a GET is a 304 -- the opposite reading, "only if it
# does not exist", is the conditional-create semantic of a PUT.
for FORM in "\"${CETAG}\"" "W/\"${CETAG}\"" \
	"\"0000000000000000\", \"${CETAG}\"" "*"; do
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
		-H "If-None-Match: ${FORM}" \
		"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
	assert_http_status "304" "$HTTP_CODE" \
		"cond: If-None-Match ${FORM} is 304"
done

HTTP_CODE=$(curl -s -w '%{http_code}' \
	-D /tmp/curl_uss_c3.txt -o /tmp/curl_uss_c3.body -K "$MVSMF_CURLRC" \
	-H "If-None-Match: 0000000000000000" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "200" "$HTTP_CODE" "cond: a stale If-None-Match is 200"

if [ -s /tmp/curl_uss_c3.body ]; then
	pass "cond: the 200 still carries the content"
else
	fail "cond: the 200 still carries the content" "empty body"
fi

# The miss carries the stamp as well, without X-IBM-Return-Etag being
# sent -- If-None-Match alone now widens the pass that computes it. A
# reader polling on that header would otherwise receive the changed
# content and no validator to ask about the next change with.
if [ "$(get_etag /tmp/curl_uss_c3.txt)" = "$CETAG" ]; then
	pass "cond: the 200 carries the current ETag too"
else
	fail "cond: the 200 carries the current ETag too" \
		"got '$(get_etag /tmp/curl_uss_c3.txt)', expected '$CETAG'"
fi

# The stamp is over the stored bytes, so it does not depend on
# X-IBM-Data-Type -- and neither does the 304 it answers. The stamp above
# came from a text read; this one asks in binary.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: binary" \
	-H "If-None-Match: ${CETAG}" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "304" "$HTTP_CODE" "cond: a binary read is 304 too"

# 304 has to be a statement about the current content, not about the
# header having been seen once. Change the file and the same stamp must
# stop matching.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-d "CHANGED UNDERNEATH THE POLL" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "204" "$HTTP_CODE" "cond: rewrite the file"

HTTP_CODE=$(curl -s -w '%{http_code}' -D /tmp/curl_uss_c4.txt -o /dev/null \
	-K "$MVSMF_CURLRC" -H "If-None-Match: ${CETAG}" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "200" "$HTTP_CODE" "cond: a changed file is 200 again"

# ... and the stamp it hands back is the new one, which is what lets the
# poll continue from here without a second request.
CETAGNEW=$(get_etag /tmp/curl_uss_c4.txt)
if [ -n "$CETAGNEW" ] && [ "$CETAGNEW" != "$CETAG" ]; then
	pass "cond: the 200 after a change carries the new stamp ($CETAGNEW)"
else
	fail "cond: the 200 after a change carries the new stamp" \
		"got '$CETAGNEW', was '$CETAG'"
fi

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "If-None-Match: ${CETAGNEW}" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
assert_http_status "304" "$HTTP_CODE" "cond: the new stamp is 304 in turn"

# Nothing to be fresh about: the 404 is the more specific answer and wins.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "If-None-Match: *" \
	"${BASE_URL}/zosmf/restfiles/fs${MISSING_FILE}")
assert_http_status "404" "$HTTP_CODE" "cond: a missing file is 404, not 304"

# A directory is the case where the plain wildcard reading gives the wrong
# answer: it exists, so "*" would be 304 -- but a directory has no
# representation to hand back and the unconditional GET answers 400 ISDIR
# (issue #269). Adding If-None-Match must not change that.
cleanup_recursive "$ETAG_DIR"
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory"}' \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_DIR}")
assert_http_status "201" "$HTTP_CODE" "cond: create the directory fixture"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "If-None-Match: *" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_DIR}")
assert_http_status "400" "$HTTP_CODE" \
	"cond: If-None-Match on a directory answers as the plain read does"

cleanup_recursive "$ETAG_DIR"

# A bodiless response is framed by its header block alone. If that framing
# were wrong the next request on the same connection would hang or read the
# previous response's tail -- curl reuses the connection when both URLs are
# given in one invocation, so a second 304 here is the evidence.
CODES=$(curl -s --max-time 30 -o /dev/null -w '%{http_code} ' -K "$MVSMF_CURLRC" \
	-H "If-None-Match: ${CETAGNEW}" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}" \
	"${BASE_URL}/zosmf/restfiles/fs${ETAG_FILE}")
if [ "$CODES" = "304 304 " ]; then
	pass "cond: a second request on the same connection still answers"
else
	fail "cond: a second request on the same connection still answers" \
		"got '$CODES', expected '304 304 '"
fi

cleanup "$ETAG_FILE"
rm -f /tmp/curl_uss_h1.txt /tmp/curl_uss_h2.txt /tmp/curl_uss_h3.txt \
	/tmp/curl_uss_h4.txt /tmp/curl_uss_h5.txt /tmp/curl_uss_h6.txt \
	/tmp/curl_uss_h7.txt /tmp/curl_uss_c1.txt /tmp/curl_uss_c2.txt \
	/tmp/curl_uss_c2.body /tmp/curl_uss_c3.txt /tmp/curl_uss_c3.body \
	/tmp/curl_uss_c4.txt

# =========================================================================
# 4. Delete file/directory tests (creates own fixtures, cleans up)
# =========================================================================

DELETE_FILE="$(dirname "$TEST_FILE")/curl-delete-test-file.txt"
DELETE_DIR="$(dirname "$TEST_FILE")/curl-delete-test-dir"
DELETE_DIR_REC="$(dirname "$TEST_FILE")/curl-delete-test-rec"

# Pre-cleanup in case a previous run left debris
cleanup "$DELETE_FILE"
cleanup "$DELETE_DIR"
cleanup_recursive "$DELETE_DIR_REC"

echo ""
echo "--- Delete file ---"

# Create a file to delete
curl -s -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"file"}' \
	"${BASE_URL}/zosmf/restfiles/fs${DELETE_FILE}" 2>&1

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${DELETE_FILE}")

assert_http_status "204" "$HTTP_CODE" "delete file ${DELETE_FILE}"

# Verify it's gone
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${DELETE_FILE}")

assert_http_status "404" "$HTTP_CODE" "deleted file returns 404"

echo ""
echo "--- Delete non-existent file ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs/nonexistent/file/path.txt")

assert_http_status "404" "$HTTP_CODE" "delete non-existent file returns 404"

echo ""
echo "--- Delete empty directory ---"

# Create a directory to delete
curl -s -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory"}' \
	"${BASE_URL}/zosmf/restfiles/fs${DELETE_DIR}" 2>&1

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${DELETE_DIR}")

assert_http_status "204" "$HTTP_CODE" "delete empty directory"

echo ""
echo "--- Delete non-empty directory (no recursive) ---"

# Create dir with a file inside
curl -s -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory"}' \
	"${BASE_URL}/zosmf/restfiles/fs${DELETE_DIR_REC}" 2>&1

curl -s -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"file"}' \
	"${BASE_URL}/zosmf/restfiles/fs${DELETE_DIR_REC}/child.txt" 2>&1

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${DELETE_DIR_REC}")

assert_http_status "400" "$HTTP_CODE" "delete non-empty dir without recursive returns 400"

echo ""
echo "--- Delete non-empty directory (recursive) ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	-H "X-IBM-Option: recursive" \
	"${BASE_URL}/zosmf/restfiles/fs${DELETE_DIR_REC}")

assert_http_status "204" "$HTTP_CODE" "delete non-empty dir with recursive"

# Verify it's gone
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${DELETE_DIR_REC}")

assert_http_status "404" "$HTTP_CODE" "recursively deleted dir returns 404"

# =========================================================================
# 5. Create file/directory tests (cleans up own fixtures via DELETE)
# =========================================================================

CREATE_DIR="$(dirname "$TEST_FILE")/curl-create-test-dir"
CREATE_FILE="$(dirname "$TEST_FILE")/curl-create-test-file.txt"
CREATE_FILE_MODE="$(dirname "$TEST_FILE")/curl-create-mode.txt"
CREATE_DIR_ALIAS="$(dirname "$TEST_FILE")/curl-create-test-dir2"

# Pre-cleanup in case a previous run left debris
cleanup "$CREATE_FILE"
cleanup "$CREATE_FILE_MODE"
cleanup "$CREATE_DIR"
cleanup "$CREATE_DIR_ALIAS"

echo ""
echo "--- Create directory ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory"}' \
	"${BASE_URL}/zosmf/restfiles/fs${CREATE_DIR}")

assert_http_status "201" "$HTTP_CODE" "create directory ${CREATE_DIR}"

echo ""
echo "--- Create directory (already exists) ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory"}' \
	"${BASE_URL}/zosmf/restfiles/fs${CREATE_DIR}")

assert_http_status "400" "$HTTP_CODE" "create duplicate directory returns 400"

echo ""
echo "--- Create file ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"file"}' \
	"${BASE_URL}/zosmf/restfiles/fs${CREATE_FILE}")

assert_http_status "201" "$HTTP_CODE" "create file ${CREATE_FILE}"

echo ""
echo "--- Create file with mode ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"file","mode":"rw-r--r--"}' \
	"${BASE_URL}/zosmf/restfiles/fs${CREATE_FILE_MODE}")

assert_http_status "201" "$HTTP_CODE" "create file with mode rw-r--r--"

echo ""
echo "--- Create directory (dir alias) ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"dir"}' \
	"${BASE_URL}/zosmf/restfiles/fs${CREATE_DIR_ALIAS}")

assert_http_status "201" "$HTTP_CODE" "create directory with type=dir"

echo ""
echo "--- Create error cases ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"mode":"rwxr-xr-x"}' \
	"${BASE_URL}/zosmf/restfiles/fs/tmp/test-no-type")

assert_http_status "400" "$HTTP_CODE" "create without type returns 400"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"symlink"}' \
	"${BASE_URL}/zosmf/restfiles/fs/tmp/test-bad-type")

assert_http_status "400" "$HTTP_CODE" "create with invalid type returns 400"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"file"}' \
	"${BASE_URL}/zosmf/restfiles/fs/nonexistent/parent/dir/file.txt")

# UFSD returns ROFS (read-only filesystem) for paths outside writable
# mounts, which maps to 400 since #250 -- it was 403 before. A missing
# parent is a 404. Either is a correct refusal here.
if [ "$HTTP_CODE" = "400" ] || [ "$HTTP_CODE" = "404" ]; then
	pass "create in non-existent parent returns error (HTTP $HTTP_CODE)"
else
	fail "create in non-existent parent" "expected HTTP 400 or 404, got $HTTP_CODE"
fi

# Cleanup
cleanup "$CREATE_FILE"
cleanup "$CREATE_FILE_MODE"
cleanup "$CREATE_DIR"
cleanup "$CREATE_DIR_ALIAS"

# =========================================================================
# 6. Integration tests (full CRUD lifecycle, nested recursive delete)
# =========================================================================

INT_DIR="$(dirname "$TEST_FILE")/curl-int-test-$$"
INT_FILE="${INT_DIR}/testfile.txt"

# Pre-cleanup in case a previous run left debris
cleanup_recursive "$INT_DIR"

echo ""
echo "--- Integration: full CRUD lifecycle ---"

# Create directory
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory"}' \
	"${BASE_URL}/zosmf/restfiles/fs${INT_DIR}")

assert_http_status "201" "$HTTP_CODE" "integration: create directory"

# Create file inside directory
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"file"}' \
	"${BASE_URL}/zosmf/restfiles/fs${INT_FILE}")

assert_http_status "201" "$HTTP_CODE" "integration: create file"

# Write content to file
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-d "Integration test content line 1" \
	"${BASE_URL}/zosmf/restfiles/fs${INT_FILE}")

assert_http_status "204" "$HTTP_CODE" "integration: write file"

# Read content back
RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${INT_FILE}")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')

assert_http_status "200" "$HTTP_CODE" "integration: read file"
if echo "$BODY" | grep -q "Integration test content line 1"; then
	pass "integration: content round-trip matches"
else
	fail "integration: content round-trip" "content mismatch: '$BODY'"
fi

# List directory and verify file appears
RESP=$(curl -s -w '\n%{http_code}' \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${INT_DIR}")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')

assert_http_status "200" "$HTTP_CODE" "integration: list directory"

HAS_FILE=$(echo "$BODY" | jq '[.items[].name] | index("testfile.txt") != null' 2>/dev/null)
if [ "$HAS_FILE" = "true" ]; then
	pass "integration: created file appears in listing"
else
	fail "integration: created file in listing" "testfile.txt not found"
fi

# Delete file
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${INT_FILE}")

assert_http_status "204" "$HTTP_CODE" "integration: delete file"

# Delete directory
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${INT_DIR}")

assert_http_status "204" "$HTTP_CODE" "integration: delete empty directory"

# Verify directory is gone
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${INT_DIR}")

assert_http_status "404" "$HTTP_CODE" "integration: directory gone after delete"

echo ""
echo "--- Integration: nested recursive delete ---"

NEST_DIR="${INT_DIR}"
NEST_SUB="${NEST_DIR}/subdir"
NEST_FILE1="${NEST_DIR}/top.txt"
NEST_FILE2="${NEST_SUB}/nested.txt"

# Create nested structure: dir/top.txt + dir/subdir/nested.txt
curl -s -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory"}' \
	"${BASE_URL}/zosmf/restfiles/fs${NEST_DIR}" 2>&1

curl -s -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"file"}' \
	"${BASE_URL}/zosmf/restfiles/fs${NEST_FILE1}" 2>&1

curl -s -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"directory"}' \
	"${BASE_URL}/zosmf/restfiles/fs${NEST_SUB}" 2>&1

curl -s -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"type":"file"}' \
	"${BASE_URL}/zosmf/restfiles/fs${NEST_FILE2}" 2>&1

# Non-recursive delete should fail
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${NEST_DIR}")

assert_http_status "400" "$HTTP_CODE" "nested: non-recursive delete fails"

# Recursive delete should succeed
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	-H "X-IBM-Option: recursive" \
	"${BASE_URL}/zosmf/restfiles/fs${NEST_DIR}")

assert_http_status "204" "$HTTP_CODE" "nested: recursive delete succeeds"

# Verify everything is gone
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${NEST_DIR}")

assert_http_status "404" "$HTTP_CODE" "nested: directory tree gone after recursive delete"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${NEST_FILE2}")

assert_http_status "404" "$HTTP_CODE" "nested: nested file gone after recursive delete"

echo ""
echo "--- Integration: recursive delete of a tree with several branches ---"

# The delete reads the whole tree before it removes anything (#746): a tree
# without a mount point must still go, empty directories included. The refusal
# at a mount point needs a second file system and is covered by TSTUSSDL.
for ENTRY in "directory:" "directory:/a" "directory:/a/b" "file:/a/b/deep.txt" \
	"directory:/empty" "file:/last.txt"; do
	curl -s -o /dev/null \
		-X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		-d "{\"type\":\"${ENTRY%%:*}\"}" \
		"${BASE_URL}/zosmf/restfiles/fs${NEST_DIR}${ENTRY#*:}" 2>&1
done

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${NEST_DIR}/a/b/deep.txt")

assert_http_status "200" "$HTTP_CODE" "branches: tree created"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	-H "X-IBM-Option: recursive" \
	"${BASE_URL}/zosmf/restfiles/fs${NEST_DIR}")

assert_http_status "204" "$HTTP_CODE" "branches: recursive delete succeeds"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${NEST_DIR}")

assert_http_status "404" "$HTTP_CODE" "branches: tree gone"

echo ""
echo "--- Delete: a path that ends in . or .. is refused ---"
# HTTPD refuses such a path itself; what counts here is that nothing is removed.

DOT_DIR="${WORK_DIR}/dot"

uss_mk() {	# uss_mk <file|directory> <path>
	curl -s -o /dev/null -X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		-d "{\"type\":\"$1\"}" \
		"${BASE_URL}/zosmf/restfiles/fs$2"
}

uss_mk directory "$DOT_DIR"
uss_mk directory "${DOT_DIR}/sub"
uss_mk file "${DOT_DIR}/sub/keep.txt"

for DOT_PATH in "${DOT_DIR}/sub/." "${DOT_DIR}/sub/.." "${DOT_DIR}/sub/./"; do
	# --path-as-is: curl would resolve the dots itself
	HTTP_CODE=$(curl -s --path-as-is -w '%{http_code}' -o /dev/null \
		-X DELETE -K "$MVSMF_CURLRC" -H "X-IBM-Option: recursive" \
		"${BASE_URL}/zosmf/restfiles/fs${DOT_PATH}")
	assert_http_status "400" "$HTTP_CODE" "recursive delete of ${DOT_PATH#"$DOT_DIR"/}"
done

HTTP_CODE=$(curl -s --path-as-is -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${DOT_DIR}/sub/.")
assert_http_status "400" "$HTTP_CODE" "delete of sub/. without recursive"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${DOT_DIR}/sub/keep.txt")
assert_http_status "200" "$HTTP_CODE" "the refused deletes removed nothing"

cleanup_recursive "$DOT_DIR"

echo ""
echo "--- Recursive delete: depth limit (24 directory levels) ---"

# The directory of the request is level 1: 23 below it is the deepest tree.
DEEP_DIR="${WORK_DIR}/deep"
DEEP_PATH="$DEEP_DIR"
uss_mk directory "$DEEP_PATH"
for _ in $(seq 2 24); do
	DEEP_PATH="${DEEP_PATH}/d"
	uss_mk directory "$DEEP_PATH"
done
uss_mk file "${DEEP_PATH}/bottom.txt"

# One level more: refused. "a.txt" is listed before the deep branch, so it
# shows that nothing at all is removed (#746).
uss_mk file "${DEEP_DIR}/a.txt"
uss_mk directory "${DEEP_PATH}/d"
BODY=$(curl -s -w '\n%{http_code}' -X DELETE -K "$MVSMF_CURLRC" \
	-H "X-IBM-Option: recursive" "${BASE_URL}/zosmf/restfiles/fs${DEEP_DIR}")
assert_http_status "400" "${BODY##*$'\n'}" "25 levels are refused"
assert_json_field "${BODY%$'\n'*}" ".message" \
	"Directory tree is too deep for a recursive delete" "the message says why"
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs${DEEP_DIR}/a.txt")
assert_http_status "200" "$HTTP_CODE" "the file before the deep branch is still there"

cleanup "${DEEP_PATH}/d"
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	-H "X-IBM-Option: recursive" "${BASE_URL}/zosmf/restfiles/fs${DEEP_DIR}")
assert_http_status "204" "$HTTP_CODE" "24 levels are removed"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/fs?path=${DEEP_DIR}")
assert_http_status "404" "$HTTP_CODE" "the deep tree is gone"

# =========================================================================
# Path name too long: the same condition on every verb (issue #248)
# =========================================================================
# uss_build_path() overflows at UFS_PATH_MAX (256), and all four handlers hit
# it identically. GET and PUT used to answer 414 here while POST and DELETE
# answered 400, so a client special-casing the code saw the same failure
# differently depending on the verb -- and 414 is not a z/OSMF status at all.
#
# The body assertion is not decoration: httpd emits a 414 of its own when the
# request line overruns its buffer (httpin.c), and that one carries a
# text/plain page. Only the JSON error report proves the request reached the
# CGI and that this is mvsMF's answer rather than the server's.
echo ""
echo "--- Path name too long is 400 on every verb (issue #248) ---"

USS_LONG_PATH=$(printf 'a%.0s' $(seq 1 300))

for USS_M in GET PUT POST DELETE; do
	if [ "$USS_M" = "PUT" ]; then
		BODY=$(curl -s -w '\n%{http_code}' -X PUT -K "$MVSMF_CURLRC" -H "Expect:" \
			--data-binary 'hello' \
			"${BASE_URL}/zosmf/restfiles/fs/${USS_LONG_PATH}")
	else
		BODY=$(curl -s -w '\n%{http_code}' -X "$USS_M" -K "$MVSMF_CURLRC" -H "Expect:" \
			"${BASE_URL}/zosmf/restfiles/fs/${USS_LONG_PATH}")
	fi
	HTTP_CODE=$(echo "$BODY" | tail -1)
	CONTENT=$(echo "$BODY" | sed '$d')

	assert_http_status "400" "$HTTP_CODE" "${USS_M}: an over-long path is 400"
	if echo "$CONTENT" | grep -q "Path name too long"; then
		pass "${USS_M}: the answer is mvsMF's, naming the reason"
	else
		fail "${USS_M}: the answer is mvsMF's, naming the reason" \
			"got: $(echo "$CONTENT" | head -c 120)"
	fi
done

# =========================================================================
# Path is decoded once (issue #507)
# =========================================================================
# httpd decodes the path before the CGI sees it. The router used to decode it
# again, so a name with a literal percent sign was stored under another name.

echo ""
echo "--- The path is decoded once (issue #507) ---"

for USS_PAIR in 'once%2541:once%41' 'once%25b1:once%b1' 'once%25:once%' 'once%41:onceA'; do
	USS_URL_NAME="${USS_PAIR%%:*}"
	USS_WANT_NAME="${USS_PAIR#*:}"

	HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' -X PUT -K "$MVSMF_CURLRC" \
		-H "Expect:" --data-binary 'x' \
		"${BASE_URL}/zosmf/restfiles/fs${WORK_DIR}/${USS_URL_NAME}")
	assert_http_status "204" "$HTTP_CODE" "PUT .../${USS_URL_NAME}"

	BODY=$(curl -s -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/fs?path=${WORK_DIR}")
	if echo "$BODY" | jq -e --arg n "$USS_WANT_NAME" \
		'[.items[].name] | index($n) != null' >/dev/null 2>&1; then
		pass "${USS_URL_NAME} is stored as ${USS_WANT_NAME}"
	else
		fail "${USS_URL_NAME} is stored as ${USS_WANT_NAME}" \
			"names: $(echo "$BODY" | jq -c '[.items[].name]' 2>/dev/null)"
	fi
done

# =========================================================================
# Identity and permissions (issue #607)
# =========================================================================
# Who the session acts as is read from UFSD itself, through
# /zosmf/test?fn=ufsuser: a development build only, and READ on FACILITY
# MVSMF.CONSOLE. The refusals need the target's further user (MVSMF_USER2), and
# two users UFSD tells apart: without a line in /etc/passwd both are nobody and
# own each other's files.

echo ""
echo "--- The session acts as the request's user (issue #607) ---"

USS_UID=""
USS_UID2=""

if mvsmf_dev_build "${BASE_URL}/zosmf/info"; then
	BODY=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=ufsuser")
	assert_json_field "$BODY" ".owner" "$MVSMF_USER" "session user is the request's user"
	assert_json_field "$BODY" ".source" "2" "set with SETUSER"
	USS_UID=$(echo "$BODY" | jq -r '.uid // empty' 2>/dev/null)

	if [ -n "$MVSMF_CURLRC2" ]; then
		BODY=$(curl -s -K "$MVSMF_CURLRC2" "${BASE_URL}/zosmf/test?fn=ufsuser")
		USS_UID2=$(echo "$BODY" | jq -r '.uid // empty' 2>/dev/null)
		if [ -n "$USS_UID2" ]; then
			assert_json_field "$BODY" ".owner" "$MVSMF_USER2" "second user: its own session user"
		fi
	fi
else
	skip "fn=ufsuser needs a development build"
fi

echo ""
echo "--- Another user is refused (issue #607) ---"

# uss_refused <label> <curl arguments...>: 500, category 4, as MVSMF_USER2
uss_refused() {
	local label="$1" resp code body
	shift
	resp=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC2" "$@")
	code=$(echo "$resp" | tail -1)
	body=$(echo "$resp" | sed '$d')
	assert_http_status "500" "$code" "$label"
	assert_json_field "$body" ".category" "4" "$label: category"
	assert_json_field "$body" ".message" "Permission denied" "$label: message"
}

# uss_make <path> <type> <mode>: as MVSMF_USER
uss_make() {
	local code
	code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		-d "{\"type\":\"$2\",\"mode\":\"$3\"}" \
		"${BASE_URL}/zosmf/restfiles/fs$1")
	assert_http_status "201" "$code" "create $2 $3 ${1##*/}"
}

if [ -z "$USS_UID" ] || [ -z "$USS_UID2" ] || [ "$USS_UID" = "$USS_UID2" ] ||
	[ "$USS_UID" = "0" ] || [ "$USS_UID2" = "0" ]; then
	skip "refusals: need a development build and two users UFSD tells apart, neither uid 0 (uid '${USS_UID}', '${USS_UID2}')"
else
	PRIV="${WORK_DIR}/private.txt"
	LOCKED="${WORK_DIR}/locked"
	FS="${BASE_URL}/zosmf/restfiles/fs"

	uss_make "$PRIV" file rw-------
	curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" -H "Expect:" \
		--data-binary 'secret' "${FS}${PRIV}"
	uss_make "$LOCKED" directory rwx------
	uss_make "${LOCKED}/inside" file rw-r--r--

	uss_refused "read a private file" "${FS}${PRIV}"
	uss_refused "write it" -X PUT -H "Expect:" --data-binary 'changed' "${FS}${PRIV}"
	uss_refused "delete it" -X DELETE "${FS}${PRIV}"
	uss_refused "create a file in another's directory" -X POST \
		-H "Content-Type: application/json" -d '{"type":"file"}' \
		"${FS}${WORK_DIR}/theirs"
	uss_refused "list a private directory" "${FS}?path=${LOCKED}"
	uss_refused "read a file behind it" "${FS}${LOCKED}/inside"
	uss_refused "delete it recursively" -X DELETE \
		-H "X-IBM-Option: recursive" "${FS}${LOCKED}"

	GOT=$(curl -s -K "$MVSMF_CURLRC" "${FS}${PRIV}")
	if [ "$GOT" = "secret" ]; then
		pass "the refused file is untouched"
	else
		fail "the refused file is untouched" "content: '$GOT'"
	fi

	# what the permission bits allow stays allowed
	HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' -K "$MVSMF_CURLRC2" "${FS}${TEST_FILE}")
	assert_http_status "200" "$HTTP_CODE" "second user reads a rw-r--r-- file"
	HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' -K "$MVSMF_CURLRC2" "${FS}?path=${PRIV}")
	assert_http_status "200" "$HTTP_CODE" "second user sees the attributes of a private file"
	uss_refused "write a rw-r--r-- file of another user" -X PUT -H "Expect:" \
		--data-binary 'changed' "${FS}${TEST_FILE}"

	# an empty directory nobody may read goes with the recursive option too
	uss_make "${WORK_DIR}/noread" directory ---------
	HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' -X DELETE -K "$MVSMF_CURLRC" \
		-H "X-IBM-Option: recursive" "${FS}${WORK_DIR}/noread")
	assert_http_status "204" "$HTTP_CODE" "recursive delete of an empty --------- directory"
fi

# =========================================================================
# Summary
# =========================================================================

echo ""
echo "========================================"
echo " Results: ${PASSED} passed, ${FAILED} failed, ${SKIPPED} skipped (${TOTAL} total)"
echo "========================================"

if [ "$FAILED" -gt 0 ]; then
	exit 1
fi
