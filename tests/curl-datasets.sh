#!/bin/bash
# =========================================================================
# mvsMF Datasets REST API - curl test suite
#
# Tests dataset endpoints with volume serial prefix support:
#   1. POST   /zosmf/restfiles/ds/{dataset-name}          (create)
#   2. GET    /zosmf/restfiles/ds                          (list)
#   3. PUT    /zosmf/restfiles/ds/{dataset-name}           (write seq)
#   4. GET    /zosmf/restfiles/ds/{dataset-name}           (read seq)
#   5. DELETE /zosmf/restfiles/ds/{dataset-name}           (delete)
#   6. GET    /zosmf/restfiles/ds/{dataset-name}/member    (list members)
#   7. PUT    /zosmf/restfiles/ds/{dsn}({member})          (write member)
#   8. GET    /zosmf/restfiles/ds/{dsn}({member})          (read member)
#   9. DELETE /zosmf/restfiles/ds/{dsn}({member})          (delete member)
#  10. Volume prefix variants: -(vol)/... (right volume, wrong volume, uncataloged)
#
# Prerequisites:
#   - Run through mbt (see Usage), which hands over the target's
#     connection (tests/lib/conn.sh)
#   - curl and jq must be installed
#
# Usage:
#   mbt run rest-tests -- curl-datasets
# =========================================================================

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

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${SCRIPT_DIR}/lib/conn.sh"
. "${SCRIPT_DIR}/lib/body.sh"
. "${SCRIPT_DIR}/lib/ispfstats.sh"


# Test dataset names
TEST_SEQ="${MVSMF_USER}.CURL.TESTSEQ"
TEST_SEQ2="${MVSMF_USER}.CURL.TESTSEQ2"
TEST_PDS="${MVSMF_USER}.CURL.TESTPDS"
TEST_HYPH="${MVSMF_USER}.CURL.HY-PHEN"
# Large-LRECL fixtures for issue #198 (records above the old 1024-byte limit)
TEST_BIG="${MVSMF_USER}.CURL.TESTBIG"
TEST_BIGPDS="${MVSMF_USER}.CURL.TESTBGP"

# --- state ---
PASSED=0
FAILED=0
SKIPPED=0
TOTAL=0
VOLUME=""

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

# the first record of a data set, without its trailing blanks: curlrc dsname text
assert_ds_content() {
	local got
	got=$(curl -s -K "$1" "${BASE_URL}/zosmf/restfiles/ds/$2" | head -1 |
		sed 's/[[:space:]]*$//')
	if [ "$got" = "$3" ]; then
		pass "$4"
	else
		fail "$4" "expected '$3' in $2, got '$got'"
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

# Count handler-abend lines currently in the Master Trace Table.
#
# A refusal cannot be verified from its response. The response is correct
# either way: the gate sends the 500 and then, if it fails to stop the handler,
# the operation runs anyway and abends at OPEN. The client sees exactly the same
# bytes. The only observable difference is the S913 on the console -- which is
# how that bug was found, and why this exists.
mtt_abend_count() {
	curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=mtt&step=3" 2>/dev/null \
		| grep -c "HANDLER ABEND" || true
}

assert_no_new_abend() {
	local before="$1"
	local label="$2"
	local after
	after=$(mtt_abend_count)
	if [ "$after" = "$before" ]; then
		pass "$label"
	else
		fail "$label" "handler abend lines went from ${before} to ${after}: the refusal was sent but the operation ran anyway"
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

# =========================================================================
# Cleanup helper — delete datasets ignoring errors
# =========================================================================

cleanup_datasets() {
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}" >/dev/null 2>&1 || true
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ2}" >/dev/null 2>&1 || true
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}" >/dev/null 2>&1 || true
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.TESTENC" >/dev/null 2>&1 || true
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_HYPH}" >/dev/null 2>&1 || true
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.VOLDEL" >/dev/null 2>&1 || true
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.BODY" >/dev/null 2>&1 || true
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.BODYMDL" >/dev/null 2>&1 || true
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.BODYNONE" >/dev/null 2>&1 || true
}

# =========================================================================
# Tests
# =========================================================================

echo ""
echo "========================================"
echo " mvsMF Datasets API - curl test suite"
echo " Host: ${MVSMF_HOST}:${MVSMF_PORT}"
echo " User: ${MVSMF_USER}"
echo "========================================"

# Clean up any leftovers from previous runs
cleanup_datasets

# --- Create sequential dataset ---
echo ""
echo "--- Create Sequential Dataset ---"

BODY='{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1}'
HTTP_CODE=$(curl -s -w '%{http_code}' -o /tmp/curl_ds_create.json \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "$BODY" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}")
assert_http_status "201" "$HTTP_CODE" "create sequential dataset"

# --- Create with a body in two pieces ---
# Cut before "alcunit" the first piece is a valid request on its own: the data
# set was allocated in tracks, without the secondary asked for (#738).
echo ""
echo "--- Create: a body that arrives in two pieces ---"

SPLIT_DS="${MVSMF_USER}.CURL.SPLITB"
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${SPLIT_DS}"
RESP=$(mvsmf_split_post "/zosmf/restfiles/ds/${SPLIT_DS}" \
	'{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"primary":1' \
	',"alcunit":"CYL","secondary":1}')
assert_http_status "400" "${RESP##*$'\n'}" "create with a body cut before alcunit"
assert_json_field "${RESP%$'\n'*}" '.message' \
	"The request body is shorter than the Content-Length" "cut body: message"
LISTED=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds?dslevel=${SPLIT_DS}" \
	| jq -r --arg dsn "$SPLIT_DS" '[.items[] | select(.dsname == $dsn)] | length')
if [[ "$LISTED" = "0" ]]; then
	pass "cut body: nothing allocated"
else
	fail "cut body: nothing allocated" "listing returned '${LISTED}'"
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${SPLIT_DS}"
fi

# --- Write to sequential dataset ---
echo ""
echo "--- Write Sequential Dataset ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary $'LINE 1 TEST DATA\nLINE 2 TEST DATA\nLINE 3 TEST DATA\n' \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}")
assert_http_status "204" "$HTTP_CODE" "write sequential dataset"

# --- Read sequential dataset ---
echo ""
echo "--- Read Sequential Dataset ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "read sequential dataset"

if echo "$CONTENT" | grep -q "LINE 1 TEST DATA"; then
	pass "read content matches"
else
	fail "read content matches" "expected 'LINE 1 TEST DATA' in output"
fi

# FB datasets pad records to LRECL with spaces; verify they are stripped on download
if echo "$CONTENT" | grep -q "LINE 1 TEST DATA  "; then
	fail "FB dataset strips trailing spaces" "trailing space padding found in text output"
else
	pass "FB dataset strips trailing spaces"
fi

# Regression for #138: trailing-space stripping must not leak a raw control
# byte into the (already ASCII) output. The earlier fix re-added the newline
# after EBCDIC->ASCII translation, writing the compiler's EBCDIC '\n' (X'15')
# straight into the stream, which surfaced as a stray ^U (0x15) on every line
# but the first. Download to a file and check the raw bytes.
RAW_FILE=$(mktemp)
curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}" > "$RAW_FILE"
if LC_ALL=C grep -q $'\025' "$RAW_FILE"; then
	fail "FB download has no stray control bytes" "found 0x15 (NEL/^U) in text output"
else
	pass "FB download has no stray control bytes"
fi
rm -f "$RAW_FILE"

# --- List datasets (two-level prefix) ---
echo ""
echo "--- List Datasets (two-level prefix) ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "list datasets (two-level prefix)"

ITEMS=$(echo "$CONTENT" | jq '.items | length' 2>/dev/null) || ITEMS=0
if [ "$ITEMS" -gt 0 ] 2>/dev/null; then
	pass "list returned results ($ITEMS items)"
else
	fail "list returned results" "expected >0 items"
fi

# Extract volume serial for later volume-prefix tests
VOLUME=$(echo "$CONTENT" | jq -r --arg dsn "$TEST_SEQ" \
	'.items[] | select(.dsname == $dsn) | .vol // empty' 2>/dev/null) || VOLUME=""

# Device type for DS4DEVTK of a volume's format-4 DSCB (#443).
dev_for_devtk() {
	case "$1" in
	13165) echo "3330" ;;
	19254) echo "3350" ;;
	36000) echo "3375" ;;
	47968) echo "3380" ;;
	58786) echo "3390" ;;
	*) echo "????" ;;
	esac
}

# --- List datasets (exact three-level name) ---
echo ""
echo "--- List Datasets (exact name) ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${TEST_SEQ}")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "list datasets (exact name)"
assert_json_field "$CONTENT" '.items[0].dsname' "$TEST_SEQ" "exact name match"

# dev is named from the volume's track capacity (devtk of its format-4 DSCB,
# #443), not from tracks per cylinder: a 3380 and a 3390 both have 15.
# devtk comes from /zosmf/test, which only a development build has (#508).
if mvsmf_dev_build "${BASE_URL}/zosmf/info"; then
	DEVTK=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=dscb&dsn=${TEST_SEQ}" | jq -r '.devtk')
	WANT_DEV=$(dev_for_devtk "$DEVTK")
	assert_json_field "$CONTENT" '.items[0].dev' "$WANT_DEV" "dev follows devtk $DEVTK"
else
	skip "dev follows devtk: not a development build, /zosmf/test is not registered"
fi

# --- dev on every volume a listing touches (#443) ---
# The check above sees only the volume the fixtures live on. A mixed listing
# (data sets on several device types) has to name each volume's own device, so
# every volume in the listing is compared with devtk read for one of its data sets.
echo ""
echo "--- List Datasets (dev per volume, issue #443) ---"

DEV_VOLS=0
for LVL in SYS1 HTTPD "${MVSMF_USER}"; do
	LIST=$(curl -s -K "$MVSMF_CURLRC" -H 'X-IBM-Max-Items: 0' \
		"${BASE_URL}/zosmf/restfiles/ds?dslevel=${LVL}")
	for VOL in $(echo "$LIST" | jq -r '.items[]?.vol' 2>/dev/null | sort -u); do
		DSN=$(echo "$LIST" | jq -r --arg v "$VOL" '[.items[] | select(.vol == $v)][0].dsname')
		TK=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=dscb&dsn=${DSN}" | jq -r '.devtk // empty')
		[ -n "$TK" ] && [ "$TK" != "0" ] || continue
		WANT=$(dev_for_devtk "$TK")
		BAD=$(echo "$LIST" | jq -r --arg v "$VOL" --arg w "$WANT" \
			'[.items[] | select(.vol == $v and .dev != $w)] | length')
		if [ "$BAD" = "0" ]; then
			pass "dev per volume: ${LVL} on ${VOL} is ${WANT} (devtk ${TK})"
		else
			fail "dev per volume: ${LVL} on ${VOL}" "$BAD item(s) not ${WANT} (devtk ${TK})"
		fi
		DEV_VOLS=$((DEV_VOLS + 1))
	done
done
[ "$DEV_VOLS" -gt 0 ] || skip "dev per volume: no volume with a readable format-4 DSCB"

# --- List datasets (exact two-level name, issue #61) ---
echo ""
echo "--- List Datasets (exact two-level name) ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=SYS1.MACLIB")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "list datasets (exact two-level name)"
assert_json_field "$CONTENT" '.items[0].dsname' "SYS1.MACLIB" "two-level exact name match"

# --- List datasets (two-level prefix returns exact + sub-datasets, issue #61) ---
echo ""
echo "--- List Datasets (two-level prefix semantics) ---"

# Create a two-level dataset alongside the existing three-level TEST_SEQ
TEST_2LVL="${MVSMF_USER}.CURL"
BODY_2LVL='{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1}'
curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "$BODY_2LVL" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_2LVL}" >/dev/null 2>&1

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${TEST_2LVL}")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "list datasets (two-level prefix)"

# Should find both the exact two-level dataset and the three-level ones below it
ITEMS=$(echo "$CONTENT" | jq '.items | length' 2>/dev/null) || ITEMS=0
if [ "$ITEMS" -ge 2 ] 2>/dev/null; then
	pass "two-level prefix returned exact + sub-datasets ($ITEMS items)"
else
	fail "two-level prefix returned exact + sub-datasets" "expected >=2 items, got $ITEMS"
fi

HAS_EXACT=$(echo "$CONTENT" | jq --arg n "$TEST_2LVL" '[.items[].dsname] | index($n) != null' 2>/dev/null)
if [ "$HAS_EXACT" = "true" ]; then
	pass "two-level prefix includes exact match ($TEST_2LVL)"
else
	fail "two-level prefix includes exact match" "expected $TEST_2LVL in results"
fi

HAS_SUB=$(echo "$CONTENT" | jq --arg n "$TEST_SEQ" '[.items[].dsname] | index($n) != null' 2>/dev/null)
if [ "$HAS_SUB" = "true" ]; then
	pass "two-level prefix includes sub-dataset ($TEST_SEQ)"
else
	fail "two-level prefix includes sub-dataset" "expected $TEST_SEQ in results"
fi

# Clean up the two-level dataset
curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_2LVL}" >/dev/null 2>&1 || true

# --- List datasets (wildcard *) ---
echo ""
echo "--- List Datasets (wildcard *) ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.*")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "list datasets (wildcard *)"

ITEMS=$(echo "$CONTENT" | jq '.items | length' 2>/dev/null) || ITEMS=0
if [ "$ITEMS" -gt 0 ] 2>/dev/null; then
	pass "wildcard * returned results ($ITEMS items)"
else
	fail "wildcard * returned results" "expected >0 items"
fi

# --- List datasets (wildcard **) ---
echo ""
echo "--- List Datasets (wildcard **) ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.**")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "list datasets (wildcard **)"

ITEMS=$(echo "$CONTENT" | jq '.items | length' 2>/dev/null) || ITEMS=0
if [ "$ITEMS" -gt 0 ] 2>/dev/null; then
	pass "wildcard ** returned results ($ITEMS items)"
else
	fail "wildcard ** returned results" "expected >0 items"
fi

# --- List datasets (partial wildcard) ---
echo ""
echo "--- List Datasets (partial wildcard) ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL*")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "list datasets (partial wildcard)"

ITEMS=$(echo "$CONTENT" | jq '.items | length' 2>/dev/null) || ITEMS=0
if [ "$ITEMS" -gt 0 ] 2>/dev/null; then
	pass "partial wildcard returned results ($ITEMS items)"
else
	fail "partial wildcard returned results" "expected >0 items"
fi

# --- List datasets (wildcard %: exactly one character, mvsmf#617) ---
echo ""
echo "--- List Datasets (wildcard %) ---"

# Status line and data set names of one list request, for a level that is
# already URL-encoded ("%" is sent as %25).
list_level() {
	curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds?dslevel=$1"
}

# assert_listed <level> <dsname> <true|false> <label>
assert_listed() {
	local body code found
	body=$(list_level "$1")
	code=$(echo "$body" | tail -1)
	found=$(echo "$body" | sed '$d' |
		jq --arg n "$2" '[.items[].dsname] | index($n) != null' 2>/dev/null)
	if [ "$code" = "200" ] && [ "$found" = "$3" ]; then
		pass "$4"
	else
		fail "$4" "HTTP $code, $2 listed: ${found:-no answer}, expected $3"
	fi
}

assert_listed "SYS1.MACLI%25" "SYS1.MACLIB" true \
	"% at the end of the second qualifier"
assert_listed "SYS1.MA%25LIB" "SYS1.MACLIB" true \
	"% inside the second qualifier"
assert_listed "${MVSMF_USER}.CURL.TESTS%25Q" "$TEST_SEQ" true \
	"% inside the third qualifier"
assert_listed "SYS1.MACLIB%25" "SYS1.MACLIB" false \
	"% does not stand for no character"
assert_listed "SYS1.MACL%25" "SYS1.MACLIB" false \
	"% does not stand for two characters"

# In the first qualifier there is no catalog level to search below; % must
# answer there as * does.
for STUB in "SYS%25.MACLIB SYS*.MACLIB" "SY%251.MACLIB SY*1.MACLIB"; do
	read -r WITH_PCT WITH_STAR <<<"$STUB"
	# the names and the status line, on one line
	PCT=$(list_level "$WITH_PCT" |
		jq -cS 'if type == "object" then [.items[].dsname] else . end' |
		tr '\n' ' ')
	STAR=$(list_level "$WITH_STAR" |
		jq -cS 'if type == "object" then [.items[].dsname] else . end' |
		tr '\n' ' ')
	if [ -n "$PCT" ] && [ "$PCT" = "$STAR" ]; then
		pass "$WITH_PCT answers as $WITH_STAR does ($PCT)"
	else
		fail "$WITH_PCT answers as $WITH_STAR does" "%: $PCT  *: $STAR"
	fi
done

# --- List datasets (character a level may not hold) ---
echo ""
echo "--- List Datasets (invalid character in the level) ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL%21")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "400" "$HTTP_CODE" "list datasets refuses the character"
assert_json_field "$CONTENT" '.message' \
	"Dataset level contains an invalid character" "message names the level"

if mvsmf_dev_build "${BASE_URL}/zosmf/info"; then
	HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/test?fn=listds&level=${MVSMF_USER}.CURL%21")
	assert_http_status "400" "$HTTP_CODE" "fn=listds refuses the character"
else
	skip "fn=listds level check: not a development build, /zosmf/test is not registered"
fi

# --- Create PDS (needed before max-items test so two datasets exist) ---
echo ""
echo "--- Create PDS ---"

BODY='{"dsorg":"PO","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1,"dirblk":5}'
HTTP_CODE=$(curl -s -w '%{http_code}' -o /tmp/curl_ds_pds.json \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "$BODY" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}")
assert_http_status "201" "$HTTP_CODE" "create PDS"

# --- List datasets (X-IBM-Max-Items) ---
echo ""
echo "--- List Datasets (X-IBM-Max-Items) ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	-H "X-IBM-Max-Items: 1" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
# a listing cut short by X-IBM-Max-Items stays 200 and says so in moreRows --
# that is what real z/OSMF does, measured (#274)
assert_http_status "200" "$HTTP_CODE" "list datasets (max-items=1)"

RETURNED=$(echo "$CONTENT" | jq '.returnedRows' 2>/dev/null) || RETURNED=0
if [ "$RETURNED" -eq 1 ] 2>/dev/null; then
	pass "max-items limited to 1 row"
else
	fail "max-items limited to 1 row" "expected returnedRows=1, got $RETURNED"
fi

MORE_ROWS=$(echo "$CONTENT" | jq -r '.moreRows' 2>/dev/null) || MORE_ROWS=""
if [ "$MORE_ROWS" = "true" ]; then
	pass "moreRows=true when truncated"
else
	fail "moreRows=true when truncated" "expected true, got $MORE_ROWS"
fi

# The other half: the header alone does not make a listing partial. A limit
# nothing reaches is a complete answer, and a complete answer carries no
# moreRows key at all (#279).
BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	-H "X-IBM-Max-Items: 1000" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "max-items above the row count stays 200"
assert_json_field_absent "$CONTENT" 'has("moreRows")' \
	"max-items above the row count: no moreRows"

# --- List datasets (start=) ---
#
# start= was read from the query string and then never used, so every page
# began at the first entry and a client paging by name never advanced (#232).
echo ""
echo "--- List Datasets (start=) ---"

ALL=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL" |
	jq -r '.items[].dsname' 2>/dev/null)
COUNT=$(echo "$ALL" | grep -c .)

if [ "$COUNT" -lt 2 ]; then
	# This suite creates its own data sets under <user>.CURL earlier in the run,
	# so fewer than two here means the listing under test lost them, not that
	# the system is bare. Reporting that as a skip hides it (#304).
	fail "start= returns the tail of the list" \
		"the listing reported ${COUNT} data set(s) under ${MVSMF_USER}.CURL; this suite created more"
	fail "start= beyond the last dataset" \
		"the listing reported ${COUNT} data set(s) under ${MVSMF_USER}.CURL; this suite created more"
else
	SECOND=$(echo "$ALL" | sed -n 2p)

	BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL&start=${SECOND}")
	HTTP_CODE=$(echo "$BODY" | tail -1)
	CONTENT=$(echo "$BODY" | sed '$d')
	FIRST=$(echo "$CONTENT" | jq -r '.items[0].dsname' 2>/dev/null)
	RETURNED=$(echo "$CONTENT" | jq -r '.returnedRows' 2>/dev/null)

	if [ "$HTTP_CODE" = "200" ] && [ "$FIRST" = "$SECOND" ] &&
	   [ "$RETURNED" = "$((COUNT - 1))" ]; then
		pass "start=${SECOND} returns the tail of the list (inclusive)"
	else
		fail "start=${SECOND} returns the tail of the list" \
			"got HTTP $HTTP_CODE first='$FIRST' returnedRows=$RETURNED (expected first='$SECOND', $((COUNT - 1)) rows)"
	fi

	# The exact-name entry must sort in front of its own children. LISTC
	# returns the children of a level and the handler looks the exact name up
	# separately, so before #232 it was appended last -- with max-items=1 the
	# first page was the CHILD and the parent was unreachable from any later
	# start=.
	BODY='{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1}'
	for D in "${MVSMF_USER}.CURL.EXACT" "${MVSMF_USER}.CURL.EXACT.CHILD"; do
		curl -s -o /dev/null -X POST -K "$MVSMF_CURLRC" \
			-H "Content-Type: application/json" -d "$BODY" \
			"${BASE_URL}/zosmf/restfiles/ds/${D}"
	done

	CONTENT=$(curl -s -K "$MVSMF_CURLRC" -H "X-IBM-Max-Items: 1" \
		"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL.EXACT")
	if [ "$(echo "$CONTENT" | jq -r '.items[0].dsname' 2>/dev/null)" = "${MVSMF_USER}.CURL.EXACT" ] &&
	   [ "$(echo "$CONTENT" | jq -r '.moreRows' 2>/dev/null)" = "true" ]; then
		pass "exact-name entry sorts before its children"
	else
		fail "exact-name entry sorts before its children" \
			"first item is '$(echo "$CONTENT" | jq -r '.items[0].dsname' 2>/dev/null)'"
	fi

	for D in "${MVSMF_USER}.CURL.EXACT.CHILD" "${MVSMF_USER}.CURL.EXACT"; do
		curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
			"${BASE_URL}/zosmf/restfiles/ds/${D}"
	done

	# past the last name is an empty page, not a full one -- and nothing may
	# claim there is more to fetch, which since #279 means no moreRows key
	CONTENT=$(curl -s -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL&start=ZZZZZZZZ")
	if [ "$(echo "$CONTENT" | jq -r '.returnedRows' 2>/dev/null)" = "0" ]; then
		pass "start= beyond the last dataset returns an empty page"
	else
		fail "start= beyond the last dataset returns an empty page" \
			"returnedRows=$(echo "$CONTENT" | jq -r '.returnedRows' 2>/dev/null)"
	fi
	assert_json_field_absent "$CONTENT" 'has("moreRows")' \
		"start= beyond the last dataset: no moreRows"

	# --- over-long start= (issue #240) ---
	#
	# The dataset list cuts start= to 44 characters, the longest a cataloged
	# name can be. A 45-character value was then applied as if the client had
	# asked for its 44-character prefix, so a data set named exactly that
	# prefix -- which sorts BEFORE the value that was sent -- stayed in the
	# page. Only a 44-character name can collide, so one is built here.
	LONG_DSN="${MVSMF_USER}.CURL"
	while [ "${#LONG_DSN}" -lt 44 ]; do
		QLEN=$((44 - ${#LONG_DSN} - 1))
		[ "$QLEN" -le 0 ] && break
		[ "$QLEN" -gt 8 ] && QLEN=8
		LONG_DSN="${LONG_DSN}.$(printf 'Q%.0s' $(seq 1 $QLEN))"
	done

	if [ "${#LONG_DSN}" -ne 44 ]; then
		skip "over-long start= (no 44-character name fits under ${MVSMF_USER}.CURL)"
	else
		curl -s -o /dev/null -X POST -K "$MVSMF_CURLRC" \
			-H "Content-Type: application/json" \
			-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1}' \
			"${BASE_URL}/zosmf/restfiles/ds/${LONG_DSN}"

		# 44 characters fit, so start= still names the first row
		LIST=$(curl -s -K "$MVSMF_CURLRC" \
			"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL&start=${LONG_DSN}" |
			jq -r '.items[].dsname' 2>/dev/null)

		if echo "$LIST" | grep -qx "$LONG_DSN"; then
			pass "start= at 44 characters is inclusive"
		else
			fail "start= at 44 characters is inclusive" \
				"got: $(echo "$LIST" | tr '\n' ' ')"
		fi

		# 45 do not, and the prefix must not readmit the name
		LIST=$(curl -s -K "$MVSMF_CURLRC" \
			"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL&start=${LONG_DSN}X" |
			jq -r '.items[].dsname' 2>/dev/null)

		if ! echo "$LIST" | grep -qx "$LONG_DSN"; then
			pass "start= at 45 characters starts after the truncated prefix"
		else
			fail "start= at 45 characters starts after the truncated prefix" \
				"got: $(echo "$LIST" | tr '\n' ' ') -- a truncated start= must not readmit the prefix"
		fi

		curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
			"${BASE_URL}/zosmf/restfiles/ds/${LONG_DSN}"
	fi
fi

# --- The -(volume-serial) routes ---
echo ""
echo "--- Volume Prefix Routes (#336) ---"

# The seven -(VOLSER) routes read the volume. A cataloged data set whose
# catalog entry is on exactly that volume is served like the cataloged form;
# another volume and an uncataloged name are 404 with a reason of their own
# (13 and 14), never an answer from the cataloged data set. Reason 7 would be
# the router's own "no such route", i.e. the routes missing again.
#
# $VOLUME is the volume the listing reported for $TEST_SEQ, i.e. the right one.
# NOVOL1 is a well-formed volume serial no stand mounts.
#
# The PUT cases send a body to a route that may answer before draining it,
# which is #257/#335's exact shape. ~25 bytes fits one segment, so they pass.
# A transport error rather than a status mismatch would be #257.
VOLDEL="${MVSMF_USER}.CURL.VOLDEL"
WRONGVOL="NOVOL1"

# status and body of one request, in $VCODE / $VBODY
vcall() {
	local out
	out=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" "$@")
	VCODE=$(echo "$out" | tail -1)
	VBODY=$(echo "$out" | sed '$d')
}

assert_not_on_volume() {
	local what="$1" reason="$2"
	assert_http_status "404" "$VCODE" "$what"
	assert_json_field "$VBODY" '.reason' "$reason" "$what: reason $reason"
}

assert_not_cataloged() {
	assert_http_status "404" "$VCODE" "$1"
	assert_json_field "$VBODY" '.reason' "4" "$1: reason 4, as without a volume"
	assert_json_field "$VBODY" '.message' "Dataset not found" "$1: message as without a volume"
}

if [ -n "$VOLUME" ] && [ "$VOLUME" != "null" ]; then
	VP="-(${VOLUME})"
	WP="-(${WRONGVOL})"
	VPL="-($(echo "$VOLUME" | tr 'A-Z' 'a-z'))"

	# the PDS need not be on the volume of the sequential data set
	vcall "${BASE_URL}/zosmf/restfiles/ds?dslevel=${TEST_PDS}"
	PDSVOL=$(echo "$VBODY" | jq -r --arg dsn "$TEST_PDS" '.items[] | select(.dsname == $dsn) | .vol // empty' 2>/dev/null) || PDSVOL=""
	PP="-(${PDSVOL:-$VOLUME})"

	# a member of our own: TESTMBR does not exist yet at this point of the run
	curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/octet-stream" \
		--data-binary $'VOLBASE LINE\n' \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(VOLBASE)"

	# -- the right volume is the cataloged form --
	vcall "${BASE_URL}/zosmf/restfiles/ds/${VP}/${TEST_SEQ}"
	assert_http_status "200" "$VCODE" "GET dataset on its volume"
	if echo "$VBODY" | grep -q "LINE 1 TEST DATA"; then
		pass "GET dataset on its volume returns the data"
	else
		fail "GET dataset on its volume returns the data" "got: $VBODY"
	fi

	vcall "${BASE_URL}/zosmf/restfiles/ds/${VPL}/${TEST_SEQ}"
	assert_http_status "200" "$VCODE" "the volume serial is case-insensitive"

	# -- another volume: 404 reason 13, nothing read, nothing changed --
	vcall "${BASE_URL}/zosmf/restfiles/ds/${WP}/${TEST_SEQ}"
	assert_not_on_volume "GET dataset on the wrong volume" 13
	if echo "$VBODY" | grep -q "LINE 1 TEST DATA"; then
		fail "GET on the wrong volume returns no data" "the cataloged data set was read"
	else
		pass "GET on the wrong volume returns no data"
	fi

	vcall -X PUT -H "Content-Type: application/octet-stream" \
		--data-binary $'VOLUME PREFIX WRITE TEST\n' \
		"${BASE_URL}/zosmf/restfiles/ds/${WP}/${TEST_SEQ}"
	assert_not_on_volume "PUT dataset on the wrong volume" 13

	vcall "${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}"
	if echo "$VBODY" | grep -q "VOLUME PREFIX WRITE TEST"; then
		fail "PUT on the wrong volume writes nothing" "the refused PUT reached ${TEST_SEQ}"
	else
		pass "PUT on the wrong volume writes nothing"
	fi

	vcall -X DELETE "${BASE_URL}/zosmf/restfiles/ds/${WP}/${TEST_SEQ}"
	assert_not_on_volume "DELETE dataset on the wrong volume" 13
	vcall "${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}"
	assert_http_status "200" "$VCODE" "DELETE on the wrong volume deletes nothing"

	vcall "${BASE_URL}/zosmf/restfiles/ds/${WP}/${TEST_PDS}/member"
	assert_not_on_volume "member list on the wrong volume" 13

	vcall "${BASE_URL}/zosmf/restfiles/ds/${WP}/${TEST_PDS}(VOLBASE)"
	assert_not_on_volume "GET member on the wrong volume" 13

	vcall -X PUT -H "Content-Type: application/octet-stream" \
		--data-binary $'VOLUME PREFIX WRITE TEST\n' \
		"${BASE_URL}/zosmf/restfiles/ds/${WP}/${TEST_PDS}(VOLMBR)"
	assert_not_on_volume "PUT member on the wrong volume" 13
	vcall "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(VOLMBR)"
	assert_http_status "404" "$VCODE" "PUT member on the wrong volume creates no member"

	vcall -X DELETE "${BASE_URL}/zosmf/restfiles/ds/${WP}/${TEST_PDS}(VOLBASE)"
	assert_not_on_volume "DELETE member on the wrong volume" 13
	vcall "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(VOLBASE)"
	assert_http_status "200" "$VCODE" "DELETE member on the wrong volume deletes nothing"

	# -- not cataloged: the answer of the route without a volume, whatever
	# the volume (the reference does the same, measured) --
	vcall "${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.NOSUCH"
	NOVOLCODE="$VCODE"; NOVOLBODY="$VBODY"
	assert_http_status "404" "$NOVOLCODE" "GET an uncataloged name without a volume"
	vcall "${BASE_URL}/zosmf/restfiles/ds/${VP}/${MVSMF_USER}.CURL.NOSUCH"
	assert_not_cataloged "GET an uncataloged name by volume"
	if [ "$NOVOLBODY" = "$VBODY" ]; then
		pass "GET an uncataloged name by volume: same body as without a volume"
	else
		fail "GET an uncataloged name by volume: same body as without a volume" "without: $NOVOLBODY / with: $VBODY"
	fi
	vcall "${BASE_URL}/zosmf/restfiles/ds/${WP}/${MVSMF_USER}.CURL.NOSUCH"
	assert_not_cataloged "GET an uncataloged name by another volume"

	vcall -X PUT -H "Content-Type: application/octet-stream" \
		--data-binary $'VOLUME PREFIX WRITE TEST\n' \
		"${BASE_URL}/zosmf/restfiles/ds/${VP}/${MVSMF_USER}.CURL.NOSUCH"
	assert_not_cataloged "PUT an uncataloged name by volume"
	vcall "${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.NOSUCH"
	assert_http_status "404" "$VCODE" "PUT by volume creates no data set"

	vcall "${BASE_URL}/zosmf/restfiles/ds/${VP}/${MVSMF_USER}.CURL.NOSUCH/member"
	assert_not_cataloged "member list of an uncataloged name by volume"

	# -- a malformed volume serial is a client error, not a guess --
	vcall "${BASE_URL}/zosmf/restfiles/ds/-(TOOLONG1)/${TEST_SEQ}"
	assert_http_status "400" "$VCODE" "a volume serial over six characters"
	vcall "${BASE_URL}/zosmf/restfiles/ds/-(BAD.VL)/${TEST_SEQ}"
	assert_http_status "400" "$VCODE" "a volume serial with a period"

	# -- the right volume writes and deletes --
	vcall -X PUT -H "Content-Type: application/octet-stream" \
		--data-binary $'VOLUME PREFIX WRITE TEST\n' \
		"${BASE_URL}/zosmf/restfiles/ds/${VP}/${TEST_SEQ}"
	assert_http_status "204" "$VCODE" "PUT dataset on its volume"
	vcall "${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}"
	if echo "$VBODY" | grep -q "VOLUME PREFIX WRITE TEST"; then
		pass "PUT on its volume wrote the data"
	else
		fail "PUT on its volume wrote the data" "got: $VBODY"
	fi
	# the later sections read the original content back
	curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/octet-stream" \
		--data-binary $'LINE 1 TEST DATA\nLINE 2 TEST DATA\nLINE 3 TEST DATA\n' \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}"

	vcall "${BASE_URL}/zosmf/restfiles/ds/${PP}/${TEST_PDS}/member"
	assert_http_status "200" "$VCODE" "member list on its volume"
	assert_json_field_exists "$VBODY" '.items' "member list on its volume has items"

	vcall "${BASE_URL}/zosmf/restfiles/ds/${PP}/${TEST_PDS}(VOLBASE)"
	assert_http_status "200" "$VCODE" "GET member on its volume"

	vcall -X PUT -H "Content-Type: application/octet-stream" \
		--data-binary $'VOLUME PREFIX WRITE TEST\n' \
		"${BASE_URL}/zosmf/restfiles/ds/${PP}/${TEST_PDS}(VOLMBR)"
	assert_http_status "204" "$VCODE" "PUT member on its volume"
	vcall "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(VOLMBR)"
	assert_http_status "200" "$VCODE" "PUT member on its volume created the member"

	vcall -X DELETE "${BASE_URL}/zosmf/restfiles/ds/${PP}/${TEST_PDS}(VOLMBR)"
	assert_http_status "204" "$VCODE" "DELETE member on its volume"
	vcall "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(VOLMBR)"
	assert_http_status "404" "$VCODE" "DELETE member on its volume removed the member"
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(VOLBASE)"

	# DELETE dataset on its volume: a data set of its own, so the sections
	# below keep theirs
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${VOLDEL}"
	vcall -X POST -H "Content-Type: application/json" \
		-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1}' \
		"${BASE_URL}/zosmf/restfiles/ds/${VOLDEL}"
	assert_http_status "201" "$VCODE" "create the data set for the volume delete"
	vcall "${BASE_URL}/zosmf/restfiles/ds?dslevel=${VOLDEL}"
	DELVOL=$(echo "$VBODY" | jq -r --arg dsn "$VOLDEL" '.items[] | select(.dsname == $dsn) | .vol // empty' 2>/dev/null) || DELVOL=""
	if [ -n "$DELVOL" ]; then
		vcall -X DELETE "${BASE_URL}/zosmf/restfiles/ds/-(${DELVOL})/${VOLDEL}"
		assert_http_status "204" "$VCODE" "DELETE dataset on its volume"
		vcall "${BASE_URL}/zosmf/restfiles/ds/${VOLDEL}"
		assert_http_status "404" "$VCODE" "DELETE on its volume removed the data set"
	else
		fail "DELETE dataset on its volume" "the listing reported no volume for ${VOLDEL}"
		curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${VOLDEL}"
	fi
else
	fail "volume prefix routes" "the listing reported no volume for ${TEST_SEQ} -- the value comes from the API under test"
fi

# --- Delete sequential dataset ---
echo ""
echo "--- Delete Sequential Dataset ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}")
assert_http_status "204" "$HTTP_CODE" "delete sequential dataset"

# --- Delete non-existent dataset ---
echo ""
echo "--- Delete Dataset: not found ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}")
assert_http_status "404" "$HTTP_CODE" "delete non-existent dataset"

# --- Write PDS member ---
echo ""
echo "--- Write PDS Member ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary $'MEMBER TEST LINE 1\nMEMBER TEST LINE 2\n' \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TESTMBR)")
assert_http_status "204" "$HTTP_CODE" "write PDS member"

# --- List PDS members ---
echo ""
echo "--- List PDS Members ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "list PDS members"
assert_json_field_exists "$CONTENT" '.items[0].member' "member list has member field"
assert_json_field_absent "$CONTENT" 'has("moreRows")' \
	"member list: no moreRows when complete"

# Names come back as z/OSMF reports them, without the directory's blank padding
# (#154). A padded name makes a client build "dsn(member )" for the follow-up
# request. Every other member assertion below compares the exact string, so this
# is checked once here for the directory as a whole.
if echo "$CONTENT" | jq -e '[.items[].member] | length > 0 and all(test("^[^ ]+$"))' \
	>/dev/null 2>&1; then
	pass "member names are returned unpadded"
else
	fail "member names are returned unpadded" \
		"got: $(echo "$CONTENT" | jq -c '[.items[].member]' 2>/dev/null)"
fi

# --- List PDS members (start=) ---
#
# start= was accepted and ignored, so Zowe Explorer could never page past the
# first X-IBM-Max-Items members of a directory (#232).
#
# The names below pin the collating order down. A PDS directory is stored in
# EBCDIC order, where 'F' (0xC6) sorts BEFORE '0' (0xF0) -- in ASCII it is the
# other way round. The directory therefore reads
#
#     MBRA, MBRB, MBRC, MBRF1, MBR03, TESTMBR
#
# and a start=MBR03 compared in ASCII would wrongly keep MBRF1 in the answer.
echo ""
echo "--- List PDS Members (start=, issue #232) ---"

for M in MBRA MBRB MBRC MBRF1 MBR03; do
	curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/octet-stream" \
		--data-binary "MEMBER ${M}" \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(${M})"
done

LIST=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?start=MBRC" |
	jq -r '.items[].member' 2>/dev/null)

if [ "$(echo "$LIST" | head -1)" = "MBRC" ] &&
   ! echo "$LIST" | grep -qxE 'MBRA|MBRB'; then
	pass "start=MBRC begins at MBRC and drops the earlier members"
else
	fail "start=MBRC begins at MBRC and drops the earlier members" \
		"got: $(echo "$LIST" | tr '\n' ' ')"
fi

LIST=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?start=MBR03" |
	jq -r '.items[].member' 2>/dev/null)

if [ "$(echo "$LIST" | head -1)" = "MBR03" ] && ! echo "$LIST" | grep -qx 'MBRF1'; then
	pass "start=MBR03 skips MBRF1 (EBCDIC collating order)"
else
	fail "start=MBR03 skips MBRF1 (EBCDIC collating order)" \
		"got: $(echo "$LIST" | tr '\n' ' ') -- an ASCII compare keeps MBRF1"
fi

# the skipped members must not eat the page budget: with the skip applied
# after the cap this returns zero items and moreRows true
BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" -H 'X-IBM-Max-Items: 2' \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?start=MBRC")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
LIST=$(echo "$CONTENT" | jq -r '.items[].member' 2>/dev/null)

if [ "$HTTP_CODE" = "200" ] &&
   [ "$(echo "$CONTENT" | jq -r '.returnedRows' 2>/dev/null)" = "2" ] &&
   [ "$(echo "$LIST" | head -1)" = "MBRC" ] &&
   [ "$(echo "$LIST" | sed -n 2p)" = "MBRF1" ] &&
   [ "$(echo "$CONTENT" | jq -r '.moreRows' 2>/dev/null)" = "true" ]; then
	pass "start=MBRC with max-items=2 returns MBRC,MBRF1 and moreRows=true"
else
	fail "start=MBRC with max-items=2 returns MBRC,MBRF1 and moreRows=true" \
		"got HTTP $HTTP_CODE rows=$(echo "$CONTENT" | jq -r '.returnedRows' 2>/dev/null) items='$(echo "$LIST" | tr '\n' ' ')' moreRows=$(echo "$CONTENT" | jq -r '.moreRows' 2>/dev/null)"
fi

# the listing no longer pads the names it returns (#154), but a client holding
# an older list -- or padding a name itself -- still sends the blanks, and
# start= has to keep tolerating them
LIST=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?start=MBRC%20%20%20%20" |
	jq -r '.items[].member' 2>/dev/null)

if [ "$(echo "$LIST" | head -1)" = "MBRC" ]; then
	pass "start= tolerates a blank-padded member name"
else
	fail "start= tolerates a blank-padded member name" \
		"got: $(echo "$LIST" | tr '\n' ' ')"
fi

CONTENT=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?start=ZZZZZZZZ")
if [ "$(echo "$CONTENT" | jq -r '.returnedRows' 2>/dev/null)" = "0" ]; then
	pass "start= beyond the last member returns an empty page"
else
	fail "start= beyond the last member returns an empty page" \
		"returnedRows=$(echo "$CONTENT" | jq -r '.returnedRows' 2>/dev/null)"
fi
assert_json_field_absent "$CONTENT" 'has("moreRows")' \
	"start= beyond the last member: no moreRows"

# --- List PDS members (pattern=) ---
#
# pattern= was accepted and ignored, so a filtered member view silently showed
# the whole directory (#236). '*' matches any run of characters, '%' exactly
# one -- and '%' has to be sent percent-encoded as %25, or the URL parser eats
# it as an escape.
#
# The directory at this point is MBRA, MBRB, MBRC, MBRF1, MBR03, TESTMBR.
echo ""
echo "--- List PDS Members (pattern=, issue #236) ---"

pattern_list() {
	curl -s -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?pattern=$1" |
		jq -r '.items[].member' 2>/dev/null | tr '\n' ' ' |
		sed 's/ *$//'
}

assert_pattern() {
	local got
	got=$(pattern_list "$1")
	if [ "$got" = "$2" ]; then
		pass "pattern=$1 -> $2"
	else
		fail "pattern=$1 -> $2" "got '$got'"
	fi
}

assert_pattern 'MBR*'  'MBRA MBRB MBRC MBRF1 MBR03'
assert_pattern 'MBR%25' 'MBRA MBRB MBRC'
assert_pattern '*MBR*' 'MBRA MBRB MBRC MBRF1 MBR03 TESTMBR'
assert_pattern 'MBRC'  'MBRC'
assert_pattern 'NOSUCH*' ''

# a filtered-out member must not consume a slot of the page
BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" -H 'X-IBM-Max-Items: 2' \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?pattern=MBR%25")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
LIST=$(echo "$CONTENT" | jq -r '.items[].member' 2>/dev/null |
	tr '\n' ' ' | sed 's/ *$//')

if [ "$HTTP_CODE" = "200" ] && [ "$LIST" = "MBRA MBRB" ] &&
   [ "$(echo "$CONTENT" | jq -r '.returnedRows' 2>/dev/null)" = "2" ] &&
   [ "$(echo "$CONTENT" | jq -r '.moreRows' 2>/dev/null)" = "true" ]; then
	pass "pattern= with max-items=2 fills the page with matches only"
else
	fail "pattern= with max-items=2 fills the page with matches only" \
		"got HTTP $HTTP_CODE items='$LIST' moreRows=$(echo "$CONTENT" | jq -r '.moreRows' 2>/dev/null)"
fi

# A page that is exactly full is not truncated. The walk looks one match past
# the page to tell those two apart, and a walk bounded at the page instead
# cannot: it returns the limit either way, and every directory whose member
# count equals the limit would report moreRows true (#274). The limit is read
# off an unlimited listing rather than hardcoded, so adding members above does
# not quietly turn this into the truncated case again.
# MEMBER_COUNT, not TOTAL: TOTAL is the suite's own test counter, and assigning
# to it here reset the run tally mid-suite -- which is why the summary line read
# "188 passed, 0 failed, 2 skipped (141 total)".
MEMBER_COUNT=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member" |
	jq -r '.returnedRows' 2>/dev/null)
BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" -H "X-IBM-Max-Items: ${MEMBER_COUNT}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')

if [ "$HTTP_CODE" = "200" ] &&
   [ "$(echo "$CONTENT" | jq -r '.returnedRows' 2>/dev/null)" = "$MEMBER_COUNT" ]; then
	pass "max-items equal to the member count returns every member"
else
	fail "max-items equal to the member count returns every member" \
		"got HTTP $HTTP_CODE rows=$(echo "$CONTENT" | jq -r '.returnedRows' 2>/dev/null) of $MEMBER_COUNT"
fi
assert_json_field_absent "$CONTENT" 'has("moreRows")' \
	"max-items equal to the member count: no moreRows"

# an over-long pattern is rejected, not quietly cut down to size: a truncated
# pattern selects a different set of members, and answering 200 with that list
# is a wrong answer rather than an error
LONG_PATTERN=$(printf 'A%.0s' $(seq 1 60))
HTTP_CODE=$(curl -s -o /tmp/curl_ds_pat.json -w '%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?pattern=${LONG_PATTERN}")
assert_http_status "400" "$HTTP_CODE" "over-long pattern is rejected"
assert_json_field "$(cat /tmp/curl_ds_pat.json)" '.reason' "9" \
	"over-long pattern: reason 9 (pattern too long)"

# pattern= and start= have to compose -- Zowe pages a filtered list
LIST=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?start=MBRB&pattern=MBR%25" |
	jq -r '.items[].member' 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')

if [ "$LIST" = "MBRB MBRC" ]; then
	pass "start= and pattern= compose"
else
	fail "start= and pattern= compose" "got '$LIST' (expected 'MBRB MBRC')"
fi

# --- List PDS members (over-long start=, issue #240) ---
#
# A start= value longer than eight characters is cut to eight. It used to be
# applied as if the client had asked for that prefix, so a member named exactly
# the prefix -- which sorts BEFORE the value the client sent -- came back in the
# page. The prefix now starts the page exclusively.
#
# The directory here is MBRA, MBRB, MBRC, MBRCXXXX, MBRF1, MBR03, TESTMBR, in
# EBCDIC order: MBRC pads with blanks and 0x40 sorts below 'X'.
echo ""
echo "--- List PDS Members (over-long start=, issue #240) ---"

curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary "MEMBER MBRCXXXX" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(MBRCXXXX)"

# eight characters still fit, so start= keeps naming the first member of the page
LIST=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?start=MBRCXXXX" |
	jq -r '.items[].member' 2>/dev/null)

if [ "$(echo "$LIST" | head -1)" = "MBRCXXXX" ]; then
	pass "start=MBRCXXXX (8 chars) is inclusive"
else
	fail "start=MBRCXXXX (8 chars) is inclusive" \
		"got: $(echo "$LIST" | tr '\n' ' ')"
fi

# nine characters do not: MBRCXXXX sorts before MBRCXXXXY and must be dropped
LIST=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member?start=MBRCXXXXY" |
	jq -r '.items[].member' 2>/dev/null)

if [ "$(echo "$LIST" | head -1)" = "MBRF1" ] &&
   ! echo "$LIST" | grep -qx 'MBRCXXXX'; then
	pass "start=MBRCXXXXY (9 chars) starts after the truncated prefix"
else
	fail "start=MBRCXXXXY (9 chars) starts after the truncated prefix" \
		"got: $(echo "$LIST" | tr '\n' ' ') -- a truncated start= must not readmit the prefix"
fi

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(MBRCXXXX)"

for M in MBRA MBRB MBRC MBRF1 MBR03; do
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(${M})"
done

# --- List members: a large directory must not take the server down (#212) ---
# memberListHandler used to build the whole member array in storage via
# __listpd(). On SYS1.SMPCDS (~23000 members) that exhausts the region and
# abends S878, and because the abend unwinds before __freepd() the storage is
# never returned -- httpd can then no longer load MVSMF and EVERY endpoint
# answers S80A until it is restarted. One request was enough.
#
# So this case asserts two things: the request itself succeeds, and the server
# is still alive afterwards. The second assertion is the one that matters.
echo ""
echo "--- List PDS Members: large directory (issue #212) ---"

BIG_PDS="${BIG_PDS:-SYS1.SMPCDS}"

HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' -m 180 -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${BIG_PDS}/member")

if [ "$HTTP_CODE" = "404" ]; then
	skip "large member list (${BIG_PDS} not on this system)"
	skip "large member list: X-IBM-Max-Items (${BIG_PDS} not on this system)"
	skip "server survives a large member list (${BIG_PDS} not on this system)"
else
	assert_http_status "200" "$HTTP_CODE" "list members of ${BIG_PDS}"

	# Member names are not guaranteed to be printable -- the SMP/E keys in
	# SYS1.SMPCDS are binary. Emitted raw they produce control characters
	# inside a JSON string, which no parser accepts, so the response has to
	# survive an actual parse and not merely arrive with status 200.
	if curl -s -m 180 -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${BIG_PDS}/member" | jq -e . >/dev/null 2>&1; then
		pass "${BIG_PDS} member list is valid JSON (binary names escaped)"
	else
		fail "${BIG_PDS} member list is valid JSON" \
			"jq rejected the response -- unescaped bytes in a member name"
	fi

	# The cap is asserted here rather than against TEST_PDS: that one holds a
	# single member, so max-items=1 and no cap at all produce byte-identical
	# output and the assertion would pass either way. Against a directory with
	# thousands of entries the cap is the only thing that can produce 10 rows,
	# and moreRows must then be true.
	BODY=$(curl -s -w '\n%{http_code}' -m 180 -K "$MVSMF_CURLRC" -H 'X-IBM-Max-Items: 10' \
		"${BASE_URL}/zosmf/restfiles/ds/${BIG_PDS}/member")
	HTTP_CODE=$(echo "$BODY" | tail -1)
	CONTENT=$(echo "$BODY" | sed '$d')

	if [ "$HTTP_CODE" = "200" ] &&
	   [ "$(echo "$CONTENT" | jq -r '.returnedRows')" = "10" ] &&
	   [ "$(echo "$CONTENT" | jq -r '.items | length')" = "10" ] &&
	   [ "$(echo "$CONTENT" | jq -r '.moreRows')" = "true" ]; then
		pass "max-items=10 on ${BIG_PDS}: 10 rows and moreRows=true"
	else
		fail "max-items=10 on ${BIG_PDS}" \
			"got HTTP $HTTP_CODE returnedRows=$(echo "$CONTENT" | jq -r '.returnedRows') moreRows=$(echo "$CONTENT" | jq -r '.moreRows')"
	fi

	# This is where a large directory shows whether the walk still stops one
	# match past the page: with start= applied first it must return the first
	# 10 members behind the key and give up there, not read 23000 entries.
	# A timeout here is the regression.
	START=$(date +%s)
	BODY=$(curl -s -w '\n%{http_code}' -m 180 -K "$MVSMF_CURLRC" -H 'X-IBM-Max-Items: 10' \
		"${BASE_URL}/zosmf/restfiles/ds/${BIG_PDS}/member?start=A")
	ELAPSED=$(( $(date +%s) - START ))
	HTTP_CODE=$(echo "$BODY" | tail -1)
	CONTENT=$(echo "$BODY" | sed '$d')

	if [ "$HTTP_CODE" = "200" ] &&
	   [ "$(echo "$CONTENT" | jq -r '.returnedRows')" = "10" ]; then
		pass "max-items=10 with start= on ${BIG_PDS} (${ELAPSED}s)"
	else
		fail "max-items=10 with start= on ${BIG_PDS}" \
			"got HTTP $HTTP_CODE returnedRows=$(echo "$CONTENT" | jq -r '.returnedRows') after ${ELAPSED}s"
	fi

	# the regression: is MVSMF still loadable at all?
	AFTER=$(curl -s -m 20 -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/info")
	case "$AFTER" in
		*S80A*|"")
			fail "server survives a large member list" \
				"MVSMF no longer loads after ${BIG_PDS} -- httpd needs a restart"
			;;
		*)
			pass "server still serves requests after listing ${BIG_PDS}"
			;;
	esac
fi

# --- List members: the target must actually be a PDS (issue #193) ---
# __listpd() reads the directory with BPAM and abends S001 on a sequential
# data set, so this used to be answered by the router's abend recovery. A
# data set that is not cataloged at all used to come back as an empty 200,
# which reads as "this PDS has no members".
echo ""
echo "--- List PDS Members: wrong or missing target (issue #193) ---"

LIST_SEQ="${MVSMF_USER}.CURL.LISTSEQ"
curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${LIST_SEQ}" >/dev/null 2>&1 || true
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" -H "Content-Type: application/json" \
	-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":800,"alcunit":"TRK","primary":1}' \
	"${BASE_URL}/zosmf/restfiles/ds/${LIST_SEQ}")

if [ "$HTTP_CODE" = "201" ]; then
	BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${LIST_SEQ}/member")
	HTTP_CODE=$(echo "$BODY" | tail -1)
	CONTENT=$(echo "$BODY" | sed '$d')
	assert_http_status "400" "$HTTP_CODE" "list members of a sequential dataset"
	if echo "$CONTENT" | grep -q "abend"; then
		fail "list members of a sequential dataset must not abend" "abend recovery response"
	else
		pass "list members of a sequential dataset does not abend"
	fi
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${LIST_SEQ}" >/dev/null 2>&1 || true
else
	fail "list members of a sequential dataset" "could not create ${LIST_SEQ} (HTTP ${HTTP_CODE})"
fi

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.NOSUCH.LISTPDS/member")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "404" "$HTTP_CODE" "list members of a missing dataset"
assert_json_field "$CONTENT" '.reason' "4" "missing dataset: reason 4 (dataset not found)"

# --- Read PDS member ---
echo ""
echo "--- Read PDS Member ---"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TESTMBR)")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "read PDS member"

if echo "$CONTENT" | grep -q "MEMBER TEST LINE 1"; then
	pass "member content matches"
else
	fail "member content matches" "expected 'MEMBER TEST LINE 1' in output"
fi

# --- Rename PDS member ---
echo ""
echo "--- Rename PDS Member ---"

# rename TESTMBR -> TESTMBR2 (z/OSMF control request)
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${TEST_PDS}\",\"member\":\"TESTMBR\"}}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TESTMBR2)")
assert_http_status "204" "$HTTP_CODE" "rename PDS member TESTMBR -> TESTMBR2"

# new member is readable and keeps the original content
BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TESTMBR2)")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "read renamed member TESTMBR2"
if echo "$CONTENT" | grep -q "MEMBER TEST LINE 1"; then
	pass "renamed member content preserved"
else
	fail "renamed member content preserved" "expected 'MEMBER TEST LINE 1' in output"
fi

# old member no longer exists
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TESTMBR)")
assert_http_status "404" "$HTTP_CODE" "old member TESTMBR is gone after rename"

# rename a non-existent member -> 404
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${TEST_PDS}\",\"member\":\"NOSUCH\"}}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(WHATEVER)")
assert_http_status "404" "$HTTP_CODE" "rename non-existent member returns 404"

# rename back so the remaining tests operate on TESTMBR
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${TEST_PDS}\",\"member\":\"TESTMBR2\"}}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TESTMBR)")
assert_http_status "204" "$HTTP_CODE" "rename PDS member TESTMBR2 -> TESTMBR (restore)"

# --- Delete PDS member ---
echo ""
echo "--- Delete PDS Member ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TESTMBR)")
assert_http_status "204" "$HTTP_CODE" "delete PDS member"

# --- Delete PDS member: not found ---
echo ""
echo "--- Delete PDS Member: not found ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TESTMBR)")
assert_http_status "404" "$HTTP_CODE" "delete non-existent member"

# --- Open failures: 404 vs 500 (Issue #191) ---
# fopen() only reports NULL, so every failed open used to be an I/O error 500 —
# a member that is simply not there was indistinguishable from a broken server,
# and 500 invites a retry that can never succeed.
echo ""
echo "--- Open failures: not found must be 404, not 500 (issue #191) ---"

# missing sequential dataset
RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.NOSUCH.SEQDS")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')
assert_http_status "404" "$HTTP_CODE" "read missing sequential dataset"
assert_json_field "$BODY" '.reason' "4" "missing dataset: reason 4 (dataset not found)"

# missing member of a dataset that does exist
RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(NOSUCHMB)")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')
assert_http_status "404" "$HTTP_CODE" "read missing member of an existing PDS"
assert_json_field "$BODY" '.reason' "5" "missing member: reason 5 (member not found)"

# member of a dataset that does not exist — the dataset is the reason, not the member
RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.NOSUCH.PDS(M1)")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | sed '$d')
assert_http_status "404" "$HTTP_CODE" "read member of a missing PDS"
assert_json_field "$BODY" '.reason' "4" "member of missing PDS: reason 4 (dataset not found)"

# asking for a member of a data set that is not partitioned. __listpd() reads
# the directory with BPAM and abends S001 on a sequential data set, so this
# used to come back as the router's abend-recovery 500.
# Self-contained: TEST_SEQ has already been deleted by the delete tests at
# this point, and a missing data set would answer 404 instead of 400.
PROBE_SEQ="${MVSMF_USER}.CURL.NOTPDS"
curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${PROBE_SEQ}" >/dev/null 2>&1 || true
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" -H "Content-Type: application/json" \
	-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":800,"alcunit":"TRK","primary":1}' \
	"${BASE_URL}/zosmf/restfiles/ds/${PROBE_SEQ}")

if [ "$HTTP_CODE" = "201" ]; then
	RESP=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${PROBE_SEQ}(M1)")
	HTTP_CODE=$(echo "$RESP" | tail -1)
	BODY=$(echo "$RESP" | sed '$d')
	assert_http_status "400" "$HTTP_CODE" "read a member of a sequential dataset"
	if echo "$BODY" | grep -q "abend"; then
		fail "member of sequential dataset must not abend" "abend recovery response"
	else
		pass "member of sequential dataset does not abend"
	fi
	curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${PROBE_SEQ}" >/dev/null 2>&1 || true
else
	fail "member of a sequential dataset" "could not create ${PROBE_SEQ} (HTTP ${HTTP_CODE})"
fi

# writing into a dataset that does not exist. fopen("w") auto-allocates an
# unknown name with the wrong DCB, so this used to answer 500 *and* leave a
# RECFM=V sequential data set behind (same defect as issue #65 on the
# sequential path). Assert both the status and that nothing was created.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary $'X\n' \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.NOSUCH.PDS(M1)")
assert_http_status "404" "$HTTP_CODE" "write member into a missing PDS"

LOCBODY=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/test?fn=locate&dsn=${MVSMF_USER}.NOSUCH.PDS")
if echo "$LOCBODY" | grep -q '"rc": 0'; then
	fail "failed member write must not create the dataset" "${MVSMF_USER}.NOSUCH.PDS now exists"
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.NOSUCH.PDS"
else
	pass "failed member write did not create the dataset"
fi

# ... but a member that does not exist YET is a create, not an error. This is
# the regression guard for the write path: it must not inherit the read path's
# member check, or creating a member would start answering 404.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary $'NEW MEMBER\n' \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(NEWMBR)")
assert_http_status "204" "$HTTP_CODE" "create a new member in an existing PDS"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(NEWMBR)")
assert_http_status "204" "$HTTP_CODE" "delete the member just created"

# --- Long DSN(member) name validation (Issue #133) ---
# DSN <=44 and member <=8 are individually valid even when combined they exceed 44.
# A 36-char DSN + 8-char member = 36+1+8+1=46 chars qualified: previously false 400, now passes guard.
echo ""
echo "--- Long DSN(member): individually valid names, combined >44 chars ---"

# GET: long qualified name — validation passes, 404 because dataset doesn't exist on this system
LONGDSN="IBMUSER.REXX370.V1R0M0D.REF.LINKLIB"  # 36 chars — valid MVS DSN
LONGMBR="IRXTSPRM"                               # 8 chars  — valid MVS member
BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${LONGDSN}(${LONGMBR})")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
if [ "$HTTP_CODE" = "400" ] && echo "$CONTENT" | grep -q "too long"; then
	fail "long DSN(member) GET passes validation" "server still rejects valid name with 400 'too long' — guard not fixed"
else
	pass "long DSN(member) GET passes validation (got HTTP $HTTP_CODE, not false 400)"
fi

# DELETE: same long name — validation passes, 404 because dataset doesn't exist
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${LONGDSN}(${LONGMBR})")
if [ "$HTTP_CODE" = "400" ]; then
	BODY2=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${LONGDSN}(${LONGMBR})")
	if echo "$BODY2" | grep -q "too long"; then
		fail "long DSN(member) DELETE passes validation" "server still rejects valid name with 400 'too long'"
	else
		pass "long DSN(member) DELETE passes validation (got HTTP $HTTP_CODE)"
	fi
else
	pass "long DSN(member) DELETE passes validation (got HTTP $HTTP_CODE, not false 400)"
fi

# GET: dsname > 44 chars — must still return 400 "too long" (dsname itself is invalid)
# IBMUSER.REXX370.V1R0M0D.REF.LINKLIB.EXTRAS.XX = 45 chars (7+1+7+1+7+1+3+1+7+1+6+1+2)
TOOLONG_DSN="IBMUSER.REXX370.V1R0M0D.REF.LINKLIB.EXTRAS.XX"  # 45 chars
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TOOLONG_DSN}(TESTMBR)")
assert_http_status "400" "$HTTP_CODE" "GET with dsname >44 chars returns 400"

# GET: member > 8 chars — must return 400 "too long" (member name itself is invalid)
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TOOLONGMEMBER)")
assert_http_status "400" "$HTTP_CODE" "GET with member >8 chars returns 400"

# --- Name alphabet validation (#541) ---
# A name may be the right length and still hold a character an MVS data set or
# member name cannot. That is refused with 400.
echo ""
echo "--- Name alphabet validation (#541) ---"

BAD_DSN="${MVSMF_USER}.CURL:BAD"
BAD_MEMBER="BAD-MEM"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${BAD_DSN}")
assert_http_status "400" "$HTTP_CODE" "GET dataset-name with a colon returns 400"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(${BAD_MEMBER})")
assert_http_status "400" "$HTTP_CODE" "GET member with a hyphen returns 400"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" -H "Content-Type: application/octet-stream" \
	--data-binary $'x\n' \
	"${BASE_URL}/zosmf/restfiles/ds/${BAD_DSN}")
assert_http_status "400" "$HTTP_CODE" "PUT dataset-name with a colon returns 400"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${BAD_DSN}")
assert_http_status "400" "$HTTP_CODE" "DELETE dataset-name with a colon returns 400"

# self-contained: the target must not already exist, or "already exists"
# would mask whatever the like= check answers
curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}.LIKEBAD" >/dev/null 2>&1 || true
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" -H "Content-Type: application/json" \
	-d "{\"like\":\"${BAD_DSN}\"}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}.LIKEBAD")
assert_http_status "400" "$HTTP_CODE" "create with a bad-character like= returns 400"

# Rename control body: the OLD name (from-dataset.dsn) is checked too, not
# just the URL (new) name.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" -H "Content-Type: application/json" \
	-d "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${BAD_DSN}\"}}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ2}")
assert_http_status "400" "$HTTP_CODE" "rename from a bad-character source name returns 400"

# --- Rename sequential dataset ---
echo ""
echo "--- Rename Sequential Dataset ---"

# self-contained: fresh source + clean target
curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}"  >/dev/null 2>&1 || true
curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ2}" >/dev/null 2>&1 || true

CREATE_BODY='{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":800,"alcunit":"TRK","primary":1}'
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" -H "Content-Type: application/json" \
	-d "$CREATE_BODY" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}")

if [ "$HTTP_CODE" = "201" ]; then
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
		-X PUT -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: text" \
		--data-binary 'RENAMED CONTENT' \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}")
	assert_http_status "204" "$HTTP_CODE" "write the rename source"

	# rename TEST_SEQ -> TEST_SEQ2 (z/OSMF control request)
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
		-X PUT -K "$MVSMF_CURLRC" -H "Content-Type: application/json" \
		--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${TEST_SEQ}\"}}" \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ2}")
	assert_http_status "204" "$HTTP_CODE" "rename sequential dataset TESTSEQ -> TESTSEQ2"

	# the new name is cataloged
	BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds?dslevel=${TEST_SEQ2}")
	HTTP_CODE=$(echo "$BODY" | tail -1)
	CONTENT=$(echo "$BODY" | sed '$d')
	assert_http_status "200" "$HTTP_CODE" "list renamed dataset"
	assert_json_field "$CONTENT" '.items[0].dsname' "$TEST_SEQ2" "renamed dataset present in catalog"

	# and it opens under it: a 204 alone does not say that (#667)
	assert_ds_content "$MVSMF_CURLRC" "$TEST_SEQ2" "RENAMED CONTENT" \
		"renamed dataset reads back under its new name"

	# rename a non-existent source -> 404
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
		-X PUT -K "$MVSMF_CURLRC" -H "Content-Type: application/json" \
		--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${TEST_SEQ}.NOPE\"}}" \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ}.NOPE2")
	assert_http_status "404" "$HTTP_CODE" "rename non-existent dataset returns 404"
else
	fail "rename sequential dataset" "could not create the rename source"
fi

# =========================================================================
# Rename to a name of another catalog (issue #667)
#
# Where a data set can be renamed to such a name it has to be readable there;
# where it cannot, the request is refused and the old name stays readable.
# Neither used to hold: the answer was 204 and no name reached the data set.
#
# XCAT_HLQ must have no catalog alias, so that its names are in the master
# catalog, while the userids have one that leads to a user catalog -- as on
# MVS/CE and TK5. The administrator may update the master catalog; test2, an
# ordinary user, may not. test2's target is a temporary data set name: the one
# kind of name outside its own qualifier on which it has ALTER without a
# profile.
# =========================================================================

echo ""
echo "--- Rename to a Name of Another Catalog (issue #667) ---"

XCAT_HLQ="CURL667"

# create a data set and write one line into it: curlrc dsname text
make_ds() {
	curl -s -o /dev/null -X DELETE -K "$1" "${BASE_URL}/zosmf/restfiles/ds/$2"
	curl -s -o /dev/null -X POST -K "$1" -H "Content-Type: application/json" \
		-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":800,"alcunit":"TRK","primary":1}' \
		"${BASE_URL}/zosmf/restfiles/ds/$2"
	curl -s -o /dev/null -X PUT -K "$1" -H "X-IBM-Data-Type: text" \
		--data-binary "$3" "${BASE_URL}/zosmf/restfiles/ds/$2"
}

# rename: curlrc old new; prints the body and, on the last line, the status
rename_ds() {
	curl -s -w '\n%{http_code}' -X PUT -K "$1" -H "Content-Type: application/json" \
		--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"$2\"}}" \
		"${BASE_URL}/zosmf/restfiles/ds/$3"
}

# number of catalog entries of exactly this name
listed() {
	curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds?dslevel=$1" |
		jq -r --arg n "$1" '[.items[] | select(.dsname == $n)] | length'
}

# the administrator, from the user catalog to the master catalog
XOLD="${MVSMF_USER}.CURL.XCAT"
XNEW="${XCAT_HLQ}.CURL.XCAT"
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${XNEW}"
make_ds "$MVSMF_CURLRC" "$XOLD" "ANOTHER CATALOG"
RESP=$(rename_ds "$MVSMF_CURLRC" "$XOLD" "$XNEW")
assert_http_status "204" "${RESP##*$'\n'}" "xcat: administrator renames into the master catalog"
assert_ds_content "$MVSMF_CURLRC" "$XNEW" "ANOTHER CATALOG" "xcat: the new name reads back"
if [ "$(listed "$XNEW")" = "1" ]; then
	pass "xcat: the new name is listed"
else
	fail "xcat: the new name is listed" "not in the list of ${XNEW}"
fi

# a generation name cannot change the catalog: refused before anything changes
XGEN="${XCAT_HLQ}.CURL.G0001V00"
make_ds "$MVSMF_CURLRC" "$XOLD" "STAYS HERE"
RESP=$(rename_ds "$MVSMF_CURLRC" "$XOLD" "$XGEN")
assert_http_status "500" "${RESP##*$'\n'}" "xcat: a generation name in another catalog is refused"
assert_json_field "${RESP%$'\n'*}" '.reason' "8" "xcat: refused as a failed rename"
assert_json_field "${RESP%$'\n'*}" '.details[0]' \
	"The new name belongs to another catalog, and this data set cannot be moved there" \
	"xcat: the refusal says why"
assert_ds_content "$MVSMF_CURLRC" "$XOLD" "STAYS HERE" "xcat: the old name still reads"
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${XOLD}"
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${XNEW}"

if [ -z "${MVSMF_CURLRC2:-}" ]; then
	skip "xcat: needs a further user test2 in the mbt target"
else
	XOLD="${MVSMF_USER2}.CURL.XCAT"
	XSAME="${MVSMF_USER2}.CURL.XCAT2"
	XNEW="SYS00001.T000000.RA000.CURL667"
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${XNEW}"
	make_ds "$MVSMF_CURLRC2" "$XOLD" "OF THE SECOND USER"

	RESP=$(rename_ds "$MVSMF_CURLRC2" "$XOLD" "$XNEW")
	assert_http_status "500" "${RESP##*$'\n'}" \
		"xcat: a user who may not update the master catalog is refused"
	assert_json_field "${RESP%$'\n'*}" '.category' "4" "xcat: refused for authority"
	assert_json_field "${RESP%$'\n'*}" '.details[0]' \
		"The new name belongs to a catalog that you are not authorized to update" \
		"xcat: the refusal says which authority"
	# reading the old name needs the data set under it on the volume, too
	assert_ds_content "$MVSMF_CURLRC2" "$XOLD" "OF THE SECOND USER" \
		"xcat: the old name still reads"
	if [ "$(listed "$XOLD")" = "1" ] && [ "$(listed "$XNEW")" = "0" ]; then
		pass "xcat: only the old name is listed"
	else
		fail "xcat: only the old name is listed" "old or new entry is wrong"
	fi

	# the control: the same user, within one catalog
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC2" "${BASE_URL}/zosmf/restfiles/ds/${XSAME}"
	RESP=$(rename_ds "$MVSMF_CURLRC2" "$XOLD" "$XSAME")
	assert_http_status "204" "${RESP##*$'\n'}" "xcat: the same user renames within one catalog"
	assert_ds_content "$MVSMF_CURLRC2" "$XSAME" "OF THE SECOND USER" \
		"xcat: and reads it back"

	for ds in "$XOLD" "$XSAME" "$XNEW"; do
		curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${ds}"
	done
fi

# =========================================================================
# Records longer than 1024 bytes (issue #198)
#
# write_record() used to convert TEXT records through a fixed 1024-byte
# stack buffer while clamping the length to the data set's LRECL, and
# memberPutHandler bounded its binary reads by fp->lrecl into a 1024-byte
# stack array. Either one smashed the stack for LRECL > 1024 -- observed
# as S0C1 in the handler, answered as HTTP 500 by the ESTAE recovery.
# Both paths need an LRECL well above 1024 to be exercised at all.
# =========================================================================

echo ""
echo "--- Large LRECL: sequential write (issue #198) ---"

BIGLINE=$(awk 'BEGIN { s = ""; while (length(s) < 4000) s = s "X"; print substr(s, 1, 4000) }')

BODY='{"dsorg":"PS","recfm":"VB","lrecl":4004,"blksize":8000,"alcunit":"TRK","primary":5,"secondary":5}'
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "$BODY" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_BIG}")
assert_http_status "201" "$HTTP_CODE" "create VB dataset with LRECL 4004"

printf '%s\n%s\n%s\n' "$BIGLINE" "$BIGLINE" "$BIGLINE" > /tmp/curl_ds_big.txt
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary @/tmp/curl_ds_big.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_BIG}")
assert_http_status "204" "$HTTP_CODE" "write 4000-byte records (was S0C1)"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_BIG}")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "read back 4000-byte records"

LONGEST=$(echo "$CONTENT" | awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }')
if [ "$LONGEST" = "4000" ]; then
	pass "records survived at full length (longest=$LONGEST)"
else
	fail "records survived at full length" "expected longest line 4000, got $LONGEST"
fi

echo ""
echo "--- Large LRECL: binary member write (issue #198) ---"

BODY='{"dsorg":"PO","recfm":"FB","lrecl":4004,"blksize":8008,"alcunit":"TRK","primary":5,"secondary":5,"dirblk":5}'
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "$BODY" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_BIGPDS}")
assert_http_status "201" "$HTTP_CODE" "create PDS with LRECL 4004"

# Exactly two full 4004-byte records
awk 'BEGIN { s = ""; while (length(s) < 8008) s = s "B"; printf "%s", substr(s, 1, 8008) }' \
	> /tmp/curl_ds_big.bin
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	-H "X-IBM-Data-Type: binary" \
	--data-binary @/tmp/curl_ds_big.bin \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_BIGPDS}(BIGBIN)")
assert_http_status "204" "$HTTP_CODE" "write binary member with LRECL 4004 (was S0C1)"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /tmp/curl_ds_big_rt.bin \
	-K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: binary" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_BIGPDS}(BIGBIN)")
assert_http_status "200" "$HTTP_CODE" "read back binary member"

RT_SIZE=$(wc -c < /tmp/curl_ds_big_rt.bin | tr -d ' ')
if [ "$RT_SIZE" = "8008" ]; then
	pass "binary member round-trips at full size ($RT_SIZE bytes)"
else
	fail "binary member round-trips at full size" "expected 8008 bytes, got $RT_SIZE"
fi

rm -f /tmp/curl_ds_big.txt /tmp/curl_ds_big.bin /tmp/curl_ds_big_rt.bin

# =========================================================================
# Text record framing (issue #233)
#
# Two defects on the text write path, both reproducible with plain ASCII
# into the FB80 PDS above:
#
#   - a blank line produced a zero-length fwrite(), which libc370's fflush()
#     discards at its empty-buffer guard -- the record disappeared and the
#     upload still answered 204;
#   - the length guard ran before the byte was stored and counted the
#     terminator, so the usable line length was LRECL-2: 79 and 80 columns
#     were rejected as "Record too long".
#
# Record counts are checked through a BINARY read: it returns the stored
# records verbatim (80 bytes each), while the text read strips the padding
# and would hide a missing blank record.
# =========================================================================

echo ""
echo "--- Text framing: blank lines are records (issue #233) ---"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary $'ERSTE ZEILE\n\nDRITTE ZEILE\n' \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(BLANKT)")
assert_http_status "204" "$HTTP_CODE" "write member with a blank line"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /tmp/curl_ds_blank.bin \
	-K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: binary" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(BLANKT)")
assert_http_status "200" "$HTTP_CODE" "read back the member"

RT_SIZE=$(wc -c < /tmp/curl_ds_blank.bin | tr -d ' ')
if [ "$RT_SIZE" = "240" ]; then
	pass "three lines stored as three records ($RT_SIZE bytes)"
else
	fail "three lines stored as three records" \
		"expected 240 bytes (3 x 80), got $RT_SIZE"
fi

CONTENT=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(BLANKT)")
LINE2=$(echo "$CONTENT" | sed -n '2p')
if [ -z "$LINE2" ]; then
	pass "the blank line reads back as an empty line"
else
	fail "the blank line reads back as an empty line" "got '$LINE2'"
fi

echo ""
echo "--- Text framing: a full-width line fits (issue #233) ---"

# 77..80 columns into LRECL=80. 79 and 80 were rejected before the fix.
# Each width gets its own member and is read back on the spot -- writing them
# all to one member would only ever prove something about the last one.
# The line is uploaded from a file: the trailing newline is the byte the old
# guard tripped over, and a command substitution would strip it.
for COLS in 77 78 79 80; do
	awk -v n="$COLS" 'BEGIN { s = ""; while (length(s) < n) s = s "A"; print substr(s, 1, n) }' \
		> /tmp/curl_ds_wide.txt
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
		-X PUT -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/octet-stream" \
		--data-binary @/tmp/curl_ds_wide.txt \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(WIDE${COLS})")
	assert_http_status "204" "$HTTP_CODE" "write a ${COLS}-column line into LRECL=80"

	# Binary read: one stored record is exactly LRECL bytes, whatever the
	# line's own width, so this catches a line that was split in two.
	curl -s -o /tmp/curl_ds_wide.bin -K "$MVSMF_CURLRC" \
		-H "X-IBM-Data-Type: binary" \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(WIDE${COLS})"
	RT_SIZE=$(wc -c < /tmp/curl_ds_wide.bin | tr -d ' ')
	if [ "$RT_SIZE" = "80" ]; then
		pass "the ${COLS}-column line is one record ($RT_SIZE bytes)"
	else
		fail "the ${COLS}-column line is one record" \
			"expected 80 bytes, got $RT_SIZE"
	fi

	CONTENT=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(WIDE${COLS})")
	RT_COLS=$(echo "$CONTENT" | head -1 | tr -d '\r' | awk '{ print length($0) }')
	if [ "$RT_COLS" = "$COLS" ]; then
		pass "all ${COLS} columns survive the round trip"
	else
		fail "all ${COLS} columns survive the round trip" \
			"expected $COLS characters, got $RT_COLS"
	fi
done

echo ""
echo "--- Text framing: one column too many is truncated, not refused ---"

awk 'BEGIN { s = ""; while (length(s) < 81) s = s "A"; print substr(s, 1, 81) }' \
	> /tmp/curl_ds_wide.txt
BODY=$(curl -s -w '\n%{http_code}' \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary @/tmp/curl_ds_wide.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TOOWIDE)")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "500" "$HTTP_CODE" "an 81-column line reports 500"
# The status stays 500, but the reason changed with #243: real z/OSMF truncates
# the record to LRECL and writes it rather than refusing, so "Record too long"
# no longer describes what happened.
if echo "$CONTENT" | grep -qi "truncated"; then
	pass "the failure names the truncation"
else
	fail "the failure names the truncation" "got: $CONTENT"
fi

# ...and the record is there, cut to LRECL. The half of #243 that lost data was
# that the write got abandoned instead.
WIDE_RT=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(TOOWIDE)" | sed -n 1p)
if [ "${#WIDE_RT}" = "80" ]; then
	pass "the over-long record landed, cut to LRECL 80"
else
	fail "the over-long record landed, cut to LRECL 80" "got ${#WIDE_RT} columns"
fi

echo ""
echo "--- Text framing: terminators and chunked transfer (issue #233) ---"

# CRLF endings, a body that does not end in a newline, and a body that does:
# each must produce exactly two records and no phantom third one.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary $'ALPHA\r\nBETA\r\n' \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(CRLFT)")
assert_http_status "204" "$HTTP_CODE" "write a CRLF body"

curl -s -o /tmp/curl_ds_crlf.bin -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: binary" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(CRLFT)"
RT_SIZE=$(wc -c < /tmp/curl_ds_crlf.bin | tr -d ' ')
if [ "$RT_SIZE" = "160" ]; then
	pass "CRLF body stored as two records ($RT_SIZE bytes)"
else
	fail "CRLF body stored as two records" "expected 160 bytes, got $RT_SIZE"
fi

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary $'ALPHA\nBETA' \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(NOEOLT)")
assert_http_status "204" "$HTTP_CODE" "write a body without a trailing newline"

curl -s -o /tmp/curl_ds_noeol.bin -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: binary" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(NOEOLT)"
RT_SIZE=$(wc -c < /tmp/curl_ds_noeol.bin | tr -d ' ')
if [ "$RT_SIZE" = "160" ]; then
	pass "last line without a terminator still stored ($RT_SIZE bytes)"
else
	fail "last line without a terminator still stored" \
		"expected 160 bytes, got $RT_SIZE"
fi

# Chunked: the framing state has to survive the chunk boundaries curl inserts,
# and a trailing newline must not add a blank record at the end.
printf 'CHUNK ONE\n\nCHUNK THREE\n' > /tmp/curl_ds_chunk.txt
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	-H "Transfer-Encoding: chunked" \
	--data-binary @/tmp/curl_ds_chunk.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(CHUNKT)")
assert_http_status "204" "$HTTP_CODE" "write a chunked body with a blank line"

curl -s -o /tmp/curl_ds_chunk.bin -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: binary" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(CHUNKT)"
RT_SIZE=$(wc -c < /tmp/curl_ds_chunk.bin | tr -d ' ')
if [ "$RT_SIZE" = "240" ]; then
	pass "chunked body stored as three records ($RT_SIZE bytes)"
else
	fail "chunked body stored as three records" \
		"expected 240 bytes (3 x 80), got $RT_SIZE"
fi

rm -f /tmp/curl_ds_blank.bin /tmp/curl_ds_wide.txt /tmp/curl_ds_wide.bin \
	/tmp/curl_ds_crlf.bin /tmp/curl_ds_noeol.bin /tmp/curl_ds_chunk.txt \
	/tmp/curl_ds_chunk.bin

# =========================================================================
# fileEncoding (issue #391)
#
# X-IBM-Data-Type: text;fileEncoding=IBM-1047 used to be dropped, so content
# with the brackets at X'AD'/X'BD' (IBM-1047) always went through CP037 and
# came out as 'Ý' / '¨' (#390). The stored bytes are checked through a BINARY
# read, which returns them untranslated: a text round trip alone proves
# nothing, because etoa inverts atoe in either code page.
#
#   'A[2]' in CP037    = C1 BA F2 BB      (the default)
#   'A[2]' in IBM-1047 = C1 AD F2 BD
# =========================================================================

TEST_ENC="${MVSMF_USER}.CURL.TESTENC"

# Hex of a downloaded file, one string, no blanks.
hex_of() {
	od -An -tx1 "$1" | tr -d ' \n'
}

# Two lines, so a read-back also proves the record ends survived the table.
ENC_TEXT=$'INT A[2];\nINT B[3];'

enc_put() {	# enc_put <data-type> <url> -> HTTP code; body is ENC_TEXT
	curl -s -w '%{http_code}' -o /tmp/curl_ds_enc.json \
		-X PUT -K "$MVSMF_CURLRC" \
		-H "Content-Type: text/plain" \
		-H "X-IBM-Data-Type: $1" \
		--data-binary "${ENC_TEXT}"$'\n' \
		"$2"
}

enc_stored() {	# enc_stored <url> -> hex of the stored record(s)
	curl -s -o /tmp/curl_ds_enc.bin -K "$MVSMF_CURLRC" \
		-H "X-IBM-Data-Type: binary" "$1"
	hex_of /tmp/curl_ds_enc.bin
}

echo ""
echo "--- fileEncoding: members (issue #391) ---"

ENC_MBR="${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ENCTEST)"

HTTP_CODE=$(enc_put "text" "$ENC_MBR")
assert_http_status "204" "$HTTP_CODE" "write member with the default encoding"
case "$(enc_stored "$ENC_MBR")" in
	*c1baf2bb*) pass "default stores the brackets as CP037 (BA/BB)" ;;
	*)          fail "default stores the brackets as CP037 (BA/BB)" "got $(hex_of /tmp/curl_ds_enc.bin | cut -c1-24)" ;;
esac

HTTP_CODE=$(enc_put "text;fileEncoding=IBM-1047" "$ENC_MBR")
assert_http_status "204" "$HTTP_CODE" "write member with fileEncoding=IBM-1047"
case "$(enc_stored "$ENC_MBR")" in
	*c1adf2bd*) pass "IBM-1047 stores the brackets as AD/BD" ;;
	*)          fail "IBM-1047 stores the brackets as AD/BD" "got $(hex_of /tmp/curl_ds_enc.bin | cut -c1-24)" ;;
esac

CONTENT=$(curl -s -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: text;fileEncoding=IBM-1047" "$ENC_MBR")
if [ "$CONTENT" = "$ENC_TEXT" ]; then
	pass "IBM-1047 content reads back with fileEncoding=IBM-1047"
else
	fail "IBM-1047 content reads back with fileEncoding=IBM-1047" "got '$CONTENT'"
fi

# The other spellings the reference accepts, and its case-insensitivity.
for V in "text;fileEncoding=1047" "TEXT;fileencoding=ibm-1047" "text;crlf=true;fileEncoding=IBM-1047"; do
	CONTENT=$(curl -s -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: $V" "$ENC_MBR")
	if [ "$CONTENT" = "$ENC_TEXT" ]; then
		pass "'$V' selects IBM-1047"
	else
		fail "'$V' selects IBM-1047" "got '$CONTENT'"
	fi
done

# Read as CP037, the same bytes are what #390 reported: X'DD' and X'A8'.
curl -s -o /tmp/curl_ds_enc.txt -K "$MVSMF_CURLRC" "$ENC_MBR"
case "$(hex_of /tmp/curl_ds_enc.txt)" in
	*41dd32a8*) pass "IBM-1047 content read as CP037 is still Ý/¨ (the default is unchanged)" ;;
	*)          fail "IBM-1047 content read as CP037 is still Ý/¨" "got $(hex_of /tmp/curl_ds_enc.txt)" ;;
esac

# Explicit IBM-037 is the default spelled out.
HTTP_CODE=$(enc_put "text;fileEncoding=IBM-037" "$ENC_MBR")
assert_http_status "204" "$HTTP_CODE" "write member with fileEncoding=IBM-037"
case "$(enc_stored "$ENC_MBR")" in
	*c1baf2bb*) pass "IBM-037 stores the brackets as BA/BB" ;;
	*)          fail "IBM-037 stores the brackets as BA/BB" "got $(hex_of /tmp/curl_ds_enc.bin | cut -c1-24)" ;;
esac

# An unsupported encoding is the reference's 500 -- and on a write it must be
# refused before the member is opened, so the content above survives.
HTTP_CODE=$(enc_put "text;fileEncoding=BOGUS" "$ENC_MBR")
assert_http_status "500" "$HTTP_CODE" "write member with an unsupported encoding"
BODY=$(cat /tmp/curl_ds_enc.json)
assert_json_field "$BODY" ".category" "16" "unsupported encoding: category"
assert_json_field "$BODY" ".rc" "121" "unsupported encoding: rc"
assert_json_field "$BODY" ".message" "iconv_open() failed." "unsupported encoding: message"
case "$(enc_stored "$ENC_MBR")" in
	*c1baf2bb*) pass "a refused write leaves the member untouched" ;;
	*)          fail "a refused write leaves the member untouched" "got $(hex_of /tmp/curl_ds_enc.bin | cut -c1-24)" ;;
esac

HTTP_CODE=$(curl -s -w '%{http_code}' -o /tmp/curl_ds_enc.json -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: text;fileEncoding=IBM-37" "$ENC_MBR")
assert_http_status "500" "$HTTP_CODE" "read member with IBM-37 (refused by the reference too)"

# Measured on the reference: a blank after ';' hides the parameter, and binary
# ignores fileEncoding entirely -- neither is an error.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: text; fileEncoding=BOGUS" "$ENC_MBR")
assert_http_status "200" "$HTTP_CODE" "a blank after ';' is not a fileEncoding"
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: binary;fileEncoding=BOGUS" "$ENC_MBR")
assert_http_status "200" "$HTTP_CODE" "binary ignores fileEncoding"

# BINARY and binary;param used to fall back to text -- a translated download.
for V in "BINARY" "binary;foo=bar"; do
	curl -s -o /tmp/curl_ds_enc.bin -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: $V" "$ENC_MBR"
	SIZE=$(wc -c < /tmp/curl_ds_enc.bin | tr -d ' ')
	case "$(hex_of /tmp/curl_ds_enc.bin)" in
		c9d5e340c1baf2bb*) [ "$SIZE" = "160" ] \
			&& pass "'$V' is a binary read (160 raw bytes, two records)" \
			|| fail "'$V' is a binary read" "expected 160 bytes, got $SIZE" ;;
		*) fail "'$V' is a binary read" "got $(hex_of /tmp/curl_ds_enc.bin | cut -c1-24)" ;;
	esac
done

curl -s -X DELETE -K "$MVSMF_CURLRC" "$ENC_MBR" >/dev/null 2>&1 || true

echo ""
echo "--- fileEncoding: sequential data set (issue #391) ---"

ENC_SEQ="${BASE_URL}/zosmf/restfiles/ds/${TEST_ENC}"
curl -s -X DELETE -K "$MVSMF_CURLRC" "$ENC_SEQ" >/dev/null 2>&1 || true

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1}' \
	"$ENC_SEQ")
assert_http_status "201" "$HTTP_CODE" "create sequential data set"

HTTP_CODE=$(enc_put "text;fileEncoding=IBM-1047" "$ENC_SEQ")
assert_http_status "204" "$HTTP_CODE" "write sequential data set with fileEncoding=IBM-1047"
case "$(enc_stored "$ENC_SEQ")" in
	c9d5e340c1adf2bd*) pass "IBM-1047 stores the brackets as AD/BD" ;;
	*)                 fail "IBM-1047 stores the brackets as AD/BD" "got $(hex_of /tmp/curl_ds_enc.bin | cut -c1-24)" ;;
esac

CONTENT=$(curl -s -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: text;fileEncoding=IBM-1047" "$ENC_SEQ")
if [ "$CONTENT" = "$ENC_TEXT" ]; then
	pass "IBM-1047 content reads back with fileEncoding=IBM-1047"
else
	fail "IBM-1047 content reads back with fileEncoding=IBM-1047" "got '$CONTENT'"
fi

HTTP_CODE=$(enc_put "text;fileEncoding=BOGUS" "$ENC_SEQ")
assert_http_status "500" "$HTTP_CODE" "write sequential data set with an unsupported encoding"
case "$(enc_stored "$ENC_SEQ")" in
	c9d5e340c1adf2bd*) pass "a refused write leaves the data set untouched" ;;
	*)                 fail "a refused write leaves the data set untouched" "got $(hex_of /tmp/curl_ds_enc.bin | cut -c1-24)" ;;
esac

HTTP_CODE=$(curl -s -w '%{http_code}' -o /tmp/curl_ds_enc.json -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: text;fileEncoding=BOGUS" "$ENC_SEQ")
assert_http_status "500" "$HTTP_CODE" "read sequential data set with an unsupported encoding"
assert_json_field "$(cat /tmp/curl_ds_enc.json)" ".category" "16" "unsupported encoding: category"

curl -s -X DELETE -K "$MVSMF_CURLRC" "$ENC_SEQ" >/dev/null 2>&1 || true
rm -f /tmp/curl_ds_enc.json /tmp/curl_ds_enc.bin /tmp/curl_ds_enc.txt

# --- ETag / optimistic locking (issue #152) ---
echo ""
echo "--- ETag: optimistic locking (issue #152) ---"

# Pull the ETag out of a response header dump. Case-insensitive, CR stripped:
# the value is compared literally later, and a stray CR silently breaks that.
get_etag() {
	grep -i '^ETag:' "$1" | tr -d '\r' | sed 's/^[Ee][Tt][Aa][Gg]:[ ]*//'
}

printf 'LINE ONE\nLINE TWO\n' > /tmp/curl_ds_etag.txt
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "204" "$HTTP_CODE" "etag: seed the member"

# An ETag costs an extra read pass, so it is opt-in: no header, no ETag.
curl -s -D /tmp/curl_ds_h1.txt -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)"
if [ -z "$(get_etag /tmp/curl_ds_h1.txt)" ]; then
	pass "etag: a plain GET returns no ETag"
else
	fail "etag: a plain GET returns no ETag" "got $(get_etag /tmp/curl_ds_h1.txt)"
fi

curl -s -D /tmp/curl_ds_h1.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)"
ETAG1=$(get_etag /tmp/curl_ds_h1.txt)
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

# Stability: an unchanged member must stamp the same, or every save would
# fail its own precondition.
curl -s -D /tmp/curl_ds_h2.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)"
ETAG2=$(get_etag /tmp/curl_ds_h2.txt)
if [ "$ETAG1" = "$ETAG2" ]; then
	pass "etag: an unchanged member stamps the same twice"
else
	fail "etag: an unchanged member stamps the same twice" "$ETAG1 vs $ETAG2"
fi

# The mode the client reads in must not change the stamp: a text read and a
# binary read describe the same resource state.
curl -s -D /tmp/curl_ds_h3.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	-H "X-IBM-Data-Type: binary" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)"
ETAG3=$(get_etag /tmp/curl_ds_h3.txt)
if [ "$ETAG1" = "$ETAG3" ]; then
	pass "etag: text and binary reads stamp alike"
else
	fail "etag: text and binary reads stamp alike" "$ETAG1 vs $ETAG3"
fi

# A stale precondition must fail, and must fail BEFORE anything is written.
printf 'LINE ONE\nLINE TWO CHANGED\n' > /tmp/curl_ds_etag2.txt
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "If-Match: 0000000000000000" \
	--data-binary @/tmp/curl_ds_etag2.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "412" "$HTTP_CODE" "etag: a stale If-Match is refused"

curl -s -o /tmp/curl_ds_after412.txt -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)"
if grep -q 'LINE TWO$' /tmp/curl_ds_after412.txt; then
	pass "etag: the refused write left the member untouched"
else
	fail "etag: the refused write left the member untouched" \
		"content changed despite the 412"
fi

# The current stamp is accepted, and the response carries the stamp of what
# was just written -- without it the next save would fail on a stale value.
HTTP_CODE=$(curl -s -w '%{http_code}' -D /tmp/curl_ds_h4.txt -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "X-IBM-Return-Etag: true" \
	-H "If-Match: ${ETAG1}" \
	--data-binary @/tmp/curl_ds_etag2.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "204" "$HTTP_CODE" "etag: a current If-Match is accepted"

ETAG4=$(get_etag /tmp/curl_ds_h4.txt)
if [ -n "$ETAG4" ] && [ "$ETAG4" != "$ETAG1" ]; then
	pass "etag: the PUT returns the new stamp ($ETAG4)"
else
	fail "etag: the PUT returns the new stamp" "got '$ETAG4', was '$ETAG1'"
fi

# The round trip that makes repeated saves work: what the PUT handed back has
# to be what the next GET computes.
curl -s -D /tmp/curl_ds_h5.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)"
ETAG5=$(get_etag /tmp/curl_ds_h5.txt)
if [ "$ETAG4" = "$ETAG5" ]; then
	pass "etag: the PUT stamp matches the next GET stamp"
else
	fail "etag: the PUT stamp matches the next GET stamp" "$ETAG4 vs $ETAG5"
fi

# Saving twice in a row with the stamp the previous save returned: the case
# that breaks if the PUT hashes the request body instead of the stored member.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "If-Match: ${ETAG4}" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "204" "$HTTP_CODE" "etag: a second save with the returned stamp"

# Header forms clients actually send.
curl -s -D /tmp/curl_ds_h6.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)"
ETAG6=$(get_etag /tmp/curl_ds_h6.txt)

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "If-Match: \"${ETAG6}\"" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "204" "$HTTP_CODE" "etag: a quoted If-Match is accepted"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "If-Match: W/\"${ETAG6}\"" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "204" "$HTTP_CODE" "etag: a weak If-Match is accepted"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "If-Match: *" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "204" "$HTTP_CODE" "etag: If-Match * on an existing member"

# "*" asserts the resource exists. A member that does not is the deletion case
# the precondition is there to catch.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "If-Match: *" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGNON)")
assert_http_status "412" "$HTTP_CODE" "etag: If-Match on a missing member is 412"

# Without If-Match nothing changes: last write wins, as before the feature.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	--data-binary @/tmp/curl_ds_etag2.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "204" "$HTTP_CODE" "etag: a PUT without If-Match still writes"

# A missing PDS is still a 404 -- the more specific answer wins over 412.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "If-Match: *" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.NO.SUCH.PDS(M1)")
assert_http_status "404" "$HTTP_CODE" "etag: a missing data set is 404, not 412"

# The same protocol on the sequential endpoint. This allocates its own data
# set rather than reusing TEST_SEQ: that one is deleted further up as part of
# the DELETE test case and no longer exists by the time this section runs.
TEST_ETAGSEQ="${MVSMF_USER}.CURL.TESTETG"
curl -s -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}" >/dev/null 2>&1 || true

BODY='{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1}'
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "$BODY" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}")
assert_http_status "201" "$HTTP_CODE" "etag: allocate a sequential data set"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}")
assert_http_status "204" "$HTTP_CODE" "etag: seed the sequential data set"

curl -s -D /tmp/curl_ds_h7.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}"
ETAG7=$(get_etag /tmp/curl_ds_h7.txt)
if [ -n "$ETAG7" ]; then
	pass "etag: sequential GET returns one ($ETAG7)"
else
	fail "etag: sequential GET returns one" "no ETag header in response"
fi

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "If-Match: 0000000000000000" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}")
assert_http_status "412" "$HTTP_CODE" "etag: sequential stale If-Match is refused"

HTTP_CODE=$(curl -s -w '%{http_code}' -D /tmp/curl_ds_h8.txt -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "X-IBM-Return-Etag: true" \
	-H "If-Match: ${ETAG7}" \
	--data-binary @/tmp/curl_ds_etag2.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}")
assert_http_status "204" "$HTTP_CODE" "etag: sequential current If-Match is accepted"

# The round trip again, on the sequential path. It does not inherit the member
# evidence above: the post-write stamp here is bounded by get_fb_record_count()
# against a data set whose DSCB was just rewritten, not by the member path's
# plain read-to-EOF. If that count disagreed with what the next GET computes,
# the symptom would be every second save failing 412.
ETAG8=$(get_etag /tmp/curl_ds_h8.txt)
if [ -n "$ETAG8" ]; then
	pass "etag: sequential PUT returns the new stamp ($ETAG8)"
else
	fail "etag: sequential PUT returns the new stamp" "no ETag header in response"
fi

curl -s -D /tmp/curl_ds_h9.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}"
ETAG9=$(get_etag /tmp/curl_ds_h9.txt)
if [ "$ETAG8" = "$ETAG9" ]; then
	pass "etag: sequential PUT stamp matches the next GET stamp"
else
	fail "etag: sequential PUT stamp matches the next GET stamp" "$ETAG8 vs $ETAG9"
fi

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	-H "If-Match: ${ETAG8}" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}")
assert_http_status "204" "$HTTP_CODE" "etag: sequential second save with the returned stamp"

# --- ETag: conditional reads (issue #263) ---
echo ""
echo "--- ETag: conditional reads / If-None-Match (issue #263) ---"

# One value drives every check below: the stamp the member returns right now.
# The read half computes its own stamp for the comparison, so if that pass ever
# drifted from the one behind X-IBM-Return-Etag, it would surface here as a 200
# where a 304 was asked for -- which is why the two are hashed in one pass.
curl -s -D /tmp/curl_ds_c1.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)"
CETAG=$(get_etag /tmp/curl_ds_c1.txt)

HTTP_CODE=$(curl -s -w '%{http_code}' \
	-D /tmp/curl_ds_c2.txt -o /tmp/curl_ds_c2.body \
	-K "$MVSMF_CURLRC" -H "If-None-Match: ${CETAG}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "304" "$HTTP_CODE" "cond: a current If-None-Match is 304"

# A body is the one thing the status promises not to send.
if [ ! -s /tmp/curl_ds_c2.body ]; then
	pass "cond: the 304 carries no body"
else
	fail "cond: the 304 carries no body" \
		"got $(wc -c < /tmp/curl_ds_c2.body) bytes"
fi

# The ETag rides along without X-IBM-Return-Etag being sent: a client on
# If-None-Match is already speaking the protocol, and the stamp had to be
# computed to answer at all.
if [ "$(get_etag /tmp/curl_ds_c2.txt)" = "$CETAG" ]; then
	pass "cond: the 304 carries the ETag it confirmed"
else
	fail "cond: the 304 carries the ETag it confirmed" \
		"got '$(get_etag /tmp/curl_ds_c2.txt)', expected '$CETAG'"
fi

# The forms clients send, and the wildcard. "*" fails the If-None-Match
# condition whenever a representation exists (RFC 9110 13.1.2), and a failed
# condition on a GET is a 304 -- the opposite reading, "only if it does not
# exist", is the conditional-create semantic of a PUT.
for FORM in "\"${CETAG}\"" "W/\"${CETAG}\"" \
	"\"0000000000000000\", \"${CETAG}\"" "*"; do
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
		-H "If-None-Match: ${FORM}" \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
	assert_http_status "304" "$HTTP_CODE" \
		"cond: If-None-Match ${FORM} is 304"
done

HTTP_CODE=$(curl -s -w '%{http_code}' \
	-D /tmp/curl_ds_c3.txt -o /tmp/curl_ds_c3.body -K "$MVSMF_CURLRC" \
	-H "If-None-Match: 0000000000000000" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "200" "$HTTP_CODE" "cond: a stale If-None-Match is 200"

if [ -s /tmp/curl_ds_c3.body ]; then
	pass "cond: the 200 still carries the content"
else
	fail "cond: the 200 still carries the content" "empty body"
fi

# The miss carries the stamp as well, without X-IBM-Return-Etag being sent.
# A reader polling on If-None-Match alone would otherwise receive the changed
# content and no validator to ask about the next change with.
if [ "$(get_etag /tmp/curl_ds_c3.txt)" = "$CETAG" ]; then
	pass "cond: the 200 carries the current ETag too"
else
	fail "cond: the 200 carries the current ETag too" \
		"got '$(get_etag /tmp/curl_ds_c3.txt)', expected '$CETAG'"
fi

# 304 has to be a statement about the current content, not about the header
# having been seen once. Change the member and the same stamp must stop matching.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: text/plain" \
	--data-binary @/tmp/curl_ds_etag.txt \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "204" "$HTTP_CODE" "cond: rewrite the member"

HTTP_CODE=$(curl -s -w '%{http_code}' -D /tmp/curl_ds_c7.txt -o /dev/null \
	-K "$MVSMF_CURLRC" -H "If-None-Match: ${CETAG}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
assert_http_status "200" "$HTTP_CODE" "cond: a changed member is 200 again"

# ... and the stamp it hands back is the new one, which is what lets the poll
# continue from here without a second request.
CETAGNEW=$(get_etag /tmp/curl_ds_c7.txt)
if [ -n "$CETAGNEW" ] && [ "$CETAGNEW" != "$CETAG" ]; then
	pass "cond: the 200 after a change carries the new stamp ($CETAGNEW)"
else
	fail "cond: the 200 after a change carries the new stamp" \
		"got '$CETAGNEW', was '$CETAG'"
fi

# Nothing to be fresh about: the 404 is the more specific answer and wins.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "If-None-Match: *" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGNON)")
assert_http_status "404" "$HTTP_CODE" "cond: a missing member is 404, not 304"

# A bodiless response is framed by its header block alone. If that framing were
# wrong the next request on the same connection would hang or read the previous
# response's tail -- curl reuses the connection when both URLs are given in one
# invocation, so a second 304 here is the evidence.
curl -s -D /tmp/curl_ds_c4.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)"
CETAG2=$(get_etag /tmp/curl_ds_c4.txt)
CODES=$(curl -s --max-time 30 -o /dev/null -w '%{http_code} ' -K "$MVSMF_CURLRC" \
	-H "If-None-Match: ${CETAG2}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)")
if [ "$CODES" = "304 304 " ]; then
	pass "cond: a second request on the same connection still answers"
else
	fail "cond: a second request on the same connection still answers" \
		"got '$CODES', expected '304 304 '"
fi

# The sequential path, where the hash pass is bounded by get_fb_record_count()
# rather than reading to EOF. A bound copied from the member path would hash
# the residue of the last block as well, and this 304 would come back 200.
curl -s -D /tmp/curl_ds_c5.txt -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Return-Etag: true" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}"
SETAG=$(get_etag /tmp/curl_ds_c5.txt)

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "If-None-Match: ${SETAG}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}")
assert_http_status "304" "$HTTP_CODE" "cond: sequential current stamp is 304"

# The stamp does not depend on X-IBM-Data-Type, so neither does the 304.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	-H "X-IBM-Data-Type: binary" \
	-H "If-None-Match: ${SETAG}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}")
assert_http_status "304" "$HTTP_CODE" "cond: sequential binary read is 304 too"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /tmp/curl_ds_c6.body -K "$MVSMF_CURLRC" \
	-H "If-None-Match: 0000000000000000" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}")
assert_http_status "200" "$HTTP_CODE" "cond: sequential stale stamp is 200"

curl -s -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ETAGT)" >/dev/null 2>&1 || true
curl -s -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_ETAGSEQ}" >/dev/null 2>&1 || true
rm -f /tmp/curl_ds_etag.txt /tmp/curl_ds_etag2.txt /tmp/curl_ds_after412.txt \
	/tmp/curl_ds_h1.txt /tmp/curl_ds_h2.txt /tmp/curl_ds_h3.txt \
	/tmp/curl_ds_h4.txt /tmp/curl_ds_h5.txt /tmp/curl_ds_h6.txt \
	/tmp/curl_ds_h7.txt /tmp/curl_ds_h8.txt /tmp/curl_ds_h9.txt \
	/tmp/curl_ds_c1.txt /tmp/curl_ds_c2.txt /tmp/curl_ds_c2.body \
	/tmp/curl_ds_c3.txt /tmp/curl_ds_c3.body /tmp/curl_ds_c4.txt \
	/tmp/curl_ds_c5.txt /tmp/curl_ds_c6.body /tmp/curl_ds_c7.txt

# =========================================================================
# A failed PUT must not destroy what it failed to replace (issues #243, #246)
# =========================================================================
echo ""
echo "--- Failed PUT preserves the previous content (issues #243, #246) ---"

ATOM_SEQ="${MVSMF_USER}.CURL.ATOMSEQ"
ATOM_PDS="${MVSMF_USER}.CURL.ATOMPDS"

# Announce a Content-Length and then close the sending half, so the handler's
# very first recv() fails. curl cannot express this, hence the raw request.
put_dies_before_body() {
	# The token comes from the environment, so it is never an argument.
	python3 - "$MVSMF_HOST" "$MVSMF_PORT" "$1" >/dev/null 2>&1 <<-'PYEOF'
		import os, socket, sys, time
		host, port, target = sys.argv[1], int(sys.argv[2]), sys.argv[3]
		req = (f"PUT /zosmf/restfiles/ds/{target} HTTP/1.1\r\n"
		       f"Host: {host}:{port}\r\n"
		       f"Cookie: LtpaToken2={os.environ['MVSMF_TOKEN']}\r\n"
		       f"X-IBM-Data-Type: text\r\nContent-Length: 500\r\n\r\n")
		s = socket.create_connection((host, port), timeout=30)
		s.sendall(req.encode()); time.sleep(0.5); s.shutdown(socket.SHUT_WR)
		try: s.recv(4096)
		except Exception: pass
		s.close()
	PYEOF
}

printf 'ORIGINAL LINE ONE\nORIGINAL LINE TWO\n' > /tmp/curl_ds_atom_good.txt
# second line is 200 columns -- rejected by the record framing, but only after
# the first line has already been framed as a record
{
	printf 'FIRST GOOD LINE\n'
	awk 'BEGIN { while (i++ < 200) printf "X"; printf "\n" }'
	printf 'LAST GOOD LINE\n'
} > /tmp/curl_ds_atom_long.txt

# What the target must hold after that PUT, measured against real z/OSMF v29
# (#243): the over-long record is truncated to LRECL and the record AFTER it is
# written. Three records of 15, 80 and 14 -- not the previous content, which
# the reference does not preserve either, and not a body cut short at the
# offending line, which is what mvsMF used to leave behind.
assert_truncated_body() {
	local uri="$1" label="$2"
	local body n l1 l2 l3
	body=$(curl -s -K "$MVSMF_CURLRC" "$uri")
	n=$(printf '%s\n' "$body" | grep -c .)
	l1=$(printf '%s\n' "$body" | sed -n 1p)
	l2=$(printf '%s\n' "$body" | sed -n 2p)
	l3=$(printf '%s\n' "$body" | sed -n 3p)

	if [ "$n" != "3" ]; then
		fail "$label" "expected 3 records, got ${n}"
		return
	fi
	if [ "$l1" != "FIRST GOOD LINE" ]; then
		fail "$label" "record 1 is '${l1}'"
		return
	fi
	if [ "${#l2}" != "80" ]; then
		fail "$label" "record 2 is ${#l2} columns, expected it cut to LRECL 80"
		return
	fi
	if [ "$l3" != "LAST GOOD LINE" ]; then
		fail "$label" "record 3 is '${l3}' -- the record after the over-long one was lost"
		return
	fi
	pass "$label (3 records, the long one cut to 80, the one after it kept)"
}

curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${ATOM_SEQ}" >/dev/null 2>&1 || true
curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${ATOM_PDS}" >/dev/null 2>&1 || true

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":800,"alcunit":"TRK","primary":1,"secondary":1}' \
	"${BASE_URL}/zosmf/restfiles/ds/${ATOM_SEQ}")
HTTP_CODE2=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"dsorg":"PO","recfm":"FB","lrecl":80,"blksize":800,"alcunit":"TRK","primary":1,"secondary":1,"dirblk":5}' \
	"${BASE_URL}/zosmf/restfiles/ds/${ATOM_PDS}")

if [ "$HTTP_CODE" = "201" ] && [ "$HTTP_CODE2" = "201" ]; then
	# --- sequential: a mid-body failure (issue #243) ---
	curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: text" -H "Expect:" \
		--data-binary @/tmp/curl_ds_atom_good.txt \
		"${BASE_URL}/zosmf/restfiles/ds/${ATOM_SEQ}"

	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
		-H "X-IBM-Data-Type: text" -H "Expect:" \
		--data-binary @/tmp/curl_ds_atom_long.txt \
		"${BASE_URL}/zosmf/restfiles/ds/${ATOM_SEQ}")
	assert_http_status "500" "$HTTP_CODE" "seq: over-long record reports 500"

	assert_truncated_body "${BASE_URL}/zosmf/restfiles/ds/${ATOM_SEQ}" \
		"seq: over-long record truncated, body written in full"

	# --- member: the same, where CLOSE is what commits (issue #243) ---
	curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: text" -H "Expect:" \
		--data-binary @/tmp/curl_ds_atom_good.txt \
		"${BASE_URL}/zosmf/restfiles/ds/${ATOM_PDS}(KEEPME)"

	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
		-H "X-IBM-Data-Type: text" -H "Expect:" \
		--data-binary @/tmp/curl_ds_atom_long.txt \
		"${BASE_URL}/zosmf/restfiles/ds/${ATOM_PDS}(KEEPME)")
	assert_http_status "500" "$HTTP_CODE" "member: over-long record reports 500"

	assert_truncated_body "${BASE_URL}/zosmf/restfiles/ds/${ATOM_PDS}(KEEPME)" \
		"member: over-long record truncated, body written in full"

	# Re-seed: the mid-body case above deliberately damaged the member, and the
	# #246 case below has to start from a known state or it measures the wrong
	# thing -- it would compare against content the previous case already ate.
	curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: text" -H "Expect:" \
		--data-binary @/tmp/curl_ds_atom_good.txt \
		"${BASE_URL}/zosmf/restfiles/ds/${ATOM_PDS}(KEEPME)"

	# --- failure before a single body byte is read (issue #246) ---
	# A member and a sequential data set commit by different mechanisms -- STOW
	# of the directory entry versus DS1LSTAR at CLOSE -- so both are covered.
	if command -v python3 >/dev/null 2>&1; then
		for ATOM_T in "${ATOM_PDS}(KEEPME)" "${ATOM_SEQ}"; do
			curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
				-H "X-IBM-Data-Type: text" -H "Expect:" \
				--data-binary @/tmp/curl_ds_atom_good.txt \
				"${BASE_URL}/zosmf/restfiles/ds/${ATOM_T}"

			put_dies_before_body "$ATOM_T"

			CONTENT=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${ATOM_T}")
			if [ "$CONTENT" = "$(cat /tmp/curl_ds_atom_good.txt)" ]; then
				pass "${ATOM_T}: a PUT that dies before the body leaves the content intact"
			else
				fail "${ATOM_T}: a PUT that dies before the body leaves the content intact" \
					"got: $(echo "$CONTENT" | tr '\n' '/')"
			fi
		done
	else
		skip "a PUT that dies before the body (needs python3)"
	fi

	# --- the negative: an empty body must still empty the target ---
	# The lazy open must not turn "PUT nothing" into "change nothing".
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
		-H "X-IBM-Data-Type: text" -H "Expect:" -H "Content-Length: 0" \
		"${BASE_URL}/zosmf/restfiles/ds/${ATOM_PDS}(KEEPME)")
	assert_http_status "204" "$HTTP_CODE" "member: empty body is accepted"

	CONTENT=$(curl -s -w '%{size_download}' -o /dev/null -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${ATOM_PDS}(KEEPME)")
	if [ "$CONTENT" = "0" ]; then
		pass "member: an empty body still empties the member"
	else
		fail "member: an empty body still empties the member" \
			"expected 0 bytes, got $CONTENT"
	fi
else
	fail "failed-PUT atomicity" "could not create ${ATOM_SEQ}/${ATOM_PDS}"
fi

curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${ATOM_SEQ}" >/dev/null 2>&1 || true
curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${ATOM_PDS}" >/dev/null 2>&1 || true
rm -f /tmp/curl_ds_atom_good.txt /tmp/curl_ds_atom_long.txt

# =========================================================================
# A client slower than the server must not fail the write (issue #247)
# =========================================================================
echo ""
echo "--- Slow and Expect: 100-continue clients (issue #247) ---"

SLOW_SEQ="${MVSMF_USER}.CURL.SLOWSEQ"

# Deliberately NO -H "Expect:" in this section. Every other PUT in this suite
# suppresses that header, and that workaround is exactly what hid #247 for so
# long -- these two cases exist to keep it visible.
#
# Both provoke the same thing: an empty socket receive buffer at a moment the
# handler wants a byte. httpd's sockets are non-blocking, so recv() answers
# EWOULDBLOCK at once, and mvsMF used to read that as "client gone" and abandon
# the write with 500 -- over a target already open for output.

curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${SLOW_SEQ}" >/dev/null 2>&1 || true

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":5,"secondary":5}' \
	"${BASE_URL}/zosmf/restfiles/ds/${SLOW_SEQ}")

if [ "$HTTP_CODE" = "201" ]; then
	# 800 records = 64 KB, comfortably more than the socket receive buffer
	awk 'BEGIN { while (i++ < 800) printf "%-79s\n", "SLOW CLIENT RECORD " i }' \
		> /tmp/curl_ds_slow.txt

	# --- a body arriving slower than mvsMF consumes it (~130 KB/s) ---
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
		-H "X-IBM-Data-Type: text" --limit-rate 32k \
		--data-binary @/tmp/curl_ds_slow.txt \
		"${BASE_URL}/zosmf/restfiles/ds/${SLOW_SEQ}")
	assert_http_status "204" "$HTTP_CODE" "slow client: throttled PUT succeeds"

	RECS=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${SLOW_SEQ}" | grep -c .)
	if [ "$RECS" = "800" ]; then
		pass "slow client: all 800 records written"
	else
		fail "slow client: all 800 records written" "got ${RECS}"
	fi

	# --- Expect: 100-continue, the header curl adds by itself above 1 MB ---
	# Set explicitly so the case stays cheap: curl honours a manual header the
	# same way, holding the body back until an interim response arrives or its
	# 1 s expect100 timeout expires. Either way the handler's first read finds
	# an empty buffer, which is #247 at byte zero.
	printf 'EXPECT LINE ONE\nEXPECT LINE TWO\n' > /tmp/curl_ds_expect.txt

	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
		-H "X-IBM-Data-Type: text" -H "Expect: 100-continue" \
		--data-binary @/tmp/curl_ds_expect.txt \
		"${BASE_URL}/zosmf/restfiles/ds/${SLOW_SEQ}")
	assert_http_status "204" "$HTTP_CODE" "Expect: 100-continue PUT succeeds"

	RECS=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${SLOW_SEQ}" | grep -c .)
	if [ "$RECS" = "2" ]; then
		pass "Expect: 100-continue: body written in full"
	else
		fail "Expect: 100-continue: body written in full" "expected 2 records, got ${RECS}"
	fi
else
	fail "slow client" "could not create ${SLOW_SEQ}"
fi

curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${SLOW_SEQ}" >/dev/null 2>&1 || true
rm -f /tmp/curl_ds_slow.txt /tmp/curl_ds_expect.txt

# =========================================================================
# Authorization (issue #228)
# =========================================================================
#
# Every check below has to come in a PAIR. A refusal on its own proves nothing:
# a gate that always denies and a gate that works look identical from one
# request, and a gate that never runs looks identical to a permitted answer.
# Only the contrast shows that the decision is actually being made.
#
# The target is deliberately a name under SYS1.SECURE.* that DOES NOT EXIST.
# RAKF gives RAKFADM only UPDATE there, so ALTER is refused even for an admin
# id, which is what makes the refusal reachable with ordinary test credentials.
# And because the name does not exist, a gate that wrongly permitted would fall
# through to the catalog lookup and answer 404 -- nothing is ever scratched, so
# the test cannot damage the security configuration it points at.
#
# NOT covered here, and not coverable as an admin: a READ or UPDATE refusal.
# The generic profile is DATASET * READ with ALTER for ADMIN/STCGROUP, so an
# admin id is permitted for every attribute except the SYS1.SECURE.* ALTER
# above. Those two paths need a non-admin userid.

echo ""
echo "--- Authorization: refusal and its control (issue #228) ---"

DENY_DS="SYS1.SECURE.NOSUCH"
ALLOW_DS="${MVSMF_USER}.CURL.NOSU228"

# The console baseline. Every refusal below has to leave it untouched: a gate
# that sends the refusal and then performs the operation anyway is invisible in
# the response and shows up only here.
ABEND_BEFORE=$(mtt_abend_count)

# 1. delete: ALTER refused
RESP=$(curl -s -w '\n%{http_code}' -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${DENY_DS}")
HTTP_CODE=$(echo "$RESP" | tail -1)
CONTENT=$(echo "$RESP" | sed '$d')
DENY_CODE="$HTTP_CODE"
assert_http_status "500" "$HTTP_CODE" "auth: delete without ALTER is refused"
assert_json_field "$CONTENT" '.category' "4" "auth: refusal category"
assert_json_field "$CONTENT" '.rc' "8" "auth: refusal rc"
assert_json_field "$CONTENT" '.reason' "0" "auth: refusal reason"
assert_json_field "$CONTENT" '.message' "LMOPEN error" "auth: refusal message"

# details is an ARRAY, which is the shape z/OSMF sends. It was emitted as a
# bare string until #228 -- unnoticed, because nothing passed one.
assert_json_field "$CONTENT" '.details | type' "array" "auth: details is an array"
assert_json_field_exists "$CONTENT" '.details[0]' "auth: details carries a sentence"

# The refusal must not name an abend it did not take: the reference's own text
# ends "Open 913 abend", true where OPEN refused, false for a pre-check.
if echo "$CONTENT" | jq -r '.details[0]' 2>/dev/null | grep -qi "abend"; then
	fail "auth: refusal does not claim an abend" "details mentions an abend"
else
	pass "auth: refusal does not claim an abend"
fi

# 2. the control: same verb, a name the caller MAY alter. Must get past the
#    gate and fail on the catalog lookup instead.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${ALLOW_DS}")
ALLOW_CODE="$HTTP_CODE"
assert_http_status "404" "$HTTP_CODE" "auth: delete with ALTER reaches the catalog"

# 3. rename INTO a protected namespace: the source is permitted, so only the
#    target-side check can refuse this. Without it, ALTER over your own
#    qualifier would be enough to move a data set anywhere.
RESP=$(curl -s -w '\n%{http_code}' -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${ALLOW_DS}\"}}" \
	"${BASE_URL}/zosmf/restfiles/ds/${DENY_DS}")
HTTP_CODE=$(echo "$RESP" | tail -1)
CONTENT=$(echo "$RESP" | sed '$d')
assert_http_status "500" "$HTTP_CODE" "auth: rename into a protected name is refused"
assert_json_field "$CONTENT" '.category' "4" "auth: rename refusal category"

# 4. control for 3: both names permitted, so it must reach the catalog.
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${ALLOW_DS}\"}}" \
	"${BASE_URL}/zosmf/restfiles/ds/${ALLOW_DS}2")
assert_http_status "404" "$HTTP_CODE" "auth: rename with ALTER on both names reaches the catalog"

# 5. A refusal must not be distinguishable from "does not exist", or the gate
#    becomes the existence oracle it was added to prevent.
#
#    Test 1 already proves it, read the other way round: DENY_DS does not exist,
#    so if the check ran after the catalog lookup the answer would have been
#    404. It answered the refusal, therefore the check precedes the lookup and
#    an existing and an absent denied name are indistinguishable.
#
#    Deliberately NOT tested by deleting a protected data set that does exist.
#    The only such names here belong to the RAKF configuration, and a suite that
#    aims DELETE at the live security configuration destroys the system the day
#    a profile change makes the gate permit it. The inference above costs
#    nothing and risks nothing.
#    Both names in tests 1 and 2 are absent. Only the authority differs, and the
#    answers differ -- so the answer is decided by authority, before existence is
#    ever consulted. A denied caller therefore learns nothing about what exists.
if [ "$DENY_CODE" = "500" ] && [ "$ALLOW_CODE" = "404" ]; then
	pass "auth: the refusal is decided before existence is consulted"
else
	fail "auth: the refusal is decided before existence is consulted" \
		"denied=${DENY_CODE} permitted=${ALLOW_CODE}, expected 500 and 404 on two equally absent names"
fi

# 6. The one that response assertions cannot make: a refused request must not
#    have done the thing. If the gate returns "permitted" for a delivered
#    refusal -- which is what happens if it hands back the send's return code,
#    since a successful send is 0 -- the handler carries on to the open, abends
#    S913, and the client still sees the correct 500 above.
assert_no_new_abend "$ABEND_BEFORE" "auth: a refused request performs no operation (no handler abend)"

# --- Allocation failures report what z/OSMF reports (issue #317) ---
#
# Measured on a real z/OSMF: a create refused for authority and a create asking
# for more space than exists BOTH answer, byte for byte,
#
#   500 {"category":8,"rc":900,"reason":7,"message":"Dynamic allocation Error"}
#
# The sameness is the contract, not a defect. mvsMF can separate the two cases
# -- __dsalcf() answers RC=4 and RC=12 -- and must not, because the reference
# does not. The assertion below fails if someone later "improves" it, which is
# the whole reason it exists. (The authority half needs a second userid and
# lives in the next section; this one covers the parameter half, which any id
# can provoke.)

echo ""
echo "--- Allocation failure report (issue #317) ---"

RESP=$(curl -s -w '\n%{http_code}' -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	--data-binary '{"dsorg":"PS","alcunit":"CYL","primary":999999,"secondary":1,"recfm":"FB","lrecl":80,"blksize":800}' \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.TOOBG317")
HTTP_CODE=$(echo "$RESP" | tail -1)
CONTENT=$(echo "$RESP" | sed '$d')
ALLOC_FAIL_BODY="$CONTENT"

assert_http_status "500" "$HTTP_CODE" "alloc: an impossible SPACE request fails"
assert_json_field "$CONTENT" '.category' "8" "alloc: category matches z/OSMF"
assert_json_field "$CONTENT" '.rc' "900" "alloc: rc matches z/OSMF"
assert_json_field "$CONTENT" '.reason' "7" "alloc: reason matches z/OSMF"
assert_json_field "$CONTENT" '.message' "Dynamic allocation Error" "alloc: message matches z/OSMF"

# nothing may be left behind by a failed create
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.TOOBG317")
assert_http_status "404" "$HTTP_CODE" "alloc: a failed create leaves nothing behind"

# --- A name no profile covers (issue #656) ---
#
# Only a system without a catch-all DATASET profile has such a name; the shipped
# RAKF profiles have "DATASET *", so there this section skips. To run it, take a
# throwaway container, replace that profile by one per qualifier in use and
# leave MVSMF656 uncovered.
#
# The create used to reach the allocation: abend S130 on TK5, and HTTPD lost
# storage with every one of them. It must be the ordinary allocation error.

echo ""
echo "--- Create of a name no profile covers (issue #656) ---"

NOPROF_DS="MVSMF656.CURL.NOPROF"
NOPROF_RC=""
if mvsmf_dev_build "${BASE_URL}/zosmf/info"; then
	NOPROF_RC=$(curl -s -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/test?fn=checkauth&dsn=${NOPROF_DS}&attr=alter" |
		jq -r '.racf_auth_rc // empty' 2> /dev/null)
fi

if [ "$NOPROF_RC" != "4" ]; then
	skip "noprofile: ${NOPROF_DS} is not an uncovered name here (needs a development build and no catch-all DATASET profile)"
else
	ABEND_BEFORE656=$(mtt_abend_count)

	RESP=$(curl -s -w '\n%{http_code}' -X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		--data-binary '{"dsorg":"PS","alcunit":"TRK","primary":1,"secondary":1,"recfm":"FB","lrecl":80,"blksize":800}' \
		"${BASE_URL}/zosmf/restfiles/ds/${NOPROF_DS}")
	HTTP_CODE=$(echo "$RESP" | tail -1)
	CONTENT=$(echo "$RESP" | sed '$d')

	assert_http_status "500" "$HTTP_CODE" "noprofile: the create is refused"
	assert_json_field "$CONTENT" '.category' "8" "noprofile: category is the allocation error's"
	assert_json_field "$CONTENT" '.rc' "900" "noprofile: rc is the allocation error's"
	assert_json_field "$CONTENT" '.reason' "7" "noprofile: reason is the allocation error's"
	assert_no_new_abend "$ABEND_BEFORE656" "noprofile: no handler abend"
fi

# --- Rename to a name no profile covers (issue #661) ---
#
# Same prerequisite as the section above, and the same uncovered qualifier. The
# rename used to reach the system: it failed with "Rename operation failed" and
# a console message on some, and renamed the data set on others. It must be the
# answer a denying profile gets, with nothing changed and nothing logged.

echo ""
echo "--- Rename to a name no profile covers (issue #661) ---"

if [ "$NOPROF_RC" != "4" ]; then
	skip "noprofile rename: ${NOPROF_DS} is not an uncovered name here (needs a development build and no catch-all DATASET profile)"
else
	SRC661="${MVSMF_USER}.CURL.R661"
	OWN661="${MVSMF_USER}.CURL.R661B"
	NEW661="MVSMF656.CURL.R661"

	for DS in "$SRC661" "$OWN661"; do
		curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${DS}"
	done
	curl -s -o /dev/null -X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		--data-binary '{"dsorg":"PS","alcunit":"TRK","primary":1,"secondary":1,"recfm":"FB","lrecl":80,"blksize":800}' \
		"${BASE_URL}/zosmf/restfiles/ds/${SRC661}"
	curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" -H "Content-Type: text/plain" \
		--data-binary "ORIGINAL CONTENT" \
		"${BASE_URL}/zosmf/restfiles/ds/${SRC661}"

	mtt_name_count() {
		curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=mtt&step=3" 2>/dev/null \
			| grep -c -F "$NEW661" || true
	}
	LINES_BEFORE661=$(mtt_name_count)
	ABEND_BEFORE661=$(mtt_abend_count)

	RESP=$(curl -s -w '\n%{http_code}' -X PUT -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${SRC661}\"}}" \
		"${BASE_URL}/zosmf/restfiles/ds/${NEW661}")
	HTTP_CODE=$(echo "$RESP" | tail -1)
	CONTENT=$(echo "$RESP" | sed '$d')

	assert_http_status "500" "$HTTP_CODE" "noprofile rename: refused"
	assert_json_field "$CONTENT" '.category' "4" "noprofile rename: category is the authorization refusal's"
	assert_json_field "$CONTENT" '.rc' "8" "noprofile rename: rc is the authorization refusal's"
	assert_json_field "$CONTENT" '.reason' "0" "noprofile rename: reason is the authorization refusal's"
	assert_no_new_abend "$ABEND_BEFORE661" "noprofile rename: no handler abend"
	LINES_AFTER661=$(mtt_name_count)
	if [ "$LINES_AFTER661" = "$LINES_BEFORE661" ]; then
		pass "noprofile rename: no console line for it"
	else
		fail "noprofile rename: no console line for it" \
			"lines naming ${NEW661} went from ${LINES_BEFORE661} to ${LINES_AFTER661}"
	fi

	# The same bytes as a new name a profile denies, where this system has one.
	DENIED661="SYS1.SECURE.CURL.R661"
	DENIED_RC=$(curl -s -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/test?fn=checkauth&dsn=${DENIED661}&attr=alter" |
		jq -r '.racf_auth_rc // empty' 2> /dev/null)
	if [ "$DENIED_RC" = "8" ]; then
		BODY=$(curl -s -X PUT -K "$MVSMF_CURLRC" \
			-H "Content-Type: application/json" \
			--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${SRC661}\"}}" \
			"${BASE_URL}/zosmf/restfiles/ds/${DENIED661}")
		if [ "$BODY" = "$CONTENT" ]; then
			pass "noprofile rename: same body as a denying profile"
		else
			fail "noprofile rename: same body as a denying profile" \
				"denied '${BODY}', uncovered '${CONTENT}'"
		fi
	else
		skip "noprofile rename: ${DENIED661} is not denied here, bodies not compared"
	fi

	# The effect: the source is still there and readable, the new name is not.
	BODY=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${SRC661}")
	if echo "$BODY" | grep -q "ORIGINAL CONTENT"; then
		pass "noprofile rename: the source is unchanged"
	else
		fail "noprofile rename: the source is unchanged" "answer was '${BODY}'"
	fi
	BODY=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds?dslevel=${NEW661}")
	assert_json_field "$BODY" '.items | length' "0" "noprofile rename: the new name is not cataloged"

	# The caller's own qualifier needs no profile.
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${SRC661}\"}}" \
		"${BASE_URL}/zosmf/restfiles/ds/${OWN661}")
	assert_http_status "204" "$HTTP_CODE" "noprofile rename: a rename within the own qualifier still works"

	for DS in "$SRC661" "$OWN661" "$NEW661"; do
		curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${DS}"
	done
fi

# --- Non-admin refusals (needs a second, ordinary userid) ---
#
# The checks above run as whoever MVSMF_USER is. On a system where that is an
# admin, only ONE attribute is refusable (ALTER under a prefix the admin group
# does not hold), so READ and UPDATE refusals are unreachable and the suite
# cannot see a regression in either. Give the mbt target a further user test2,
# an ordinary userid, to cover them:
#
#   [target.<name>.mvsmf.users.test2]
#   user     = "..."
#   password = { keychain = "..." }
#
# This is also the only place the refusal is verified by its EFFECT rather than
# its answer: the target exists and holds known content, so a gate that sends
# the refusal and performs the operation anyway is caught here even if the
# console is not consulted.

echo ""
echo "--- Authorization: non-admin refusals (issue #228) ---"

if [ -z "${MVSMF_CURLRC2:-}" ]; then
	skip "auth: non-admin refusals (give the mbt target a further user test2 to enable)"
else
	VICTIM="${MVSMF_USER}.CURL.A228"
	ABEND_BEFORE2=$(mtt_abend_count)

	curl -s -o /dev/null -X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		--data-binary '{"dsorg":"PS","alcunit":"TRK","primary":1,"secondary":1,"recfm":"FB","lrecl":80,"blksize":800}' \
		"${BASE_URL}/zosmf/restfiles/ds/${VICTIM}"
	curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" -H "Content-Type: text/plain" \
		--data-binary "ORIGINAL CONTENT" \
		"${BASE_URL}/zosmf/restfiles/ds/${VICTIM}"

	# READ is permitted -- the generic profile grants it -- so this is the
	# control that proves the id is not simply refused everything.
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC2" \
		"${BASE_URL}/zosmf/restfiles/ds/${VICTIM}")
	assert_http_status "200" "$HTTP_CODE" "auth2: read of another user's data set is permitted"

	# UPDATE and ALTER on someone else's data set are not.
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC2" \
		-H "Content-Type: text/plain" --data-binary "OVERWRITTEN" \
		"${BASE_URL}/zosmf/restfiles/ds/${VICTIM}")
	assert_http_status "500" "$HTTP_CODE" "auth2: write to another user's data set is refused"

	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X DELETE -K "$MVSMF_CURLRC2" \
		"${BASE_URL}/zosmf/restfiles/ds/${VICTIM}")
	assert_http_status "500" "$HTTP_CODE" "auth2: delete of another user's data set is refused"

	# The effect, which is the part the response cannot show.
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${VICTIM}")
	assert_http_status "200" "$HTTP_CODE" "auth2: the refused delete did not delete"

	CONTENT=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${VICTIM}")
	if echo "$CONTENT" | grep -q "ORIGINAL CONTENT"; then
		pass "auth2: the refused write did not write"
	else
		fail "auth2: the refused write did not write" "content is now: ${CONTENT}"
	fi

	assert_no_new_abend "$ABEND_BEFORE2" "auth2: no handler abend from any refusal"

	# An ordinary user keeps full control of their own qualifier -- RAKF grants
	# the owner READ/UPDATE/ALTER implicitly, which the generic DATASET * READ
	# rule alone would not suggest. If this breaks, the checks are too strict.
	OWN="${MVSMF_USER2}.CURL.OWN228"
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC2" \
		-H "Content-Type: application/json" \
		--data-binary '{"dsorg":"PS","alcunit":"TRK","primary":1,"secondary":1,"recfm":"FB","lrecl":80,"blksize":800}' \
		"${BASE_URL}/zosmf/restfiles/ds/${OWN}")
	assert_http_status "201" "$HTTP_CODE" "auth2: create in own qualifier"

	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC2" \
		-H "Content-Type: text/plain" --data-binary "own data" \
		"${BASE_URL}/zosmf/restfiles/ds/${OWN}")
	assert_http_status "204" "$HTTP_CODE" "auth2: write in own qualifier"

	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X DELETE -K "$MVSMF_CURLRC2" \
		"${BASE_URL}/zosmf/restfiles/ds/${OWN}")
	assert_http_status "204" "$HTTP_CODE" "auth2: delete in own qualifier"

	# #317: a create refused for authority must be INDISTINGUISHABLE from the
	# space failure above -- that is what the reference does.
	RESP=$(curl -s -w '\n%{http_code}' -X POST -K "$MVSMF_CURLRC2" \
		-H "Content-Type: application/json" \
		--data-binary '{"dsorg":"PS","alcunit":"TRK","primary":1,"secondary":1,"recfm":"FB","lrecl":80,"blksize":800}' \
		"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.HOLE317")
	HTTP_CODE=$(echo "$RESP" | tail -1)
	CONTENT=$(echo "$RESP" | sed '$d')
	assert_http_status "500" "$HTTP_CODE" "auth2: create under another user's qualifier is refused"

	if [ -n "${ALLOC_FAIL_BODY:-}" ] && [ "$CONTENT" = "$ALLOC_FAIL_BODY" ]; then
		pass "auth2: the refusal is indistinguishable from a space failure (matches z/OSMF)"
	else
		fail "auth2: the refusal is indistinguishable from a space failure (matches z/OSMF)" \
			"authority body '${CONTENT}' differs from space body '${ALLOC_FAIL_BODY:-<unset>}'"
	fi

	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.HOLE317")
	assert_http_status "404" "$HTTP_CODE" "auth2: the refused create created nothing"

	# #621: on some MVS service levels an allocation that RAKF refuses ends in
	# abend S130 instead of failing, so every way of asking has to be turned
	# away before it gets there -- and again the twentieth time.
	REFUSED=0
	for _ in $(seq 20); do
		BODY=$(curl -s -X POST -K "$MVSMF_CURLRC2" \
			-H "Content-Type: application/json" \
			--data-binary '{"dsorg":"PS","alcunit":"TRK","primary":1,"secondary":1,"recfm":"FB","lrecl":80,"blksize":800}' \
			"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.HOLE317")
		if [ "$BODY" = "${ALLOC_FAIL_BODY:-<unset>}" ]; then
			REFUSED=$((REFUSED + 1))
		fi
	done
	if [ "$REFUSED" = "20" ]; then
		pass "auth2: 20 refused creates give the same answer"
	else
		fail "auth2: 20 refused creates give the same answer" "only ${REFUSED} of 20 did"
	fi

	for SHAPE in '{"dsorg":"PO","alcunit":"TRK","primary":1,"secondary":1,"dirblk":5,"recfm":"FB","lrecl":80,"blksize":800}' \
		"{\"like\":\"${VICTIM}\"}"; do
		BODY=$(curl -s -X POST -K "$MVSMF_CURLRC2" \
			-H "Content-Type: application/json" --data-binary "$SHAPE" \
			"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.HOLE317")
		if [ "$BODY" = "${ALLOC_FAIL_BODY:-<unset>}" ]; then
			pass "auth2: refused create, body ${SHAPE}"
		else
			fail "auth2: refused create, body ${SHAPE}" "answer was '${BODY}'"
		fi
	done

	assert_no_new_abend "$ABEND_BEFORE2" "auth2: no handler abend from a refused create"

	# Nothing of the refused requests may still hold the name.
	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		--data-binary '{"dsorg":"PS","alcunit":"TRK","primary":1,"secondary":1,"recfm":"FB","lrecl":80,"blksize":800}' \
		"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.HOLE317")
	assert_http_status "201" "$HTTP_CODE" "auth2: the owner can create the name that was refused"

	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.HOLE317" || true
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${VICTIM}" || true
fi

# --- Lower-case names are folded to upper case (issue #334) ---
#
# Every files endpoint used to take the name exactly as typed, so a lower-case
# request found nothing: the catalog, the VTOC and a PDS directory are all upper
# case. Real z/OSMF folds both the {dataset-name} path variable and the dslevel
# query value -- measured against z/OSMF 29 -- so mvsMF has to as well.
#
# This is the class of bug the Zowe suite structurally CANNOT catch: the CLI
# folds the name client-side before it reaches the wire, so zowe-datasets.sh
# sends upper case no matter what is typed. Only curl can see it, which is why
# these cases live here.
echo ""
echo "--- Lower-case names are folded (issue #334) ---"

PDS_LOWER=$(echo "$TEST_PDS" | tr '[:upper:]' '[:lower:]')

# a member to look for, written under the upper-case name
curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary "FOLDED" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(FOLD1)"

# 1. dslevel= -- the reported symptom: an empty listing, not an error
COUNT=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${PDS_LOWER}" |
	jq -r '.items | length' 2>/dev/null)
if [ "${COUNT:-0}" -ge 1 ]; then
	pass "lower-case dslevel finds the data set"
else
	fail "lower-case dslevel finds the data set" \
		"expected at least one item, got '${COUNT:-<none>}'"
fi

# 2. member list under a lower-case data set name
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${PDS_LOWER}/member")
assert_http_status "200" "$HTTP_CODE" "lower-case dsname: member list"

# 3. read a member, both names lower case
CONTENT=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${PDS_LOWER}(fold1)")
if echo "$CONTENT" | grep -q "FOLDED"; then
	pass "lower-case dsname and member: read"
else
	fail "lower-case dsname and member: read" \
		"expected the member content, got '${CONTENT}'"
fi

# 4. a write through the lower-case name must land on the UPPER-case member --
#    proving the name was folded, not that a second lower-case name was created
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary "WRITTEN VIA LOWER CASE" \
	"${BASE_URL}/zosmf/restfiles/ds/${PDS_LOWER}(fold2)")
assert_http_status "204" "$HTTP_CODE" "lower-case dsname and member: write"

CONTENT=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(FOLD2)")
if echo "$CONTENT" | grep -q "WRITTEN VIA LOWER CASE"; then
	pass "the lower-case write landed on the upper-case member"
else
	fail "the lower-case write landed on the upper-case member" \
		"reading ${TEST_PDS}(FOLD2) gave '${CONTENT}'"
fi

# 5. delete through the lower-case name
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${PDS_LOWER}(fold2)")
assert_http_status "204" "$HTTP_CODE" "lower-case dsname and member: delete"

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(FOLD1)"

# --- A hyphen in a qualifier survives the level listing (issue #402) ---
#
# A '-' is valid in a qualifier after its first character. The level listing
# comes from libc370's __listds(), which read the name out of the LISTCAT
# output with '-' as a delimiter -- the same character as the dashes in
# "NONVSAM ------- name" -- so the name ended at its first hyphen
# (libc370#519, fixed in 2.10.2). mvsMF then looked up the short name, found
# no DSCB and listed it with empty attributes. Only the LEVEL listing went that
# way: a dslevel naming the data set exactly takes __locate() instead, and a
# GET by name never lists at all. So the checks below list the level above.
echo ""
echo "--- Hyphen in a qualifier survives the level listing (issue #402) ---"

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_HYPH}"
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":0}' \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_HYPH}")
assert_http_status "201" "$HTTP_CODE" "create ${TEST_HYPH}"

HYPH_STUB="${TEST_HYPH%%-*}"
CONTENT=$(curl -s -K "$MVSMF_CURLRC" -H "X-IBM-Attributes: base" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${MVSMF_USER}.CURL")
ITEM=$(echo "$CONTENT" | jq -c --arg dsn "$TEST_HYPH" \
	'[.items[] | select(.dsname == $dsn)][0] // empty' 2>/dev/null)
if [ -n "$ITEM" ]; then
	pass "the level listing names ${TEST_HYPH} whole"
	assert_json_field "$ITEM" '.dsorg' "PS" "its attributes are the data set's"
	assert_json_field "$ITEM" '.recfm' "FB" "its attributes are the data set's"
	assert_json_field "$ITEM" '.lrecl' "80" "its attributes are the data set's"
else
	fail "the level listing names ${TEST_HYPH} whole" \
		"names: $(echo "$CONTENT" | jq -r '[.items[].dsname] | join(" ")' 2>/dev/null)"
fi
STUBS=$(echo "$CONTENT" | jq --arg dsn "$HYPH_STUB" \
	'[.items[] | select(.dsname == $dsn)] | length' 2>/dev/null)
if [ "${STUBS:-0}" = "0" ]; then
	pass "no entry cut at the hyphen (${HYPH_STUB})"
else
	fail "no entry cut at the hyphen (${HYPH_STUB})" \
		"the listing carries ${STUBS} entry named ${HYPH_STUB}"
fi

# the filter sees the whole name too: a pattern across the hyphen
CONTENT=$(curl -s -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${HYPH_STUB}-*")
assert_json_field "$CONTENT" \
	"any(.items[]; .dsname == \"${TEST_HYPH}\")" "true" \
	"dslevel=${HYPH_STUB}-* finds ${TEST_HYPH}"

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_HYPH}"

# --- An over-long dslevel is refused, not copied (issue #337) ---
#
# extract_level_prefix() used to strcpy() the raw query value into a 45-byte
# stack buffer, and httpd lets a query value reach CBUFSIZE = 4000. The lengths
# below are deliberately just over the limit rather than 4000: against a build
# without the fix these still exercise the overflow, and the point is to detect
# it, not to maximise the damage to the stand while doing so.
#
# The liveness check at the end is the actual assertion. A stack smash in the
# CGI is never cleaned up (mvslovers/httpd#154), so "the server still answers"
# is what separates a fixed build from one that happened not to crash yet.
echo ""
echo "--- Over-long dslevel is refused (issue #337) ---"

LEVEL44=$(printf 'A%.0s' $(seq 1 44))
LEVEL45=$(printf 'A%.0s' $(seq 1 45))
LEVEL200=$(printf 'A%.0s' $(seq 1 200))

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${LEVEL44}")
assert_http_status "200" "$HTTP_CODE" "dslevel at the 44-character limit is accepted"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${LEVEL45}")
assert_http_status "400" "$HTTP_CODE" "dslevel one character over the limit is refused"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${LEVEL200}")
assert_http_status "400" "$HTTP_CODE" "a 200-character dslevel is refused"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member")
assert_http_status "200" "$HTTP_CODE" "the server still answers after the over-long dslevels"

# --- An over-long name in the PATH is refused too (issue #337) ---
#
# dslevel was not the only door. get_fb_record_count() and is_pds() copied
# dsname into a 44-byte dsn44 with a bare memcpy(..., strlen(dsname)), and the
# sequential GET/DELETE/POST handlers had no length check on dsname at all --
# only the two member handlers did. So an over-long name in the path was the
# same stack smash. The fold refuses it; dsn44_len() clamps behind that.
echo ""
echo "--- Over-long name in the path is refused (issue #337) ---"

NAME45=$(printf 'A%.0s' $(seq 1 45))

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${NAME45}")
assert_http_status "400" "$HTTP_CODE" "over-long dsname in the path is refused"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(${NAME45})")
assert_http_status "400" "$HTTP_CODE" "over-long member name in the path is refused"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member")
assert_http_status "200" "$HTTP_CODE" "the server still answers after the over-long path names"

# --- Create and rename accept lower case too (issue #334) ---
#
# Both are changed code and neither was covered. The rename cases matter most:
# process_rename() takes its source name from the JSON control body, not the
# URL, and that is the one fold done in place (value == out).
echo ""
echo "--- Create and rename fold lower case (issue #334) ---"

FOLD_NEW="${MVSMF_USER}.CURL.FOLDNEW"
FOLD_SRC="${MVSMF_USER}.CURL.FOLDSRC"
FOLD_DST="${MVSMF_USER}.CURL.FOLDDST"
FOLD_NEW_LOWER=$(echo "$FOLD_NEW" | tr '[:upper:]' '[:lower:]')
FOLD_SRC_LOWER=$(echo "$FOLD_SRC" | tr '[:upper:]' '[:lower:]')

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${FOLD_NEW}" || true
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${FOLD_SRC}" || true
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${FOLD_DST}" || true

ALLOC='{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1}'

# create through a lower-case name ...
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" -d "$ALLOC" \
	"${BASE_URL}/zosmf/restfiles/ds/${FOLD_NEW_LOWER}")
assert_http_status "201" "$HTTP_CODE" "create through a lower-case name"

# ... and the data set exists under the upper-case name
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${FOLD_NEW}")
assert_http_status "200" "$HTTP_CODE" "the lower-case create landed on the upper-case name"

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${FOLD_NEW}"

# data set rename with a lower-case source in the control body
curl -s -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" -d "$ALLOC" \
	"${BASE_URL}/zosmf/restfiles/ds/${FOLD_SRC}"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${FOLD_SRC_LOWER}\"}}" \
	"${BASE_URL}/zosmf/restfiles/ds/${FOLD_DST}")
assert_http_status "204" "$HTTP_CODE" "rename with a lower-case source data set"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${FOLD_DST}")
assert_http_status "200" "$HTTP_CODE" "the renamed data set is there"

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${FOLD_DST}"
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${FOLD_SRC}"

# member rename with a lower-case source member in the control body
curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary "RENAME ME" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(FOLD3)"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${TEST_PDS}\",\"member\":\"fold3\"}}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(FOLD4)")
assert_http_status "204" "$HTTP_CODE" "rename with a lower-case source member"

CONTENT=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(FOLD4)")
if echo "$CONTENT" | grep -q "RENAME ME"; then
	pass "the renamed member kept its content"
else
	fail "the renamed member kept its content" "got '${CONTENT}'"
fi

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(FOLD4)"

# An over-long member name in the control body must not rename a DIFFERENT
# member. extract_json_string() truncates a value that does not fit and still
# returns 0, so a target buffer sized to the 8-character limit would turn
# "ABCDEFGHIJ" into "ABCDEFGH" -- an existing member -- and __renmem() would
# rename that one and answer 204. The extraction buffer is deliberately wider
# than the limit so the length refusal happens on the real value.
curl -s -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary "DO NOT RENAME ME" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ABCDEFGH)"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	--data-binary "{\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${TEST_PDS}\",\"member\":\"ABCDEFGHIJ\"}}" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(WRONGTGT)")
if [ "$HTTP_CODE" = "204" ]; then
	fail "an over-long source member is not truncated into a real one" \
		"got HTTP 204 -- the rename hit a different member"
else
	pass "an over-long source member is refused (HTTP $HTTP_CODE)"
fi

CONTENT=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ABCDEFGH)")
if echo "$CONTENT" | grep -q "DO NOT RENAME ME"; then
	pass "the truncation target was left alone"
else
	fail "the truncation target was left alone" \
		"ABCDEFGH no longer holds its content -- it was renamed by a truncated name"
fi

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(ABCDEFGH)"
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}(WRONGTGT)" || true

# --- Create modelled on an existing data set: like= (issue #338) ---
#
# This is what `zowe files cp ds` sends -- {"like":"SRC","blksize":19040} -- and
# a body with none of the five otherwise-required fields used to come back
# "Invalid or missing allocation parameters".
#
# The 201 proves nothing on its own: the point is whether the attributes were
# actually taken from the model, so every case reads them back off the listing.
echo ""
echo "--- Create with like= (issue #338) ---"

LIKE_NEW="${MVSMF_USER}.CURL.LIKENEW"
LIKE_OVR="${MVSMF_USER}.CURL.LIKEOVR"

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${LIKE_NEW}" || true
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${LIKE_OVR}" || true

# the model's own attributes, straight from the listing
MODEL=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds?dslevel=${TEST_PDS}")
M_DSORG=$(echo "$MODEL" | jq -r '.items[0].dsorg')
M_RECFM=$(echo "$MODEL" | jq -r '.items[0].recfm')
M_LRECL=$(echo "$MODEL" | jq -r '.items[0].lrecl')
M_BLKSZ=$(echo "$MODEL" | jq -r '.items[0].blksz')

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "{\"like\":\"${TEST_PDS}\"}" \
	"${BASE_URL}/zosmf/restfiles/ds/${LIKE_NEW}")
assert_http_status "201" "$HTTP_CODE" "create with like= only"

NEWDS=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds?dslevel=${LIKE_NEW}")
assert_json_field "$NEWDS" '.items[0].dsorg' "$M_DSORG" "like: dsorg copied from the model"
assert_json_field "$NEWDS" '.items[0].recfm' "$M_RECFM" "like: recfm copied from the model"
assert_json_field "$NEWDS" '.items[0].lrecl' "$M_LRECL" "like: lrecl copied from the model"
assert_json_field "$NEWDS" '.items[0].blksz' "$M_BLKSZ" "like: blksize copied from the model"

# the new PDS must actually be usable as one -- a directory with no blocks is
# the failure mode LIKE_DIRBLK exists to avoid, and it only shows on a write
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary "MEMBER IN A MODELLED PDS" \
	"${BASE_URL}/zosmf/restfiles/ds/${LIKE_NEW}(LIKEMBR)")
assert_http_status "204" "$HTTP_CODE" "like: the modelled PDS takes a member"

# an explicit field overrides the model
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "{\"like\":\"${TEST_PDS}\",\"blksize\":800}" \
	"${BASE_URL}/zosmf/restfiles/ds/${LIKE_OVR}")
assert_http_status "201" "$HTTP_CODE" "create with like= plus an override"

OVRDS=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds?dslevel=${LIKE_OVR}")
assert_json_field "$OVRDS" '.items[0].blksz' "800" "like: an explicit blksize wins over the model"
assert_json_field "$OVRDS" '.items[0].lrecl' "$M_LRECL" "like: the unspecified lrecl still comes from the model"

# a model that does not exist is a 404, not the generic dynalloc 500
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "{\"like\":\"${MVSMF_USER}.NO.SUCH.MODEL\"}" \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.LIKEBAD")
assert_http_status "404" "$HTTP_CODE" "like: a missing model is a 404"

# ... and it created nothing
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.LIKEBAD")
assert_http_status "404" "$HTTP_CODE" "like: the refused create created nothing"

# an over-long model name must be refused, not truncated into a real one
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "{\"like\":\"$(printf 'A%.0s' $(seq 1 60))\"}" \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.LIKEBAD")
if [ "$HTTP_CODE" = "201" ]; then
	fail "like: an over-long model name is refused" \
		"got HTTP 201 -- a truncated name was accepted as a model"
else
	pass "like: an over-long model name is refused (HTTP $HTTP_CODE)"
fi

# a body with neither like= nor the five required fields is still a 400
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" -d '{"recfm":"FB"}' \
	"${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.LIKEBAD")
assert_http_status "400" "$HTTP_CODE" "no like= and incomplete parameters is still a 400"

# --- like= and the allocation unit -----------------------------------------
#
# model_alloc() answers in TRACKS whatever unit the model was allocated in. The
# derived primary is guarded by forcing TRK, and it is easy to believe that
# covers the secondary too. It does not: with an explicit primary the client's
# unit governs, and a derived track count emitted under CYL over-allocates every
# extent about fifteenfold.
#
# Nothing in the listing reports the secondary quantity, which is why this needs
# ?fn=dscb -- asserting only on what the listing shows would pass either way,
# and that is how this got shipped in the first place.

DSCB_SEC() { curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=dscb&dsn=$1" | jq -r '.secondary'; }
DSCB_UNIT() { curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=dscb&dsn=$1" | jq -r '.spacu'; }

DEV_BUILD=0
mvsmf_dev_build "${BASE_URL}/zosmf/info" && DEV_BUILD=1

if [[ "$DEV_BUILD" == 1 ]]; then
	assert_json_field "$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=dscb&dsn=${LIKE_NEW}")" 	'.spacu' "TRK" "like: a fully derived allocation is stated in tracks"
else
	skip "like: derived allocation in tracks (needs ?fn=dscb, development builds only)"
fi

LIKE_CYL="${MVSMF_USER}.CURL.LIKECYL"
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${LIKE_CYL}" || true

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" 	-H "Content-Type: application/json" 	-d "{\"like\":\"${TEST_PDS}\",\"primary\":1,\"alcunit\":\"CYL\"}" 	"${BASE_URL}/zosmf/restfiles/ds/${LIKE_CYL}")
assert_http_status "201" "$HTTP_CODE" "like: create with an explicit primary in cylinders"

if [[ "$DEV_BUILD" == 1 ]]; then
	CYL_UNIT=$(DSCB_UNIT "${LIKE_CYL}")
	CYL_SEC=$(DSCB_SEC "${LIKE_CYL}")
	MODEL_SEC=$(DSCB_SEC "${TEST_PDS}")

	if [ "$CYL_UNIT" = "CYL" ]; then
		pass "like: an explicit alcunit is honoured (CYL)"
	else
		fail "like: an explicit alcunit is honoured (CYL)" "got spacu=${CYL_UNIT}"
	fi

	# the derived, track-denominated secondary must not have been emitted as cylinders
	if [ "${CYL_SEC:-0}" = "0" ]; then
		pass "like: no track-denominated secondary is emitted under CYL"
	else
		fail "like: no track-denominated secondary is emitted under CYL" 		"secondary=${CYL_SEC} under spacu=${CYL_UNIT} (model's own secondary is ${MODEL_SEC} tracks) -- a track count written as cylinders over-allocates every extent"
	fi
else
	skip "like: alcunit and secondary under CYL (needs ?fn=dscb, development builds only)"
fi

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${LIKE_CYL}"

# --- like= a sequential model, but asking for a PDS -------------------------
#
# dirblk keys off the dsorg actually going out, not the model's: a PS model with
# an explicit dsorg=PO would otherwise be allocated with zero directory blocks.
LIKE_PS="${MVSMF_USER}.CURL.LIKEPS"
LIKE_PO="${MVSMF_USER}.CURL.LIKEPO"
for D in "$LIKE_PS" "$LIKE_PO"; do
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${D}" || true
done

curl -s -o /dev/null -X POST -K "$MVSMF_CURLRC" -H "Content-Type: application/json" 	-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1}' 	"${BASE_URL}/zosmf/restfiles/ds/${LIKE_PS}"

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" 	-H "Content-Type: application/json" 	-d "{\"like\":\"${LIKE_PS}\",\"dsorg\":\"PO\"}" 	"${BASE_URL}/zosmf/restfiles/ds/${LIKE_PO}")
assert_http_status "201" "$HTTP_CODE" "like: a PS model with an explicit dsorg=PO"

# the proof is that it works as a PDS -- zero directory blocks only shows here
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null -X PUT -K "$MVSMF_CURLRC" 	-H "Content-Type: application/octet-stream" --data-binary "MEMBER" 	"${BASE_URL}/zosmf/restfiles/ds/${LIKE_PO}(DIRMBR)")
assert_http_status "204" "$HTTP_CODE" "like: that PDS got directory blocks and takes a member"

for D in "$LIKE_PS" "$LIKE_PO"; do
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${D}"
done

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${LIKE_NEW}"
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${LIKE_OVR}"

# =========================================================================
# Create: only known values for dsorg, recfm and alcunit (#616)
# =========================================================================
echo ""
echo "--- Create: values of dsorg, recfm and alcunit (issue #616) ---"

VAL_DS="${MVSMF_USER}.CURL.VALUES"
VAL_MODEL="${MVSMF_USER}.CURL.VALMODEL"

val_delete() {	# val_delete <dsn>
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/$1" 2>/dev/null || true
}

val_create() {	# val_create <body> -> HTTP code
	curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" -d "$1" \
		"${BASE_URL}/zosmf/restfiles/ds/${VAL_DS}"
}

val_body() {	# val_body <dsorg> <recfm> <alcunit>
	printf '{"dsorg":"%s","recfm":"%s","alcunit":"%s","lrecl":80,"blksize":3120,"primary":1,"secondary":1,"dirblk":%s}' \
		"$1" "$2" "$3" "$(case "$1" in [Pp][Oo]*) echo 5 ;; *) echo 0 ;; esac)"
}

val_accepted() {	# val_accepted <label> <body>
	val_delete "$VAL_DS"
	assert_http_status "201" "$(val_create "$2")" "values: $1"
}

# 400, and nothing of that name afterwards
val_refused() {	# val_refused <label> <body>
	local count
	val_delete "$VAL_DS"
	assert_http_status "400" "$(val_create "$2")" "values: $1"
	count=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds?dslevel=${VAL_DS}" \
		| jq -r '.items | length' 2>/dev/null)
	if [ "$count" = "0" ]; then
		pass "values: $1: nothing was created"
	else
		fail "values: $1: nothing was created" "${VAL_DS} listed ${count:-?} time(s)"
	fi
}

val_delete "$VAL_MODEL"
assert_http_status "201" "$(curl -s -w '%{http_code}' -o /dev/null -X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" -d "$(val_body PS FB TRK)" \
	"${BASE_URL}/zosmf/restfiles/ds/${VAL_MODEL}")" "values: create the model"

# --- accepted, without like= ---
val_accepted "dsorg PS, recfm FB, alcunit TRK" "$(val_body PS FB TRK)"
val_accepted "lower case values" "$(val_body po fb trk)"
val_accepted "dsorg DA, recfm F, alcunit CYL" "$(val_body DA F CYL)"
val_accepted "dsorg PSU, recfm VBA" "$(val_body PSU VBA TRK)"
val_accepted "recfm FBM" "$(val_body PS FBM TRK)"
val_accepted "recfm U" '{"dsorg":"PS","recfm":"U","blksize":3120,"lrecl":0,"primary":1}'
val_accepted "empty dsorg, as before" "$(val_body '' FB TRK)"
val_accepted "empty recfm, as before" "$(val_body PS '' TRK)"
val_accepted "empty alcunit" "$(val_body PS FB '')"
if [[ "$DEV_BUILD" == 1 ]]; then
	assert_json_field "$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=dscb&dsn=${VAL_DS}")" \
		'.spacu' "TRK" "values: an empty alcunit allocates in tracks"
else
	skip "values: an empty alcunit allocates in tracks (needs ?fn=dscb, development builds only)"
fi

# --- refused, without like= ---
val_refused "dsorg unknown" "$(val_body PX FB TRK)"
val_refused "dsorg known value plus one letter" "$(val_body PSX FB TRK)"
val_refused "dsorg too long" "$(val_body PSUXXXXXXXXXX FB TRK)"
val_refused "recfm letter twice" "$(val_body PS FBB TRK)"
val_refused "recfm A and M" "$(val_body PS FAM TRK)"
val_refused "recfm wrong first letter" "$(val_body PS BF TRK)"
val_refused "recfm unknown letter" "$(val_body PS FBX TRK)"
val_refused "recfm with a special character" "$(val_body PS F-B TRK)"
val_refused "recfm too long" "$(val_body PS FBSTAXXXXXXXX TRK)"
val_refused "alcunit BLK" "$(val_body PS FB BLK)"
val_refused "alcunit block length" "$(val_body PS FB 800)"
val_refused "alcunit known value plus one letter" "$(val_body PS FB TRKS)"
val_refused "alcunit too long" "$(val_body PS FB TRKXXXXXXXXXX)"

# --- with like= ---
val_accepted "like: all three given" \
	"{\"like\":\"${VAL_MODEL}\",\"dsorg\":\"ps\",\"recfm\":\"vb\",\"alcunit\":\"cyl\",\"primary\":1}"
val_accepted "like: all three empty" \
	"{\"like\":\"${VAL_MODEL}\",\"dsorg\":\"\",\"recfm\":\"\",\"alcunit\":\"\"}"
if [[ "$DEV_BUILD" == 1 ]]; then
	assert_json_field "$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/test?fn=dscb&dsn=${VAL_DS}")" \
		'.spacu' "TRK" "values: like: an empty alcunit allocates in tracks"
else
	skip "values: like: an empty alcunit allocates in tracks (needs ?fn=dscb, development builds only)"
fi
val_refused "like: dsorg unknown" "{\"like\":\"${VAL_MODEL}\",\"dsorg\":\"PX\"}"
val_refused "like: recfm unknown letter" "{\"like\":\"${VAL_MODEL}\",\"recfm\":\"FBX\"}"
val_refused "like: alcunit BLK" "{\"like\":\"${VAL_MODEL}\",\"alcunit\":\"BLK\"}"
val_refused "like: alcunit unknown, unit derived from the model" \
	"{\"like\":\"${VAL_MODEL}\",\"alcunit\":\"XXX\"}"

val_delete "$VAL_DS"
val_delete "$VAL_MODEL"

# =========================================================================
# A read error mid-body must reach the client as a broken transfer (#421)
# =========================================================================
echo ""
echo "--- Read error mid-body: no clean end (issue #421) ---"

# The fixture (tests/jcl/wronglen.jcl) is a data set whose label says VB/129
# while its first block is a 160-byte FB block, so every read of it ends in a
# wrong-length record: MVSMF106E on the console, after the 200 has gone out.
# The only honest answer left then is to break the connection. Before #421 the
# chunked body was closed with a clean terminator instead: 200, curl exit 0,
# and an empty body that looked complete.
#
# A data set that was allocated and never opened (no end-of-file mark) is the
# case that was reported, but it is no fixture: whether its read fails depends
# on what earlier data sets left on its tracks -- measured on mvsdev, 1 of 2.
WLEN_DSN="${MVSMF_USER}.CURL.WRONGLEN"

wlen_errors() {
	curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restconsoles/v1/log?timeRange=5m" 2>/dev/null \
		| grep -o "MVSMF106E I/O ERROR READING ${WLEN_DSN} " | wc -l | tr -d ' '
}

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${WLEN_DSN}" 2>/dev/null || true

WLEN_JCL=$(sed "s/@DSN@/${WLEN_DSN}/" "${SCRIPT_DIR}/jcl/wronglen.jcl")
WLEN_JOB=$(curl -s -X PUT -K "$MVSMF_CURLRC" -H "Content-Type: text/plain" \
	--data-binary "$WLEN_JCL" "${BASE_URL}/zosmf/restjobs/jobs" | jq -r '.jobid // empty')

WLEN_RC=""
if [ -n "$WLEN_JOB" ]; then
	for _ in $(seq 1 30); do
		WLEN_RC=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restjobs/jobs/WRONGLEN/${WLEN_JOB}" \
			| jq -r 'select(.status == "OUTPUT") | .retcode // empty')
		[ -n "$WLEN_RC" ] && break
		sleep 1
	done
fi

if [ "$WLEN_RC" != "CC 0000" ]; then
	# created through the API under test -- its absence is red, not a skip (#304)
	fail "wronglen: fixture job" "job '${WLEN_JOB:-none}' ended '${WLEN_RC:-not at all}'"
else
	BEFORE=$(wlen_errors)
	curl -s -o /dev/null -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${WLEN_DSN}"
	CURL_RC=$?
	AFTER=$(wlen_errors)

	if [ "$AFTER" = "$BEFORE" ]; then
		fail "wronglen: the read reports an I/O error" \
			"no new MVSMF106E for ${WLEN_DSN}: the fixture did not fail its read, so nothing below was tested"
	elif [ "$CURL_RC" -ne 0 ]; then
		pass "wronglen: a read error breaks the transfer (curl exit ${CURL_RC})"
	else
		fail "wronglen: a read error breaks the transfer" \
			"MVSMF106E was written, but the response ended cleanly (curl exit 0): a truncated body that looks complete"
	fi
fi

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${WLEN_DSN}" 2>/dev/null || true
[ -n "$WLEN_JOB" ] && curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restjobs/jobs/WRONGLEN/${WLEN_JOB}" 2>/dev/null

# --- Size and fill of a data set with more than three extents (issue #370) ---
# The listing used to add up the three extents of the format-1 DSCB and stop;
# extents 4-16 are in the format-3 DSCB. With one track for the primary and one
# for every secondary, a data set's size in tracks IS its extent count, so the
# listing can be checked against itself: sizex must equal extx, and used (the
# last used track against sizex) can no longer pass 100.
echo ""
echo "--- List Datasets (more than three extents, issue #370) ---"

EXT_DSN="${MVSMF_USER}.CURL.EXTENTS"
curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${EXT_DSN}" 2>/dev/null || true

BODY='{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":6160,"alcunit":"TRK","primary":1,"secondary":1}'
HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X POST -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/json" \
	-d "$BODY" \
	"${BASE_URL}/zosmf/restfiles/ds/${EXT_DSN}")
assert_http_status "201" "$HTTP_CODE" "extents: create the one-track data set"

# 2400 records of 80 bytes are 32 blocks of 6160: more than three tracks on a
# 3390 (8 blocks a track), and still within 16 extents where a track holds only
# two or three
HTTP_CODE=$(seq 1 2400 | awk '{ printf "EXTENT FIXTURE RECORD %05d\n", $1 }' \
	| curl -s -w '%{http_code}' -o /dev/null \
	-X PUT -K "$MVSMF_CURLRC" \
	-H "Content-Type: application/octet-stream" \
	--data-binary @- \
	"${BASE_URL}/zosmf/restfiles/ds/${EXT_DSN}")
assert_http_status "204" "$HTTP_CODE" "extents: write enough records to take secondary extents"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${EXT_DSN}")
HTTP_CODE=$(echo "$BODY" | tail -1)
CONTENT=$(echo "$BODY" | sed '$d')
assert_http_status "200" "$HTTP_CODE" "extents: list the data set"

EXT_X=$(echo "$CONTENT" | jq -r '.items[0].extx // empty' 2>/dev/null) || EXT_X=""
EXT_SIZEX=$(echo "$CONTENT" | jq -r '.items[0].sizex // empty' 2>/dev/null) || EXT_SIZEX=""
EXT_USED=$(echo "$CONTENT" | jq -r '.items[0].used // empty' 2>/dev/null) || EXT_USED=""

if [ -z "$EXT_X" ] || [ "$EXT_X" -lt 4 ] 2>/dev/null; then
	# the fixture is made through the API under test, so this is red (#304)
	fail "extents: the fixture reaches more than three extents" "extx='${EXT_X}', sizex='${EXT_SIZEX}'"
else
	pass "extents: the fixture reaches more than three extents (extx=${EXT_X})"
	if [ "$EXT_SIZEX" = "$EXT_X" ]; then
		pass "extents: sizex counts the extents past the third (sizex=${EXT_SIZEX}, extx=${EXT_X})"
	else
		fail "extents: sizex counts the extents past the third" \
			"sizex='${EXT_SIZEX}', extx='${EXT_X}': one track per extent, so they must agree"
	fi
	if [ "$EXT_USED" -ge 1 ] && [ "$EXT_USED" -le 100 ] 2>/dev/null; then
		pass "extents: used is a percentage (used=${EXT_USED})"
	else
		fail "extents: used is a percentage" "used='${EXT_USED}', expected 1..100"
	fi
fi

curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${EXT_DSN}" 2>/dev/null || true

# =========================================================================
# Records that cross a block boundary: VBS, and VB with BLKSIZE < LRECL+4
# (issue #570)
#
# libc370's fwrite() loses the tail of a record that has to be split over two
# blocks and still reports success (libc370#757), so the PUT answers 204 and
# the GET returns fewer lines -- or, from the damaged record on, nothing the
# reader can follow. The OPEN exit makes a VB data set spanned when
# LRECL+4 > BLKSIZE, which is why the second pair of rows is no VBS data set
# on paper and behaves as one.
#
# Each case is a pair: the failing attributes, and a control that differs only
# in that no record has to be split. The control is green on every library;
# the failing case is red until libc370 carries the fix, and its failure
# message says which of the two things broke (the line count or the bytes).
# =========================================================================
echo ""
echo "--- Spanned and block-crossing records: round trip (issue #570) ---"

SPAN_DSN="${MVSMF_USER}.CURL.SPAN"
SPAN_BODY="${MVSMF_CONN_DIR}/span.body"
SPAN_OUT="${MVSMF_CONN_DIR}/span.out"

# $1 label, $2 create attributes (JSON), $3 file with the text to write
span_roundtrip() {
	local label="$1" attrs="$2" body="$3"
	local want got put_code

	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${SPAN_DSN}" 2>/dev/null || true

	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
		-X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		-d "$attrs" \
		"${BASE_URL}/zosmf/restfiles/ds/${SPAN_DSN}")
	assert_http_status "201" "$HTTP_CODE" "${label}: create"

	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
		-X PUT -K "$MVSMF_CURLRC" \
		-H "Content-Type: text/plain" \
		--data-binary @"$body" \
		"${BASE_URL}/zosmf/restfiles/ds/${SPAN_DSN}")
	assert_http_status "204" "$HTTP_CODE" "${label}: write"
	put_code="$HTTP_CODE"

	HTTP_CODE=$(curl -s -w '%{http_code}' -o "$SPAN_OUT" \
		-K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${SPAN_DSN}")
	assert_http_status "200" "$HTTP_CODE" "${label}: read"

	want=$(wc -l < "$body" | tr -d ' ')
	got=$(wc -l < "$SPAN_OUT" | tr -d ' ')
	if [ "$got" = "$want" ]; then
		pass "${label}: all ${want} lines read back"
	else
		fail "${label}: all ${want} lines read back" \
			"read ${got} lines of ${want} -- the PUT answered ${put_code}"
	fi

	if cmp -s "$body" "$SPAN_OUT"; then
		pass "${label}: the text round-trips byte for byte"
	else
		fail "${label}: the text round-trips byte for byte" \
			"wrote $(wc -c < "$body" | tr -d ' ') bytes, read $(wc -c < "$SPAN_OUT" | tr -d ' '): $(cmp "$body" "$SPAN_OUT" 2>&1 | head -n 1)"
	fi

	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${SPAN_DSN}" 2>/dev/null || true
}

# 100 lines of 200 bytes: 000xxx...x, 001xxx...x, each 3 digits and 197 x
awk 'BEGIN { for (i = 0; i < 100; i++) { s = sprintf("%03d", i); while (length(s) < 200) s = s "x"; print s } }' \
	> "$SPAN_BODY"
if [ "$(wc -c < "$SPAN_BODY" | tr -d ' ')" != 20100 ]; then
	fail "span fixture: 100 lines of 200 bytes" "the generated body is $(wc -c < "$SPAN_BODY" | tr -d ' ') bytes, not 20100"
fi

echo ""
echo "--- VBS, LRECL 255, BLKSIZE 6233: 100 lines of 200 ---"
span_roundtrip "VBS 255/6233" \
	'{"dsorg":"PS","recfm":"VBS","lrecl":255,"blksize":6233,"alcunit":"TRK","primary":5,"secondary":5}' \
	"$SPAN_BODY"

echo ""
echo "--- VB, LRECL 255, BLKSIZE 6233: the same lines, none split (control) ---"
span_roundtrip "VB 255/6233" \
	'{"dsorg":"PS","recfm":"VB","lrecl":255,"blksize":6233,"alcunit":"TRK","primary":5,"secondary":5}' \
	"$SPAN_BODY"

# 79, 80, 81 and 10 bytes, told apart by letter, into one 255-byte block: the
# 81-byte record is the one that does not fit the space left in the block
{
	awk 'BEGIN { s = ""; while (length(s) < 79) s = s "a"; print s }'
	awk 'BEGIN { s = ""; while (length(s) < 80) s = s "b"; print s }'
	awk 'BEGIN { s = ""; while (length(s) < 81) s = s "c"; print s }'
	awk 'BEGIN { s = ""; while (length(s) < 10) s = s "d"; print s }'
} > "$SPAN_BODY"

echo ""
echo "--- VB, LRECL 255, BLKSIZE 255: lines of 79, 80, 81, 10 ---"
span_roundtrip "VB 255/255" \
	'{"dsorg":"PS","recfm":"VB","lrecl":255,"blksize":255,"alcunit":"TRK","primary":1,"secondary":1}' \
	"$SPAN_BODY"

echo ""
echo "--- VB, LRECL 255, BLKSIZE 259: the same lines, none split (control) ---"
span_roundtrip "VB 255/259" \
	'{"dsorg":"PS","recfm":"VB","lrecl":255,"blksize":259,"alcunit":"TRK","primary":1,"secondary":1}' \
	"$SPAN_BODY"

# Five short lines in a spanned data set: nothing to split, so this is green
# on every library and shows that the failures above are the split and not VBS
awk 'BEGIN { for (i = 1; i <= 5; i++) printf "VBS SHORT LINE %d\n", i }' > "$SPAN_BODY"

echo ""
echo "--- VBS, LRECL 255, BLKSIZE 6233: five short lines (control) ---"
span_roundtrip "VBS short lines" \
	'{"dsorg":"PS","recfm":"VBS","lrecl":255,"blksize":6233,"alcunit":"TRK","primary":1,"secondary":1}' \
	"$SPAN_BODY"

# One line of LRECL-8 = 247 bytes, the longest record a spanned data set takes:
# libc370's write routine (@@awrite.asm, WRITEVAT) abends U0002 for a record
# whose length plus RDW plus four more exceeds LRECL (#578). RECFM=V without
# spanning takes LRECL-4; this is the limit of the spanned ones, and it holds
# with libc370 2.25.1 and 2.29.1 alike.
awk 'BEGIN { s = ""; while (length(s) < 247) s = s "z"; print s }' > "$SPAN_BODY"

echo ""
echo "--- VBS, LRECL 255, BLKSIZE 6233: one line of 247 bytes, the longest record ---"
span_roundtrip "VBS full record" \
	'{"dsorg":"PS","recfm":"VBS","lrecl":255,"blksize":6233,"alcunit":"TRK","primary":1,"secondary":1}' \
	"$SPAN_BODY"

echo ""
echo "--- VB, LRECL 255, BLKSIZE 255: one line of 247 bytes, spanned by the OPEN exit ---"
span_roundtrip "VB 255/255 full record" \
	'{"dsorg":"PS","recfm":"VB","lrecl":255,"blksize":255,"alcunit":"TRK","primary":1,"secondary":1}' \
	"$SPAN_BODY"

# A line longer than a spanned record holds is an overlong line like any other
# (#243): cut to the record, the rest of the body written, the PUT answers 500
# "Record truncated". It used to abend U0002 in the access method and leave the
# data set empty (#578). Three lines: a short one before, the overlong one, a
# short one after; the 248-byte one is the first byte past the limit.
# $1 label, $2 create attributes (JSON), $3 length of the overlong line
span_overlong() {
	local label="$1" attrs="$2" len="$3"

	{
		echo "BEFORE"
		awk -v n="$len" 'BEGIN { s = ""; while (length(s) < n) s = s "y"; print s }'
		echo "AFTER"
	} > "$SPAN_BODY"
	{
		echo "BEFORE"
		awk 'BEGIN { s = ""; while (length(s) < 247) s = s "y"; print s }'
		echo "AFTER"
	} > "$SPAN_OUT.want"

	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${SPAN_DSN}" 2>/dev/null || true

	HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
		-X POST -K "$MVSMF_CURLRC" \
		-H "Content-Type: application/json" \
		-d "$attrs" \
		"${BASE_URL}/zosmf/restfiles/ds/${SPAN_DSN}")
	assert_http_status "201" "$HTTP_CODE" "${label}: create"

	HTTP_CODE=$(curl -s -w '%{http_code}' -o "$SPAN_OUT" \
		-X PUT -K "$MVSMF_CURLRC" \
		-H "Content-Type: text/plain" \
		--data-binary @"$SPAN_BODY" \
		"${BASE_URL}/zosmf/restfiles/ds/${SPAN_DSN}")
	assert_http_status "500" "$HTTP_CODE" "${label}: write answers 500, not an abend"
	if grep -q "Record truncated to the record length of the data set" "$SPAN_OUT"; then
		pass "${label}: the message says the record was truncated"
	else
		fail "${label}: the message says the record was truncated" "body: $(body_head "$SPAN_OUT")"
	fi

	HTTP_CODE=$(curl -s -w '%{http_code}' -o "$SPAN_OUT" \
		-K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${SPAN_DSN}")
	assert_http_status "200" "$HTTP_CODE" "${label}: read"
	if cmp -s "$SPAN_OUT.want" "$SPAN_OUT"; then
		pass "${label}: BEFORE, the line cut to 247 bytes, AFTER -- the data set is not empty"
	else
		fail "${label}: BEFORE, the line cut to 247 bytes, AFTER -- the data set is not empty" \
			"read $(wc -c < "$SPAN_OUT" | tr -d ' ') bytes, want $(wc -c < "$SPAN_OUT.want" | tr -d ' '): $(cmp "$SPAN_OUT.want" "$SPAN_OUT" 2>&1 | head -n 1)"
	fi

	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${SPAN_DSN}" 2>/dev/null || true
}

echo ""
echo "--- VBS, LRECL 255, BLKSIZE 6233: a line of 248 bytes is cut, the data set keeps its records ---"
span_overlong "VBS overlong line" \
	'{"dsorg":"PS","recfm":"VBS","lrecl":255,"blksize":6233,"alcunit":"TRK","primary":1,"secondary":1}' \
	248

echo ""
echo "--- VBS, LRECL 255, BLKSIZE 6233: a line of 251 bytes, the old limit ---"
span_overlong "VBS 251-byte line" \
	'{"dsorg":"PS","recfm":"VBS","lrecl":255,"blksize":6233,"alcunit":"TRK","primary":1,"secondary":1}' \
	251

echo ""
echo "--- VB, LRECL 255, BLKSIZE 255: a line of 248 bytes, spanned by the OPEN exit ---"
span_overlong "VB 255/255 overlong line" \
	'{"dsorg":"PS","recfm":"VB","lrecl":255,"blksize":255,"alcunit":"TRK","primary":1,"secondary":1}' \
	248

rm -f "$SPAN_BODY" "$SPAN_OUT" "$SPAN_OUT.want"

# =========================================================================
# ISPF statistics in the member list: X-IBM-Attributes: base (issue #573)
# =========================================================================
#
# Zowe asks for the base attributes with `files list am --attributes` and
# prints what comes back, so a list of bare names was all a user ever saw. The
# statistics are in the user data of the directory entry. tests/jcl/ispfstats.jcl
# stows five entries that cover the cases: two with statistics (one of them
# SCLM, with counts above 255), the extended 40-byte form, another tool's 30
# bytes, and no user data. The expected values are spelled out in that JCL.
echo ""
echo "--- List PDS Members (X-IBM-Attributes: base, issue #573) ---"

ISPF_PDS="${MVSMF_USER}.CURL.ISPFSTAT"

if ! ispf_fixture "$ISPF_PDS"; then
	# the fixture is built by a job this suite submits, so its absence is red (#304)
	fail "ispf stats: the fixture job" "$ISPF_FIXTURE_WHY"
else
	pass "ispf stats: the fixture job ended CC 0000"

	ISPF_URL="${BASE_URL}/zosmf/restfiles/ds/${ISPF_PDS}/member"

	BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
		-H 'X-IBM-Attributes: base' "$ISPF_URL")
	HTTP_CODE=$(echo "$BODY" | tail -1)
	CONTENT=$(echo "$BODY" | sed '$d')
	assert_http_status "200" "$HTTP_CODE" "ispf stats: list with base"
	assert_json_field "$CONTENT" '[.items[].member] | join(" ")' \
		"EXTEND FOREIGN PLAIN SCLMMEM WITHST" "ispf stats: every member is listed"
	assert_json_field "$CONTENT" '.returnedRows' "5" "ispf stats: returnedRows"

	WANT='{"member":"WITHST","vers":1,"mod":5,"c4date":"2015/08/12","m4date":"2015/08/12","cnorc":22,"inorc":22,"mnorc":3,"mtime":"05:48","msec":"43","user":"IBMUSER","sclm":"N"}'
	GOT=$(echo "$CONTENT" | jq -c '.items[] | select(.member == "WITHST")' 2>/dev/null)
	if [ "$GOT" = "$WANT" ]; then
		pass "ispf stats: WITHST carries its statistics, in z/OSMF's field order"
	else
		fail "ispf stats: WITHST carries its statistics, in z/OSMF's field order" \
			"got: $GOT"
	fi

	WANT='{"member":"SCLMMEM","vers":12,"mod":34,"c4date":"2024/02/29","m4date":"1999/12/31","cnorc":1000,"inorc":65535,"mnorc":0,"mtime":"23:59","msec":"59","user":"MVSMF","sclm":"Y"}'
	GOT=$(echo "$CONTENT" | jq -c '.items[] | select(.member == "SCLMMEM")' 2>/dev/null)
	if [ "$GOT" = "$WANT" ]; then
		pass "ispf stats: SCLMMEM (leap day, 1999, counts over 255, SCLM flag)"
	else
		fail "ispf stats: SCLMMEM (leap day, 1999, counts over 255, SCLM flag)" \
			"got: $GOT"
	fi

	# the counts are numbers and msec is a string, as in the reference
	if echo "$CONTENT" | jq -e '.items[] | select(.member == "WITHST") |
		(.vers, .mod, .cnorc, .inorc, .mnorc | type == "number") and
		(.msec, .mtime, .user, .sclm | type == "string")' 2>/dev/null |
		grep -qv true; then
		fail "ispf stats: counts are JSON numbers, msec and mtime strings"
	else
		pass "ispf stats: counts are JSON numbers, msec and mtime strings"
	fi

	# no statistics means the name alone: no fields invented, no error
	for M in EXTEND FOREIGN PLAIN; do
		GOT=$(echo "$CONTENT" | jq -c ".items[] | select(.member == \"${M}\")" 2>/dev/null)
		if [ "$GOT" = "{\"member\":\"${M}\"}" ]; then
			pass "ispf stats: ${M} has no statistics and is listed by name only"
		else
			fail "ispf stats: ${M} has no statistics and is listed by name only" \
				"got: $GOT"
		fi
	done

	# without the header the answer is what it was: names only
	CONTENT=$(curl -s -K "$MVSMF_CURLRC" "$ISPF_URL")
	if echo "$CONTENT" | jq -e '[.items[] | keys] | all(. == ["member"])' \
		>/dev/null 2>&1; then
		pass "ispf stats: no header, names only"
	else
		fail "ispf stats: no header, names only" "got: $(echo "$CONTENT" | tr -d '\n ')"
	fi

	# member is the other value of the header, and means names only too
	CONTENT=$(curl -s -K "$MVSMF_CURLRC" -H 'X-IBM-Attributes: member' "$ISPF_URL")
	if echo "$CONTENT" | jq -e '[.items[] | keys] | all(. == ["member"])' \
		>/dev/null 2>&1; then
		pass "ispf stats: X-IBM-Attributes: member, names only"
	else
		fail "ispf stats: X-IBM-Attributes: member, names only" \
			"got: $(echo "$CONTENT" | tr -d '\n ')"
	fi

	# the value is case-insensitive; ",total" is accepted and changes nothing
	for V in BASE 'Base,total'; do
		CONTENT=$(curl -s -K "$MVSMF_CURLRC" -H "X-IBM-Attributes: ${V}" "$ISPF_URL")
		if [ "$(echo "$CONTENT" | jq -r '.items[] | select(.member == "WITHST") | .user' 2>/dev/null)" = "IBMUSER" ]; then
			pass "ispf stats: X-IBM-Attributes: ${V}"
		else
			fail "ispf stats: X-IBM-Attributes: ${V}" \
				"got: $(echo "$CONTENT" | tr -d '\n ')"
		fi
	done

	# an unknown word is not base
	CONTENT=$(curl -s -K "$MVSMF_CURLRC" -H 'X-IBM-Attributes: basement' "$ISPF_URL")
	if echo "$CONTENT" | jq -e '[.items[] | keys] | all(. == ["member"])' \
		>/dev/null 2>&1; then
		pass "ispf stats: an unknown attribute word is not base"
	else
		fail "ispf stats: an unknown attribute word is not base" \
			"got: $(echo "$CONTENT" | tr -d '\n ')"
	fi

	# paging and filtering behave as they do without the header
	BODY=$(curl -s -K "$MVSMF_CURLRC" -H 'X-IBM-Attributes: base' \
		-H 'X-IBM-Max-Items: 4' "${ISPF_URL}?start=PLAIN")
	assert_json_field "$BODY" '[.items[].member] | join(" ")' \
		"PLAIN SCLMMEM WITHST" "ispf stats: start= with base"
	assert_json_field "$BODY" '.items[] | select(.member == "SCLMMEM") | .user' \
		"MVSMF" "ispf stats: start= with base keeps the statistics"
	assert_json_field_absent "$BODY" 'has("moreRows")' "ispf stats: start= with base, no moreRows"

	BODY=$(curl -s -K "$MVSMF_CURLRC" -H 'X-IBM-Attributes: base' \
		-H 'X-IBM-Max-Items: 2' "$ISPF_URL")
	assert_json_field "$BODY" '[.items[].member] | join(" ")' \
		"EXTEND FOREIGN" "ispf stats: max-items=2 with base"
	assert_json_field "$BODY" '.moreRows' "true" "ispf stats: max-items=2 with base: moreRows"

	BODY=$(curl -s -K "$MVSMF_CURLRC" -H 'X-IBM-Attributes: base' \
		-H 'X-IBM-Max-Items: 2' "${ISPF_URL}?start=SCLMMEM")
	assert_json_field "$BODY" '[.items[] | .vers // "-"] | join(" ")' \
		"12 1" "ispf stats: a page of two members with statistics"
	assert_json_field_absent "$BODY" 'has("moreRows")' \
		"ispf stats: a page that ends with the directory, no moreRows"

	BODY=$(curl -s -K "$MVSMF_CURLRC" -H 'X-IBM-Attributes: base' "${ISPF_URL}?pattern=W*")
	assert_json_field "$BODY" '[.items[].member] | join(" ")' "WITHST" \
		"ispf stats: pattern= with base"
	assert_json_field "$BODY" '.items[0].cnorc' "22" \
		"ispf stats: pattern= with base keeps the statistics"

	# a member mvsMF wrote itself has no statistics: no ISPF stamped it
	BODY=$(curl -s -K "$MVSMF_CURLRC" -H 'X-IBM-Attributes: base' \
		"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}/member")
	if echo "$BODY" | jq -e '(.items | length) > 0 and
		([.items[] | keys] | all(. == ["member"]))' >/dev/null 2>&1; then
		pass "ispf stats: members written through mvsMF are listed by name only"
	else
		fail "ispf stats: members written through mvsMF are listed by name only" \
			"got: $(echo "$BODY" | tr -d '\n ')"
	fi

	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restfiles/ds/${ISPF_PDS}" 2>/dev/null || true
fi

# --- Cleanup: delete PDS ---
echo ""
echo "--- Cleanup ---"

curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_BIG}" >/dev/null 2>&1 || true
curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_BIGPDS}" >/dev/null 2>&1 || true

curl -s -X DELETE -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds/${TEST_SEQ2}" >/dev/null 2>&1 || true

HTTP_CODE=$(curl -s -w '%{http_code}' -o /dev/null \
	-X DELETE -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds/${TEST_PDS}")
assert_http_status "204" "$HTTP_CODE" "cleanup: delete PDS"

echo ""
echo "--- A control body is limited to 64 KB (create, rename) ---"

BODY_FILE=$(mktemp)
BODY_DS="${BASE_URL}/zosmf/restfiles/ds/${MVSMF_USER}.CURL.BODY"
ALLOC_FIELDS='"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"alcunit":"TRK","primary":1,"secondary":1'
RENAME_FIELDS="\"request\":\"rename\",\"from-dataset\":{\"dsn\":\"${MVSMF_USER}.CURL.NOSUCH\"}"

POST_SKIP=$(large_post_skip "$BASE_URL")

for TE in length chunked; do
	pad_json "$BODY_FILE" 65537 "$ALLOC_FIELDS"
	assert_http_status "413" \
		"$(send_body POST "$BODY_DS" application/json "$BODY_FILE" "$TE")" \
		"create with 65537 bytes ($TE)"

	if [[ "$TE" == length && -n "$POST_SKIP" ]]; then
		skip "create with 65536 bytes ($TE): $POST_SKIP"
	else
		pad_json "$BODY_FILE" 65536 "$ALLOC_FIELDS"
		assert_http_status "201" \
			"$(send_body POST "$BODY_DS" application/json "$BODY_FILE" "$TE")" \
			"create with 65536 bytes ($TE)"
		curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "$BODY_DS"
	fi

	pad_json "$BODY_FILE" 65537 "$RENAME_FIELDS"
	assert_http_status "413" \
		"$(send_body PUT "$BODY_DS" application/json "$BODY_FILE" "$TE")" \
		"rename with 65537 bytes ($TE)"

	pad_json "$BODY_FILE" 65536 "$RENAME_FIELDS"
	assert_http_status "404" \
		"$(send_body PUT "$BODY_DS" application/json "$BODY_FILE" "$TE")" \
		"rename with 65536 bytes is read ($TE)"
done
rm -f "$BODY_FILE"

# =========================================================================
# Request body length cases (create, issue #651)
#
# POST /zosmf/restfiles/ds/{dsn} with and without Content-Type, with a
# Content-Length and chunked. In the long bodies the required fields are the
# last bytes, so a 201 with the expected attributes shows that the whole body
# was read.
# =========================================================================
echo ""
echo "--- Request body length cases (create, issue #651) ---"

LEN_DSN="${MVSMF_USER}.CURL.BODY"
LEN_MODEL="${MVSMF_USER}.CURL.BODYMDL"
LEN_NONE="${MVSMF_USER}.CURL.BODYNONE"
LEN_URL="${BASE_URL}/zosmf/restfiles/ds/${LEN_DSN}"
LEN_MODEL_URL="${BASE_URL}/zosmf/restfiles/ds/${LEN_MODEL}"
LEN_NONE_URL="${BASE_URL}/zosmf/restfiles/ds/${LEN_NONE}"
LEN_WANT="PS FB 80 3120"
LEN_FILE=$(mktemp)

len_cleanup() {
	local url
	for url in "$LEN_URL" "$LEN_MODEL_URL" "$LEN_NONE_URL"; do
		curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "$url" 2>/dev/null || true
	done
	rm -f "$LEN_FILE"
}
mvsmf_on_exit len_cleanup

# curl picks its own chunk size, so chunks of a given size need a raw request.
# send_chunks PATH CONTENT_TYPE FILE CHUNK_SIZE prints the HTTP status.
send_chunks() {
	# The token comes from the environment, so it is never an argument.
	python3 - "$MVSMF_HOST" "$MVSMF_PORT" "$@" <<-'PYEOF'
		import os, socket, sys
		host, port, path, ctype, name = sys.argv[1], int(sys.argv[2]), *sys.argv[3:6]
		size = int(sys.argv[6])
		body = open(name, "rb").read()
		head = (f"POST {path} HTTP/1.1\r\nHost: {host}:{port}\r\n"
		        f"Cookie: LtpaToken2={os.environ['MVSMF_TOKEN']}\r\n"
		        "Connection: close\r\nTransfer-Encoding: chunked\r\n")
		if ctype:
		    head += f"Content-Type: {ctype}\r\n"
		wire = b"".join(b"%X\r\n%s\r\n" % (len(part), part)
		                for part in (body[i:i + size] for i in range(0, len(body), size)))
		s = socket.create_connection((host, port), timeout=90)
		s.sendall((head + "\r\n").encode() + wire + b"0\r\n\r\n")
		status = s.makefile("rb").read().split()
		print(status[1].decode() if len(status) > 1 else "000")
		s.close()
	PYEOF
}

# len_create LABEL CONTENT_TYPE FRAMING: POSTs LEN_FILE, expects 201 and the
# attributes, and deletes the data set again. FRAMING is length, chunked, or a
# chunk size in bytes.
len_create() {
	local label="$1" type="$2" framing="$3" code attrs
	case "$framing" in
		length|chunked) code=$(send_body POST "$LEN_URL" "$type" "$LEN_FILE" "$framing") ;;
		*) code=$(send_chunks "/zosmf/restfiles/ds/${LEN_DSN}" "$type" "$LEN_FILE" "$framing") ;;
	esac
	if [[ "$code" != "201" ]]; then
		fail "$label" "expected HTTP 201, got ${code}"
	else
		attrs=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restfiles/ds?dslevel=${LEN_DSN}" |
			jq -r --arg d "$LEN_DSN" '.items[]? | select(.dsname == $d) |
				"\(.dsorg) \(.recfm) \(.lrecl) \(.blksz)"')
		if [[ "$attrs" == "$LEN_WANT" ]]; then
			pass "$label (HTTP 201, ${attrs})"
		else
			fail "$label" "dsorg recfm lrecl blksz: expected '${LEN_WANT}', got '${attrs}'"
		fi
	fi
	curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "$LEN_URL"
}

printf '{%s}' "$ALLOC_FIELDS" > "$LEN_FILE"
assert_http_status "201" \
	"$(send_body POST "$LEN_MODEL_URL" application/json "$LEN_FILE")" \
	"create the model for like="

for LEN_TYPE in application/json ""; do
	if [[ -n "$LEN_TYPE" ]]; then
		LEN_CT="with Content-Type"
	else
		LEN_CT="without Content-Type"
	fi
	for LEN_FRAMING in length chunked 16 1; do
		case "$LEN_FRAMING" in
			length)  LEN_HOW="Content-Length" ;;
			chunked) LEN_HOW="chunked" ;;
			*)       LEN_HOW="chunks of ${LEN_FRAMING}" ;;
		esac
		for LEN_SIZE in short 4095 4096 8000 like=; do
			LEN_LABEL="create, ${LEN_SIZE} body, ${LEN_CT}, ${LEN_HOW}"
			if [[ "$LEN_FRAMING" == [0-9]* ]] && ! command -v python3 >/dev/null 2>&1; then
				skip "${LEN_LABEL} (needs python3)"
				continue
			fi
			if [[ "$LEN_FRAMING" == length && "$LEN_SIZE" == [0-9]* && -n "$POST_SKIP" ]]; then
				skip "${LEN_LABEL}: $POST_SKIP"
				continue
			fi
			case "$LEN_SIZE" in
				short) printf '{%s}' "$ALLOC_FIELDS" > "$LEN_FILE" ;;
				like=) printf '{"like":"%s"}' "$LEN_MODEL" > "$LEN_FILE" ;;
				*)     front_pad_json "$LEN_FILE" "$LEN_SIZE" "$ALLOC_FIELDS" ;;
			esac
			len_create "$LEN_LABEL" "$LEN_TYPE" "$LEN_FRAMING"
		done
	done
done

# Without Content-Type: what is refused, and the 64 KB limit
for LEN_FRAMING in length chunked; do
	: > "$LEN_FILE"
	assert_http_status "400" \
		"$(send_body POST "$LEN_NONE_URL" "" "$LEN_FILE" "$LEN_FRAMING")" \
		"create with an empty body, without Content-Type ($LEN_FRAMING)"

	printf '{"x":1}' > "$LEN_FILE"
	assert_http_status "400" \
		"$(send_body POST "$LEN_NONE_URL" "" "$LEN_FILE" "$LEN_FRAMING")" \
		"create without the required fields, without Content-Type ($LEN_FRAMING)"

	front_pad_json "$LEN_FILE" 65537 "$ALLOC_FIELDS"
	assert_http_status "413" \
		"$(send_body POST "$LEN_NONE_URL" "" "$LEN_FILE" "$LEN_FRAMING")" \
		"create with 65537 bytes, without Content-Type ($LEN_FRAMING)"

	LEN_LABEL="create with 65536 bytes, without Content-Type ($LEN_FRAMING)"
	if [[ "$LEN_FRAMING" == length && -n "$POST_SKIP" ]]; then
		skip "${LEN_LABEL}: $POST_SKIP"
	else
		front_pad_json "$LEN_FILE" 65536 "$ALLOC_FIELDS"
		len_create "$LEN_LABEL" "" "$LEN_FRAMING"
	fi
done

# No body is sent: the announced length alone is refused.
assert_http_status "413" \
	"$(curl -s -o /dev/null -w '%{http_code}' --max-time 90 -X POST \
		-K "$MVSMF_CURLRC" -H "Content-Type:" -H "Expect:" \
		-H "Content-Length: 16777216" "$LEN_NONE_URL")" \
	"create announcing 16777216 bytes, without Content-Type"

BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" \
	"${BASE_URL}/zosmf/restfiles/ds?dslevel=${LEN_NONE}")
assert_http_status "200" "$(echo "$BODY" | tail -1)" "list after the refused creates"
assert_json_field "$(echo "$BODY" | sed '$d')" \
	"[.items[] | select(.dsname == \"${LEN_NONE}\")] | length" "0" \
	"the refused creates left no data set"

assert_http_status "200" \
	"$(curl -s -o /dev/null -w '%{http_code}' -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/info")" \
	"GET /zosmf/info still answers"

len_cleanup

# =========================================================================
# Writes the server refuses (issue #758): record mode, and a direct access
# data set. Each must be answered with 400 and its reason, and the target must
# stay as it was. The server reads the body away before it closes, up to
# 1 MB: without that TCP resets the connection, and the answer can be lost.
# =========================================================================
echo ""
echo "--- Refused writes: record mode and DSORG=DA (issue #758) ---"

REF_SEQ="${MVSMF_USER}.CURL.REFSEQ"
REF_PDS="${MVSMF_USER}.CURL.REFPDS"
REF_DA="${MVSMF_USER}.CURL.REFDA"
REF_DAU="${MVSMF_USER}.CURL.REFDAU"
REF_URL="${BASE_URL}/zosmf/restfiles/ds"
REF_DIR=$(mktemp -d)
REF_JOB=""

ref_cleanup() {
	local dsn
	for dsn in "$REF_SEQ" "$REF_PDS" "$REF_DA" "$REF_DAU"; do
		curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" "${REF_URL}/${dsn}" 2>/dev/null || true
	done
	[ -n "$REF_JOB" ] && curl -s -o /dev/null -X DELETE -K "$MVSMF_CURLRC" \
		"${BASE_URL}/zosmf/restjobs/jobs/DIRECTDS/${REF_JOB}" 2>/dev/null
	rm -rf "$REF_DIR"
}
mvsmf_on_exit ref_cleanup

# The stored content of $1, as binary, into file $2.
ref_read() {
	curl -s -o "$2" -K "$MVSMF_CURLRC" -H "X-IBM-Data-Type: binary" "${REF_URL}/$1"
}

# ref_refused LABEL TARGET DATA-TYPE FILE FRAMING REASON
ref_refused() {
	local label="$1" target="$2" type="$3" file="$4" framing="$5" reason="$6"
	local code got
	local te=()
	[[ "$framing" == "chunked" ]] && te=(-H "Transfer-Encoding: chunked")
	code=$(curl -s -o "$REF_DIR/reply" -w '%{http_code}' -K "$MVSMF_CURLRC" -X PUT \
		-H "X-IBM-Data-Type: $type" -H "Expect:" ${te[@]+"${te[@]}"} \
		--data-binary "@$file" "${REF_URL}/${target}")
	got=$(jq -r '[.category, .rc, .reason] | join(",")' "$REF_DIR/reply" 2>/dev/null)
	if [[ "$code" == "400" && "$got" == "6,8,${reason}" ]]; then
		pass "$label (HTTP 400, reason ${reason})"
	else
		fail "$label" "expected HTTP 400 and 6,8,${reason}, got HTTP ${code} and ${got:-no report}"
	fi
}

# ref_unchanged LABEL TARGET FILE: the target still holds what FILE holds.
ref_unchanged() {
	ref_read "$2" "$REF_DIR/now"
	if cmp -s "$3" "$REF_DIR/now"; then
		pass "$1"
	else
		fail "$1" "the content of $2 changed ($(wc -c < "$3") bytes before, $(wc -c < "$REF_DIR/now") now)"
	fi
}

# ref_close TARGET DATA-TYPE FILE FRAMING sends the PUT on a socket of its own
# and prints "<status> <responses> <clean|reset>": a connection closed with
# unread data is reset, and what is left of a body read as a next request
# would answer a second time.
ref_close() {
	python3 - "$MVSMF_HOST" "$MVSMF_PORT" "${REF_URL#"${BASE_URL}"}/$1" "$2" "$3" "$4" <<-'PYEOF'
		import os, socket, sys
		host, port, path, dtype, name, framing = sys.argv[1:7]
		body = open(name, "rb").read()
		head = (f"PUT {path} HTTP/1.1\r\nHost: {host}:{port}\r\n"
		        f"Cookie: LtpaToken2={os.environ['MVSMF_TOKEN']}\r\n"
		        f"X-IBM-Data-Type: {dtype}\r\n")
		if framing == "chunked":
		    head += "Transfer-Encoding: chunked\r\n"
		    body = b"".join(b"%X\r\n%s\r\n" % (len(part), part)
		                    for part in (body[i:i + 4096] for i in range(0, len(body), 4096)))
		    body += b"0\r\n\r\n"
		else:
		    head += f"Content-Length: {len(body)}\r\n"
		s = socket.create_connection((host, int(port)), timeout=90)
		reply, end = b"", "clean"
		try:
		    s.sendall((head + "\r\n").encode() + body)
		except OSError:
		    end = "reset"
		try:
		    while True:
		        part = s.recv(4096)
		        if not part:
		            break
		        reply += part
		except OSError:
		    end = "reset"
		status = reply.split()
		print(status[1].decode() if len(status) > 1 else "000",
		      reply.count(b"HTTP/1."), end)
		s.close()
	PYEOF
}

printf '\000\000\000\005HELLO\000\000\000\003ABC' > "$REF_DIR/small"
printf 'NEW LINE ONE\nNEW LINE TWO\n' > "$REF_DIR/text"
# 1 MB of 80-byte lines
printf '%079d\n' $(seq 1 13108) | head -c 1048576 > "$REF_DIR/large"

assert_http_status "201" \
	"$(curl -s -o /dev/null -w '%{http_code}' -K "$MVSMF_CURLRC" -X POST -H "Content-Type: application/json" \
		-d '{"dsorg":"PS","recfm":"FB","lrecl":80,"blksize":3120,"primary":5,"secondary":5,"alcunit":"TRK"}' \
		"${REF_URL}/${REF_SEQ}")" "refused writes: create the sequential target"
assert_http_status "201" \
	"$(curl -s -o /dev/null -w '%{http_code}' -K "$MVSMF_CURLRC" -X POST -H "Content-Type: application/json" \
		-d '{"dsorg":"PO","recfm":"FB","lrecl":80,"blksize":3120,"primary":5,"secondary":5,"dirblk":5,"alcunit":"TRK"}' \
		"${REF_URL}/${REF_PDS}")" "refused writes: create the PDS"
assert_http_status "204" \
	"$(send_body PUT "${REF_URL}/${REF_SEQ}" text/plain "$REF_DIR/text")" \
	"refused writes: fill the sequential target"
assert_http_status "204" \
	"$(send_body PUT "${REF_URL}/${REF_PDS}(KEEP)" text/plain "$REF_DIR/text")" \
	"refused writes: fill the member"
ref_read "$REF_SEQ" "$REF_DIR/seq.before"
ref_read "${REF_PDS}(KEEP)" "$REF_DIR/mem.before"

REF_ABENDS=$(mtt_abend_count)

for REF_FRAMING in length chunked; do
	for REF_BODY in small large; do
		ref_refused "record write, data set, ${REF_BODY} body, ${REF_FRAMING}" \
			"$REF_SEQ" record "$REF_DIR/$REF_BODY" "$REF_FRAMING" 16
		ref_unchanged "record write, data set, ${REF_BODY} body, ${REF_FRAMING}: unchanged" \
			"$REF_SEQ" "$REF_DIR/seq.before"
		ref_refused "record write, member, ${REF_BODY} body, ${REF_FRAMING}" \
			"${REF_PDS}(KEEP)" record "$REF_DIR/$REF_BODY" "$REF_FRAMING" 16
		ref_unchanged "record write, member, ${REF_BODY} body, ${REF_FRAMING}: unchanged" \
			"${REF_PDS}(KEEP)" "$REF_DIR/mem.before"
	done
done

ref_refused "record write to a member that does not exist" \
	"${REF_PDS}(NOSUCH)" record "$REF_DIR/small" length 16
BODY=$(curl -s -w '\n%{http_code}' -K "$MVSMF_CURLRC" "${REF_URL}/${REF_PDS}/member")
assert_http_status "200" "$(echo "$BODY" | tail -1)" "member list after the refused record write"
assert_json_field "$(echo "$BODY" | sed '$d')" '[.items[].member] | join(" ")' "KEEP" \
	"the refused record write created no member"

REF_JCL=$(sed -e "s/@DA@/${REF_DA}/g" -e "s/@DAU@/${REF_DAU}/g" "${SCRIPT_DIR}/jcl/direct.jcl")
REF_JOB=$(curl -s -X PUT -K "$MVSMF_CURLRC" -H "Content-Type: text/plain" \
	--data-binary "$REF_JCL" "${BASE_URL}/zosmf/restjobs/jobs" | jq -r '.jobid // empty')
REF_RC=""
if [ -n "$REF_JOB" ]; then
	for _ in $(seq 1 60); do
		REF_RC=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restjobs/jobs/DIRECTDS/${REF_JOB}" \
			| jq -r 'select(.status == "OUTPUT") | .retcode // empty')
		[ -n "$REF_RC" ] && break
		sleep 1
	done
fi

if [ "$REF_RC" != "CC 0000" ]; then
	# created through the API under test -- its absence is red, not a skip (#304)
	fail "refused writes: the DA fixture job" "job '${REF_JOB:-none}' ended '${REF_RC:-not at all}'"
else
	pass "refused writes: the DA fixture job ended CC 0000"
	ref_read "$REF_DA" "$REF_DIR/da.before"
	ref_read "$REF_DAU" "$REF_DIR/dau.before"

	for REF_FRAMING in length chunked; do
		for REF_BODY in text large; do
			for REF_TYPE in text binary; do
				ref_refused "write to DSORG=DA, ${REF_TYPE}, ${REF_BODY} body, ${REF_FRAMING}" \
					"$REF_DA" "$REF_TYPE" "$REF_DIR/$REF_BODY" "$REF_FRAMING" 17
				ref_unchanged "write to DSORG=DA, ${REF_TYPE}, ${REF_BODY} body, ${REF_FRAMING}: unchanged" \
					"$REF_DA" "$REF_DIR/da.before"
			done
		done
	done
	ref_refused "write to DSORG=DAU" "$REF_DAU" text "$REF_DIR/text" length 17
	ref_unchanged "write to DSORG=DAU: unchanged" "$REF_DAU" "$REF_DIR/dau.before"
fi

assert_no_new_abend "$REF_ABENDS" "the refused writes abended nothing"

for REF_CASE in "$REF_SEQ record small length" "$REF_SEQ record large chunked" \
		"${REF_PDS}(KEEP) record large length" "$REF_DA binary text length" \
		"$REF_DA text large chunked"; do
	read -r REF_TARGET REF_TYPE REF_BODY REF_FRAMING <<< "$REF_CASE"
	REF_LABEL="refused ${REF_TYPE} write to ${REF_TARGET}, ${REF_BODY} body, ${REF_FRAMING}: one reply, no reset"
	if ! command -v python3 >/dev/null 2>&1; then
		skip "${REF_LABEL} (needs python3)"
		continue
	fi
	REF_GOT=$(ref_close "$REF_TARGET" "$REF_TYPE" "$REF_DIR/$REF_BODY" "$REF_FRAMING")
	if [[ "$REF_GOT" == "400 1 clean" ]]; then
		pass "$REF_LABEL"
	else
		fail "$REF_LABEL" "status, replies, end: ${REF_GOT}"
	fi
done

# Text and binary still write.
assert_http_status "204" \
	"$(send_body PUT "${REF_URL}/${REF_SEQ}" text/plain "$REF_DIR/large")" \
	"1 MB text write after the refusals"
assert_http_status "204" \
	"$(send_body PUT "${REF_URL}/${REF_PDS}(KEEP)" text/plain "$REF_DIR/text" chunked)" \
	"chunked member write after the refusals"

ref_cleanup
REF_JOB=""

# --- Data sets on a volume that is not mounted (#707) ---
echo ""
echo "--- Volume not mounted (#707) ---"

# An allocation through the catalog waits for the operator (IEF238D) when the
# volume is not mounted, and the whole server waits with it. The entries below
# are catalog entries only, on NOVOL1. Every request has a time limit: a server
# that waits answers nothing more until somebody replies CANCEL, so the first
# request without an answer ends the section.
NM_SEQ="${MVSMF_USER}.CURL.NOVOL"
NM_PDS="${MVSMF_USER}.CURL.NOVOLPO"
NM_TWO="${MVSMF_USER}.CURL.NOVOL2"
NM_URL="${BASE_URL}/zosmf/restfiles/ds"
NM_STOP=""

# submit a fixture of tests/jcl with the names filled in; prints the retcode
nm_job() {
	local jcl job id rc=""
	jcl=$(sed -e "s/@SEQ@/${NM_SEQ}/g" -e "s/@PDS@/${NM_PDS}/g" \
		-e "s/@TWO@/${NM_TWO}/g" -e "s/@VOL@/${NM_VOL}/g" \
		-e "s/@DEV@/${NM_DEV}/g" "${SCRIPT_DIR}/jcl/$1")
	job=$(curl -s -X PUT -K "$MVSMF_CURLRC" -H "Content-Type: text/plain" \
		--data-binary "$jcl" "${BASE_URL}/zosmf/restjobs/jobs")
	id=$(echo "$job" | jq -r '.jobid // empty')
	job=$(echo "$job" | jq -r '.jobname // empty')
	if [ -n "$id" ]; then
		for _ in $(seq 1 60); do
			rc=$(curl -s -K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/restjobs/jobs/${job}/${id}" \
				| jq -r 'select(.status == "OUTPUT") | .retcode // empty')
			[ -n "$rc" ] && break
			sleep 1
		done
	fi
	echo "$rc"
}

nm_cleanup() {
	[ -n "$NM_STOP" ] || nm_job novoldel.jcl >/dev/null
}

# nm_refused <label> <curl arguments>: 500 with reason 18, within 30 seconds
nm_refused() {
	local label="$1" out code
	shift
	if [ -n "$NM_STOP" ]; then
		skip "${label} (an earlier request got no answer)"
		return
	fi
	out=$(curl -s --max-time 30 -w '\n%{http_code}' -K "$MVSMF_CURLRC" "$@")
	code=$(echo "$out" | tail -1)
	if [ "$code" = "000" ]; then
		NM_STOP=1
		fail "$label" "no answer in 30 s: the server waits for the volume, reply CANCEL on the console"
		return
	fi
	assert_http_status "500" "$code" "$label"
	assert_json_field "$(echo "$out" | sed '$d')" '.reason' "18" "${label}: reason 18"
}

nm_rename() {	# the body of a rename: from-data-set [from-member]
	printf '{"request":"rename","from-dataset":{"dsn":"%s"%s}}' \
		"$1" "${2:+,\"member\":\"$2\"}"
}

# the volume and device of a data set that is there, for the entry on two
BODY=$(curl -s -K "$MVSMF_CURLRC" "${NM_URL}?dslevel=SYS1.MACLIB" -H "X-IBM-Attributes: base")
NM_VOL=$(echo "$BODY" | jq -r '.items[] | select(.dsname == "SYS1.MACLIB") | .vol // empty')
NM_DEV=$(echo "$BODY" | jq -r '.items[] | select(.dsname == "SYS1.MACLIB") | .dev // empty')
case "$NM_DEV" in
	33[0-9][0-9]) ;;
	*) NM_DEV=3350 ;;
esac

NM_RC=""
[ -n "$NM_VOL" ] && NM_RC=$(nm_job novol.jcl)

if [ "$NM_RC" != "CC 0000" ]; then
	# created through the API under test -- its absence is red, not a skip (#304)
	fail "volume not mounted: the catalog entries" \
		"volume of SYS1.MACLIB '${NM_VOL}', job ended '${NM_RC:-not at all}'"
else
	pass "volume not mounted: the catalog entries are defined"
	mvsmf_on_exit nm_cleanup

	nm_refused "GET, text" "${NM_URL}/${NM_SEQ}"
	nm_refused "GET, binary" -H "X-IBM-Data-Type: binary" "${NM_URL}/${NM_SEQ}"
	nm_refused "GET with ETag" -H "X-IBM-Return-Etag: true" "${NM_URL}/${NM_SEQ}"
	nm_refused "GET on -(NOVOL1)" "${NM_URL}/-(NOVOL1)/${NM_SEQ}"
	nm_refused "PUT" -X PUT -H "Content-Type: text/plain" \
		--data-binary $'A LINE\n' "${NM_URL}/${NM_SEQ}"
	nm_refused "DELETE" -X DELETE "${NM_URL}/${NM_SEQ}"
	nm_refused "rename" -X PUT -H "Content-Type: application/json" \
		-d "$(nm_rename "$NM_SEQ")" "${NM_URL}/${NM_SEQ}X"
	nm_refused "member list" "${NM_URL}/${NM_PDS}/member"
	nm_refused "GET member" "${NM_URL}/${NM_PDS}(MEM)"
	nm_refused "PUT member" -X PUT -H "Content-Type: text/plain" \
		--data-binary $'A LINE\n' "${NM_URL}/${NM_PDS}(MEM)"
	nm_refused "DELETE member" -X DELETE "${NM_URL}/${NM_PDS}(MEM)"
	nm_refused "rename member" -X PUT -H "Content-Type: application/json" \
		-d "$(nm_rename "$NM_PDS" MEM)" "${NM_URL}/${NM_PDS}(NEW)"
	nm_refused "GET, second volume missing" "${NM_URL}/${NM_TWO}"
	nm_refused "PUT, second volume missing" -X PUT -H "Content-Type: text/plain" \
		--data-binary $'A LINE\n' "${NM_URL}/${NM_TWO}"
	nm_refused "DELETE, second volume missing" -X DELETE "${NM_URL}/${NM_TWO}"
	nm_refused "rename, second volume missing" -X PUT \
		-H "Content-Type: application/json" \
		-d "$(nm_rename "$NM_TWO")" "${NM_URL}/${NM_TWO}X"

	# The refusal comes before the body is read: it is read and thrown away,
	# or a large upload gets a reset in place of the answer.
	NM_BIG=$(mktemp)
	awk 'BEGIN { for (i = 0; i < 11000; i++) printf "%079d\n", i }' > "$NM_BIG"
	nm_refused "PUT of 880 KB" -X PUT -H "Content-Type: text/plain" \
		--data-binary @"$NM_BIG" "${NM_URL}/${NM_SEQ}"
	nm_refused "PUT member of 880 KB" -X PUT -H "Content-Type: text/plain" \
		--data-binary @"$NM_BIG" "${NM_URL}/${NM_PDS}(MEM)"
	rm -f "$NM_BIG"

	if [ -z "$NM_STOP" ]; then
		assert_http_status "200" "$(curl -s --max-time 30 -w '%{http_code}' -o /dev/null \
			-K "$MVSMF_CURLRC" "${BASE_URL}/zosmf/info")" "/zosmf/info after the refusals"
		# Neither the DELETE nor the rename touched the catalog. Listed by the
		# level above: a level that is the full name needs the DSCB.
		BODY=$(curl -s -K "$MVSMF_CURLRC" "${NM_URL}?dslevel=${MVSMF_USER}.CURL")
		for NM_DSN in "$NM_SEQ" "$NM_TWO"; do
			assert_json_field "$BODY" "[.items[] | select(.dsname == \"${NM_DSN}\")] | length" \
				"1" "${NM_DSN} is still cataloged"
			assert_json_field "$BODY" "[.items[] | select(.dsname == \"${NM_DSN}X\")] | length" \
				"0" "the refused rename made no ${NM_DSN}X"
		done
		assert_http_status "200" "$(curl -s --max-time 30 -w '%{http_code}' -o /dev/null \
			-K "$MVSMF_CURLRC" "${NM_URL}/SYS1.PARMLIB/member")" \
			"a library on a mounted volume is listed as before"
	fi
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
