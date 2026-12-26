# shellcheck shell=bash
# =========================================================================
# tests/lib/body.sh -- request bodies of an exact size
#
# Sourced after conn.sh, never run.
#
#   pad_json FILE SIZE FIELDS
#       writes the object {FIELDS,"pad":"x..."} of exactly SIZE bytes
#   send_body METHOD URL CONTENT_TYPE FILE [length|chunked]
#       sends FILE and prints the HTTP status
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

send_body() {
	local method="$1" url="$2" type="$3" file="$4" framing="${5:-length}"
	local te=()
	[[ "$framing" == "chunked" ]] && te=(-H "Transfer-Encoding: chunked")
	curl -s -o /dev/null -w '%{http_code}' -K "$MVSMF_CURLRC" -X "$method" \
		-H "Content-Type: $type" -H "Expect:" ${te[@]+"${te[@]}"} \
		--data-binary "@$file" "$url"
}
