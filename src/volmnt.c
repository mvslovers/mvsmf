/*
 * volmnt.c - is every volume of a cataloged data set mounted? (#707)
 *
 * See volmnt.h.
 */
#include <string.h>

#include "volmnt.h"

#ifdef __MVS__
#include <mvs/dscb.h>
__asm__("\n&FUNC	SETC 'volmnt_missing'");
#endif
int
volmnt_missing(const unsigned char *area, size_t size, VOLMNT_OBTAIN obtain,
	void *ctx)
{
	unsigned	count;
	unsigned	i;

	if (!area || !obtain || size < VOLMNT_COUNT_LEN) {
		return 0;
	}

	count = ((unsigned) area[0] << 8) | area[1];
	if (count > VOLMNT_MAXVOL) {
		count = VOLMNT_MAXVOL;
	}

	for (i = 0; i < count; i++) {
		size_t	off = VOLMNT_COUNT_LEN + (size_t) i * VOLMNT_ENTRY_LEN;

		if (off + VOLMNT_ENTRY_LEN > size) {
			break;
		}
		if (obtain((const char *) area + off + VOLMNT_SER_OFF, ctx)
				== VOLMNT_NOT_MOUNTED) {
			return 1;
		}
	}

	return 0;
}

#ifdef __MVS__

/* The format-4 DSCB is the first record of a VTOC: the cheapest OBTAIN that
   says whether the volume is there. */
__asm__("\n&FUNC	SETC 'obtain_volume'");
static int
obtain_volume(const char *volser, void *ctx)
{
	DSCB	dscb;

	(void) ctx;
	memset(&dscb, 0, sizeof(dscb));
	return __dscbv(volser, &dscb);
}

__asm__("\n&FUNC	SETC 'volmnt_ds_missing'");
int
volmnt_dataset_missing(const char *dsname)
{
	LOCWORK	locwork;
	char	dsn44[44];
	size_t	len;

	if (!dsname) {
		return 0;
	}

	len = strlen(dsname);
	if (len > sizeof(dsn44)) {
		len = sizeof(dsn44);
	}
	memset(dsn44, ' ', sizeof(dsn44));
	memcpy(dsn44, dsname, len);
	memset(&locwork, 0, sizeof(locwork));

	if (__locate(dsn44, &locwork) != 0) {
		return 0;
	}

	return volmnt_missing((const unsigned char *) &locwork, sizeof(locwork),
		obtain_volume, NULL);
}

#endif /* __MVS__ */
