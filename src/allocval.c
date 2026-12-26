#include <ctype.h>
#include <stddef.h>
#include <string.h>

#include "allocval.h"

/* The longest accepted value, a record format such as FBSTA. */
#define ALLOCVAL_MAX	5

/* Fold `value` to upper case into `out`. 0 when there is no value or it is
   longer than any accepted one. */
static int
allocval_fold(const char *value, char out[ALLOCVAL_MAX + 1])
{
	size_t	i;

	if (!value || !*value) {
		return 0;
	}

	for (i = 0; value[i]; i++) {
		if (i == ALLOCVAL_MAX) {
			return 0;
		}
		out[i] = (char) toupper((unsigned char) value[i]);
	}
	out[i] = '\0';

	return 1;
}

#ifdef __MVS__
__asm__("\n&FUNC	SETC 'dsorg_value_ok'");
#endif
int
dsorg_value_ok(const char *value)
{
	char	v[ALLOCVAL_MAX + 1];

	if (!allocval_fold(value, v)) {
		return 0;
	}

	return strcmp(v, "PS") == 0 || strcmp(v, "PSU") == 0 ||
	       strcmp(v, "PO") == 0 || strcmp(v, "POU") == 0 ||
	       strcmp(v, "DA") == 0 || strcmp(v, "DAU") == 0;
}

#ifdef __MVS__
__asm__("\n&FUNC	SETC 'recfm_value_ok'");
#endif
int
recfm_value_ok(const char *value)
{
	char	v[ALLOCVAL_MAX + 1];
	size_t	i;

	if (!allocval_fold(value, v)) {
		return 0;
	}

	if (strchr("FVU", v[0]) == NULL) {
		return 0;
	}

	for (i = 1; v[i]; i++) {
		if (strchr("BSTAM", v[i]) == NULL) {
			return 0;
		}
		if (strchr(v + i + 1, v[i]) != NULL) {
			return 0;	/* given twice */
		}
	}

	/* one kind of carriage control only */
	return strchr(v, 'A') == NULL || strchr(v, 'M') == NULL;
}

#ifdef __MVS__
__asm__("\n&FUNC	SETC 'alcunit_value_ok'");
#endif
int
alcunit_value_ok(const char *value)
{
	char	v[ALLOCVAL_MAX + 1];

	if (!allocval_fold(value, v)) {
		return 0;
	}

	return strcmp(v, "TRK") == 0 || strcmp(v, "CYL") == 0;
}
