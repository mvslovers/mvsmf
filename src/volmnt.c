/*
 * volmnt.c - is every volume of a cataloged data set mounted? (#707)
 *
 * See volmnt.h.
 */
#include <string.h>

#include "volmnt.h"

#ifdef __MVS__
#include <mvs/dscb.h>
#include <mvs/dynalloc.h>
#include <mvs/wto.h>
#include <ext/array.h>

#include "mvsmfmsg.h"

__asm__("\n&FUNC	SETC 'volmnt_entries'");
#endif
/* The number of entries of the list that lie inside the area. */
static unsigned
volmnt_entries(const unsigned char *area, size_t size)
{
	unsigned	count;
	size_t		fit;

	if (size < VOLMNT_COUNT_LEN) {
		return 0;
	}

	count = ((unsigned) area[0] << 8) | area[1];
	if (count > VOLMNT_MAXVOL) {
		count = VOLMNT_MAXVOL;
	}
	fit = (size - VOLMNT_COUNT_LEN) / VOLMNT_ENTRY_LEN;

	return count > fit ? (unsigned) fit : count;
}

#ifdef __MVS__
__asm__("\n&FUNC	SETC 'any_not_mounted'");
#endif
static int
any_not_mounted(const unsigned char *area, unsigned entries,
	VOLMNT_OBTAIN obtain, void *ctx)
{
	unsigned	i;

	for (i = 0; i < entries; i++) {
		const unsigned char	*entry = area + VOLMNT_COUNT_LEN
			+ (size_t) i * VOLMNT_ENTRY_LEN;

		if (obtain((const char *) entry + VOLMNT_SER_OFF, ctx)
				== VOLMNT_NOT_MOUNTED) {
			return 1;
		}
	}

	return 0;
}

#ifdef __MVS__
__asm__("\n&FUNC	SETC 'all_disks'");
#endif
static int
all_disks(const unsigned char *area, unsigned entries)
{
	unsigned	i;

	for (i = 0; i < entries; i++) {
		if (area[VOLMNT_COUNT_LEN + (size_t) i * VOLMNT_ENTRY_LEN
				+ VOLMNT_CLASS_OFF] != VOLMNT_CLASS_DASD) {
			return 0;
		}
	}

	return 1;
}

#ifdef __MVS__
__asm__("\n&FUNC	SETC 'volmnt_missing'");
#endif
int
volmnt_missing(const unsigned char *area, size_t size, VOLMNT_OBTAIN obtain,
	VOLMNT_ALLOC allocate, void *ctx)
{
	unsigned	entries;

	if (!area || !obtain) {
		return 0;
	}

	entries = volmnt_entries(area, size);
	if (!any_not_mounted(area, entries, obtain, ctx)) {
		return 0;
	}
	if (!allocate || !all_disks(area, entries)) {
		return 1;
	}

	allocate(ctx);

	return any_not_mounted(area, entries, obtain, ctx);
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

/* After VARY ONLINE the system reads a volume's label only when something
   allocates it. DISP=SHR,KEEP through the catalog brings in every volume of the
   data set and changes nothing; S99NOMNT makes SVC 99 fail, not wait, for a
   volume that is not there. */
__asm__("\n&FUNC	SETC 'allocate_nomount'");
static void
allocate_nomount(void *ctx)
{
	const char	*dsname = (const char *) ctx;
	TXT99		**txt = NULL;
	RB99		rb99;
	unsigned	count;
	char		ddname[9];
	int		rc;

	if (__txrddn(&txt, NULL) != 0 || __txdsn(&txt, dsname) != 0
			|| __txshr(&txt, NULL) != 0
			|| __txkeep(&txt, NULL) != 0) {
		goto quit;
	}

	count = arraycount(&txt);
	if (!count) {
		goto quit;
	}
	txt[count - 1] = (TXT99 *) ((unsigned) txt[count - 1] | 0x80000000);

	memset(&rb99, 0, sizeof(rb99));
	rb99.len = sizeof(rb99);
	rb99.request = S99VRBAL;
	rb99.flag1 = S99NOCNV | S99NOMNT;
	rb99.txtptr = txt;

	/* a failure allocates nothing, and OBTAIN then still says so */
	if (__svc99(&rb99) != 0) {
		goto quit;
	}

	memcpy(ddname, txt[0]->text, 8);
	ddname[8] = '\0';
	rc = __dsfree(ddname);
	if (rc != 0) {
		wtof(MSG_DS_FREE_FAILED, ddname, dsname, rc);
	}

quit:
	if (txt) {
		FreeTXT99Array(&txt);
	}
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
		obtain_volume, allocate_nomount, (void *) dsname);
}

#endif /* __MVS__ */
