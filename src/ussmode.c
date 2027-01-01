/*
 * ussmode.c - the "mode" of a USS create request (issue #731).
 *
 * See include/ussmode.h for why this is its own TU.
 *
 * Portable C on purpose: no httpd headers, no libufs, no writable statics. The
 * host test #includes it (test/host/tstussmd.c) so the reader it drives is the
 * one that runs on MVS, not a copy of it.
 */

#include <string.h>

#include "ussmode.h"

// White space between the tokens of a JSON document. A line feed of the client
// arrives as '\n' or as X'25', depending on the table that translated the body.
#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_md_skip'");
#endif
static const char *
skip_blanks(const char *p)
{
	while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n'
#ifdef __MVS__
	       || *p == 0x25
#endif
	       ) {
		p++;
	}
	return p;
}

// The value behind the opening quote: exactly "rwxrwxrwx", each letter in
// either case, with '-' for a bit that is not given, then the closing quote. The
// NUL of a body that ends early matches none of them, so nothing behind it is
// looked at.
#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_md_perm'");
#endif
static int
read_perm(const char *value, unsigned int *out)
{
	static const char lower[] = "rwxrwxrwx";
	static const char upper[] = "RWXRWXRWX";
	unsigned int perm = 0;

	for (int i = 0; i < 9; i++) {
		perm <<= 1;
		if (value[i] == lower[i] || value[i] == upper[i]) {
			perm |= 1;
		} else if (value[i] != '-') {
			return USS_MODE_BAD;
		}
	}
	if (value[9] != '"') {
		return USS_MODE_BAD;
	}

	*out = perm;
	return USS_MODE_SET;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'uss_body_mode'");
#endif
int
uss_body_mode(const char *body, unsigned int *perm)
{
	static const char key[] = "\"mode\"";
	const char *pos = body;

	// The key is the "mode" a colon follows; the same word as a value of
	// another field is passed over.
	while ((pos = strstr(pos, key)) != NULL) {
		const char *p;

		pos += sizeof(key) - 1;
		p = skip_blanks(pos);
		if (*p != ':') {
			continue;
		}
		p = skip_blanks(p + 1);
		if (*p != '"') {
			// a number, null, true, an array, an object, nothing
			return USS_MODE_BAD;
		}
		return read_perm(p + 1, perm);
	}
	return USS_MODE_NONE;
}
