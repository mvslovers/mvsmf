#include <string.h>

#include "dsnchk.h"

/* See dsnchk.h for why these are spelled out rather than asked of ctype.h. */
#define DSNCHK_FIRST	"ABCDEFGHIJKLMNOPQRSTUVWXYZ$#@"
#define DSNCHK_REST_DS	"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789$#@-"
/* A handful of IBM-supplied SYS1.LPALIB members (error-recovery exits, e.g.
   IGC0002{) end in '{' -- measured: never as the first character, and never
   in SYS1.LINKLIB, SYS1.SVCLIB, SYS1.NUCLEUS or SYS1.CMDLIB. A member name
   needs it; a data set qualifier does not. */
#define DSNCHK_REST_MBR	"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789$#@{"

/* A list level is a pattern, not a name: the data set name characters, the dot
   and the pattern characters. */
#define DSNCHK_LEVEL	"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789$#@-.*?%"

#define DSNCHK_MAX_PART	8	/* length of a qualifier or a member name */

/* One qualifier (or the member name, which follows the same first-character
   rule): 1-8 characters, first in DSNCHK_FIRST, the rest in `rest`. */
static int
dsnchk_part_ok(const char *part, size_t len, const char *rest)
{
	size_t	i;

	if (len == 0 || len > DSNCHK_MAX_PART) {
		return 0;
	}
	if (strchr(DSNCHK_FIRST, part[0]) == NULL) {
		return 0;
	}
	for (i = 1; i < len && part[i] != '\0'; i++) {
		if (strchr(rest, part[i]) == NULL) {
			return 0;
		}
	}
	return 1;
}

#ifdef __MVS__
__asm__("\n&FUNC	SETC 'dsname_chars_ok'");
#endif
int
dsname_chars_ok(const char *dsname)
{
	const char	*start;

	if (!dsname || !*dsname) {
		return 0;
	}

	start = dsname;

	for (;;) {
		const char	*dot = strchr(start, '.');
		size_t		len = dot ? (size_t)(dot - start) : strlen(start);

		if (!dsnchk_part_ok(start, len, DSNCHK_REST_DS)) {
			return 0;
		}

		if (!dot) {
			break;
		}
		start = dot + 1;
	}

	return 1;
}

#ifdef __MVS__
__asm__("\n&FUNC	SETC 'member_chars_ok'");
#endif
int
member_chars_ok(const char *member)
{
	if (!member || !*member) {
		return 0;
	}

	return dsnchk_part_ok(member, strlen(member), DSNCHK_REST_MBR);
}

#ifdef __MVS__
__asm__("\n&FUNC	SETC 'dslevel_chars_ok'");
#endif
int
dslevel_chars_ok(const char *dslevel)
{
	if (!dslevel || !*dslevel) {
		return 0;
	}

	for (; *dslevel; dslevel++) {
		if (strchr(DSNCHK_LEVEL, *dslevel) == NULL) {
			return 0;
		}
	}

	return 1;
}
