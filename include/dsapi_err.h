#ifndef DSAPI_ERR_H
#define DSAPI_ERR_H

/**
 * @file dsapi_err.h
 * @brief Dataset REST API error reason codes and messages
 *
 * Service-specific reason codes for z/OSMF Dataset REST interface.
 */

#include "zosmferr.h"

// Reason codes for Category 6 (Service error)
#define REASON_PDS_NOT_SEQUENTIAL		1	// Dataset is PDS, not sequential
/* 2 is burned: it meant "Dataset allocation failed" in shipped responses, and
 * was reported for failed deletes too (#319). Do not reuse it. The create path
 * answers the reference's own report now -- see CATEGORY_DYNALLOC below. */
#define REASON_INVALID_ALLOC_PARAMS		3	// Invalid or missing allocation parameters
#define REASON_DATASET_NOT_FOUND		4	// Dataset not found
#define REASON_MEMBER_NOT_FOUND			5	// PDS member not found
#define REASON_INVALID_RENAME_REQUEST	6	// Unsupported or malformed control request
#define REASON_RENAME_TARGET_EXISTS		7	// Rename target already exists
#define REASON_RENAME_FAILED			8	// Rename operation failed
#define REASON_PATTERN_TOO_LONG			9	// Member pattern longer than the handler accepts
#define REASON_ETAG_MISMATCH			10	// If-Match precondition failed (issue #152)
#define REASON_DELETE_FAILED			11	// Scratch/uncatalog or STOW delete failed (issue #319)
#define REASON_RECORD_MODE_RECFM_V		12	// X-IBM-Data-Type: record on a RECFM=V data set (issue #455)
#define REASON_DATASET_NOT_ON_VOLUME		13	// -(volser): cataloged, but on another volume (issue #336)
#define REASON_DATASET_BUSY			14	// another writer held the data set for 10 s (issue #674)
#define REASON_DATASET_LOCK_FAILED		15	// the write lock cannot be taken (issue #674)
#define REASON_RECORD_MODE_WRITE		16	// X-IBM-Data-Type: record on a write (issue #758)
#define REASON_DIRECT_ACCESS_WRITE		17	// write to a DSORG=DA data set (issue #758)
#define REASON_VOLUME_NOT_MOUNTED		18	// a volume of the data set is not mounted (issue #707)

/* Dynamic allocation failure -- the reference's own report, measured (#317).
 *
 * A real z/OSMF answers a POST that fails to allocate with
 *
 *   500 {"category":8,"rc":900,"reason":7,"message":"Dynamic allocation Error"}
 *
 * and it answers EXACTLY that whether the caller lacked authority for the name
 * or asked for more space than exists -- byte for byte, both measured. So these
 * are not category 6 reason codes and do not belong in the block above: they are
 * one complete report, and the four values travel together.
 *
 * Do not make the two cases distinguishable here. mvsMF can tell them apart
 * (__dsalcf() answers RC=4 for the denial and RC=12 for the space failure) and
 * deliberately does not pass that on, because the reference does not. That is
 * the same rule that made #228 ADD a distinct body for a read denial: there the
 * reference draws the line, here it does not.
 *
 * rc 900 is not a typo and not a SAF code. z/OSMF's `rc` is not always the
 * 0/4/8/12 the rest of this file uses -- copy the measured value.
 */
#define CATEGORY_DYNALLOC			8
#define RC_DYNALLOC_ERROR			900
#define REASON_DYNALLOC_ERROR			7
#define ERR_MSG_DYNALLOC_ERROR			"Dynamic allocation Error"

// Error messages for Category 6
#define ERR_MSG_PDS_NOT_SEQUENTIAL		"Dataset is a partitioned dataset (PDS). Use /ds/{dataset-name}({member-name}) to access members"
#define ERR_MSG_INVALID_ALLOC_PARAMS	"Invalid or missing allocation parameters"
#define ERR_MSG_DELETE_FAILED		"Dataset delete failed"
#define ERR_MSG_DATASET_NOT_FOUND	"Dataset not found"
#define ERR_MSG_MEMBER_NOT_FOUND	"PDS member not found"
#define ERR_MSG_INVALID_RENAME_REQUEST	"Unsupported request; only 'rename' is supported"
#define ERR_MSG_RENAME_TARGET_EXISTS	"Rename target already exists"
#define ERR_MSG_RENAME_FAILED		"Rename operation failed"
/* details[] of a rename to a name of another catalog that is refused (#667) */
#define ERR_MSG_RENAME_CATALOG_DENIED \
	"The new name belongs to a catalog that you are not authorized to update"
#define ERR_MSG_RENAME_CATALOG_KEPT \
	"The new name belongs to another catalog, and this data set cannot be moved there"
#define ERR_MSG_RENAME_CATALOG_UNKNOWN \
	"The catalog of the old or the new name cannot be determined"
#define ERR_MSG_PATTERN_TOO_LONG	"Member pattern is too long"
#define ERR_MSG_LIST_NOMEM		"Storage for the list could not be obtained"
#define ERR_MSG_RECORD_MODE_RECFM_V	"Record mode (X-IBM-Data-Type: record) is not supported for RECFM=V data sets; use X-IBM-Data-Type: binary or text"
#define ERR_MSG_RECORD_MODE_WRITE	"Record mode (X-IBM-Data-Type: record) is not supported for writing; use X-IBM-Data-Type: binary or text"
#define ERR_MSG_DIRECT_ACCESS_WRITE	"Writing to a direct access data set (DSORG=DA) is not supported"
#define ERR_MSG_DATASET_NOT_ON_VOLUME	"Dataset not found on the requested volume"
#define ERR_MSG_INVALID_VOLSER		"Invalid volume serial"
#define ERR_MSG_VOLUME_NOT_MOUNTED	"A volume of the data set is not mounted"
#define ERR_MSG_ETAG_MISMATCH		"The resource was modified since the supplied ETag was created"
#define ERR_MSG_DATASET_BUSY		"Data set %s is in use by another write request; try again later"
#define ERR_MSG_DATASET_LOCK_FAILED	"The data set could not be locked for writing; nothing was changed"

#endif // DSAPI_ERR_H
