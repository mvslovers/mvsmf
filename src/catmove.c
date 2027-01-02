/*
** What LISTCAT ENTRIES(name) ALL says about a name (#667)
**
** See include/catmove.h.  Free of project and MVS headers on purpose.
**
** The lines that matter, after the carriage control byte:
**
**     NONVSAM ------- IBMUSER.TEST.DATA
**          IN-CAT --- UCPUB000
**          ASSOCIATIONS
**            ALIAS----IBMUSER.TEST.OTHER
**     ALIAS --------- IBMUSER
**          IN-CAT --- SYS1.VSAM.MASTER.CATALOG
**          ASSOCIATIONS
**            USERCAT--UCPUB000
**
** The first line of an entry is its type, a blank, dashes, a blank and its
** name.  A member of a generation data group is listed indented and with
** fewer dashes.
*/
#include <stddef.h>
#include <string.h>

#include "catmove.h"

#define MSG_NOT_FOUND   3012        /* IDC3012I ENTRY name NOT FOUND */

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'cm_starts'");
#endif
/* Does the text begin with the literal? */
static int
starts(const char *text, int len, const char *literal)
{
	int n = (int) strlen(literal);

	return len >= n && memcmp(text, literal, n) == 0;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'cm_word'");
#endif
/* The name at text, up to a blank or the end.  Returns 0 when there is none
   or it is longer than a name: one cut off could be another one. */
static int
word(char out[CATMOVE_NAME_SIZE], const char *text, int len)
{
	int n = 0;

	while (n < len && text[n] != ' ' && text[n] != '\0') {
		n++;
	}
	if (n == 0 || n >= CATMOVE_NAME_SIZE) {
		return 0;
	}
	memcpy(out, text, n);
	out[n] = '\0';

	return 1;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'cm_header'");
#endif
/* The first line of an entry: `type --- name`.  Sets *type_len to the length
   of the type and returns the offset of the name, or 0 for another line. */
static int
header(const char *text, int len, int *type_len)
{
	int i = 0;
	int t;

	while (i + 3 < len && memcmp(text + i, " ---", 4) != 0) {
		i++;
	}
	if (i == 0 || i + 3 >= len) {
		return 0;
	}
	t = i;
	i++;
	while (i < len && text[i] == '-') {
		i++;
	}
	if (i >= len || text[i] != ' ') {
		return 0;
	}
	*type_len = t;

	return i + 1;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'catmove_init'");
#endif
void
catmove_init(CATMOVE_ENTRY *entry, const char *name)
{
	memset(entry, 0, sizeof(*entry));
	entry->name = name;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'catmove_line'");
#endif
void
catmove_line(CATMOVE_ENTRY *entry, int msgno, const char *text, int len)
{
	char	found[CATMOVE_NAME_SIZE];
	int	at;
	int	type_len = 0;

	if (msgno == MSG_NOT_FOUND) {
		entry->notfound = 1;
		return;
	}
	if (msgno || len < 2) {
		return;
	}

	/* the carriage control byte, then the indentation */
	text++;
	len--;
	while (len > 0 && *text == ' ') {
		text++;
		len--;
	}

	if (starts(text, len, "IN-CAT --- ")) {
		if (entry->current && entry->catalog[0] == '\0') {
			(void) word(entry->catalog, text + 11, len - 11);
		}
		return;
	}

	at = header(text, len, &type_len);
	if (at) {
		entry->current = 0;
		if (entry->type != CATMOVE_NONE
		    || !word(found, text + at, len - at)
		    || strcmp(found, entry->name) != 0) {
			return;
		}
		entry->current = 1;
		if (type_len == 7 && starts(text, len, "NONVSAM")) {
			entry->type = CATMOVE_NONVSAM;
		} else if (type_len == 5 && starts(text, len, "ALIAS")) {
			entry->type = CATMOVE_ALIAS;
		} else if (type_len == 11 && starts(text, len, "USERCATALOG")) {
			entry->type = CATMOVE_USERCATALOG;
		} else {
			entry->type = CATMOVE_OTHER;
		}
		return;
	}

	if (!entry->current) {
		return;
	}

	/* the associations: an entry names its aliases, an alias names what it
	   stands for */
	if (entry->type != CATMOVE_ALIAS) {
		if (starts(text, len, "ALIAS----")) {
			entry->aliased = 1;
		}
	} else if (starts(text, len, "USERCAT--")) {
		(void) word(entry->related, text + 9, len - 9);
	} else if (starts(text, len, "NONVSAM--")) {
		(void) word(entry->related, text + 9, len - 9);
	}
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'cm_same_qual'");
#endif
int
catmove_same_qualifier(const char *a, const char *b)
{
	size_t n = strcspn(a, ".");

	return n == strcspn(b, ".") && memcmp(a, b, n) == 0;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'cm_generation'");
#endif
int
catmove_generation(const char *dsn)
{
	static const char	digits[] = "0123456789";
	const char		*q = strrchr(dsn, '.');

	q = q ? q + 1 : dsn;

	return strlen(q) == 8
	    && q[0] == 'G' && strspn(q + 1, digits) == 4
	    && q[5] == 'V' && strspn(q + 6, digits) == 2;
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'cm_catalog_for'");
#endif
const char *
catmove_catalog_for(const CATMOVE_ENTRY *entry, const char *master)
{
	switch (entry->type) {
	case CATMOVE_ALIAS:
		return entry->related[0] ? entry->related : NULL;
	case CATMOVE_USERCATALOG:
		return entry->name;
	case CATMOVE_NONE:
		return entry->notfound ? master : NULL;
	default:
		return master;
	}
}
