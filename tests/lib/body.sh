# shellcheck shell=bash
# =========================================================================
# tests/lib/body.sh -- request bodies of an exact size
#
# Sourced after conn.sh, never run.
#
#   pad_json FILE SIZE FIELDS
#       writes the object {FIELDS,"pad":"x..."} of exactly SIZE bytes
#   front_pad_json FILE SIZE FIELDS
#       writes the object {    ...    FIELDS} of exactly SIZE bytes: the filler
#       comes first, so FIELDS are the last bytes of the body
#   send_body METHOD URL CONTENT_TYPE FILE [length|chunked]
#       sends FILE and prints the HTTP status; an empty CONTENT_TYPE sends no
#       Content-Type header at all
#   large_post_skip BASE_URL
#       prints why a large POST with a Content-Length cannot reach mvsMF on
#       this server, or nothing if it can
#
# An HTTPD before 4.5.0 answers a POST with a Content-Length above 3999 bytes
# with a 413 of its own, before mvsMF is called (docs/endpoints/README.md,
# "Request body size"). Its Server header carries no version, so the version is
# asked on the console: F HTTPD,D V, which needs READ on FACILITY
# MVSMF.CONSOLE. MVSMF_HTTPD_STC names the started task if it is not HTTPD,
# MVSMF_HTTPD_VERSION states the version and skips the question.
# =========================================================================

pad_json() {
	local file="$1" size="$2" fields="$3"
	local n=$((size - ${#fields} - 11))
	{
		printf '{%s,"pad":"' "$fields"
		head -c "$n" /dev/zero | tr '\0' 'x'
		printf '"}'
	} > "$file"
}

front_pad_json() {
	local file="$1" size="$2" fields="$3"
	local n=$((size - ${#fields} - 2))
	{
		printf '{'
		head -c "$n" /dev/zero | tr '\0' ' '
		printf '%s}' "$fields"
	} > "$file"
}

send_body() {
	local method="$1" url="$2" type="$3" file="$4" framing="${5:-length}"
	local te=()
	[[ "$framing" == "chunked" ]] && te=(-H "Transfer-Encoding: chunked")
	# "Content-Type:" with no value also removes the header curl would add.
	curl -s -o /dev/null -w '%{http_code}' -K "$MVSMF_CURLRC" -X "$method" \
		-H "Content-Type: $type" -H "Expect:" ${te[@]+"${te[@]}"} \
		--data-binary "@$file" "$url"
}

large_post_skip() {
	local version="${MVSMF_HTTPD_VERSION:-}"
	local stc="${MVSMF_HTTPD_STC:-HTTPD}"
	local base_url="$1"

	if [[ -z "$version" ]]; then
		version=$(curl -s -K "$MVSMF_CURLRC" -X PUT \
			-H "Content-Type: application/json" \
			--data-binary "{\"cmd\":\"F ${stc},D V\"}" \
			"${base_url}/zosmf/restconsoles/consoles/defcn" |
			jq -r '."cmd-response" // empty' 2>/dev/null | tr '\r' '\n' |
			sed -n 's/.*HTTPD140I HTTPD \([^ ]*\).*/\1/p' | head -n 1)
	fi

	# No version is no reason to skip: the cases run, and a 413 fails them.
	if [[ ! "$version" =~ ^([0-9]+)\.([0-9]+) ]]; then
		echo "  NOTE: HTTPD version unknown, the large POST cases run." \
			"Set MVSMF_HTTPD_VERSION if it is before 4.5.0." >&2
		return 0
	fi

	if (( BASH_REMATCH[1] < 4 ||
	      (BASH_REMATCH[1] == 4 && BASH_REMATCH[2] < 5) )); then
		echo "HTTPD ${version} is before 4.5.0 and answers this POST with 413 itself"
	fi
}
