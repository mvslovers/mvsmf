#ifndef VOLMNT_H
#define VOLMNT_H

#include <stddef.h>

/**
 * @file volmnt.h
 * @brief Is every volume of a cataloged data set mounted? (#707)
 *
 * An allocation through the catalog waits for the operator when a volume of
 * the data set is not mounted (IEF238D, or a mount request for a tape), and the
 * whole server waits with it. A handler therefore asks before it opens: OBTAIN
 * answers 4 for such a volume and does not wait.
 *
 * For a disk that answer is not final. After VARY ONLINE the system has not
 * read the volume label yet, and OBTAIN answers 4 until something allocates
 * the volume. So a disk is allocated once with no mount allowed (S99NOMNT,
 * which never waits) and asked for again. A tape is not tried: OBTAIN knows
 * disks only.
 *
 * The LOCATE work area starts with a 2-byte volume count, followed by 12 bytes
 * per volume: device type (4), volume serial (6), file sequence number (2).
 * The third byte of the device type is the device class (UCBTYP).
 * LOCWORK names only the first of them.
 */

#define VOLMNT_COUNT_LEN	2
#define VOLMNT_ENTRY_LEN	12
#define VOLMNT_CLASS_OFF	2	/* device class within an entry */
#define VOLMNT_CLASS_DASD	0x20	/* UCB3DACC: direct access */
#define VOLMNT_SER_OFF		4	/* volume serial within an entry */
#define VOLMNT_MAXVOL		20	/* volumes LOCATE returns at most */
#define VOLMNT_NOT_MOUNTED	4	/* OBTAIN return code */

/** OBTAIN on one volume: the six-byte serial is NOT terminated. */
typedef int (*VOLMNT_OBTAIN)(const char *volser, void *ctx);

/** Allocate the data set without allowing a mount, and free it again. */
typedef void (*VOLMNT_ALLOC)(void *ctx);

/**
 * Walk the volume list of a LOCATE work area.
 *
 * @param area     the work area LOCATE filled
 * @param size     its length; an entry that does not fit is not read
 * @param obtain   called for each volume until one answers VOLMNT_NOT_MOUNTED
 * @param allocate called once when a volume is not mounted and every volume of
 *                 the list is a disk; the list is then walked again. May be
 *                 NULL.
 * @param ctx      handed to both
 * @return 1 when a volume is not mounted, 0 otherwise. Every other OBTAIN
 *         return code leaves the request to the open.
 */
int volmnt_missing(const unsigned char *area, size_t size,
	VOLMNT_OBTAIN obtain, VOLMNT_ALLOC allocate,
	void *ctx)							asm("MFVOLMCK");

/**
 * The same for a data set name: LOCATE, then OBTAIN on each volume. 0 for a
 * name the catalog does not resolve. MVS only.
 *
 * @param dsname folded data set name without a member
 */
int volmnt_dataset_missing(const char *dsname)				asm("MFVOLMDS");

#endif /* VOLMNT_H */
