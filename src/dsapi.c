#include <stdio.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <limits.h>
#include <ext/array.h>
#include <mvs/wto.h>
#include <mvs/dslist.h>
#include <mvs/dscb.h>
#include <mvs/dynalloc.h>
#include <mvs/pds.h>
#include <ibm/mvs/dcbd.h>
#include <errno.h>
#include <mvs/racf.h>
#include <mvs/lock.h>

#include "dsapi.h"
#include "dsapi_err.h"
#include "mvsmfmsg.h"
#include "common.h"
#include "blkptrk.h"
#include "listfail.h"
#include "dsextent.h"
#include "datatype.h"
#include "etag.h"
#include "volmnt.h"
#include "volser.h"
#include "httpcgi.h"
#include "reclines.h"
#include "reclimit.h"
#include "ispfstat.h"
#include "dsnchk.h"
#include "dsenq.h"
#include "identity.h"
#include "allocval.h"
#include "authdec.h"
#include "catmove.h"

// Record format flags
#define FIXED     0x0001
#define VARIABLE  0x0002
#define UNDEFINED 0x0004

// Constants for better readability and maintainability
/* Directory blocks given to a PDS created with like= when the client does not
   say. See datasetCreateHandler() for why this is a decision rather than a
   measurement. */
#define LIKE_DIRBLK 20

#define MAX_DATASET_NAME 44
#define MAX_MEMBER_NAME 8
// Qualified form DSN(MEMBER): 44 + '(' + 8 + ')' + NUL
#define MAX_QUALIFIED_DSN (MAX_DATASET_NAME + 1 + MAX_MEMBER_NAME + 1 + 1)
#define HTTP_OK 200
#define DEFAULT_JOB_CLASS 'A'

// Error codes
#define ERR_INVALID_PARAM -1
#define ERR_MEMORY -2
#define ERR_IO -3

// Forward declarations
static int handle_error(Session *session, int error_code, const char* message);
static int send_standard_headers(Session *session, const char* content_type,
                                 const char *etag);
static int process_rename(Session *session, const char *target_dsn,
                          const char *target_member);
static long get_fb_record_count(const char *dsname);
static int dataset_etag(Session *session, const char *dataset,
                        long max_records, char *out, size_t outlen);
static int check_if_match(Session *session, const char *dataset,
                          long max_records);
static int volume_gate(Session *session, const char *dsname);
static int mounted_gate(Session *session, const char *dsname);
static int refuse_write(Session *session, int reason, const char *message);
static int normalize_dsn(const char *value, char *out, size_t outlen);
static size_t dsn44_len(const char *dsname);

/* Fold a data set, member or qualifier name from the request into the form MVS
   actually stores: copy it out of httpd's environment storage, drop trailing
   blanks, and upper-case it.

   Catalog entries, VTOC entries and PDS directory names are all upper case, so
   a name that reaches __locate() or fopen() as the client typed it matches
   nothing -- which is what made every lower-case request a 404 or an empty
   listing (#334). Real z/OSMF folds both the {dataset-name} path variable and
   the dslevel query value; measured, so this is what makes mvsMF agree with it.

   Two properties are load-bearing and both fail silently if dropped.

   It COPIES rather than folding in place: the value is httpd's environment
   storage, not ours, and other readers of the same request see it afterwards.

   And it is the length check as well as the fold, so the two cannot disagree.
   That is not tidiness -- extract_level_prefix() used to strcpy() an unbounded
   dslevel into a 45-byte stack buffer (#337), and the only reason that is now
   unreachable is that an over-long value is refused here, before the split.

   Callers must fold BEFORE require_access(). http_check_auth() normalizes SAF
   rc 4 ("no profile covers the resource") to 0 = permitted, so authorizing the
   name as typed and then operating on the folded one lets a lower-case name be
   permitted by no-match and go on to touch the real data set.

   Returns 1 when the value fit, 0 when it was absent, empty, or too long for
   out. Shaped deliberately like make_query_key() below, which does the same job
   for start= and pattern=. */
__asm__("\n&FUNC    SETC 'normalize_dsn'");
static int
normalize_dsn(const char *value, char *out, size_t outlen)
{
	size_t	n;
	size_t	i;

	if (!value || outlen == 0) {
		return 0;
	}

	n = strlen(value);
	while (n > 0 && value[n - 1] == ' ') n--;

	if (n == 0 || n > outlen - 1) {
		return 0;
	}

	for (i = 0; i < n; i++) {
		out[i] = (char) toupper((unsigned char) value[i]);
	}
	out[n] = '\0';

	return 1;
}

/* Fold a data set name from the request (see normalize_dsn()) and check its
   alphabet (dsnchk.h). Both run before require_access(), the catalog and
   fopen(): http_check_auth() reads SAF rc 4 ("no profile covers the resource")
   as permitted, so the name that is authorized has to be the name that is
   used (#334). Returns 0 with the name in out; otherwise the 400 has been sent
   and *rc is what the handler returns. */
__asm__("\n&FUNC    SETC 'take_dsname'");
static int
take_dsname(Session *session, const char *value, char *out, size_t outlen,
	int *rc)
{
	const char	*reason;

	if (!normalize_dsn(value, out, outlen)) {
		reason = "Dataset name is too long";
	} else if (!dsname_chars_ok(out)) {
		reason = "Dataset name contains an invalid character";
	} else {
		return 0;
	}

	*rc = handle_error(session, ERR_INVALID_PARAM, reason);
	return -1;
}

/* take_dsname() for both names of a member URL. dsn_buf holds
   MAX_DATASET_NAME + 1 bytes, mbr_buf MAX_MEMBER_NAME + 1. */
__asm__("\n&FUNC    SETC 'take_member_url'");
static int
take_member_url(Session *session, char *dsn_buf, char *mbr_buf, int *rc)
{
	const char	*dsname;
	const char	*member;
	const char	*reason;

	dsname = (const char *) http_get_env(session->httpc,
		(const UCHAR *) "HTTP_dataset-name");
	member = (const char *) http_get_env(session->httpc,
		(const UCHAR *) "HTTP_member-name");

	if (!dsname || !member) {
		*rc = handle_error(session, ERR_INVALID_PARAM,
			"Dataset and member names are required");
		return -1;
	}

	if (take_dsname(session, dsname, dsn_buf, MAX_DATASET_NAME + 1, rc) != 0) {
		return -1;
	}

	if (!normalize_dsn(member, mbr_buf, MAX_MEMBER_NAME + 1)) {
		reason = "Member name is too long";
	} else if (!member_chars_ok(mbr_buf)) {
		reason = "Member name contains an invalid character";
	} else {
		return 0;
	}

	*rc = handle_error(session, ERR_INVALID_PARAM, reason);
	return -1;
}

/* Length of dsname to copy into a 44-byte, blank-padded dsn44 for __locate()
   and __dscbdv().

   Every caller now folds through normalize_dsn() first, which refuses anything
   longer than 44, so this never actually clamps. It exists because the four
   copies it guards used to be a bare memcpy(dsn44, dsname, strlen(dsname)) into
   a 44-byte stack buffer, and three of their callers had no length check on
   dsname at all -- GET /zosmf/restfiles/ds/<200 characters> was the same remote
   stack smash as #337, through the path variable instead of dslevel. The fold
   is what closes that; this makes sure a future caller cannot reopen it by
   forgetting to fold. dataset_cataloged() has always clamped here -- it was the
   only one that did. */
__asm__("\n&FUNC    SETC 'dsn44_len'");
static size_t
dsn44_len(const char *dsname)
{
	size_t	len = dsname ? strlen(dsname) : 0;

	return len > MAX_DATASET_NAME ? (size_t) MAX_DATASET_NAME : len;
}

/* The format-3 DSCB as OBTAIN (SEEK) returns it is the layout dsextent.h
   reads by offset; a libc370 header that moved a field would break that
   silently, so the offsets are checked where both are visible. */
typedef char dsx_f3_len_ok[sizeof(DSCB) == DSX_F3_LEN ? 1 : -1];
typedef char dsx_f3_ext4_ok[offsetof(DSCB3, extent4) == DSX_F3_EXT4_OFF ? 1 : -1];
typedef char dsx_f3_fmtid_ok[offsetof(DSCB3, fmtid) == DSX_F3_FMTID_OFF ? 1 : -1];
typedef char dsx_f3_ext9_ok[offsetof(DSCB3, extent9) == DSX_F3_EXT9_OFF ? 1 : -1];
typedef char dsx_f3_ptr_ok[offsetof(DSCB3, ptrds) == DSX_F3_PTR_OFF ? 1 : -1];

/* Geometry of a volume from its format-4 DSCB: tracks per cylinder (30, the
   3350 value, when the DSCB cannot be read) and the track capacity devtk (0
   then, which device_name() reports as unknown). */
__asm__("\n&FUNC    SETC 'vol_geom'");
static void
vol_geom(const char *vol, unsigned *tpc, unsigned *devtk)
{
	DSCB		dscb4buf;

	*tpc = 0;
	*devtk = 0;
	memset(&dscb4buf, 0, sizeof(dscb4buf));
	if (__dscbv(vol, &dscb4buf) == 0) {
		*tpc = dscb4buf.dscb4.dstrk;
		*devtk = dscb4buf.dscb4.devtk;
	}
	if (*tpc == 0) *tpc = 30;
}

__asm__("\n&FUNC    SETC 'vol_tpc'");
static unsigned
vol_tpc(const char *vol)
{
	unsigned	tpc;
	unsigned	devtk;

	vol_geom(vol, &tpc, &devtk);
	return tpc;
}

/* Names the device of the volume ds is on from its track capacity (#443).
   __listds() fills ds->dev from the tracks per cylinder, which a 3380 and a
   3390 share, so every entry is renamed here. A listing is mostly a few
   volumes in a row: the last volume read is kept in cvol/cdev, owned by the
   caller (stack, not a static -- the module is RENT). */
__asm__("\n&FUNC    SETC 'fix_dev'");
static void
fix_dev(DSLIST *ds, char cvol[7], char cdev[5])
{
	unsigned	tpc;
	unsigned	devtk;

	if (strcmp(cvol, ds->volser) != 0) {
		vol_geom(ds->volser, &tpc, &devtk);
		strcpy(cdev, device_name(devtk));
		strcpy(cvol, ds->volser);
	}
	strcpy(ds->dev, cdev);
}

/* dscb_alloc_tracks() reader: the format-3 DSCB at cchhr on the volume ctx. */
__asm__("\n&FUNC    SETC 'read_dscb3'");
static int
read_dscb3(const unsigned char cchhr[DSX_PTR_LEN],
	   unsigned char area[DSX_F3_LEN], void *ctx)
{
	DSCB	dscb;

	memset(&dscb, 0, sizeof(dscb));
	if (__dscbav((const char *)cchhr, (const char *)ctx, &dscb) != 0) {
		return 1;
	}
	memcpy(area, dscb.work, DSX_F3_LEN);
	return 0;
}

/* Tracks allocated to the data set whose format-1 DSCB this is, on volume
   vol: all of its extents, the format-3 DSCB's included (#370). Returns 0 and
   sets *trks, or non-zero with *trks untouched. */
__asm__("\n&FUNC    SETC 'dscb1_trks'");
static int
dscb1_trks(const DSCB1 *dscb1, char *vol, unsigned tpc, unsigned *trks)
{
	return dscb_alloc_tracks((const unsigned char *)dscb1->extent,
		dscb1->ptrds, dscb1->noepv, tpc, read_dscb3, vol, trks);
}

/* __listds() adds up the three extents of the format-1 DSCB (its own source
   says so), which is right up to three extents and short from the fourth. For
   an entry with more, the allocation is read again here, the format-3 DSCB
   included, and alloc_trks replaced. 0 left in alloc_trks means it could not
   be determined; the listing then says "?" and does not print the old partial
   sum as if it were a size. */
__asm__("\n&FUNC    SETC 'fix_alloc'");
static void
fix_alloc(DSLIST *ds)
{
	DSCB		dscb;
	char		dsn44[44];
	unsigned	trks;

	if (ds->extents <= DSX_F1_EXTENTS) return;

	ds->alloc_trks = 0;
	memset(&dscb, 0, sizeof(dscb));
	memset(dsn44, ' ', sizeof(dsn44));
	memcpy(dsn44, ds->dsn, dsn44_len(ds->dsn));

	if (__dscbdv(dsn44, ds->volser, &dscb) != 0) return;
	if (dscb1_trks(&dscb.dscb1, ds->volser, vol_tpc(ds->volser), &trks) != 0) return;
	if (trks > 0xFFFF) return;

	ds->alloc_trks = (unsigned short)trks;
}

/* An entry past the third extent whose allocation could not be read. */
__asm__("\n&FUNC    SETC 'space_unk'");
static int
space_unknown(const DSLIST *ds)
{
	return ds->extents > DSX_F1_EXTENTS && ds->alloc_trks == 0;
}

/* Read a `like` model's space allocation off its DSCB, for a create that names
   one (#338).

   MVS supplies the DCB attributes itself through the DALDCBDS text unit
   (`DCBDSN=`, the SVC 99 form of JCL DCB=(dsname)) -- DSORG, RECFM, LRECL and
   BLKSIZE all come from the model without mvsMF decoding anything. What it does
   NOT supply is SPACE: copying the allocation as well is DFSMS LIKE=, and 3.8j
   has no equivalent. Measured -- LIKE= on a DD statement is a JCL ERROR here,
   and key X'004B' is DALRSRVS ("secondary buffer reserve") in this era's
   text-unit table rather than DALLIKE, so sending it would quietly set a TCAM
   buffer size instead of modelling anything.

   So the space has to be derived here, and this is that derivation: the total
   allocated tracks of the model become the primary, and its secondary quantity
   comes off scal3. Everything is expressed in TRACKS, including a model
   allocated in cylinders -- one unit end to end is what keeps a CYL model from
   silently producing a 15-times-too-small target.

   The extents come from dscb_alloc_tracks(), which follows the format-3 DSCB
   of a model with more than three. A chain that cannot be read fails the
   lookup: a primary derived from a partial sum would be a quiet under-
   allocation of the target.

   Returns 0 on success. */
__asm__("\n&FUNC    SETC 'model_alloc'");
static int
model_alloc(const char *dsname, unsigned *pri_trks, unsigned *sec_trks)
{
	LOCWORK		locwork;
	DSCB		dscb;
	DSCB1		*dscb1 = &dscb.dscb1;
	char		vol[7] = {0};
	char		dsn44[44];
	unsigned	tpc;
	unsigned	trks = 0;
	unsigned	sec;

	memset(&locwork, 0, sizeof(locwork));
	memset(&dscb, 0, sizeof(dscb));

	*pri_trks = 0;
	*sec_trks = 0;

	memset(dsn44, ' ', sizeof(dsn44));
	memcpy(dsn44, dsname, dsn44_len(dsname));

	if (__locate(dsn44, &locwork) != 0) {
		return -1;
	}
	memcpy(vol, locwork.volser, 6);
	if (__dscbdv(dsn44, vol, &dscb) != 0) {
		return -1;
	}

	tpc = vol_tpc(vol);

	if (dscb1_trks(dscb1, vol, tpc, &trks) != 0) {
		return -1;
	}

	sec = ((unsigned)dscb1->scal3[0] << 16)
	    | ((unsigned)dscb1->scal3[1] << 8)
	    |  (unsigned)dscb1->scal3[2];

	/* scal1 says which unit scal3 counts in; normalise to tracks */
	if ((dscb1->scal1 & 0xC0) == CYL) {
		sec *= tpc;
	}

	*pri_trks = trks ? trks : 1;
	*sec_trks = sec;

	return 0;
}

// Helper function for HTTP headers
//
// etag is NULL unless the client asked for one with X-IBM-Return-Etag. The
// value goes out unquoted, the way z/OSMF emits it -- Zowe and the Desktop
// echo whatever they receive straight back into If-Match, and etag_matches()
// accepts either form on the way in.
static int send_standard_headers(Session *session, const char* content_type,
                                 const char *etag) {
    int rc = 0;

    session->headers_sent = 1;
    if ((rc = http_resp(session->httpc, HTTP_OK)) < 0) return rc;
    if ((rc = send_common_headers(session)) < 0) return rc;
    if ((rc = http_printf(session->httpc, "Content-Type: %s\r\n", content_type)) < 0) return rc;
    if (etag) {
        if ((rc = http_printf(session->httpc, "ETag: %s\r\n", etag)) < 0) return rc;
    }
    if ((rc = http_printf(session->httpc, "\r\n")) < 0) return rc;

    return rc;
}

// Calculate total record count for an FB dataset from VTOC info.
// Returns total number of records, or -1 on error / non-FB dataset.
__asm__("\n&FUNC    SETC 'get_fb_reccnt'");
static long
get_fb_record_count(const char *dsname)
{
	LOCWORK locwork;
	DSCB dscb1;
	DSCB dscb4;
	char dsn44[44];
	unsigned short blksz;
	unsigned short lrecl;
	unsigned bpt;
	unsigned recs_per_block;
	unsigned tt;
	unsigned r;
	long total_blocks;
	int rc;

	memset(dsn44, ' ', sizeof(dsn44));
	memcpy(dsn44, dsname, dsn44_len(dsname));

	/* Locate dataset to get volser */
	memset(&locwork, 0, sizeof(locwork));
	rc = __locate(dsn44, &locwork);
	if (rc != 0) return -1;

	/* Read DSCB1 for dataset attributes */
	memset(&dscb1, 0, sizeof(dscb1));
	rc = __dscbdv(dsn44, locwork.volser, &dscb1);
	if (rc != 0) return -1;

	/* Must be FB (fixed, non-keyed) */
	if ((dscb1.dscb1.recfm & RECFF) == 0) return -1;
	if (dscb1.dscb1.keyl != 0) return -1;

	blksz = dscb1.dscb1.blksz;
	lrecl = dscb1.dscb1.lrecl;
	if (blksz == 0 || lrecl == 0) return -1;

	/* Read DSCB4 for device geometry */
	memset(&dscb4, 0, sizeof(dscb4));
	rc = __dscbv(locwork.volser, &dscb4);
	if (rc != 0) return -1;

	/* blocks per track depends on the device: bytes on a 3350, cells on a
	   3380 (see blkptrk.h); 0 = a device this does not know */
	bpt = blocks_per_track(dscb4.dscb4.devtk, dscb4.dscb4.devov,
			       dscb4.dscb4.devk, dscb4.dscb4.devfg, blksz);
	if (bpt == 0) return -1;

	/* DS1LSTAR: TT = relative track (0-based), R = block on track (1-based) */
	tt = ((unsigned)dscb1.dscb1.lstar[0] << 8) | dscb1.dscb1.lstar[1];
	r  = dscb1.dscb1.lstar[2];

	total_blocks = (long)tt * bpt + r;
	recs_per_block = blksz / lrecl;

	return total_blocks * recs_per_block;
}

// Read and send dataset content respecting data type.
//
// TEXT mode: uses fgets (fp must be opened "r") for correct record
// boundaries and EOF. BINARY/RECORD mode: uses fread (fp must be
// opened "rb") with max_records limit to avoid reading past logical
// EOF. If max_records is -1, reads until fread returns 0.
__asm__("\n&FUNC    SETC 'read_and_send_ds'");
static int
read_and_send_dataset(Session *session, FILE *fp, int data_type,
	const HTTPCP *cp, long max_records, const char *etag)
{
	int rc = 0;
	char *buffer = NULL;
	const char *content_type;
	int lrecl = fp->lrecl;
	long count = 0;

	/* Record mode frames each fread() of LRECL bytes as one record, which is
	   only true of fixed-length data. On RECFM=V the reads cross record
	   boundaries and carry RDWs, so the client would get wrong data with a 200.
	   Refuse before the headers go out, and before the first read (issue
	   #455). A correct variable-length record mode is #244/#245/#361. */
	if (data_type == DATA_TYPE_RECORD
		&& (fp->recfm & _FILE_RECFM_TYPE) == _FILE_RECFM_V) {
		return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
			CATEGORY_SERVICE, RC_ERROR, REASON_RECORD_MODE_RECFM_V,
			ERR_MSG_RECORD_MODE_RECFM_V, NULL, 0);
	}

	buffer = calloc(1, lrecl + 2);
	if (!buffer) {
		return handle_error(session, ERR_MEMORY, "Memory allocation failed");
	}

	if (data_type == DATA_TYPE_TEXT) {
		content_type = "text/plain";
	} else {
		content_type = "application/octet-stream";
	}

	rc = send_standard_headers(session, content_type, etag);
	if (rc < 0) {
		free(buffer);
		return rc;
	}

	/* No Content-Length above, so httpd frames the body chunked, and its
	   chunked path is all-or-error -- which is the only reason a bare
	   http_send() per record used to be safe here. That dependency was
	   invisible at the call site and one Content-Length away from silently
	   truncating every download, so the records go through send_all() like
	   everything else (issue #298). */

	if (data_type == DATA_TYPE_TEXT) {
		/* Text mode: fgets + EBCDIC->ASCII + strlen for length.
		   F/FB records are padded with EBCDIC blanks to LRECL; strip them
		   so the download matches VB-style output (newline right after the
		   text). The stripping must happen while the buffer is still EBCDIC,
		   i.e. before the EBCDIC->ASCII translation: there the fgets line
		   terminator ('\n') and the pad character (' ' = X'40') are the
		   native character literals. Doing it after translation would compare
		   the ASCII bytes against the compiler's EBCDIC '\n' and inject a
		   stray control byte into the output. */
		int is_undefined = ((fp->recfm & _FILE_RECFM_TYPE) == _FILE_RECFM_U);
		int is_fixed = !is_undefined && !(fp->recfm & VARIABLE);
		while (fgets(buffer, lrecl + 2, fp) != NULL) {
			size_t len = strlen(buffer);
			if (is_fixed && len > 0) {
				size_t end = len;
				if (end > 0 && buffer[end - 1] == '\n') end--;
				while (end > 0 && buffer[end - 1] == ' ') end--;
				buffer[end] = '\n';
				len = end + 1;
			}
			http_xlate((unsigned char *)buffer, len, cp->etoa);
			if ((rc = send_all(session, (const UCHAR *)buffer, (int)len)) < 0) {
				break;
			}
		}
	} else if (data_type == DATA_TYPE_BINARY) {
		/* Binary: fread raw bytes, no conversion */
		size_t n;
		while ((n = fread(buffer, 1, lrecl, fp)) > 0) {
			if (max_records >= 0 && count >= max_records) break;
			if ((rc = send_all(session, (const UCHAR *)buffer, (int)n)) < 0) {
				break;
			}
			count++;
		}
	} else if (data_type == DATA_TYPE_RECORD) {
		/* Record: like binary but prefix each record with 4-byte
		   big-endian length */
		size_t n;
		while ((n = fread(buffer, 1, lrecl, fp)) > 0) {
			unsigned char len_prefix[4];
			if (max_records >= 0 && count >= max_records) break;
			len_prefix[0] = (n >> 24) & 0xFF;
			len_prefix[1] = (n >> 16) & 0xFF;
			len_prefix[2] = (n >> 8) & 0xFF;
			len_prefix[3] = n & 0xFF;
			if ((rc = send_all(session, (const UCHAR *)len_prefix, 4)) < 0) {
				break;
			}
			if ((rc = send_all(session, (const UCHAR *)buffer, (int)n)) < 0) {
				break;
			}
			count++;
		}
	}

	/* An uncorrectable I/O error is ferror() + EIO since libc370 1.0.4, and
	   feof() is deliberately NOT set -- so all three loops above end on a bad
	   track exactly as they end at the end of the data (#362). Before that
	   library the same error was ABEND S001 and the ESTAE answered 500; the
	   one outcome that must not replace it is a short body that ends cleanly,
	   which the client cannot tell from a complete one. The status is long
	   gone, so the connection is what is left to say it. */
	if (ferror(fp)) {
		wtof(MSG_DS_READ_ERROR, fp->dataset, errno);
		abort_response(session);
		rc = -1;
	}

	free(buffer);
	return rc;
}

/* Compute the ETag of a data set or PDS member (issue #152).
 *
 * One extra read pass, opened and closed here. Every caller goes through this
 * function -- the GET before it sends its headers, the PUT before it opens
 * for output, and the PUT again after the member is closed -- so there is one
 * definition of the stamp and no way for the read side and the write side to
 * drift apart.
 *
 * Two properties this depends on, both load-bearing:
 *
 *   - It never runs while the same data set is open elsewhere in the handler.
 *     Open-hash-close, then open for the body.
 *
 *   - max_records must be whatever read_and_send_dataset() would be given for
 *     the same data set. For a sequential FB data set fread() runs past the
 *     logical end into the residue of the last block, which is why the caller
 *     passes get_fb_record_count(); hashing that residue would not be wrong
 *     as such, but it would make the stamp depend on something the client
 *     never sees. Members have a real EOF and pass -1.
 *
 * Returns 0 with out filled, or -1 if the resource cannot be read -- which
 * for the caller is indistinguishable from "does not exist", and is treated
 * as such.
 */
__asm__("\n&FUNC    SETC 'dataset_etag'");
static int
dataset_etag(Session *session, const char *dataset, long max_records,
	char *out, size_t outlen)
{
	ETAGCTX	 ctx;
	FILE	*fp = NULL;
	char	*buffer = NULL;
	size_t	 eff_lrecl;
	size_t	 n;
	long	 count = 0;
	int	 is_undefined;

	fp = user_fopen(session, dataset, "rb");
	if (!fp) {
		return -1;
	}
	session_register_file(session, fp);

	/* Same sizing as the write path: for RECFM=U there is no lrecl. */
	is_undefined = ((fp->recfm & _FILE_RECFM_TYPE) == _FILE_RECFM_U);
	eff_lrecl = is_undefined ? (size_t) fp->blksize : (size_t) fp->lrecl;
	if (eff_lrecl == 0) {
		session_fclose(session, fp);
		return -1;
	}

	buffer = calloc(1, eff_lrecl);
	if (!buffer) {
		session_fclose(session, fp);
		return -1;
	}

	etag_init(&ctx);
	while ((n = fread(buffer, 1, eff_lrecl, fp)) > 0) {
		if (max_records >= 0 && count >= max_records) break;
		etag_update(&ctx, buffer, n);
		count++;
	}

	/* A read that stopped short leaves a stamp over a prefix of the resource,
	   which compares unequal to itself on the next attempt -- If-Match would
	   then refuse a write nobody conflicted with. No stamp is better than an
	   unstable one, the same call uss_etag() makes on ufs_ferror() (#362). */
	if (ferror(fp)) {
		free(buffer);
		session_fclose(session, fp);
		return -1;
	}

	free(buffer);
	session_fclose(session, fp);

	return etag_final(&ctx, out, outlen);
}

/* Enforce an If-Match precondition before a write (issue #152).
 *
 * Returns 0 when the write may proceed -- either no If-Match was sent, or it
 * still matches. Returns -1 when a 412 has already been sent, in which case
 * the caller must return without writing anything.
 *
 * A resource that cannot be read fails the precondition rather than falling
 * through to the write: the client is asserting "the state I read is still
 * there", and a member that has since been deleted is exactly the case that
 * assertion exists to catch.
 */
__asm__("\n&FUNC    SETC 'check_if_match'");
static int
check_if_match(Session *session, const char *dataset, long max_records)
{
	const char	*if_match;
	char		 current[ETAG_SIZE];

	if_match = getHeaderParam(session, "If-Match");
	if (!if_match) {
		return 0;
	}

	if (dataset_etag(session, dataset, max_records,
			current, sizeof(current)) < 0) {
		sendErrorResponse(session, HTTP_STATUS_PRECONDITION_FAILED,
			CATEGORY_SERVICE, RC_ERROR, REASON_ETAG_MISMATCH,
			ERR_MSG_ETAG_MISMATCH, NULL, 0);
		return -1;
	}

	if (!etag_matches(if_match, current)) {
		sendErrorResponse(session, HTTP_STATUS_PRECONDITION_FAILED,
			CATEGORY_SERVICE, RC_ERROR, REASON_ETAG_MISMATCH,
			ERR_MSG_ETAG_MISMATCH, NULL, 0);
		return -1;
	}

	return 0;
}

// Helper function for error handling
static int handle_error(Session *session, int error_code, const char* message) {
    int status;

    switch (error_code) {
        case ERR_INVALID_PARAM:
            status = HTTP_STATUS_BAD_REQUEST;
            break;
        default:
            status = HTTP_STATUS_INTERNAL_SERVER_ERROR;
            break;
    }

    return sendErrorResponse(session, status,
        CATEGORY_SERVICE, RC_ERROR, -error_code, message, NULL, 0);
}

/* The first DSORG byte of the data set's DSCB (DSGPS, DSGPO, DSGDA, ...), 0
   when the catalog or the VTOC cannot say. */
__asm__("\n&FUNC    SETC 'dataset_dsorg'");
static int
dataset_dsorg(const char *dsname)
{
	LOCWORK locwork;
	DSCB dscb;
	char dsn44[44];
	int rc;

	// Pad dataset name to 44 bytes (required by __locate/__dscbdv)
	memset(dsn44, ' ', sizeof(dsn44));
	memcpy(dsn44, dsname, dsn44_len(dsname));

	// Locate dataset in catalog to get volume serial
	memset(&locwork, 0, sizeof(locwork));
	rc = __locate(dsn44, &locwork);
	if (rc != 0) {
		return 0;
	}

	// Read DSCB from VTOC to get real dsorg
	memset(&dscb, 0, sizeof(dscb));
	rc = __dscbdv(dsn44, locwork.volser, &dscb);
	if (rc != 0) {
		return 0;
	}

	return dscb.dscb1.dsorg1;
}

// Helper function to check if a dataset is a PDS via VTOC DSCB lookup
__asm__("\n&FUNC    SETC 'is_pds'");
static int
is_pds(const char *dsname)
{
	return (dataset_dsorg(dsname) & DSGPO) != 0;
}

/* Refuse, with 400, a PUT the server cannot carry out (issue #758).
 *
 * The request body is read and thrown away first, up to REQBODY_DRAIN_MAX:
 * closing a socket with unread data makes TCP send a reset, and the reset can
 * take the answer with it. A limit of 0 makes the reader keep none of it. */
__asm__("\n&FUNC    SETC 'refuse_write'");
static int
refuse_write(Session *session, int reason, const char *message)
{
	char   *body = NULL;
	size_t  size = 0;

	(void) read_request_content(session, 0, &body, &size);
	free(body);

	return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
		CATEGORY_SERVICE, RC_ERROR, reason, message, NULL, 0);
}

/*
 * Why an fopen() of a data set or member failed (issue #191).
 *
 * fopen() only ever reports NULL, so the handlers had nothing to go on and
 * reported every failure as an I/O error: a member that is simply not there
 * came back as 500, indistinguishable from a broken server, and a client had
 * no reason not to retry something that can never succeed.
 *
 * Two cheap primitives settle it. __locate() is a catalog lookup, and
 * __listpd() applies its filter with __patmat() before it allocates, so
 * passing the exact member name walks the directory but builds at most one
 * entry - no full member list for a one-name question. Member names cannot
 * contain pattern characters, so the match is exact.
 *
 * Pass member = NULL for a sequential data set, and also for a write to a
 * member: a member that does not exist yet is what a create looks like, only
 * a missing data set is an error there.
 */
#define OPEN_FAIL_IO      0     /* the object is there - a real I/O error */
#define OPEN_FAIL_NODSN   1     /* the data set is not cataloged          */
#define OPEN_FAIL_NOMEM   2     /* the data set has no such member        */
#define OPEN_FAIL_NOTPDS  3     /* a member was asked of a non-PDS        */
#define OPEN_FAIL_NOSTOR  4     /* no storage to tell: the object is there */

/* Is the data set in the catalog? __locate() wants a blank-padded 44-byte
   name, which is the only reason this is a function and not a call. */
__asm__("\n&FUNC    SETC 'dataset_cataloged'");
static int
dataset_cataloged(const char *dsname)
{
    LOCWORK locwork;
    char    dsn44[44];
    size_t  len;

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

    return __locate(dsn44, &locwork) == 0;
}

/* The volumes of the data set, before a request goes on to its first
 * allocation.
 *
 * First the -({volume-serial}) routes (#336).
 *
 * Reads HTTP_volume-serial, which the router fills only on those seven routes,
 * and decides whether the request may go on as the cataloged form: only when
 * the catalog entry for dsname is on exactly the volume named. Another volume
 * is 404 with a reason of its own; a name the catalog cannot resolve gets the
 * answer of the route without a volume (as the reference does, measured). Never
 * an answer from the cataloged data set the client did not ask for.
 * Reaching an uncataloged data set by volume is not implemented.
 *
 * Then, with or without a volume in the request, mounted_gate() (#707).
 *
 * Called right after require_access(), so the answer is no existence oracle
 * for a caller without authority; dsname has been folded. Returns 0 when the
 * caller may go ahead; otherwise the response has already been sent. */
__asm__("\n&FUNC    SETC 'volume_gate'");
static int
volume_gate(Session *session, const char *dsname)
{
    const char *volser;
    LOCWORK    locwork;
    char       dsn44[44];
    int        located;

    volser = (const char *) http_get_env(session->httpc,
        (const UCHAR *) "HTTP_volume-serial");
    if (!volser) {
        return mounted_gate(session, dsname);
    }

    memset(dsn44, ' ', sizeof(dsn44));
    memcpy(dsn44, dsname, dsn44_len(dsname));
    memset(&locwork, 0, sizeof(locwork));
    located = (__locate(dsn44, &locwork) == 0);

    switch (volser_verdict(volser, located, locwork.volser)) {
    case VOLSER_ON_VOLUME:
        return mounted_gate(session, dsname);
    case VOLSER_BAD:
        handle_error(session, ERR_INVALID_PARAM, ERR_MSG_INVALID_VOLSER);
        return -1;
    case VOLSER_OTHER_VOLUME:
        sendErrorResponse(session, HTTP_STATUS_NOT_FOUND, CATEGORY_SERVICE,
            RC_ERROR, REASON_DATASET_NOT_ON_VOLUME,
            ERR_MSG_DATASET_NOT_ON_VOLUME, NULL, 0);
        return -1;
    }

    sendErrorResponse(session, HTTP_STATUS_NOT_FOUND, CATEGORY_SERVICE,
        RC_ERROR, REASON_DATASET_NOT_FOUND,
        ERR_MSG_DATASET_NOT_FOUND, NULL, 0);
    return -1;
}

/* An allocation through the catalog waits for the operator when a volume of
 * the data set is not mounted, and every other request waits with it (#707).
 * IDCAMS DELETE and ALTER wait the same way. Such a request is refused here.
 *
 * The body of a write is still unread at this point, and is read and thrown
 * away first, as refuse_write() does: closing the socket over unread data can
 * reset the connection, and the answer with it. A rename is a PUT too, but its
 * body is already read -- the Content-Type that sent it there tells. */
__asm__("\n&FUNC    SETC 'mounted_gate'");
static int
mounted_gate(Session *session, const char *dsname)
{
    const char *method;
    const char *ct;

    if (!volmnt_dataset_missing(dsname)) {
        return 0;
    }

    method = (const char *) http_get_env(session->httpc,
        (const UCHAR *) "REQUEST_METHOD");
    ct = getHeaderParam(session, "Content-Type");
    if (method && strcmp(method, "PUT") == 0 &&
            !(ct && strstr(ct, "application/json") != NULL)) {
        char   *body = NULL;
        size_t  size = 0;

        (void) read_request_content(session, 0, &body, &size);
        free(body);
    }

    sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
        CATEGORY_SERVICE, RC_ERROR, REASON_VOLUME_NOT_MOUNTED,
        ERR_MSG_VOLUME_NOT_MOUNTED, NULL, 0);
    return -1;
}

__asm__("\n&FUNC    SETC 'diagnose_open_failure'");
static int
diagnose_open_failure(Session *session, const char *dsname, const char *member)
{
    PDSLIST  **pdslist;
    int      outcome;

    if (!dsname) {
        return OPEN_FAIL_IO;
    }

    if (!dataset_cataloged(dsname)) {
        return OPEN_FAIL_NODSN;
    }

    if (!member) {
        return OPEN_FAIL_IO;
    }

    /* __listpd() reads the directory with BPAM and abends S001 if the data
       set is not partitioned, so the DSCB has to be checked first - a member
       request against a sequential data set is a client error, not a dump. */
    if (!is_pds(dsname)) {
        return OPEN_FAIL_NOTPDS;
    }

    /* errno is read before the WTO can touch it (listfail.h). LIST_FAILED, an
       unreadable directory, still answers like a missing member: splitting it
       off into a 500 needs a run on MVS showing that a successful empty walk
       leaves errno 0, which is not measured (#360). */
    pdslist = user_listpd(session, dsname, member);
    outcome = list_outcome(pdslist, errno);
    if (outcome == LIST_NOSTOR) {
        wtof(MSG_STORAGE_FAILED, ALLOC_MEMBER_LIST);
        return OPEN_FAIL_NOSTOR;
    }
    if (outcome != LIST_FOUND) {
        return OPEN_FAIL_NOMEM;
    }
    __freepd(&pdslist);

    return OPEN_FAIL_IO;
}

/* Answer a failed open with the status it deserves: 404 when the data set or
   the member is not there, 500 only for a genuine I/O error. */
__asm__("\n&FUNC    SETC 'send_open_failure'");
static int
send_open_failure(Session *session, const char *dsname, const char *member,
                  const char *io_message)
{
    switch (diagnose_open_failure(session, dsname, member)) {
    case OPEN_FAIL_NODSN:
        return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
            CATEGORY_SERVICE, RC_ERROR, REASON_DATASET_NOT_FOUND,
            ERR_MSG_DATASET_NOT_FOUND, NULL, 0);
    case OPEN_FAIL_NOMEM:
        return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
            CATEGORY_SERVICE, RC_ERROR, REASON_MEMBER_NOT_FOUND,
            ERR_MSG_MEMBER_NOT_FOUND, NULL, 0);
    case OPEN_FAIL_NOSTOR:
        return sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
            CATEGORY_UNEXPECTED, RC_SEVERE, REASON_SERVER_ERROR,
            ERR_MSG_LIST_NOMEM, NULL, 0);
    case OPEN_FAIL_NOTPDS:
        /* mirror of the "dataset is a PDS, use the member endpoint" 400 */
        return handle_error(session, ERR_INVALID_PARAM,
            "Dataset is not partitioned (use the dataset endpoint instead)");
    }

    return handle_error(session, ERR_IO, io_message);
}

/*
 * Pre-flight for a directory read (issue #193).
 *
 * __listpd() opens the data set and reads its directory with BPAM. Against a
 * data set that is not partitioned that is an S001 abend, not a NULL return -
 * so the DSCB has to be checked before the call, not the result after it.
 * Without this, GET .../{sequential-dataset}/member abends the handler and the
 * client is answered by the router's ESTAE recovery.
 *
 * Returns 0 when the caller may go ahead; otherwise the response has already
 * been sent.
 */
__asm__("\n&FUNC    SETC 'require_pds'");
static int
require_pds(Session *session, const char *dsname)
{
    if (!dataset_cataloged(dsname)) {
        sendErrorResponse(session, HTTP_STATUS_NOT_FOUND, CATEGORY_SERVICE,
            RC_ERROR, REASON_DATASET_NOT_FOUND, ERR_MSG_DATASET_NOT_FOUND,
            NULL, 0);
        return -1;
    }

    if (!is_pds(dsname)) {
        /* mirror of the "dataset is a PDS, use the member endpoint" 400 */
        handle_error(session, ERR_INVALID_PARAM,
            "Dataset is not partitioned (use the dataset endpoint instead)");
        return -1;
    }

    return 0;
}

/* The table a text transfer goes through (issue #391).
 *
 * CP037 unless the request names IBM-1047 with X-IBM-Data-Type fileEncoding:
 * MVS data is CP037 (#118), but C source typed with brackets at X'AD'/X'BD'
 * is 1047, and without this a client had no way to say so. */
static const HTTPCP *
ds_codepage(Session *session, int encoding)
{
	return (encoding == FILE_ENC_IBM1047) ? httpx->xlate_1047
	                                      : httpx->xlate_cp037;
}

/* Open the write target, but not before there is something to put in it.
 *
 * fopen(..., "w") truncates a sequential data set the moment it is called, and
 * for a PDS member it is CLOSE that stows the new directory entry over the old
 * one. Either way the destruction is committed by the mechanics of the write,
 * not by its success -- so opening up front means a PUT that fails while
 * reading the body, or before it reads a single byte, destroys content the
 * request never managed to replace (#246, #243).
 *
 * Deferring the open to the first framed record keeps the previous content
 * intact for every failure up to that point, which is the whole class #246 is
 * about. It does not make a mid-body failure atomic: once the first record is
 * written the old content is gone, and that half needs staging (#243).
 *
 * The caller must also call this on the success path when no record was ever
 * written -- a PUT with an empty body has to empty the target, not leave it
 * alone.
 *
 * The open itself is ds_open_output(): under the write lock, on an allocation
 * of its own, so that nothing is ever allocated new (#693).
 *
 * Returns 0 when *fp is usable, -1 when the open failed (WTO already issued).
 */
static int open_write_target(Session *session, FILE **fp, const char *target,
                             const char *mode)
{
    if (*fp) {
        return 0;
    }

    *fp = ds_open_output(session, target, mode);
    if (!*fp) {
        return -1;
    }

    session_register_file(session, *fp);
    return 0;
}

/* Helper function to write a complete record.
 *
 * TEXT records are translated to EBCDIC in place, inside the caller's buffer.
 * There used to be a fixed 1024-byte conversion buffer here, while the length
 * was clamped against the data set's LRECL -- so a record from a data set with
 * LRECL > 1024 overran it and smashed the stack (issue #198). The caller's
 * buffer is already sized to the data set and its contents are dead once this
 * returns, so no second buffer is needed at all.
 *
 * Record framing is NOT done here: the text callers hand over one finished
 * record, terminator already removed, courtesy of the state machine in
 * reclines.c. This function used to strip the terminator itself, which is how
 * a blank line ended up as a zero-length fwrite() and disappeared (#233).
 *
 * content_max: the usable content length of one record -- LRECL for RECFM=F,
 * LRECL-4 for RECFM=V (the RDW is not content), LRECL-8 for a spanned RECFM=V
 * (reclimit.h, #578), BLKSIZE for RECFM=U where LRECL is 0. Clamping against
 * fp->lrecl instead cut every record of a RECFM=U data set to zero length,
 * because a text-mode write is selected by the X-IBM-Data-Type header and does
 * not care what RECFM the data set has.
 */
/* Hand the buffered record to the access method, and take the answer.
 *
 * This is the only place a write failure can still be seen.  mvsMF flushes
 * after every record, but the physical I/O is per BLOCK: fflush() gives one
 * record to @@AWRITE and the block reaches DASD when it fills.  So whenever a
 * record completes a block, that block's write happens inside this call and
 * its failure is reported only here.  Discarding the rc answered 204 with
 * records missing -- measured on mvsdev 2026-09-14 (#366): a PUT of 200
 * records into a data set that held 194 lost ten and reported success.
 *
 * libc370 passes __fflush()'s rc straight through: 0, 8 (EIO) or 12, the x37
 * exit, which is out of space (libc370#176).  -2 carries that distinction up
 * to write_record_open(), which has the data set name the operator needs.
 *
 * A failure at CLOSE time is not seen here: a partial last block is written
 * by @@ACLOSE, after the last record.  close_write_target() reads that one
 * (#371).
 */
__asm__("\n&FUNC    SETC 'flush_record'");
static int flush_record(FILE *fp)
{
    int err = fflush(fp);

    if (!err) {
        return 0;
    }

    return (err == 12) ? -2 : -1;
}

static int write_record(Session *session, FILE *fp, char *record_buffer, size_t record_length, size_t *total_written, int *line_count, int data_type, const HTTPCP *cp, size_t content_max)
{
    int recfm = fp->recfm;  // Get record format from file handle
    int rc;                 // flush_record() result; -2 is out of space

    int is_variable = (recfm & VARIABLE) == VARIABLE;
    
    // Handle different data types
    switch (data_type) {
        case DATA_TYPE_BINARY:
            // Binary mode - write raw data without conversion
            if (is_variable) {
                // Add RDW for variable records
                unsigned short record_descriptor = record_length + 4;
                char rdw[4];
                rdw[0] = (record_descriptor >> 8) & 0xFF;
                rdw[1] = record_descriptor & 0xFF;
                rdw[2] = 0;
                rdw[3] = 0;
                if (fwrite(rdw, 1, 4, fp) != 4) return -1;
                *total_written += 4;
            }
            
            // Write the raw data
            if (fwrite(record_buffer, 1, record_length, fp) != record_length) return -1;
            if ((rc = flush_record(fp)) < 0) return rc;
            *total_written += record_length;
            break;
            
        case DATA_TYPE_RECORD:
            /* Record mode - each record is preceded by 4-byte length.
             *
             * NOTE: nothing frames a length-prefixed stream on the write path.
             * X-IBM-Data-Type: record shares the text loop, which cuts the
             * body at newlines, so the four bytes read below are a length
             * prefix only by accident -- a body produced by the read path
             * (which does emit the prefixes) cannot be written back. Unusable
             * as it stands, exercised by no test, and tracked separately; this
             * branch is left as it was found. */
            if (record_length < 4) return -1;  // Need at least 4 bytes for length
            
            // First 4 bytes contain the record length
            unsigned int rec_len = (record_buffer[0] << 24) | 
                                 (record_buffer[1] << 16) |
                                 (record_buffer[2] << 8) |
                                 record_buffer[3];
                                 
            // Skip the length bytes
            record_buffer += 4;
            record_length -= 4;
            
            if (rec_len > record_length) return -1;  // Invalid record length
            
            if (is_variable) {
                // Add RDW for variable records
                unsigned short record_descriptor = rec_len + 4;
                char rdw[4];
                rdw[0] = (record_descriptor >> 8) & 0xFF;
                rdw[1] = record_descriptor & 0xFF;
                rdw[2] = 0;
                rdw[3] = 0;
                if (fwrite(rdw, 1, 4, fp) != 4) return -1;
                *total_written += 4;
            }
            
            // Write the record data
            if (fwrite(record_buffer, 1, rec_len, fp) != rec_len) return -1;
            if ((rc = flush_record(fp)) < 0) return rc;
            *total_written += rec_len;
            break;
            
        case DATA_TYPE_TEXT:
        default:
            // Text mode - convert from ASCII to EBCDIC

            /* Backstop only: recline_put() already caps a line at content_max
               (truncating the overflow, #243), so this cannot normally fire.
               It stays as the last line of defence against a caller and this
               function disagreeing about the limit -- which is precisely how
               issue #198 happened. */
            if (content_max && record_length > content_max) {
                record_length = content_max;
            }

            // Convert to EBCDIC in place -- the caller's buffer is sized to the
            // data set and it does not read the ASCII back after this call.
            http_xlate((unsigned char *)record_buffer, record_length, cp->atoe);

            // Write the converted record
            if (fwrite(record_buffer, 1, record_length, fp) != record_length) return -1;
            if ((rc = flush_record(fp)) < 0) return rc;

            *total_written += record_length;
            break;
    }
    
    (*line_count)++;
    return 0;
}

/* write_record() against a target that is opened on first use.
 *
 * Every write call site goes through here so that no path can reach fwrite()
 * without having proven, one record earlier, that the body was readable. See
 * open_write_target() for why the open cannot happen up front.
 *
 * An open failure and a write failure are both -1: the WTO from
 * open_write_target() carries which one it was, and the caller's client-facing
 * message stays the write-side one either way -- from the client's side a
 * target it cannot be written to is not a distinction it can act on.
 */
static int write_record_open(Session *session, FILE **fp, const char *target,
                             const char *mode, char *record_buffer,
                             size_t record_length, size_t *total_written,
                             int *line_count, int data_type,
                             const HTTPCP *cp, size_t content_max)
{
    int rc;

    if (open_write_target(session, fp, target, mode) < 0) {
        return -1;
    }

    rc = write_record(session, *fp, record_buffer, record_length,
                      total_written, line_count, data_type, cp, content_max);

    /* -2 is out of space, and this is the one frame that has both the failure
       and the name to put in the message.  The client's 500 cannot say more
       than "the write failed" without leaving the z/OSMF status list (507 is
       not on it, #102), so the console carries the actionable half: the data
       set filled, records were lost, and its previous content is already gone
       because the write does not stage (#243). */
    if (rc == -2) {
        wtof(MSG_DS_WRITE_NOSPACE, target);
        return -1;
    }

    return rc;
}

/* Close the write target and say whether the close wrote what was left.
 *
 * The last block of a write is usually partial, and a partial block reaches
 * DASD only here, in @@ACLOSE -- after every fflush() reported success.  When
 * it does not fit, fclose() answers EOF with errno ENOSPC (libc370#182), and
 * that is the only report there is.  Discarding it answered 204 with records
 * missing: 195..199 records into a 190-record target lost the tail (#366),
 * and a body smaller than one block, written into a full PDS, left a member
 * with no records at all (#371).  So the success paths close through here,
 * before anything is sent, and an out-of-space close gets the same WTO as an
 * out-of-space record.
 *
 * NULL is nothing to close and succeeds.  Returns 0, or -1 after the WTO for
 * ENOSPC; any other failure is EIO and the caller's 500 says enough.
 */
__asm__("\n&FUNC    SETC 'close_write_target'");
static int close_write_target(Session *session, FILE *fp, const char *target)
{
    if (session_fclose(session, fp) == 0) {
        return 0;
    }

    if (errno == ENOSPC) {
        wtof(MSG_DS_WRITE_NOSPACE, target);
    }
    return -1;
}

/*
** extract_level_prefix - split a dslevel pattern into a catalog LEVEL
** prefix and an optional wildcard filter for __listds().
**
** level_size bounds every write to level_out. It is a parameter rather than
** the comment it used to be ("must be at least 45 bytes") because all three
** copies below are input-derived: with a 45-byte caller buffer and a query
** value httpd allows to reach 4000, this smashed the caller's stack (#337).
** normalize_dsn() refuses an over-long dslevel before it ever gets here, so
** truncation is unreachable today -- the bound exists so that a future caller
** cannot reintroduce the overflow by getting that wrong.
**
** *filter_out is set to the original dslevel when post-filtering is needed,
** NULL otherwise.
*/
static void
extract_level_prefix(const char *dslevel, char *level_out, size_t level_size,
		     char **filter_out)
{
	const char	*p;
	const char	*last_dot = NULL;
	int		has_wildcard = 0;
	int		dots = 0;

	*filter_out = NULL;
	level_out[0] = '\0';

	if (!dslevel || !*dslevel) return;

	/* scan for wildcards and count qualifiers */
	for (p = dslevel; *p; p++) {
		if (*p == '*' || *p == '?') has_wildcard = 1;
		if (*p == '.') {
			dots++;
			last_dot = p;
		}
	}

	if (!has_wildcard) {
		/* No wildcards: pass through as catalog LEVEL, no filter.
		** Caller handles z/OSMF prefix semantics (the exact name
		** plus anything below it) separately. */
		strncpy(level_out, dslevel, level_size - 1);
		level_out[level_size - 1] = '\0';
		return;
	}

	/* has wildcards — find longest prefix before first wild qualifier */
	{
		const char	*src = dslevel;
		const char	*seg_start = dslevel;
		const char	*prefix_end = NULL;
		int		seg_has_wild;

		while (*src) {
			seg_start = src;
			seg_has_wild = 0;

			/* scan one qualifier */
			while (*src && *src != '.') {
				if (*src == '*' || *src == '?') seg_has_wild = 1;
				src++;
			}

			if (seg_has_wild) break;

			prefix_end = src;  /* end of this clean segment */

			if (*src == '.') src++;  /* skip dot */
		}

		if (prefix_end && prefix_end > dslevel) {
			size_t plen = (size_t)(prefix_end - dslevel);
			if (plen > level_size - 1) plen = level_size - 1;
			memcpy(level_out, dslevel, plen);
			level_out[plen] = '\0';
		} else {
			/* wildcard in first qualifier — use full dslevel */
			strncpy(level_out, dslevel, level_size - 1);
			level_out[level_size - 1] = '\0';
		}

		/* HLQ.** is equivalent to bare HLQ, no filter needed */
		if (seg_start && strcmp(seg_start, "**") == 0 &&
			prefix_end == seg_start - 1) {
			*filter_out = NULL;
		} else {
			*filter_out = (char *) dslevel;
		}
	}
}

/* convert year + julian day (1-366) to month (1-12) + day (1-31) */
static void
jday_to_md(unsigned short year, unsigned short jday,
	unsigned char *mon_out, unsigned char *day_out)
{
	static const unsigned short mdays[] =
		{31,28,31,30,31,30,31,31,30,31,30,31};
	int leap = (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0));
	int m, d;
	d = jday;
	for (m = 0; m < 12; m++) {
		int dim = mdays[m] + (m == 1 && leap ? 1 : 0);
		if (d <= dim) break;
		d -= dim;
	}
	*mon_out = (unsigned char)(m + 1);
	*day_out = (unsigned char)d;
}

/* Normalise a query value -- start= or pattern= -- into a comparison key.

   The list endpoints page with z/OSMF's start= parameter (the listing begins at
   that name, inclusive, and runs to the end) and filter with pattern=.  Query
   values reach a CGI already in EBCDIC, so no translation is involved; they do
   arrive exactly as the client typed them.  The member list no longer pads the
   names it emits (#154), but a client feeding back a name it kept from before
   that fix -- or padded itself out of the directory -- still sends the blanks.
   Trim them, fold to upper case (both catalog and directory names are upper
   case), and truncate to what the key can hold.

   Returns 1 when there is a key to work with, 0 when the parameter was absent
   or empty -- list everything.  *truncated, when a pointer is passed, says
   whether the value did not fit.  The key is then a prefix of what the client
   asked for rather than the value itself, and the caller has to know: no name
   can equal the value, and a name equal to the prefix sorts before it, so the
   start of the page moves from inclusive to exclusive (#240). */
__asm__("\n&FUNC    SETC 'make_query_key'");
static int
make_query_key(const char *value, char *key, size_t keylen, int *truncated)
{
	size_t	n;
	size_t	i;

	if (truncated) {
		*truncated = 0;
	}

	if (!value) {
		return 0;
	}

	n = strlen(value);
	while (n > 0 && value[n - 1] == ' ') n--;

	if (n == 0) {
		return 0;
	}

	if (n > keylen - 1) {
		n = keylen - 1;
		if (truncated) {
			*truncated = 1;
		}
	}

	for (i = 0; i < n; i++) {
		key[i] = (char) toupper((unsigned char) value[i]);
	}
	key[n] = '\0';

	return 1;
}

/* Match a member name against a z/OSMF member pattern: '*' stands for any run
   of characters including none, '%' for exactly one.  Everything else compares
   literally, in EBCDIC on both sides -- the directory bytes are EBCDIC and so
   is the pattern from the query string.

   The loop backtracks to the last '*' instead of recursing.  A recursive
   matcher is the textbook form, and its depth is driven by the input: on this
   platform that is the wrong shape entirely.  Iterating costs two saved
   positions and nothing else.

   name is the raw directory name with its trailing blanks already trimmed off
   by the caller; it is not NUL terminated, hence namelen. */
__asm__("\n&FUNC    SETC 'member_match'");
static int
member_match(const char *name, size_t namelen, const char *pat)
{
	size_t	patlen	= strlen(pat);
	size_t	n	= 0;
	size_t	p	= 0;
	size_t	star_p	= (size_t) -1;	/* pattern position after the last '*' */
	size_t	star_n	= 0;		/* name position it was matched at */

	while (n < namelen) {
		if (p < patlen && (pat[p] == '%' || pat[p] == name[n])) {
			p++;
			n++;
		} else if (p < patlen && pat[p] == '*') {
			star_p = p++;
			star_n = n;
		} else if (star_p != (size_t) -1) {
			/* mismatch: let the last '*' swallow one more character */
			p = star_p + 1;
			n = ++star_n;
		} else {
			return 0;
		}
	}

	/* trailing stars may still match the empty rest */
	while (p < patlen && pat[p] == '*') p++;

	return p == patlen;
}

/* order two catalog entries by name, holes last */
__asm__("\n&FUNC    SETC 'dslist_cmp'");
static int
dslist_cmp(const void *a, const void *b)
{
	DSLIST *const *pa = (DSLIST *const *) a;
	DSLIST *const *pb = (DSLIST *const *) b;

	if (!*pa) return *pb ? 1 : 0;
	if (!*pb) return -1;

	/* both sides are EBCDIC and strcmp() compares as unsigned char, so this
	   is the platform's own collating order */
	return strcmp((*pa)->dsn, (*pb)->dsn);
}

/* Does this entry belong to the page the client asked for?
**
** start= is inclusive: everything sorting before it belongs to a page the
** client already has.  Unless the value did not fit -- then start_key is its
** first 44 characters, no cataloged name can be the value itself, and strcmp()
** puts a name equal to the prefix before it (the prefix ends in NUL, which
** sorts below the character the value continues with).  Drop it too (#240).
**
** Both passes below ask this one question: the counting pass turns the answer
** into eligible, the emit pass into the items.  A second copy of the rule would
** let moreRows and the list itself disagree on exactly the names #240 is
** about. */
__asm__("\n&FUNC    SETC 'dslist_in_page'");
static int
dslist_in_page(const DSLIST *ds, const char *start_key, int have_start,
               int start_after)
{
	int cmp;

	if (!ds) return 0;
	if (!have_start) return 1;

	cmp = strcmp(ds->dsn, start_key);

	return !(cmp < 0 || (start_after && cmp == 0));
}

/* __listds() under the ENQ that keeps two requests from naming the same
   temporary data set (#436, dsapi.h). Blocking, no budget: __listc() already
   runs IDCAMS one request at a time, so a waiter waits for what it would have
   waited for anyway.

   errno is read before the DEQ and put back after it: it is how a caller tells
   a storage shortage (ENOMEM, #360) from an empty level.

   If the ENQ is not granted (it returns 8 only when this task already holds
   it, which no path does), the list goes ahead unlocked as it always did, and
   nothing is released that was not taken. */
DSLIST **dslist_locked(Session *session, const char *level, const char *filter)
{
	DSLIST	**dslist;
	int	saved_errno;

	session->dslist_lock = (lock_res(DSLIST_LOCK_RNAME, LOCK_EXC) == 0);

	dslist = user_listds(session, level, "NONVSAM VOLUME", filter);
	saved_errno = errno;

	if (session->dslist_lock) {
		session->dslist_lock = 0;
		unlock_res(DSLIST_LOCK_RNAME, LOCK_EXC);
	}

	errno = saved_errno;
	return dslist;
}

int datasetListHandler(Session *session)
{
	/* signed, and that is the whole point: `if ((rc = http_printf(...)) < 0)`
	   is dead code on an unsigned rc, so every write below went unchecked and a
	   client that disconnected mid-listing had the rest of the catalog formatted
	   and sent after it (#267).  Only rc changes -- the counters below are
	   compared and bounded as unsigned on purpose. */
	int		rc		= 0;
	unsigned	count		= 0;
	unsigned	first		= 1;
	unsigned	i		= 0;
	unsigned	maxitems	= 0;
	unsigned	emitted		= 0;
	unsigned	eligible	= 0;

	char		*method		= NULL;
	char		*path		= NULL;
	char		*verb		= NULL;
	char		*maxitems_str	= NULL;

	DSLIST		**dslist	= NULL;

	char		*dslevel	= NULL;
	char		*volser		= NULL;
	char		*start		= NULL;
	char		*filter		= NULL;
	char		level_buf[45]	= {0};
	char		dev_vol[7]	= {0};
	char		dev_name[5]	= {0};
	char		dslevel_buf[MAX_DATASET_NAME + 1] = {0};
	char		start_key[MAX_DATASET_NAME + 1] = {0};
	int		have_start	= 0;
	int		start_after	= 0;

	method	= (char *) http_get_env(session->httpc, (const UCHAR *) "REQUEST_METHOD");
	path	= (char *) http_get_env(session->httpc, (const UCHAR *) "REQUEST_PATH");

	verb	= strrchr(path, '/');

	dslevel = (char *) http_get_env(session->httpc, (const UCHAR *) "QUERY_DSLEVEL");
	volser	= (char *) http_get_env(session->httpc, (const UCHAR *) "QUERY_VOLSER");
	start 	= (char *) http_get_env(session->httpc, (const UCHAR *) "QUERY_START");

	/* Fold before anything reads the catalog (#334). Everything downstream then
	   works on the folded name -- including `filter`, which extract_level_prefix()
	   aliases to this pointer, and the exact-name lookup below, which uses it
	   directly in __locate()/__dscbdv(). dslevel_buf is function-scoped for that
	   reason: its lifetime has to cover the whole listing loop.

	   An empty dslevel is not an error -- it means "list everything", which is
	   what extract_level_prefix() already does with it. An over-long one is
	   refused rather than truncated: silently listing a different level is worse
	   than saying no, and this refusal is what keeps #337 unreachable. The
	   characters are checked on the folded value (dsnchk.h). */
	if (dslevel && *dslevel) {
		if (!normalize_dsn(dslevel, dslevel_buf, sizeof(dslevel_buf))) {
			/* goto quit like every other exit here: dslist is still NULL at
			   this point, so a bare return would be correct today and wrong
			   the moment anything is allocated above it. */
			rc = handle_error(session, ERR_INVALID_PARAM,
					"Dataset level is too long");
			goto quit;
		}
		if (!dslevel_chars_ok(dslevel_buf)) {
			rc = handle_error(session, ERR_INVALID_PARAM,
					"Dataset level contains an invalid character");
			goto quit;
		}
		dslevel = dslevel_buf;

		/* z/OSMF's "%" stands for exactly one character (#617). The split
		   below and __patmat() in libc370 know only "?" for that, and "?"
		   is in no data set name, so from here on the level says "?". */
		for (i = 0; dslevel_buf[i]; i++) {
			if (dslevel_buf[i] == '%') dslevel_buf[i] = '?';
		}
	}

	extract_level_prefix(dslevel, level_buf, sizeof(level_buf), &filter);
	dslist = dslist_locked(session, level_buf, filter);

	/* NULL with errno ENOMEM is a storage shortage, not an empty level: an
	   empty items array would tell the client the catalog has nothing there
	   (#360). errno is only meaningful on NULL, and the exact-name lookup
	   below would overwrite it, so it is read here. */
	if (list_outcome(dslist, errno) == LIST_NOSTOR) {
		wtof(MSG_STORAGE_FAILED, ALLOC_DATASET_LIST);
		rc = sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
			CATEGORY_UNEXPECTED, RC_SEVERE, REASON_SERVER_ERROR,
			ERR_MSG_LIST_NOMEM, NULL, 0);
		goto quit;
	}

	/* z/OSMF prefix semantics: a bare multi-qualifier dslevel like
	** "A.B" must return the exact dataset AND anything below it.
	** LISTC LEVEL('A.B') returns entries cataloged *under* A.B
	** (e.g. A.B.C) but not A.B itself.  Look up the exact name
	** via __locate()+__dscbdv() and append it if it exists. */
	if (!filter && dslevel && strchr(dslevel, '.') &&
		!strchr(dslevel, '*') && !strchr(dslevel, '?')) {
		LOCWORK locwork;
		memset(&locwork, 0, sizeof(locwork));
		if (__locate(dslevel, &locwork) == 0) {
			DSCB dscb;
			DSCB1 *dscb1 = &dscb.dscb1;
			char vol[7] = {0};
			memset(&dscb, 0, sizeof(dscb));
			memcpy(vol, locwork.volser, 6);
			if (__dscbdv(dslevel, vol, &dscb) == 0) {
				DSLIST *ds = calloc(1, sizeof(DSLIST));
				if (ds) {
					char *p2;
					strcpy(ds->dsn, dslevel);
					strcpy(ds->volser, vol);
					p2 = NULL;
					switch(dscb1->dsorg1 & 0x7F) {
					case DSGPS: p2 = "PS"; break;
					case DSGPO: p2 = "PO"; break;
					case DSGDA: p2 = "DA"; break;
					case DSGIS: p2 = "IS"; break;
					}
					if (dscb1->dsorg2 == ORGAM) p2 = "VS";
					if (p2) strcpy(ds->dsorg, p2);
					p2 = NULL;
					switch(dscb1->recfm & 0xC0) {
					case RECFF: p2 = "F"; break;
					case RECFV: p2 = "V"; break;
					case RECFU: p2 = "U"; break;
					}
					if (p2) strcat(ds->recfm, p2);
					if (dscb1->recfm & RECFB) strcat(ds->recfm,"B");
					if (dscb1->recfm & RECFS) strcat(ds->recfm,"S");
					if (dscb1->recfm & RECFA) strcat(ds->recfm,"A");
					if (dscb1->recfm & RECMC) strcat(ds->recfm,"M");
					ds->extents = dscb1->noepv;
					ds->lrecl   = dscb1->lrecl;
					ds->blksize = dscb1->blksz;
					ds->scal1   = dscb1->scal1;
					if ((dscb1->scal1 & 0xC0) == CYL)
						ds->spacu = 'C';
					else
						ds->spacu = 'T';
					ds->secondary = ((unsigned)dscb1->scal3[0] << 16)
					              | ((unsigned)dscb1->scal3[1] << 8)
					              |  (unsigned)dscb1->scal3[2];
					ds->used_trks = (((unsigned)dscb1->lstar[0] << 8)
					              |  (unsigned)dscb1->lstar[1]) + 1;
					{
						unsigned tpc = vol_tpc(vol);
						unsigned trks = 0;

						if (dscb1_trks(dscb1, vol, tpc, &trks) == 0
						    && trks <= 0xFFFF)
							ds->alloc_trks = (unsigned short)trks;
					}
					ds->cryear  = 1900 + dscb1->credt[0];
					if (ds->cryear < 1980) ds->cryear += 100;
					ds->crjday  = *(unsigned short*)&dscb1->credt[1];
					jday_to_md(ds->cryear, ds->crjday,
						&ds->crmon, &ds->crday);
					ds->rfyear  = 1900 + dscb1->refd[0];
					if (ds->rfyear < 1980) ds->rfyear += 100;
					ds->rfjday  = *(unsigned short*)&dscb1->refd[1];
					jday_to_md(ds->rfyear, ds->rfjday,
						&ds->rfmon, &ds->rfday);
					arrayadd(&dslist, ds);
				}
			}
		}
	}

	have_start = make_query_key(start, start_key, sizeof(start_key),
			&start_after);

	/* start= paging is only well defined on an ordered list: the client asks
	** for the next page by name, so an entry that sits out of order is not
	** merely misplaced -- it is skipped for good once a page boundary passes
	** it.  LISTC returns the level's children in catalog order and the
	** exact-name entry above was appended last (A.B belongs in front of
	** A.B.C, not behind it), so order the array before emitting.  z/OSMF
	** returns its lists sorted too.  qsort() recurses only into the smaller
	** partition, which bounds the depth at log2(n) -- about 15 frames for the
	** largest catalog on this platform. */
	if (dslist) {
		count = array_count(&dslist);
		if (count > 1) {
			qsort(dslist, count, sizeof(DSLIST *), dslist_cmp);
		}
	}

	maxitems_str = getHeaderParam(session, "X-IBM-Max-Items");
	if (maxitems_str) maxitems = (unsigned) atoi(maxitems_str);

	/* Count what the client could still fetch.  The emit loop below stops at
	** the page and would otherwise have nothing to compare against: only the
	** entries at or after start= are reachable, so they are what "more to
	** come" counts.  The array is in storage and sorted already, so this pass
	** costs no I/O. */
	if (dslist) {
		count = array_count(&dslist);

		for (i = 0; i < count; i++) {
			if (dslist_in_page(dslist[i], start_key, have_start,
					start_after)) {
				eligible++;
			}
		}
	}

	/* A listing cut short by X-IBM-Max-Items stays 200 and says so in
	** moreRows -- measured against z/OSMF 29, which answers 200 for every
	** truncation and emits no 206 on the files service at all (#274). */
	session->headers_sent = 1;
	if ((rc = http_resp(session->httpc, 200)) < 0) goto quit;
	if ((rc = send_common_headers(session)) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "Content-Type: %s\r\n", "application/json")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "\r\n")) < 0) goto quit;

	if ((rc = http_printf(session->httpc, "{\n")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "  \"items\": [\n")) < 0) goto quit;

	if (!dslist) goto end;

	for(i=0; i < count; i++) {
		DSLIST *ds = dslist[i];

		if (!dslist_in_page(ds, start_key, have_start, start_after)) continue;

		/* the page is full and the counting pass already knows what is
		** left behind it, so there is nothing to be gained from walking
		** the rest of the array */
		if (maxitems > 0 && emitted >= maxitems) break;

		if (first) {
			/* first time we're printing this '{' so no ',' needed */
			if ((rc = http_printf(session->httpc, "    {\n")) < 0) goto quit;
			first = 0;
		} else {
			/* all other times we need a ',' before the '{' */
			if ((rc = http_printf(session->httpc, "   ,{\n")) < 0) goto quit;
		}

		{
		const char *dsntp;
		unsigned pct;

		fix_alloc(ds);
		fix_dev(ds, dev_vol, dev_name);

		if ((rc = http_printf(session->httpc, "      \"dsname\": \"%.44s\",\n", ds->dsn)) < 0) goto quit;

		if (strcmp(ds->dsorg, "PO") == 0) dsntp = "PDS";
		else if (strcmp(ds->dsorg, "PS") == 0) dsntp = "BASIC";
		else dsntp = "UNKNOWN";

		if ((rc = http_printf(session->httpc, "      \"blksz\": \"%u\",\n", ds->blksize)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"catnm\": \"\",\n")) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"cdate\": \"%u/%02u/%02u\",\n", ds->cryear, ds->crmon, ds->crday)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"dev\": \"%.4s\",\n", ds->dev[0] ? ds->dev : DEVICE_UNKNOWN)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"dsntp\": \"%s\",\n", dsntp)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"dsorg\": \"%.4s\",\n", ds->dsorg)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"edate\": \"***None***\",\n")) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"extx\": \"%u\",\n", ds->extents)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"lrecl\": \"%u\",\n", ds->lrecl)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"migr\": \"NO\",\n")) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"mvol\": \"N\",\n")) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"ovf\": \"NO\",\n")) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"rdate\": \"%u/%02u/%02u\",\n", ds->rfyear, ds->rfmon, ds->rfday)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"recfm\": \"%.4s\",\n", ds->recfm)) < 0) goto quit;
		if (space_unknown(ds)) {
			if ((rc = http_printf(session->httpc, "      \"sizex\": \"?\",\n")) < 0) goto quit;
		} else {
			if ((rc = http_printf(session->httpc, "      \"sizex\": \"%u\",\n", ds->alloc_trks)) < 0) goto quit;
		}
		if ((rc = http_printf(session->httpc, "      \"spacu\": \"%s\",\n",
			ds->spacu == 'C' ? "CYLINDERS" : "TRACKS")) < 0) goto quit;
		pct = ds->alloc_trks ? (ds->used_trks * 100 / ds->alloc_trks) : 0;
		if (space_unknown(ds)) {
			if ((rc = http_printf(session->httpc, "      \"used\": \"?\",\n")) < 0) goto quit;
		} else {
			if ((rc = http_printf(session->httpc, "      \"used\": \"%u\",\n", pct)) < 0) goto quit;
		}
		if ((rc = http_printf(session->httpc, "      \"vol\": \"%.6s\",\n", ds->volser)) < 0) goto quit;
		if ((rc = http_printf(session->httpc, "      \"vols\": \"%.6s\"\n", ds->volser)) < 0) goto quit;
		}

		if ((rc = http_printf(session->httpc, "    }\n")) < 0) goto quit;

		emitted++;
	}

end:
	if ((rc = http_printf(session->httpc, "  ],\n")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "  \"returnedRows\": %d,\n", emitted)) < 0) goto quit;
	// TODO: add totalRows if X-IBM-Attributes has ',total'
	/* Only when true.  z/OSMF omits the key on a complete listing rather than
	** answering false, measured on version 29 for all three listings (#279),
	** and an absent key is what a client testing the field already reads as
	** "no more rows".  JSONversion follows unconditionally, so the comma above
	** stands either way. */
	if (emitted < eligible) {
		if ((rc = http_printf(session->httpc, "  \"moreRows\": true,\n")) < 0) goto quit;
	}

	if ((rc = http_printf(session->httpc, "  \"JSONversion\": 1\n")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "} \n")) < 0) goto quit;

quit:
	if (dslist) {
		__freeds(&dslist);
	}

	return rc;
}

int datasetGetHandler(Session *session)
{
    int rc = 0;
    char *dsname = NULL;
    const char *data_type_str = NULL;
    int data_type;
    int encoding;
    const HTTPCP *cp;
    long max_records = -1;
    char etag[ETAG_SIZE] = {0};
    const char *etag_hdr = NULL;
    const char *if_none_match = NULL;
    int want_etag = 0;
    FILE *fp = NULL;

    // Validate parameters
    char dsn_buf[MAX_DATASET_NAME + 1];
    dsname = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_dataset-name");
    if (!dsname) {
        return handle_error(session, ERR_INVALID_PARAM, "Dataset name is required");
    }

    if (take_dsname(session, dsname, dsn_buf, sizeof(dsn_buf), &rc) != 0) {
        return rc;
    }
    dsname = dsn_buf;

    /* Authorize before anything looks at the data set (issue #228).
       Ahead of is_pds(), not after it: is_pds() reads the catalog and the VTOC
       (__locate + __dscbdv), so gating later would let a caller without READ
       tell a PDS from a sequential or absent name by whether the answer is 400
       or the refusal -- the same existence oracle the delete and rename paths
       close by checking before their __locate().
       Also ahead of the ETag work, because dataset_etag() opens the data set to
       hash it, and a check after that is a check after the first read. */
    if (require_access(session, dsname, RACF_ATTR_READ) != 0) {
        return 0;
    }
    if (volume_gate(session, dsname) != 0) {
        return 0;
    }

    // Reject PDS - this endpoint is for sequential datasets only
    if (is_pds(dsname)) {
        return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
            CATEGORY_SERVICE, RC_ERROR, REASON_PDS_NOT_SEQUENTIAL,
            ERR_MSG_PDS_NOT_SEQUENTIAL, NULL, 0);
    }

    // Parse X-IBM-Data-Type header
    data_type_str = (char *) http_get_env(session->httpc,
        (const UCHAR *) "HTTP_X-IBM-Data-Type");
    if (parse_data_type(data_type_str, &data_type, &encoding) < 0) {
        return send_bad_encoding(session, data_type_str);
    }
    cp = ds_codepage(session, encoding);

    /* Hash pass first, before any DCB for the body is open. It always uses
       the FB record count, even when the body will be read as text: the
       stamp must not depend on the mode the client happens to read in.

       One pass serves both halves of the protocol -- the value returned for
       X-IBM-Return-Etag (#152) and the comparison for If-None-Match (#263).
       Hashing twice would be two chances for the two answers to disagree. A
       data set that cannot be read gets neither: the open below then produces
       the real diagnosis, which is the more specific answer than a 304. */
    if_none_match = getHeaderParam(session, "If-None-Match");
    want_etag = etag_requested(getHeaderParam(session, "X-IBM-Return-Etag"));

    if (if_none_match || want_etag) {
        if (dataset_etag(session, dsname, get_fb_record_count(dsname),
                etag, sizeof(etag)) == 0) {
            if (if_none_match && etag_matches(if_none_match, etag)) {
                return send_not_modified(session, etag);
            }
            /* Either header means the client wants the validator, and this
               branch is only reached when one of them was sent -- so the
               stamp goes out on the miss too. Without it a reader polling on
               If-None-Match alone would get the changed content and no way to
               ask about the next change. */
            etag_hdr = etag;
        }
    }

    if (data_type == DATA_TYPE_TEXT) {
        fp = user_fopen(session, dsname, "r");
    } else {
        max_records = get_fb_record_count(dsname);
        fp = user_fopen(session, dsname, "rb");
    }
    if (!fp) {
        return send_open_failure(session, dsname, NULL, "Cannot open dataset");
    }
    session_register_file(session, fp);

    rc = read_and_send_dataset(session, fp, data_type, cp, max_records, etag_hdr);

    session_fclose(session, fp);
    return rc;
}

/* PUT of a data set: a rename, which takes no lock, or a write of a sequential
 * data set, which runs under its write lock once the checks are through (#693).
 * datasetPutHandler() releases the lock for every way out of here. */
__asm__("\n&FUNC    SETC 'dataset_put'");
static int dataset_put(Session *session)
{
    int rc = 0;
    char *dsname = NULL;
    char etag[ETAG_SIZE] = {0};
    const char *etag_hdr = NULL;
    FILE *fp = NULL;
    const char *content_length_str = NULL;
    const char *transfer_encoding = NULL;
    const char *data_type_str = NULL;
    int is_chunked = 0;
    int has_content_length = 0;
    size_t content_length = 0;
    size_t total_written = 0;
    int line_count = 0;
    char *record_buffer = NULL;
    size_t eff_lrecl = 0;
    size_t content_max = 0;
    int is_undefined = 0;
    size_t record_pos = 0;
    RECLINE rl;
    char *rec = NULL;
    size_t rec_len = 0;
    int data_type;
    int encoding;
    const HTTPCP *cp;
    int recfm = 0;
    int lrecl = 0;
    int blksize = 0;
    int dsorg = 0;

    // Validate parameters
    char dsn_buf[MAX_DATASET_NAME + 1];
    dsname = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_dataset-name");

    if (!dsname) {
        return handle_error(session, ERR_INVALID_PARAM, "Dataset name is required");
    }

    if (take_dsname(session, dsname, dsn_buf, sizeof(dsn_buf), &rc) != 0) {
        return rc;
    }
    dsname = dsn_buf;

    // z/OSMF control request (rename): Content-Type: application/json.
    // Must be handled before the existence/PDS checks because the target
    // data set (the URL name) does not exist yet.
    {
        const char *ct = getHeaderParam(session, "Content-Type");
        if (ct && strstr(ct, "application/json") != NULL) {
            return process_rename(session, dsname, NULL);
        }
    }

    /* Authorize the write once, here (issue #228). Two read-opens follow before
       the output open -- the existence probe that keeps fopen("w") from
       auto-allocating with the wrong DCB (#65), and check_if_match()'s ETag
       hash -- and neither is an operation of its own, so neither gets a READ
       check of its own. One request, one decision. */
    if (require_access(session, dsname, RACF_ATTR_UPDATE) != 0) {
        return 0;
    }
    if (volume_gate(session, dsname) != 0) {
        return 0;
    }

    // Reject PDS - this endpoint is for sequential datasets only
    dsorg = dataset_dsorg(dsname);
    if (dsorg & DSGPO) {
        return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
            CATEGORY_SERVICE, RC_ERROR, REASON_PDS_NOT_SEQUENTIAL,
            ERR_MSG_PDS_NOT_SEQUENTIAL, NULL, 0);
    }

    /* A direct access data set (DA, DAU) would be written as a sequential one:
       its records are replaced, and reported as saved (issue #758). */
    if (dsorg & DSGDA) {
        return refuse_write(session, REASON_DIRECT_ACCESS_WRITE,
            ERR_MSG_DIRECT_ACCESS_WRITE);
    }

    // Get headers
    data_type_str = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_X-IBM-Data-Type");
    transfer_encoding = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_TRANSFER-ENCODING");
    content_length_str = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_CONTENT-LENGTH");

    // Parse data type
    if (parse_data_type(data_type_str, &data_type, &encoding) < 0) {
        return send_bad_encoding(session, data_type_str);
    }
    if (data_type == DATA_TYPE_RECORD) {
        return refuse_write(session, REASON_RECORD_MODE_WRITE,
            ERR_MSG_RECORD_MODE_WRITE);
    }
    cp = ds_codepage(session, encoding);

    // Check transfer encoding
    is_chunked = (transfer_encoding && strstr(transfer_encoding, "chunked") != NULL);
    
    if (content_length_str) {
        has_content_length = 1;
        content_length = strtoul(content_length_str, NULL, 10);
    }

    // Require either Content-Length or chunked transfer
    if (!is_chunked && !has_content_length) {
        return handle_error(session, ERR_INVALID_PARAM, "Missing Content-Length or Transfer-Encoding header");
    }

    char mode_str[2+1];
    if (data_type == DATA_TYPE_TEXT) {
        snprintf(mode_str, sizeof(mode_str), "%s", "w"); 
    } else if (data_type == DATA_TYPE_BINARY) {
        snprintf(mode_str, sizeof(mode_str), "%s", "wb");
    } else if (data_type == DATA_TYPE_RECORD) {
        snprintf(mode_str, sizeof(mode_str), "%s", "wb");
    }

    /* A name that is not cataloged is a 404, and there is nothing to lock. */
    if (!dataset_cataloged(dsname)) {
        return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
            CATEGORY_SERVICE, RC_ERROR, REASON_DATASET_NOT_FOUND,
            ERR_MSG_DATASET_NOT_FOUND, NULL, 0);
    }

    /* One writer per data set (#693): two DCBs open for output on one data set
       overwrite each other's blocks. After the authorization checks, so that
       nobody without UPDATE can hold up a data set; before the first OPEN,
       which fails while another writer holds the data set exclusively, and
       before the If-Match check, so that what it sees cannot change under this
       request. */
    if (ds_write_lock(session, dsname) != 0) {
        return 0;
    }

    /* Verify dataset exists - do not auto-create with wrong DCB (issue #65).
       The same handle also supplies the DCB the record framing needs, so that
       the target does not have to be opened for output to learn its own record
       length -- see open_write_target() (issue #246). */
    {
        FILE *chk = user_fopen(session, dsname, "r");
        if (!chk) {
            if (!dataset_cataloged(dsname)) {
                return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
                    CATEGORY_SERVICE, RC_ERROR, REASON_DATASET_NOT_FOUND,
                    ERR_MSG_DATASET_NOT_FOUND, NULL, 0);
            }
            /* Cataloged, so not "not found": typically a job without the
               write lock has taken it while this request waited. */
            if (!ds_write_refused(session, dsname)) {
                ds_write_failed(session);
            }
            return 0;
        }
        recfm = chk->recfm;
        lrecl = chk->lrecl;
        blksize = chk->blksize;
        fclose(chk);
    }

    /* If-Match, before the data set is opened for output (issue #152) */
    if (check_if_match(session, dsname, get_fb_record_count(dsname)) < 0) {
        return 0;
    }

    /* For RECFM=U (undefined record format), lrecl is 0. Use blksize instead. */
    is_undefined = ((recfm & _FILE_RECFM_TYPE) == _FILE_RECFM_U);
    eff_lrecl = is_undefined ? (size_t)blksize : (size_t)lrecl;
    content_max = reclim_content_max(recfm, eff_lrecl, is_undefined);
    eff_lrecl = reclim_binary_piece(recfm, eff_lrecl, is_undefined); /* binary piece from here on */
    if (eff_lrecl == 0 || content_max == 0) {
        return handle_error(session, ERR_IO, "Dataset has zero record length");
    }
    // NOTE: record_buffer is not tracked by session for ESTAE recovery.
    // On abend, this allocation leaks. Acceptable since abends are rare
    // and the leak is bounded by eff_lrecl bytes per occurrence.
    record_buffer = calloc(1, eff_lrecl);
    if (!record_buffer) {
        session_fclose(session, fp);
        return handle_error(session, ERR_MEMORY, "Memory allocation failed");
    }
    recline_init(&rl, record_buffer, content_max);

    if (is_chunked) {
        // Handle chunked transfer encoding
        while (1) {
            char chunk_size_str[10] = {0};
            size_t chunk_size;
            int i = 0;
            char c;
            
            // Read chunk size as ASCII hex string
            while (i < (int)sizeof(chunk_size_str)-1) {
                if (receive_raw_data(session, &c, 1) != 1) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error reading chunk size");
                }
                if (c == 0x0D) { // ASCII CR \r
                    chunk_size_str[i] = '\0';
                    receive_raw_data(session, &c, 1);  // Read ASCII LF \n
                    break;
                }
                chunk_size_str[i++] = c;
            }
            
            // Convert chunk size from ASCII hex to EBCDIC hex
            http_xlate((unsigned char *)chunk_size_str, strlen(chunk_size_str), httpx->xlate_cp037->atoe);

            // Convert chunk size from string to integer
            chunk_size = strtoul(chunk_size_str, NULL, 16);

            if (chunk_size == 0) {
                // Write last incomplete record if any
                if (data_type == DATA_TYPE_BINARY) {
                    if (record_pos > 0) {
                        if (!is_undefined) {
                            /* Pad to full LRECL for fixed-length binary records */
                            memset(record_buffer + record_pos, 0x00, eff_lrecl - record_pos);
                            record_pos = eff_lrecl;
                        }
                        if (write_record_open(session, &fp, dsname, mode_str, record_buffer, record_pos, &total_written, &line_count, data_type, cp, content_max) < 0) {
                            free(record_buffer);
                            session_fclose(session, fp);
                            return handle_error(session, ERR_IO, "Error writing final record");
                        }
                    }
                } else if (recline_flush(&rl, &rec, &rec_len)) {
                    /* Text: a body whose last line has no terminator. Nothing
                       is pending when it ended on one, so a trailing newline
                       does not add a phantom record. */
                    if (write_record_open(session, &fp, dsname, mode_str, rec, rec_len, &total_written, &line_count, data_type, cp, content_max) < 0) {
                        free(record_buffer);
                        session_fclose(session, fp);
                        return handle_error(session, ERR_IO, "Error writing final record");
                    }
                }

                // Read final CRLF
                char crlf[2] = {0};
                if (receive_raw_data(session, crlf, 2) != 2) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error reading final line ending");
                }

                if (crlf[0] != 0x0d || crlf[1] != 0x0a) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Final line ending not CRLF");
                }

                break;
            }

            // Process chunk data
            size_t bytes_read = 0;
            if (data_type == DATA_TYPE_BINARY) {
                /* Binary mode: read in bulk, split at eff_lrecl boundaries */
                while (bytes_read < chunk_size) {
                    size_t to_read = chunk_size - bytes_read;
                    size_t space = eff_lrecl - record_pos;
                    int n;
                    if (to_read > space) to_read = space;

                    n = receive_raw_some(session, record_buffer + record_pos, (int)to_read);
                    if (n <= 0) {
                        free(record_buffer);
                        session_fclose(session, fp);
                        return handle_error(session, ERR_IO, "Error reading chunk data");
                    }
                    bytes_read += n;
                    record_pos += n;

                    if (record_pos >= eff_lrecl) {
                        if (write_record_open(session, &fp, dsname, mode_str, record_buffer, record_pos, &total_written, &line_count, data_type, cp, content_max) < 0) {
                            free(record_buffer);
                            session_fclose(session, fp);
                            return handle_error(session, ERR_IO, "Error writing record");
                        }
                        record_pos = 0;
                    }
                }
                /* Do NOT flush buffer at end of chunk for binary */
            } else {
                /* Text mode: split records at newline boundaries.
                   The RECLINE state lives across chunks on purpose -- a chunk
                   is a transport boundary, not a record boundary. Flushing
                   here (as this did) turned every line split across two chunks
                   into two records. */
                while (bytes_read < chunk_size) {
                    if (receive_raw_data(session, &c, 1) != 1) {
                        free(record_buffer);
                        session_fclose(session, fp);
                        return handle_error(session, ERR_IO, "Error reading chunk data");
                    }
                    bytes_read++;

                    switch (recline_put(&rl, c, &rec, &rec_len)) {
                    case RECLINE_RECORD:
                        if (write_record_open(session, &fp, dsname, mode_str, rec, rec_len, &total_written, &line_count, data_type, cp, content_max) < 0) {
                            free(record_buffer);
                            session_fclose(session, fp);
                            return handle_error(session, ERR_IO, "Error writing record");
                        }
                        break;

                    default:
                        break;
                    }
                }
            }

            /* Read chunk trailer (CRLF) */
            char crlf[2];
            if (receive_raw_data(session, crlf, 2) != 2) {
                free(record_buffer);
                session_fclose(session, fp);
                return handle_error(session, ERR_IO, "Error reading chunk trailer");
            }
        }
    } else {
        /* Handle Content-Length transfer */
        size_t bytes_remaining = content_length;

        if (data_type == DATA_TYPE_BINARY) {
            /* Binary mode: read in bulk, split at eff_lrecl boundaries */
            while (bytes_remaining > 0) {
                size_t to_read = bytes_remaining;
                size_t space = eff_lrecl - record_pos;
                int n;
                if (to_read > space) to_read = space;

                n = receive_raw_some(session, record_buffer + record_pos, (int)to_read);
                if (n <= 0) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error reading data");
                }
                bytes_remaining -= n;
                record_pos += n;

                if (record_pos >= eff_lrecl) {
                    if (write_record_open(session, &fp, dsname, mode_str, record_buffer, record_pos, &total_written, &line_count, data_type, cp, content_max) < 0) {
                        free(record_buffer);
                        session_fclose(session, fp);
                        return handle_error(session, ERR_IO, "Error writing record");
                    }
                    record_pos = 0;
                }
            }

            /* Pad and write final incomplete binary record (skip for RECFM=U) */
            if (record_pos > 0) {
                if (!is_undefined) {
                    memset(record_buffer + record_pos, 0x00, eff_lrecl - record_pos);
                    record_pos = eff_lrecl;
                }
                if (write_record_open(session, &fp, dsname, mode_str, record_buffer, record_pos, &total_written, &line_count, data_type, cp, content_max) < 0) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error writing final record");
                }
            }
        } else {
            /* Text mode: split records at newline boundaries. LF, CR and CRLF
               all end a record; recline_put() swallows the LF of a CRLF pair
               on the next pass through this loop, so every byte read is a byte
               counted -- the read-ahead this used to do consumed one byte more
               than Content-Length allowed whenever a CR stood alone. */
            char c;
            while (bytes_remaining > 0) {
                if (receive_raw_data(session, &c, 1) != 1) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error reading data");
                }
                bytes_remaining--;

                switch (recline_put(&rl, c, &rec, &rec_len)) {
                case RECLINE_RECORD:
                    if (write_record_open(session, &fp, dsname, mode_str, rec, rec_len, &total_written, &line_count, data_type, cp, content_max) < 0) {
                        free(record_buffer);
                        session_fclose(session, fp);
                        return handle_error(session, ERR_IO, "Error writing record");
                    }
                    break;

                default:
                    break;
                }
            }

            /* A last line without a terminator is still a record */
            if (recline_flush(&rl, &rec, &rec_len)) {
                if (write_record_open(session, &fp, dsname, mode_str, rec, rec_len, &total_written, &line_count, data_type, cp, content_max) < 0) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error writing final record");
                }
            }
        }
    }

    free(record_buffer);
    record_buffer = NULL;

    /* The body was read in full. If it held no record at all, the target still
       has to be emptied -- PUT with an empty body is a truncate, and the lazy
       open would otherwise leave the previous content in place. This is the one
       place the open happens without a record behind it, and by here nothing
       can still fail on the read side. */
    if (!fp && open_write_target(session, &fp, dsname, mode_str) < 0) {
        return handle_error(session, ERR_IO, "Cannot open dataset for writing");
    }

    rc = close_write_target(session, fp, dsname);
    fp = NULL;
    if (rc < 0) {
        return handle_error(session, ERR_IO, "Error writing the last block");
    }

    /* An over-long record is truncated to the record length and the body is
       written in full; the request then fails. Measured against real z/OSMF
       version 29 (#243): a body whose second of three lines is 200 characters
       lands in an FB/80 target as three records of 5, 80 and 6, and answers
       500. Reporting it here rather than at the offending byte is the point --
       aborting mid-body loses every record after it, and the previous content
       is already gone either way, because the reference does not stage. */
    if (rl.truncated) {
        return handle_error(session, ERR_IO,
            "Record truncated to the record length of the data set");
    }

    /* ETag of the state just written -- see the member handler for why this
       is a re-read and not a hash of the request body. */
    if (etag_requested(getHeaderParam(session, "X-IBM-Return-Etag"))) {
        if (dataset_etag(session, dsname, get_fb_record_count(dsname),
                etag, sizeof(etag)) == 0) {
            etag_hdr = etag;
        }
    }

    /* Closed and stamped: the next writer may start before the client has
       taken its answer. */
    ds_write_unlock(session);

    /* Send response */
    session->headers_sent = 1;
    if ((rc = http_resp(session->httpc, 204)) < 0) {
        return rc;
    }

    if ((rc = http_printf(session->httpc, "Content-Type: application/json\r\n")) < 0) goto error;
    if ((rc = send_common_headers(session)) < 0) goto error;
    if (etag_hdr) {
        if ((rc = http_printf(session->httpc, "ETag: %s\r\n", etag_hdr)) < 0) goto error;
    }
    if ((rc = http_printf(session->httpc, "\r\n")) < 0) goto error;

    return rc;

error:
    free(record_buffer);
    if (fp) {
        session_fclose(session, fp);
    }
    return rc;
}

int datasetPutHandler(Session *session)
{
    int rc = dataset_put(session);

    ds_write_unlock(session);
    return rc;
}

/* PDS directory block, as delivered by fopen(dataset, "r,record") -- one block
   per record, 256 bytes:

       0..1    halfword: bytes used in this block, including these two
       2..     packed entries, each
                 0..7   member name, blank padded
                 8..10  TTR
                 11     0x80 alias, 0x60 TTR count, 0x1F user data halfwords
                 12..   user data
       a name of eight 0xFF bytes marks the logical end of the directory

   This mirrors the walk in libc370's __listpd() (libc370/src/clib/@@listpd.c).
   There are now two parsers for this format -- keep them in step. */
#define PDS_DIR_BLKSIZE		256
#define PDS_DIR_ENT_FIXED	12	/* name + TTR + indicator */
#define PDS_DIR_UDATA_MASK	0x1F	/* user data size, in halfwords */

/* 8 name bytes, each worst case "\uXXXX", plus the terminator */
#define MEMBER_ESC_SIZE		(8 * 6 + 1)

/* A member pattern may be longer than the names it matches ("*A*B*C*D*"), so
   it gets its own size rather than borrowing the eight-byte name length.
   A longer one is rejected rather than truncated: cutting a pattern changes
   which members it selects, and the client would get a plain 200 carrying a
   list that does not answer what it asked. */
#define MEMBER_PATTERN_SIZE	45

/* One member with its ISPF statistics, in the fields and formats of z/OSMF's
   X-IBM-Attributes: base (#573). The userid is raw EBCDIC and is escaped the
   way the member name is. Returns -1 if a write failed. */
__asm__("\n&FUNC    SETC 'member_stats'");
static int
write_member_stats(Session *session, const char *member, const ISPFSTATS *st,
                   const unsigned char *etoa)
{
	char	user[MEMBER_ESC_SIZE];

	jsonEscapeBytes(user, sizeof(user), st->user, st->userlen,
		etoa, JSON_ESC_NONASCII);

	if (http_printf(session->httpc,
			"      \"member\": \"%s\",\n"
			"      \"vers\": %u,\n"
			"      \"mod\": %u,\n"
			"      \"c4date\": \"%s\",\n"
			"      \"m4date\": \"%s\",\n"
			"      \"cnorc\": %u,\n"
			"      \"inorc\": %u,\n"
			"      \"mnorc\": %u,\n"
			"      \"mtime\": \"%s\",\n"
			"      \"msec\": \"%s\",\n"
			"      \"user\": \"%s\",\n"
			"      \"sclm\": \"%s\"\n",
			member, st->vers, st->mod, st->c4date, st->m4date,
			st->cnorc, st->inorc, st->mnorc, st->mtime, st->msec,
			user, st->sclm ? "Y" : "N") < 0) {
		return -1;
	}
	return 0;
}

/* Walk a PDS directory once, applying start= and pattern to every entry, and
** write the matches out as JSON objects on the way past.
**
** `page` is what the client asked for (0 means no limit): that many matches are
** written, and the walk then looks one further before it stops.  So the return
** value is up to page + 1, and a caller reading page + 1 knows the page is full
** and at least one member is behind it -- without reading the 23000 entries of
** SYS1.SMPCDS to find out.  Returns -1 if a write failed.
**
** Looking one past the page is the whole trick, and dropping it fails silently:
** a walk bounded at `page` returns `page` whether or not anything follows, so a
** directory holding exactly as many members as the limit would report moreRows
** true.  The extra match is counted and deliberately not emitted. */
__asm__("\n&FUNC    SETC 'member_scan'");
static int
member_scan(Session *session, FILE *fp, const char *start_key, int start_after,
            const char *pattern_key, int have_pattern, unsigned page, int base)
{
	char		blk[PDS_DIR_BLKSIZE];
	unsigned char	etoa[256];
	unsigned	seen		= 0;
	unsigned	first		= 1;
	unsigned	bound		= 0;	/* 0 = walk the whole directory */
	int		skipping	= (start_key != NULL);
	int		at_end		= 0;

	/* The upper guard keeps page + 1 from wrapping: a negative or absurd
	   X-IBM-Max-Items arrives here as UINT_MAX, the bound would come out 0 --
	   which the loop reads as "no bound" -- and the walk would stop at the
	   first member.  No page that large can be truncated anyway, so walking it
	   all is the right answer for that value. */
	if (page > 0 && page < UINT_MAX) bound = page + 1;

	response_etoa(session, etoa);

	while (!at_end) {
		int	len;
		int	used;
		int	pos;

		len = fread(blk, 1, sizeof(blk), fp);
		if (len <= 0) break;

		used = (int) *(unsigned short *) blk;

		/* the block says how much of it is in use -- never take that at face
		   value.  A short read or a damaged block would otherwise walk us off
		   the end of blk[], the same class of defect as the MTT length in
		   #176.  Clamp to what we actually read. */
		if (used > len) used = len;

		/* PDS_DIR_ENT_FIXED bytes must be present before the indicator byte
		   at +11 can be read */
		for (pos = 2; pos + PDS_DIR_ENT_FIXED <= used; ) {
			int	size;
			size_t	nlen;
			char	member[MEMBER_ESC_SIZE];
			ISPFSTATS	stats;

			if (memcmp(&blk[pos],
			           "\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF", 8) == 0) {
				at_end = 1;
				break;
			}

			size = PDS_DIR_ENT_FIXED
			     + ((blk[pos + 11] & PDS_DIR_UDATA_MASK) * 2);

			/* The directory holds the name blank padded to eight
			   bytes; z/OSMF reports it without the padding, and a
			   client that builds "dsn(member)" from what it was
			   given otherwise asks for a member with a trailing
			   blank in its name (#154).  The trimmed length serves
			   the pattern match as well -- a name is what the
			   client sees, so both have to agree on where it ends.
			   A directory may hold arbitrary bytes rather than a
			   name, and one of those ending in 0x40 is trimmed
			   too; such an entry is \uXXXX escaped and no client
			   can address it either way. */
			nlen = MAX_MEMBER_NAME;
			while (nlen > 0 && blk[pos + nlen - 1] == ' ') {
				nlen--;
			}

			/* Skip up to the start member.  This has to happen before
			   the cap below: otherwise the skipped entries eat the
			   page budget and the response is an empty items array with
			   moreRows true -- a different-looking bug.  The directory
			   is sorted, so once we are past the key there is nothing
			   left to compare and the flag stays off.

			   start= names the first member of the page, so the match
			   is kept -- unless the value was too long for a member
			   name and start_key is only its first eight characters.
			   No member can then be the value itself, and the one
			   equal to the prefix sorts before it: the eight name
			   bytes run out and the value carries on, and every
			   character a client can put there sorts above the blank
			   the name is padded with.  So that one goes as well, and
			   the page starts after the prefix rather than at it
			   (#240). */
			if (skipping) {
				int cmp = memcmp(&blk[pos], start_key,
						MAX_MEMBER_NAME);

				if (cmp < 0 || (start_after && cmp == 0)) {
					pos += size;
					continue;
				}
				skipping = 0;
			}

			/* Filter, then cap -- for the same reason the skip above
			   comes first: a member the client did not ask for must not
			   consume a slot of the page, or a narrow pattern answers
			   with an empty items array and moreRows true.  Ordering
			   also means moreRows counts matches, not directory
			   entries. */
			if (have_pattern) {
				if (!member_match(&blk[pos], nlen, pattern_key)) {
					pos += size;
					continue;
				}
			}

			seen++;

			/* Everything up to the page goes out; the one match past
			   it is counted and not written -- it is what tells the
			   caller more members follow. */
			if (page == 0 || seen <= page) {
				/* A directory can hold arbitrary bytes (the SMP/E keys in
				   SYS1.SMPCDS are binary), and emitting those raw makes a
				   response no parser reads.  The name is escaped on the table
				   http_printf() translates it with, so a \uXXXX names the
				   character the client sees (#473); everything above U+007E is
				   escaped as well, a member name being 7-bit ASCII or an escape. */
				jsonEscapeBytes(member, sizeof(member),
					(const unsigned char *) &blk[pos], (unsigned) nlen,
					etoa, JSON_ESC_NONASCII);

				if (first) {
					/* first time we're printing this '{' so no ',' needed */
					if (http_printf(session->httpc, "    {\n") < 0) return -1;
					first = 0;
				} else {
					/* all other times we need a ',' before the '{' */
					if (http_printf(session->httpc, "   ,{\n") < 0) return -1;
				}

				/* base: the ISPF statistics from the entry's user data (#573).
				   A member without them -- no user data, a load module, a
				   field that is not ISPF's -- is the name alone, as in
				   z/OSMF; nothing is made up for it.
				   An entry whose user data runs past the used part of the block
				   is damaged, and its bytes are not read. */
				if (base && pos + size <= used &&
				    ispf_stats_parse((const unsigned char *) &blk[pos],
				                     (unsigned) size, &stats)) {
					if (write_member_stats(session, member, &stats, etoa) < 0) return -1;
				} else {
					if (http_printf(session->httpc, "      \"member\": \"%s\"\n", member) < 0) return -1;
				}
				if (http_printf(session->httpc, "    }\n") < 0) return -1;
			}

			/* the page is full and one match past it has been seen:
			   nothing left to write, and nothing left to learn */
			if (bound > 0 && seen >= bound) {
				at_end = 1;
				break;
			}

			pos += size;
		}
	}

	/* The walk ends on `len <= 0`, which since libc370 1.0.4 is an I/O error
	   as readily as it is the end of the directory -- ferror() is the only
	   thing that separates them, and feof() is deliberately not set (#362).
	   Unguarded, a bad track answers a short member list as if it were the
	   whole one. The status is already on the wire, so the connection carries
	   the failure; -1 is what the caller already treats as a failed write. */
	if (ferror(fp)) {
		wtof(MSG_DS_READ_ERROR, fp->dataset, errno);
		abort_response(session);
		return -1;
	}

	return (int) seen;
}

int memberListHandler(Session *session)
{
	/* signed for the reason spelled out in datasetListHandler() (#267).  Here it
	   is the header and trailer writes that were unchecked; the directory walk
	   itself is already guarded, because member_scan() returns int and the
	   caller below tests it. */
	int		rc		= 0;
	unsigned	emitted		= 0;
	unsigned	maxitems	= 0;
	int		truncated	= 0;
	int		scanned		= 0;

	char		*method		= NULL;
	char		*path		= NULL;
	char		*verb		= NULL;

	FILE		*fp		= NULL;

	char 		*dsname		= NULL;

	char		*start		= NULL;
	char		*pattern	= NULL;
	char		*maxitems_str	= NULL;

	char		start_key[MAX_MEMBER_NAME];	/* EBCDIC, blank padded */
	int		skipping	= 0;
	int		start_after	= 0;

	/* a pattern is not a name: "*A*B*C*D*" is longer than any member it can
	   match, so the buffer is sized for the pattern, not for eight bytes */
	char		pattern_key[MEMBER_PATTERN_SIZE];
	int		have_pattern	= 0;


	char		dsn_buf[MAX_DATASET_NAME + 1];
	dsname = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_dataset-name");
	if (!dsname){
		rc = http_resp_internal_error(session->httpc);
		goto quit;
	}

	/* goto quit, not return: this handler owns an fp by the time it reaches the
	   end, and every other early exit here goes through the label. fp is still
	   NULL at this point, so the two are equivalent today -- which is exactly
	   why the wrong one would survive review and then break when something is
	   allocated above it. */
	if (take_dsname(session, dsname, dsn_buf, sizeof(dsn_buf), &rc) != 0) {
		goto quit;
	}
	dsname = dsn_buf;

	/* Authorize before the directory is read (issue #228). This listing is
	   unlike the dslevel one in #229: it opens the PDS with BPAM, so it has
	   always been gated implicitly, and the explicit check replaces an accident
	   rather than closing a hole. */
	if (require_access(session, dsname, RACF_ATTR_READ) != 0) {
		rc = 0;
		goto quit;
	}
	if (volume_gate(session, dsname) != 0) {
		rc = 0;
		goto quit;
	}

	method	= (char *) http_get_env(session->httpc, (const UCHAR *) "REQUEST_METHOD");
	path	= (char *) http_get_env(session->httpc, (const UCHAR *) "REQUEST_PATH");

	verb	= strrchr(path, '/');

	start 	= (char *) http_get_env(session->httpc, (const UCHAR *) "QUERY_START"); 
	pattern = (char *) http_get_env(session->httpc, (const UCHAR *) "QUERY_PATTERN"); 

	maxitems_str = getHeaderParam(session, "X-IBM-Max-Items");
	if (maxitems_str) maxitems = (unsigned) atoi(maxitems_str);

	/* The directory is stored in ascending EBCDIC order -- #232's own output
	   shows IEAVNPF1 ahead of IEAVNP03, which holds only in EBCDIC ('F' 0xC6
	   < '0' 0xF0).  So the key is compared against the raw eight name bytes,
	   blank padded, with no translation at all: query values reach a CGI in
	   EBCDIC already.  Comparing in ASCII would order those two names the
	   other way round and mis-skip every name that mixes letters and digits. */
	{
		char	start_buf[MAX_MEMBER_NAME + 1];

		if (make_query_key(start, start_buf, sizeof(start_buf),
				&start_after)) {
			memset(start_key, ' ', sizeof(start_key));
			memcpy(start_key, start_buf, strlen(start_buf));
			skipping = 1;
		}
	}

	/* A truncated pattern is answered rather than obeyed: a cut pattern
	   selects a different set of members, and the client would be given a
	   plain 200 carrying a list that does not match what it asked for.  Say so
	   instead.  start= is cut to size too, but there the prefix still locates
	   the page -- see the skip in the loop below (#240). */
	if (pattern && strlen(pattern) >= sizeof(pattern_key)) {
		rc = sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
				CATEGORY_SERVICE, RC_ERROR, REASON_PATTERN_TOO_LONG,
				ERR_MSG_PATTERN_TOO_LONG, NULL, 0);
		goto quit;
	}

	have_pattern = make_query_key(pattern, pattern_key, sizeof(pattern_key),
			NULL);

	/* opening a non-partitioned data set this way abends S001 (#193) */
	if (require_pds(session, dsname) != 0) {
		goto quit;
	}

	/* Walk the directory and emit as we go.  This used to call __listpd(),
	   which builds the complete member array in storage first: on a data set
	   like SYS1.SMPCDS (~23000 members) that exhausts the region, abends S878,
	   and -- because the abend unwinds before the handler's __freepd() -- leaves
	   the storage lost, after which httpd can no longer LINK MVSMF at all and
	   every endpoint answers S80A until the server is restarted (#212).
	   Streaming keeps the footprint at one 256-byte block. */
	fp = user_fopen(session, dsname, "r,record");
	if (!fp) {
		rc = sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
				CATEGORY_UNEXPECTED, RC_ERROR, REASON_DATASET_NOT_FOUND,
				ERR_MSG_DATASET_NOT_FOUND, NULL, 0);
		goto quit;
	}

	/* The handle is held across the whole streaming loop, which on a large
	   directory runs for seconds. If this handler abends in that window the
	   quit: path below never runs, and an unregistered handle is one that
	   session_cleanup() cannot find -- the data set then stays allocated to
	   the address space for good, and the next DELETE of it waits on the
	   SCRATCH enqueue forever, costing a worker permanently (#217). */
	session_register_file(session, fp);

	/* A listing cut short by X-IBM-Max-Items stays 200 and carries the fact in
	   moreRows -- measured against z/OSMF 29, which answers 200 for every
	   truncation and emits no 206 on the files service at all (#274).  That is
	   also what lets this handler settle the question in the walk below rather
	   than reading the directory a second time before the header goes out. */
	session->headers_sent = 1;
	if ((rc = http_resp(session->httpc, 200)) < 0) goto quit;
	if ((rc = send_common_headers(session)) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "Content-Type: %s\r\n", "application/json")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "\r\n")) < 0) goto quit;

	if ((rc = http_printf(session->httpc, "{\n")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "  \"items\": [\n")) < 0) goto quit;

	scanned = member_scan(session, fp, skipping ? start_key : NULL,
			start_after, pattern_key, have_pattern, maxitems,
			ispf_wants_base(getHeaderParam(session, "X-IBM-Attributes")));
	if (scanned < 0) {
		rc = scanned;
		goto quit;
	}

	/* the walk looks one match past the page, so what it saw and what it wrote
	   part company exactly when there is more to come */
	truncated = (maxitems > 0 && (unsigned) scanned > maxitems);
	emitted   = truncated ? maxitems : (unsigned) scanned;

	if ((rc = http_printf(session->httpc, "  ],\n")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "  \"returnedRows\": %d,\n", emitted)) < 0) goto quit;
	// TODO: add totalRows if X-IBM-Attributes has ',total'
	/* only when true -- see the note in datasetListHandler() (#279) */
	if (truncated) {
		if ((rc = http_printf(session->httpc, "  \"moreRows\": true,\n")) < 0) goto quit;
	}
	if ((rc = http_printf(session->httpc, "  \"JSONversion\": 1\n")) < 0) goto quit;
	if ((rc = http_printf(session->httpc, "} \n")) < 0) goto quit;

quit:
	if (fp) {
		session_fclose(session, fp);
	}

	return rc;
}

int memberGetHandler(Session *session)
{
    int rc = 0;
    char *dsname = NULL;
    char *member = NULL;
    const char *data_type_str = NULL;
    int data_type;
    int encoding;
    const HTTPCP *cp;
    char dataset[MAX_QUALIFIED_DSN] = {0};
    char etag[ETAG_SIZE] = {0};
    const char *etag_hdr = NULL;
    const char *if_none_match = NULL;
    int want_etag = 0;
    FILE *fp = NULL;

    // Validate parameters
    char dsn_buf[MAX_DATASET_NAME + 1];
    char mbr_buf[MAX_MEMBER_NAME + 1];
    if (take_member_url(session, dsn_buf, mbr_buf, &rc) != 0) {
        return rc;
    }
    dsname = dsn_buf;
    member = mbr_buf;

    // Create dataset path
    snprintf(dataset, sizeof(dataset), "%s(%s)", dsname, member);

    /* Authorize on the PDS, not on dsname(member) (issue #228): RACF profiles
       cover data sets, so a member read is READ on the library. Ahead of the
       ETag work for the same reason as datasetGetHandler -- hashing opens. */
    if (require_access(session, dsname, RACF_ATTR_READ) != 0) {
        return 0;
    }
    if (volume_gate(session, dsname) != 0) {
        return 0;
    }

    // Parse X-IBM-Data-Type header
    data_type_str = (char *) http_get_env(session->httpc,
        (const UCHAR *) "HTTP_X-IBM-Data-Type");
    if (parse_data_type(data_type_str, &data_type, &encoding) < 0) {
        return send_bad_encoding(session, data_type_str);
    }
    cp = ds_codepage(session, encoding);

    /* The ETag has to be known before the first response byte goes out, so
       the hash pass runs before the member is opened for the body -- never
       two DCBs on the same member at once. A member with no readable content
       simply gets no ETag; the open below then produces the real diagnosis.

       The bound is -1, read to EOF: a member has a real end of data, unlike
       the sequential path, which has to stop at get_fb_record_count(). The
       two must not be swapped -- see dataset_etag(). One pass answers both
       X-IBM-Return-Etag (#152) and If-None-Match (#263). */
    if_none_match = getHeaderParam(session, "If-None-Match");
    want_etag = etag_requested(getHeaderParam(session, "X-IBM-Return-Etag"));

    if (if_none_match || want_etag) {
        if (dataset_etag(session, dataset, -1, etag, sizeof(etag)) == 0) {
            if (if_none_match && etag_matches(if_none_match, etag)) {
                return send_not_modified(session, etag);
            }
            /* See datasetGetHandler: the stamp goes out on the miss as well,
               so a client polling on If-None-Match alone can carry on. */
            etag_hdr = etag;
        }
    }

    if (data_type == DATA_TYPE_TEXT) {
        fp = user_fopen(session, dataset, "r");
    } else {
        fp = user_fopen(session, dataset, "rb");
    }
    if (!fp) {
        return send_open_failure(session, dsname, member, "Cannot open dataset member");
    }
    session_register_file(session, fp);

    // PDS member: record count unknown, pass -1 (no limit)
    rc = read_and_send_dataset(session, fp, data_type, cp, -1, etag_hdr);

    session_fclose(session, fp);
    return rc;
}

/* PUT of one member, rename included. Runs under the write lock of the PDS
 * once the checks are through (#674); memberPutHandler() releases it for every
 * way out of here. */
__asm__("\n&FUNC    SETC 'member_put'");
static int member_put(Session *session)
{
    int rc = 0;
    char *dsname = NULL;
    char *member = NULL;
    char dataset[MAX_QUALIFIED_DSN] = {0};
    char etag[ETAG_SIZE] = {0};
    const char *etag_hdr = NULL;
    FILE *fp = NULL;
    const char *content_length_str = NULL;
    const char *transfer_encoding = NULL;
    const char *data_type_str = NULL;
    int is_chunked = 0;
    int has_content_length = 0;
    size_t content_length = 0;
    size_t total_written = 0;
    int line_count = 0;
    char *record_buffer = NULL;
    size_t eff_lrecl = 0;
    size_t content_max = 0;
    int is_undefined = 0;
    size_t record_pos = 0;
    RECLINE rl;
    char *rec = NULL;
    size_t rec_len = 0;
    int data_type;
    int encoding;
    const HTTPCP *cp;
    int recfm = 0;
    int lrecl = 0;
    int blksize = 0;

    // Validate parameters
    char dsn_buf[MAX_DATASET_NAME + 1];
    char mbr_buf[MAX_MEMBER_NAME + 1];
    if (take_member_url(session, dsn_buf, mbr_buf, &rc) != 0) {
        return rc;
    }
    dsname = dsn_buf;
    member = mbr_buf;

    // z/OSMF control request (rename): Content-Type: application/json.
    // Must be handled before opening the (new) member for writing.
    {
        const char *ct = getHeaderParam(session, "Content-Type");
        if (ct && strstr(ct, "application/json") != NULL) {
            return process_rename(session, dsname, member);
        }
    }

    /* UPDATE on the library (issue #228). Writing a member -- new or existing --
       is an update of the PDS; there is no member-level profile to ask about. */
    if (require_access(session, dsname, RACF_ATTR_UPDATE) != 0) {
        return 0;
    }
    if (volume_gate(session, dsname) != 0) {
        return 0;
    }

    // Get headers
    content_length_str = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_CONTENT-LENGTH");
    transfer_encoding = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_TRANSFER-ENCODING");
    data_type_str = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_X-IBM-Data-Type");

    // Create dataset path
    snprintf(dataset, sizeof(dataset), "%s(%s)", dsname, member);

    // Check transfer encoding
    is_chunked = (transfer_encoding && strstr(transfer_encoding, "chunked") != NULL);
    
    if (content_length_str) {
        has_content_length = 1;
        content_length = strtoul(content_length_str, NULL, 10);
    }

    // Require either Content-Length or chunked transfer
    if (!is_chunked && !has_content_length) {
        return handle_error(session, ERR_INVALID_PARAM, "Missing Content-Length or Transfer-Encoding header");
    }

    // Parse data type
    if (parse_data_type(data_type_str, &data_type, &encoding) < 0) {
        return send_bad_encoding(session, data_type_str);
    }
    if (data_type == DATA_TYPE_RECORD) {
        return refuse_write(session, REASON_RECORD_MODE_WRITE,
            ERR_MSG_RECORD_MODE_WRITE);
    }
    cp = ds_codepage(session, encoding);

    // Open file for writing
    char member_mode[3];
    if (data_type == DATA_TYPE_BINARY || data_type == DATA_TYPE_RECORD) {
        snprintf(member_mode, sizeof(member_mode), "%s", "wb");
    } else {
        snprintf(member_mode, sizeof(member_mode), "%s", "w");
    }
    /* Verify the data set exists before opening the member for output. Same
       reason as the sequential path (issue #65): fopen("w") on a name that is
       not cataloged auto-allocates it, and it does so with the wrong DCB - a
       PUT to a member of a missing PDS used to leave a RECFM=V sequential data
       set behind and then answer 500. Checking afterwards cannot help; by then
       the data set exists. A member that does not exist yet is fine - that is
       what a create looks like. */
    if (!dataset_cataloged(dsname)) {
        return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
            CATEGORY_SERVICE, RC_ERROR, REASON_DATASET_NOT_FOUND,
            ERR_MSG_DATASET_NOT_FOUND, NULL, 0);
    }

    /* One writer per PDS (#674): two DCBs open for output on one data set
       overwrite each other's blocks. After the authorization checks, so that
       nobody without UPDATE can hold up a library; before the If-Match check
       and the first OPEN, so that what they see cannot change under this
       request. */
    if (ds_write_lock(session, dsname) != 0) {
        return 0;
    }

    /* If-Match, before anything is opened for output (issue #152). A missing
       data set is a 404 rather than a 412 -- it is the more specific answer,
       and it is why this sits after the catalog check. */
    if (check_if_match(session, dataset, -1) < 0) {
        return 0;
    }

    /* Size the record buffer from the DCB, exactly as the sequential handler
       does. It used to be a fixed 1024-byte array on the stack while the binary
       path bounded its reads by fp->lrecl -- a PDS with LRECL > 1024 therefore
       overran it (issue #198). For RECFM=U, lrecl is 0; use blksize.

       Where the DCB comes from depends on whether there is anything to lose.

       An existing member supplies it from a read-mode open, and the output open
       is then deferred to the first framed record so that a failed body read
       cannot stow an empty member over it (issue #246).

       A member that does not exist yet is a create: nothing can be lost, so the
       output open happens here and supplies the DCB itself. The PDS is
       deliberately NOT asked instead -- opening it by name reads the directory,
       whose 256-byte blocks would size every record wrong, and a create would
       then accept records the data set cannot hold (measured: an 81-column line
       into an LRECL=80 PDS answered 204). The cost is that a failed create can
       still leave an empty member behind; that is a stray name, not lost data,
       and it belongs with the staging work in #243. */
    {
        FILE *chk = user_fopen(session, dataset, "r");
        if (chk) {
            recfm = chk->recfm;
            lrecl = chk->lrecl;
            blksize = chk->blksize;
            fclose(chk);
        } else {
            /* member = NULL: a member that does not exist yet is a create, not
               an error - only a missing data set is */
            if (open_write_target(session, &fp, dataset, member_mode) < 0) {
                return send_open_failure(session, dsname, NULL,
                    "Cannot open dataset member for writing");
            }
            recfm = fp->recfm;
            lrecl = fp->lrecl;
            blksize = fp->blksize;
        }
    }

    is_undefined = ((recfm & _FILE_RECFM_TYPE) == _FILE_RECFM_U);
    eff_lrecl = is_undefined ? (size_t)blksize : (size_t)lrecl;
    content_max = reclim_content_max(recfm, eff_lrecl, is_undefined);
    eff_lrecl = reclim_binary_piece(recfm, eff_lrecl, is_undefined); /* binary piece from here on */
    /* fp is already open on the create path, so these two still have to close
       it; session_fclose() ignores a NULL, which is the existing-member case. */
    if (eff_lrecl == 0 || content_max == 0) {
        session_fclose(session, fp);
        return handle_error(session, ERR_IO, "Dataset has zero record length");
    }
    /* NOTE: same as the sequential handler -- record_buffer is not tracked by
       the session for ESTAE recovery, so an abend leaks it. Bounded by
       eff_lrecl per occurrence, and abends are rare. */
    record_buffer = calloc(1, eff_lrecl);
    if (!record_buffer) {
        session_fclose(session, fp);
        return handle_error(session, ERR_MEMORY, "Memory allocation failed");
    }
    recline_init(&rl, record_buffer, content_max);

    if (is_chunked) {
        // Handle chunked transfer encoding
        while (1) {
            char chunk_size_str[10] = {0};
            size_t chunk_size;
            int i = 0;
            char c;
            
            // Read chunk size as ASCII hex string
            while (i < (int)sizeof(chunk_size_str)-1) {
                if (receive_raw_data(session, &c, 1) != 1) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error reading chunk size");
                }
                if (c == '\r') {
                    chunk_size_str[i] = '\0';
                    receive_raw_data(session, &c, 1);  // Read \n
                    break;
                }
                chunk_size_str[i++] = c;
            }
            
            // Convert chunk size from ASCII hex to EBCDIC hex
            http_xlate((unsigned char *)chunk_size_str, strlen(chunk_size_str), httpx->xlate_cp037->atoe);

            // Convert chunk size from string to integer
            chunk_size = strtoul(chunk_size_str, NULL, 16);

            if (chunk_size == 0) {
                // Write last incomplete record if any
                if (data_type == DATA_TYPE_BINARY) {
                    if (record_pos > 0) {
                        // Pad to full LRECL for fixed-length binary records
                        memset(record_buffer + record_pos, 0x00, eff_lrecl - record_pos);
                        record_pos = eff_lrecl;
                        if (write_record_open(session, &fp, dataset, member_mode, record_buffer, record_pos, &total_written, &line_count, data_type, cp, content_max) < 0) {
                            free(record_buffer);
                            session_fclose(session, fp);
                            return handle_error(session, ERR_IO, "Error writing final record");
                        }
                    }
                } else if (recline_flush(&rl, &rec, &rec_len)) {
                    /* Text: only a last line without a terminator is pending
                       here -- a body ending in a newline adds no record. */
                    if (write_record_open(session, &fp, dataset, member_mode, rec, rec_len, &total_written, &line_count, data_type, cp, content_max) < 0) {
                        free(record_buffer);
                        session_fclose(session, fp);
                        return handle_error(session, ERR_IO, "Error writing final record");
                    }
                }

                // Read final CRLF
                char crlf[2] = {0};
                if (receive_raw_data(session, crlf, 2) != 2) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error reading final line ending");
                }

                if (crlf[0] != 0x0d || crlf[1] != 0x0a) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Final line ending not CRLF");
                }

                break;
            }

            // Process chunk data
            size_t bytes_read = 0;
            if (data_type == DATA_TYPE_BINARY) {
                // Binary mode: read in bulk, split at LRECL boundaries
                while (bytes_read < chunk_size) {
                    size_t to_read = chunk_size - bytes_read;
                    size_t space = eff_lrecl - record_pos;
                    int n;
                    if (to_read > space) to_read = space;

                    n = receive_raw_some(session, record_buffer + record_pos, (int)to_read);
                    if (n <= 0) {
                        free(record_buffer);
                        session_fclose(session, fp);
                        return handle_error(session, ERR_IO, "Error reading chunk data");
                    }
                    bytes_read += n;
                    record_pos += n;

                    if (record_pos >= eff_lrecl) {
                        if (write_record_open(session, &fp, dataset, member_mode, record_buffer, record_pos, &total_written, &line_count, data_type, cp, content_max) < 0) {
                            free(record_buffer);
                            session_fclose(session, fp);
                            return handle_error(session, ERR_IO, "Error writing record");
                        }
                        record_pos = 0;
                    }
                }
                // Do NOT flush buffer at end of chunk for binary
            } else {
                /* Text mode: split records at newline boundaries. The RECLINE
                   state deliberately survives the chunk boundary -- see the
                   sequential handler. */
                while (bytes_read < chunk_size) {
                    if (receive_raw_data(session, &c, 1) != 1) {
                        free(record_buffer);
                        session_fclose(session, fp);
                        return handle_error(session, ERR_IO, "Error reading chunk data");
                    }
                    bytes_read++;

                    switch (recline_put(&rl, c, &rec, &rec_len)) {
                    case RECLINE_RECORD:
                        if (write_record_open(session, &fp, dataset, member_mode, rec, rec_len, &total_written, &line_count, data_type, cp, content_max) < 0) {
                            free(record_buffer);
                            session_fclose(session, fp);
                            return handle_error(session, ERR_IO, "Error writing record");
                        }
                        break;

                    default:
                        break;
                    }
                }
            }
            
            // Read chunk trailer (CRLF)
            char crlf[2];
            if (receive_raw_data(session, crlf, 2) != 2) {
                free(record_buffer);
                session_fclose(session, fp);
                return handle_error(session, ERR_IO, "Error reading chunk trailer");
            }
        }
    } else {
        // Handle Content-Length transfer
        size_t bytes_remaining = content_length;

        if (data_type == DATA_TYPE_BINARY) {
            // Binary mode: read in bulk, split at LRECL boundaries
            while (bytes_remaining > 0) {
                size_t to_read = bytes_remaining;
                size_t space = eff_lrecl - record_pos;
                int n;
                if (to_read > space) to_read = space;

                n = receive_raw_some(session, record_buffer + record_pos, (int)to_read);
                if (n <= 0) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error reading data");
                }
                bytes_remaining -= n;
                record_pos += n;

                if (record_pos >= eff_lrecl) {
                    if (write_record_open(session, &fp, dataset, member_mode, record_buffer, record_pos, &total_written, &line_count, data_type, cp, content_max) < 0) {
                        free(record_buffer);
                        session_fclose(session, fp);
                        return handle_error(session, ERR_IO, "Error writing record");
                    }
                    record_pos = 0;
                }
            }

            // Pad and write final incomplete binary record
            if (record_pos > 0) {
                memset(record_buffer + record_pos, 0x00, eff_lrecl - record_pos);
                record_pos = eff_lrecl;
                if (write_record_open(session, &fp, dataset, member_mode, record_buffer, record_pos, &total_written, &line_count, data_type, cp, content_max) < 0) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error writing final record");
                }
            }
        } else {
            /* Text mode: split records at newline boundaries -- same framing
               as the sequential handler, including the CRLF handling that
               replaces the old read-ahead. */
            char c;
            while (bytes_remaining > 0) {
                if (receive_raw_data(session, &c, 1) != 1) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error reading data");
                }
                bytes_remaining--;

                switch (recline_put(&rl, c, &rec, &rec_len)) {
                case RECLINE_RECORD:
                    if (write_record_open(session, &fp, dataset, member_mode, rec, rec_len, &total_written, &line_count, data_type, cp, content_max) < 0) {
                        free(record_buffer);
                        session_fclose(session, fp);
                        return handle_error(session, ERR_IO, "Error writing record");
                    }
                    break;

                default:
                    break;
                }
            }

            /* A last line without a terminator is still a record */
            if (recline_flush(&rl, &rec, &rec_len)) {
                if (write_record_open(session, &fp, dataset, member_mode, rec, rec_len, &total_written, &line_count, data_type, cp, content_max) < 0) {
                    free(record_buffer);
                    session_fclose(session, fp);
                    return handle_error(session, ERR_IO, "Error writing final record");
                }
            }
        }
    }

    free(record_buffer);
    record_buffer = NULL;

    /* Same as the sequential handler: a body that held no record still has to
       leave the member empty, so the lazy open is forced here once the body has
       been read in full. */
    if (!fp && open_write_target(session, &fp, dataset, member_mode) < 0) {
        return send_open_failure(session, dsname, NULL,
            "Cannot open dataset member for writing");
    }

    rc = close_write_target(session, fp, dataset);
    fp = NULL;
    if (rc < 0) {
        return handle_error(session, ERR_IO, "Error writing the last block");
    }

    /* An over-long record is truncated to the record length and the body is
       written in full; the request then fails. Measured against real z/OSMF
       version 29 (#243): a body whose second of three lines is 200 characters
       lands in an FB/80 target as three records of 5, 80 and 6, and answers
       500. Reporting it here rather than at the offending byte is the point --
       aborting mid-body loses every record after it, and the previous content
       is already gone either way, because the reference does not stage. */
    if (rl.truncated) {
        return handle_error(session, ERR_IO,
            "Record truncated to the record length of the data set");
    }

    /* ETag of the state that was just written, from a re-read of the closed
       member -- never from the request body. The write normalizes (records
       split at newlines, FB padded to LRECL) and the read normalizes back
       (padding stripped, newline appended), so a stamp taken over the body
       would not match what the next GET produces: every second save would
       then fail its own If-Match. */
    if (etag_requested(getHeaderParam(session, "X-IBM-Return-Etag"))) {
        if (dataset_etag(session, dataset, -1, etag, sizeof(etag)) == 0) {
            etag_hdr = etag;
        }
    }

    /* Closed and stamped: the next writer may start before the client has
       taken its answer. */
    ds_write_unlock(session);

    // Send response
    session->headers_sent = 1;
    if ((rc = http_resp(session->httpc, 204)) < 0) {
        return rc;
    }

    if ((rc = http_printf(session->httpc, "Content-Type: application/json\r\n")) < 0) goto error;
    if ((rc = send_common_headers(session)) < 0) goto error;
    if (etag_hdr) {
        if ((rc = http_printf(session->httpc, "ETag: %s\r\n", etag_hdr)) < 0) goto error;
    }
    if ((rc = http_printf(session->httpc, "\r\n")) < 0) goto error;

    return rc;

error:
    if (fp) {
        session_fclose(session, fp);
    }
    return rc;
}

int memberPutHandler(Session *session)
{
    int rc = member_put(session);

    ds_write_unlock(session);
    return rc;
}

// JSON parsing helpers for dataset create
__asm__("\n&FUNC    SETC 'ext_json_str'");
static int
extract_json_string(const char *json, const char *key, char *out, size_t outlen)
{
	char search[64];
	char *pos, *val_start, *val_end;
	size_t len;

	snprintf(search, sizeof(search), "\"%s\"", key);
	pos = strstr(json, search);
	if (!pos) return -1;

	pos += strlen(search);
	while (*pos == ' ' || *pos == '\t') pos++;
	if (*pos != ':') return -1;
	pos++;
	while (*pos == ' ' || *pos == '\t') pos++;
	if (*pos != '"') return -1;
	pos++;
	val_start = pos;

	val_end = strchr(val_start, '"');
	if (!val_end) return -1;

	len = val_end - val_start;
	if (len >= outlen) len = outlen - 1;
	memcpy(out, val_start, len);
	out[len] = '\0';
	return 0;
}

__asm__("\n&FUNC    SETC 'ext_json_int'");
static int
extract_json_int(const char *json, const char *key, int *out)
{
	char search[64];
	char *pos;

	snprintf(search, sizeof(search), "\"%s\"", key);
	pos = strstr(json, search);
	if (!pos) return -1;

	pos += strlen(search);
	while (*pos == ' ' || *pos == '\t') pos++;
	if (*pos != ':') return -1;
	pos++;
	while (*pos == ' ' || *pos == '\t') pos++;

	if (*pos < '0' || *pos > '9') return -1;
	*out = atoi(pos);
	return 0;
}

// Handle a z/OSMF rename control request (Content-Type: application/json).
//
//   Member rename:  PUT /ds/{dsn}({newmember})
//                   body {"request":"rename","from-dataset":{"dsn":"{dsn}","member":"{oldmember}"}}
//                   -> target_member = newmember (URL), oldmember from body
//   Dataset rename: PUT /ds/{newdsn}
//                   body {"request":"rename","from-dataset":{"dsn":"{olddsn}"}}
//                   -> target_member = NULL, target_dsn = newdsn (URL), olddsn from body
//
// PDS members are renamed with __renmem() (STOW change); cataloged data sets
// with rename() of libc370. Returns 204 on success.

/* ALTER on the new name of a data set rename, and only when RACF permits it
   outright (#661). require_access() folds SAF rc 4 ("no profile covers the
   name") into "permitted", which is right for an OPEN and wrong here, as for
   a create (#656). The caller's own qualifier and temporary names answer 0
   without a profile.

   The refusal is the one a denying profile gets. Returns 0 when permitted; on
   refusal the response has been sent. */
__asm__("\n&FUNC    SETC 'require_cov_alter'");
static int
require_covered_alter(Session *session, const char *dsname)
{
	ACEE	*acee = http_get_acee(session->httpc);
	int	saf = acee ? racf_auth(acee, "DATASET", dsname,
			RACF_ATTR_ALTER) : 0;

	switch (authdec_decide(acee != NULL, saf)) {
	case AUTHDEC_ALLOW:
		return 0;
	case AUTHDEC_NOACEE:
		sendErrorResponse(session, HTTP_STATUS_UNAUTHORIZED,
			CATEGORY_AUTHORIZATION, RC_ERROR, REASON_NOT_AUTHORIZED,
			ERR_MSG_NOT_AUTHORIZED, NULL, 0);
		break;
	default:
		send_not_authorized(session, NULL);
		break;
	}

	return -1;
}

/* Runs in IDCAMS's output exit, on a small stack. */
__asm__("\n&FUNC    SETC 'ds_catmove'");
static void
ds_catmove_line(void *arg, int msgno, const char *text, int len)
{
	catmove_line((CATMOVE_ENTRY *) arg, msgno, text, len);
}

/* What the catalog says about one name, asked as the request's user. */
__asm__("\n&FUNC    SETC 'ds_catalog_entry'");
static void
catalog_entry(Session *session, const char *name, CATMOVE_ENTRY *entry)
{
	char	command[CATMOVE_NAME_SIZE + 32];

	catmove_init(entry, name);
	snprintf(command, sizeof(command), " LISTCAT ENTRIES(%s) ALL", name);
	(void) user_idcams(session, ds_catmove_line, entry, command);
}

/* The cases in which rename() of libc370 can move the catalog entry itself:
   a cataloged non-VSAM data set on one volume, without aliases or a password,
   neither name that of a generation. Every other one it hands to IDCAMS
   ALTER, which leaves the entry in the catalog of the old name (#667). */
__asm__("\n&FUNC    SETC 'ds_can_move'");
static int
can_change_catalog(const char *from, const char *to,
	const CATMOVE_ENTRY *entry, const LOCWORK *locwork)
{
	DSCB	dscb;
	char	dsn44[44];

	/* the volume list begins with the number of volumes */
	if (catmove_generation(from) || catmove_generation(to) ||
	    entry->type != CATMOVE_NONVSAM || entry->aliased ||
	    locwork->unused1[0] != 0 || locwork->unused1[1] != 1) {
		return 0;
	}

	memset(dsn44, ' ', sizeof(dsn44));
	memcpy(dsn44, from, dsn44_len(from));
	memset(&dscb, 0, sizeof(dscb));
	if (__dscbdv(dsn44, locwork->volser, &dscb) != 0) {
		return 0;
	}

	/* password protection, ISAM and VSAM */
	return (dscb.dscb1.dsind & (IND10 | IND04)) == 0 &&
	       (dscb.dscb1.dsorg1 & DSGIS) == 0 &&
	       dscb.dscb1.dsorg2 == 0;
}

/* A rename to a name of another catalog is refused, before anything changes,
   unless the catalog entry can move there (#667): the caller needs UPDATE on
   the catalog of the new name, and the data set has to be one that rename()
   does not leave to IDCAMS ALTER. A catalog that cannot be told is a refusal
   too. Returns 0 to go on; otherwise the response has been sent.

   Called after the authority checks and the locate of the old name, so that
   it says nothing about a data set the caller may not rename. */
__asm__("\n&FUNC    SETC 'ds_catalog_gate'");
static int
catalog_gate(Session *session, const char *from, const char *to,
	const LOCWORK *locwork)
{
	CATMOVE_ENTRY	old;
	CATMOVE_ENTRY	other;
	CATMOVE_ENTRY	sysds;
	char		qualifier[9] = {0};
	const char	*new_catalog;
	const char	*detail = ERR_MSG_RENAME_CATALOG_UNKNOWN;
	ACEE		*acee;
	int		saf;

	/* one first qualifier, one catalog */
	if (catmove_same_qualifier(from, to)) {
		return 0;
	}

	catalog_entry(session, from, &old);
	if (old.catalog[0] == '\0') {
		goto refuse;
	}

	memcpy(qualifier, to, strcspn(to, "."));
	catalog_entry(session, qualifier, &other);

	/* SYS1.LINKLIB is cataloged in the master catalog on every system */
	catalog_entry(session, "SYS1.LINKLIB", &sysds);
	new_catalog = catmove_catalog_for(&other,
			sysds.catalog[0] ? sysds.catalog : NULL);
	if (!new_catalog) {
		goto refuse;
	}

	if (strcmp(old.catalog, new_catalog) == 0) {
		return 0;
	}

	/* The catalog itself takes an entry when no profile covers its name, so
	   rc 4 permits here, unlike for a new data set name (#656, #661). */
	acee = http_get_acee(session->httpc);
	saf = acee ? racf_auth(acee, "DATASET", new_catalog,
			RACF_ATTR_UPDATE) : 8;
	if (saf != 0 && saf != 4) {
		send_not_authorized(session, ERR_MSG_RENAME_CATALOG_DENIED);
		return -1;
	}

	if (can_change_catalog(from, to, &old, locwork)) {
		return 0;
	}
	detail = ERR_MSG_RENAME_CATALOG_KEPT;

refuse:
	{
		const char *details[1];

		details[0] = detail;
		sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
			CATEGORY_SERVICE, RC_ERROR, REASON_RENAME_FAILED,
			ERR_MSG_RENAME_FAILED, details, 1);
	}

	return -1;
}

__asm__("\n&FUNC    SETC 'ds_rename'");
static int
process_rename(Session *session, const char *target_dsn,
               const char *target_member)
{
	char	*body		= NULL;
	size_t	body_len	= 0;
	char	request[16]	= {0};
	char	from_dsn[MAX_DATASET_NAME + 1] = {0};
	char	from_member[MAX_MEMBER_NAME + 1] = {0};
	/* Extraction scratch, deliberately wider than either target.
	   extract_json_string() TRUNCATES a value that does not fit and still
	   returns 0, so extracting straight into a target sized to the limit turns
	   an over-long name into a valid one: {"member":"ABCDEFGHIJ"} would arrive
	   as ABCDEFGH and __renmem() would rename a different, existing member and
	   answer 204. Extract wide, then let normalize_dsn() refuse the length.
	   Anything longer than this is truncated to 63, which no target accepts
	   either -- so no over-long name can ever alias a real one. */
	char	json_val[64] = {0};
	int	rc;

	// Read and EBCDIC-translate the JSON control body
	rc = read_request_content(session, REQBODY_CONTROL_MAX, &body, &body_len);
	if (rc != REQBODY_OK && rc != REQBODY_BAD) {
		return send_body_error(session, rc);
	}
	if (rc != REQBODY_OK) {
		return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
			CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_RENAME_REQUEST,
			ERR_MSG_INVALID_RENAME_REQUEST, NULL, 0);
	}
	http_xlate((unsigned char *)body, body_len, httpx->xlate_cp037->atoe);

	// Only "rename" is supported
	if (extract_json_string(body, "request", request, sizeof(request)) < 0 ||
	    strcmp(request, "rename") != 0) {
		free(body);
		return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
			CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_RENAME_REQUEST,
			ERR_MSG_INVALID_RENAME_REQUEST, NULL, 0);
	}

	if (target_member) {
		// Member rename: from-dataset.member is the OLD member name,
		// the URL member is the NEW name, within the same PDS (target_dsn).
		if (extract_json_string(body, "member", json_val,
				sizeof(json_val)) < 0) {
			free(body);
			return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
				CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_RENAME_REQUEST,
				ERR_MSG_INVALID_RENAME_REQUEST, NULL, 0);
		}
		free(body);

		/* The control body carries names too, and they reach __renmem() and
		   require_access() exactly like the ones in the URL -- so they get the
		   same fold (#334), and the same refusals. */
		if (!normalize_dsn(json_val, from_member, sizeof(from_member)) ||
				!member_chars_ok(from_member)) {
			return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
				CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_RENAME_REQUEST,
				ERR_MSG_INVALID_RENAME_REQUEST, NULL, 0);
		}

		/* UPDATE on the library (issue #228): both the old and the new member
		   are in target_dsn, so one check covers the whole STOW. */
		if (require_access(session, target_dsn, RACF_ATTR_UPDATE) != 0) {
			return 0;
		}
		if (volume_gate(session, target_dsn) != 0) {
			return 0;
		}

		/* The rename rewrites the directory, so it takes its turn with the
		   writers of this PDS (#674). The answer for a data set that is not
		   cataloged is the one __renmem() led to. */
		if (!dataset_cataloged(target_dsn)) {
			return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
				CATEGORY_SERVICE, RC_ERROR, REASON_MEMBER_NOT_FOUND,
				ERR_MSG_MEMBER_NOT_FOUND, NULL, 0);
		}
		if (ds_write_lock(session, target_dsn) != 0) {
			return 0;
		}
		rc = user_renmem(session, target_dsn, from_member, target_member);
		ds_write_unlock(session);

		if (rc == 0) {
			return sendDefaultHeaders(session, 204, "application/json", 0);
		}
		/* -2: not allocated. A cataloged library that a job without the
		   lock has taken meanwhile is not "not found" (#693). */
		if (rc == -2 && dataset_cataloged(target_dsn)) {
			if (!ds_write_refused(session, target_dsn)) {
				ds_write_failed(session);
			}
			return 0;
		}
		if (rc == 8 || rc == -2) {	// old member / data set not found
			return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
				CATEGORY_SERVICE, RC_ERROR, REASON_MEMBER_NOT_FOUND,
				ERR_MSG_MEMBER_NOT_FOUND, NULL, 0);
		}
		if (rc == 4) {			// new member already exists
			return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
				CATEGORY_SERVICE, RC_ERROR, REASON_RENAME_TARGET_EXISTS,
				ERR_MSG_RENAME_TARGET_EXISTS, NULL, 0);
		}
		wtof(MSG_MBR_RENAME_FAILED, target_dsn, from_member, target_member, rc);
		return sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
			CATEGORY_SERVICE, RC_ERROR, REASON_RENAME_FAILED,
			ERR_MSG_RENAME_FAILED, NULL, 0);
	} else {
		// Data set rename: from-dataset.dsn is the OLD name, the URL
		// data set (target_dsn) is the NEW name.
		LOCWORK	locwork;
		char	dsn44[44];

		if (extract_json_string(body, "dsn", json_val,
				sizeof(json_val)) < 0) {
			free(body);
			return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
				CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_RENAME_REQUEST,
				ERR_MSG_INVALID_RENAME_REQUEST, NULL, 0);
		}
		free(body);

		/* Same fold as the member branch above, and for the same reason: this
		   name is authorized and then renamed (#334). */
		if (!normalize_dsn(json_val, from_dsn, sizeof(from_dsn)) ||
				!dsname_chars_ok(from_dsn)) {
			return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
				CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_RENAME_REQUEST,
				ERR_MSG_INVALID_RENAME_REQUEST, NULL, 0);
		}

		/* ALTER on BOTH names (issue #228), before the locate so the 404 does
		   not become an existence oracle for a caller who may not rename.
		   The target is checked too, and not out of caution: gating only the
		   source would let a caller with ALTER over their own qualifier move a
		   data set INTO a namespace they have no authority over, which is an
		   escalation the source check cannot see. */
		if (require_access(session, from_dsn, RACF_ATTR_ALTER) != 0) {
			return 0;
		}
		if (require_covered_alter(session, target_dsn) != 0) {
			return 0;
		}
		/* The volume names the data set that exists, the one being renamed. */
		if (volume_gate(session, from_dsn) != 0) {
			return 0;
		}

		// Verify the source data set exists
		memset(dsn44, ' ', sizeof(dsn44));
		memcpy(dsn44, from_dsn, dsn44_len(from_dsn));
		memset(&locwork, 0, sizeof(locwork));
		if (__locate(dsn44, &locwork) != 0) {
			return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
				CATEGORY_SERVICE, RC_ERROR, REASON_DATASET_NOT_FOUND,
				ERR_MSG_DATASET_NOT_FOUND, NULL, 0);
		}

		/* Before anything changes: a new name in another catalog (#667) */
		if (catalog_gate(session, from_dsn, target_dsn, &locwork) != 0) {
			return 0;
		}

		rc = user_rename(session, from_dsn, target_dsn);	// libc370
		if (rc == 0) {
			return sendDefaultHeaders(session, 204, "application/json", 0);
		}
		wtof(MSG_DS_RENAME_FAILED, from_dsn, target_dsn, rc);
		return sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
			CATEGORY_SERVICE, RC_ERROR, REASON_RENAME_FAILED,
			ERR_MSG_RENAME_FAILED, NULL, 0);
	}
}

static int create_from_body(Session *session, const char *dsname,
                            const char *body);

/* The one answer for a create that did not allocate -- for want of space, over
   a name that is taken, or for want of authority (#317). The last must not be
   told apart from the others. */
__asm__("\n&FUNC    SETC 'ds_dynerr'");
static int
send_dynalloc_error(Session *session)
{
	return sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
		CATEGORY_DYNALLOC, RC_DYNALLOC_ERROR, REASON_DYNALLOC_ERROR,
		ERR_MSG_DYNALLOC_ERROR, NULL, 0);
}

__asm__("\n&FUNC    SETC 'DAPI0004'");
int datasetCreateHandler(Session *session)
{
	int rc = 0;
	char *dsname = NULL;
	char *body = NULL;
	char *content = NULL;
	size_t content_size = 0;

	char		dsn_buf[MAX_DATASET_NAME + 1];
	dsname = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_dataset-name");
	if (!dsname) {
		return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
			CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_ALLOC_PARAMS,
			ERR_MSG_INVALID_ALLOC_PARAMS, NULL, 0);
	}

	if (take_dsname(session, dsname, dsn_buf, sizeof(dsn_buf), &rc) != 0) {
		return rc;
	}
	dsname = dsn_buf;

	/*
	 * Try POST_STRING first — HTTPD sets this when the request
	 * includes a Content-Type header (already in EBCDIC).
	 *
	 * If POST_STRING is empty (e.g. Zowe CLI sends no Content-Type),
	 * read the body directly from the socket.
	 */
	body = (char *) http_get_env(session->httpc,
		(const UCHAR *) "POST_STRING");

	/* HTTPD fills POST_STRING from one recv(). A body that arrived in
	   pieces is cut there, and a data set would be allocated without the
	   fields behind the cut (#738). */
	if (body && check_post_string(session, body) != REQBODY_OK) {
		return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
			CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_ALLOC_PARAMS,
			ERR_MSG_BODY_SHORT, NULL, 0);
	}

	if (body && *body) {
		return create_from_body(session, dsname, body);
	}

	rc = read_request_content(session, REQBODY_CONTROL_MAX, &content,
		&content_size);
	if (rc != REQBODY_OK && rc != REQBODY_BAD) {
		return send_body_error(session, rc);
	}
	if (rc != REQBODY_OK || content_size == 0) {
		free(content);
		return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
			CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_ALLOC_PARAMS,
			ERR_MSG_INVALID_ALLOC_PARAMS, NULL, 0);
	}

	/* Convert from ASCII to EBCDIC (CP037 for dataset API) */
	http_xlate((unsigned char *)content, content_size,
		httpx->xlate_cp037->atoe);

	rc = create_from_body(session, dsname, content);
	free(content);

	return rc;
}

// Allocate the data set described by the create request's JSON body, which is
// NUL-terminated EBCDIC and stays owned by the caller.
__asm__("\n&FUNC    SETC 'ds_crtbody'");
static int
create_from_body(Session *session, const char *dsname, const char *body)
{
	int rc = 0;

	char dsorg[8] = {0};
	char alcunit[8] = {0};
	char recfm[8] = {0};
	int primary = 0;
	int secondary = 0;
	int dirblk = 0;
	int lrecl = 0;
	int blksize = 0;

	char like[MAX_DATASET_NAME + 1] = {0};
	char json_val[64] = {0};	/* see the note at the like= extraction */
	int have_like = 0;
	int have_primary = 0;
	int have_secondary = 0;
	int have_dirblk = 0;

	char ddname[9] = {0};
	char opts[512];

	/* like= -- allocate modelled on an existing data set (#338). This is what
	   `zowe files cp ds` sends: {"like":"SRC","blksize":19040}, a body with
	   none of the five fields below in it, which is why that command used to
	   come back "Invalid or missing allocation parameters".

	   Extracted through a scratch buffer wider than the target, for the same
	   reason as the rename names: extract_json_string() truncates a value that
	   does not fit and still returns 0, so extracting straight into a 45-byte
	   buffer would turn an over-long name into a valid, different one. */
	if (extract_json_string(body, "like", json_val, sizeof(json_val)) == 0) {
		if (!normalize_dsn(json_val, like, sizeof(like)) ||
				!dsname_chars_ok(like)) {
			return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
				CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_ALLOC_PARAMS,
				ERR_MSG_INVALID_ALLOC_PARAMS, NULL, 0);
		}
		/* A model that is not there is a 404. Without this it would reach
		   __dsalcf(), fail there, and come back as the generic 500 dynalloc
		   error -- which does not say that it was the *model* that was
		   missing, and that is the whole diagnosis. */
		if (!dataset_cataloged(like)) {
			return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
				CATEGORY_SERVICE, RC_ERROR, REASON_DATASET_NOT_FOUND,
				ERR_MSG_DATASET_NOT_FOUND, NULL, 0);
		}
		have_like = 1;
	}

	/* Parse JSON fields. With a model, every one of these is an override and
	   none is required -- MVS fills the rest in from the model's DSCB. Without
	   one they are all required, exactly as before. */
	if (!have_like) {
		if (extract_json_string(body, "dsorg", dsorg, sizeof(dsorg)) < 0 ||
		    extract_json_string(body, "recfm", recfm, sizeof(recfm)) < 0 ||
		    extract_json_int(body, "lrecl", &lrecl) < 0 ||
		    extract_json_int(body, "blksize", &blksize) < 0 ||
		    extract_json_int(body, "primary", &primary) < 0) {
			return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
				CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_ALLOC_PARAMS,
				ERR_MSG_INVALID_ALLOC_PARAMS, NULL, 0);
		}
		have_primary = 1;
	} else {
		extract_json_string(body, "dsorg", dsorg, sizeof(dsorg));
		extract_json_string(body, "recfm", recfm, sizeof(recfm));
		extract_json_int(body, "lrecl", &lrecl);
		extract_json_int(body, "blksize", &blksize);
		have_primary = (extract_json_int(body, "primary", &primary) == 0);
	}

	/* Optional fields */
	have_secondary = (extract_json_int(body, "secondary", &secondary) == 0);
	have_dirblk = (extract_json_int(body, "dirblk", &dirblk) == 0);
	extract_json_string(body, "alcunit", alcunit, sizeof(alcunit));

	/* Only known values go into the allocation (allocval.h). An absent or
	   empty field is not asked about: dsorg and recfm are then left out and
	   alcunit takes its default. A value too long for its buffer arrives cut
	   to seven characters and is refused all the same, the longest accepted
	   one has five. */
	if ((dsorg[0] && !dsorg_value_ok(dsorg)) ||
	    (recfm[0] && !recfm_value_ok(recfm)) ||
	    (alcunit[0] && !alcunit_value_ok(alcunit))) {
		return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
			CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_ALLOC_PARAMS,
			ERR_MSG_INVALID_ALLOC_PARAMS, NULL, 0);
	}

	if (!alcunit[0]) {
		strcpy(alcunit, "TRK");
	} else {
		/* Folded here, not left to __dsalcf(): it upper-cases the whole opts
		   string, but the unit is compared against "TRK" below that, before
		   the string is built. A client sending "trk" would otherwise miss. */
		int u;
		for (u = 0; alcunit[u]; u++) {
			alcunit[u] = (char) toupper((unsigned char) alcunit[u]);
		}
	}

	/* Fill the space the model cannot supply. DALDCBDS carries the DCB
	   attributes and nothing else -- see model_alloc() for why SPACE is not
	   part of that bargain on this platform. */
	if (have_like) {
		unsigned mpri = 0;
		unsigned msec = 0;

		if (model_alloc(like, &mpri, &msec) == 0) {
			if (!have_primary && mpri > 0) {
				primary = (int) mpri;
				/* model_alloc() answers in tracks whatever unit the model
				   was allocated in, so the unit has to follow. A client
				   that asked for CYL and left primary to us would
				   otherwise get its track count read as cylinders. */
				strcpy(alcunit, "TRK");
			}
			/* The same hazard applies to the secondary, and it is easy to
			   miss because the guard above looks like it covers both: it
			   does not. With an explicit primary the client's unit governs,
			   and a derived track count emitted under CYL is a fifteen-fold
			   over-allocation on every extent -- silent, since nothing in
			   the listing reports the secondary. So the derived value is
			   only used when the unit actually in force is TRK; under any
			   other the secondary stays whatever the client asked for. */
			if (!have_secondary && strcmp(alcunit, "TRK") == 0) {
				secondary = (int) msec;
			}
		}
		if (primary <= 0) {
			primary = 1;
		}

		/* Directory blocks are the one thing neither MVS nor the DSCB can
		   answer: the DSCB records no directory quantity, so there is nothing
		   to model. A PDS target needs some, and getting it wrong is a
		   directory-full failure part way through a copy.

		   LIKE_DIRBLK is therefore a deliberate default, not a measurement. A
		   256-byte directory block holds roughly five entries once ISPF
		   statistics are present, so 20 blocks is about 100 members -- enough
		   for the copy case this exists for, and 5 KB out of the primary
		   allocation, which is a fraction of a single track. A client that
		   knows better sends dirblk and this does not fire. */
		/* Keyed off the dsorg actually going out, not the model's: with
		   {"like":"PS.MODEL","dsorg":"PO"} the target is partitioned even
		   though the model is not, and a PO with zero directory blocks is
		   not a data set anyone can use. */
		if (!have_dirblk) {
			int target_is_pds = dsorg[0]
				? (toupper((unsigned char) dsorg[0]) == 'P' &&
				   toupper((unsigned char) dsorg[1]) == 'O')
				: is_pds(like);

			if (target_is_pds) {
				dirblk = LIKE_DIRBLK;
			}
		}
	}

	/* Build allocation options string. Assembled piecewise because with a
	   model the DCB keywords are omitted rather than sent empty -- an empty
	   DSORG= would override the model with nothing. */
	{
		int n = 0;

		n += snprintf(opts + n, sizeof(opts) - n,
			"DSN=%s;DISP=(NEW,CATLG,DELETE)", dsname);
		if (have_like) {
			n += snprintf(opts + n, sizeof(opts) - n, ";DCBDSN=%s", like);
		}
		if (dsorg[0]) {
			n += snprintf(opts + n, sizeof(opts) - n, ";DSORG=%s", dsorg);
		}
		if (recfm[0]) {
			n += snprintf(opts + n, sizeof(opts) - n, ";RECFM=%s", recfm);
		}
		if (lrecl > 0) {
			n += snprintf(opts + n, sizeof(opts) - n, ";LRECL=%d", lrecl);
		}
		if (blksize > 0) {
			n += snprintf(opts + n, sizeof(opts) - n, ";BLKSIZE=%d", blksize);
		}
		if (n < 0 || n >= (int) sizeof(opts)) {
			return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
				CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_ALLOC_PARAMS,
				ERR_MSG_INVALID_ALLOC_PARAMS, NULL, 0);
		}
		snprintf(opts + n, sizeof(opts) - n, ";SPACE=%s(%d,%d,%d)",
			alcunit, primary, secondary, dirblk);
	}

	/* Only a name RACF permits outright reaches __dsalcf(). A denial (rc 8,
	   #621) and a name no profile covers (rc 4, #656) both end the create in
	   DADSM, which asks RACDEF and takes anything but rc 0 as a failure: on
	   some service levels the failure path releases the VTOC it has not
	   reserved yet (abend S130, and every one costs HTTPD's region storage for
	   good), on others the data set counts as "previously defined". The owner's
	   own qualifier and temporary names answer 0 without a profile.

	   racf_auth(), not http_check_auth(): that one folds rc 4 into
	   "permitted", which is right for an OPEN and wrong here. ALTER is what the
	   security product asks for when the allocation defines a new data set.

	   The answer is the allocation error, NOT require_access()'s "not
	   authorized": see send_dynalloc_error(). */
	{
		ACEE *acee = http_get_acee(session->httpc);
		int   saf = acee ? racf_auth(acee, "DATASET", dsname,
		                             RACF_ATTR_ALTER) : 0;

		if (authdec_decide(acee != NULL, saf) != AUTHDEC_ALLOW) {
			return send_dynalloc_error(session);
		}
	}

	/* Allocate the dataset */
	rc = user_dsalc(session, ddname, opts);
	if (rc != 0) {
		/* No WTO, here or above. Both reachable failures are the client's -- a
		   name they may not use, or parameters that do not fit -- and a
		   client-caused condition belongs in the response and nowhere else:
		   consapi.c reads the Master Trace Table, so one retried create becomes
		   a flood served back out of mvsMF's own console API. Note that a
		   refusal by the check above is not logged by RAKF either: racf_auth()
		   asks with LOG=NONE, as for every other data set refusal. */
		return send_dynalloc_error(session);
	}

	/* Free the DD allocation */
	__dsfree(ddname);

	/* Send HTTP 201 Created */
	rc = sendDefaultHeaders(session, HTTP_STATUS_CREATED,
		"application/json", 0);

	return rc;
}

__asm__("\n&FUNC    SETC 'DAPI0005'");
int datasetDeleteHandler(Session *session)
{
	int rc = 0;
	char *dsname = NULL;
	LOCWORK locwork;
	char dsn44[44];

	char		dsn_buf[MAX_DATASET_NAME + 1];
	dsname = (char *) http_get_env(session->httpc, (const UCHAR *) "HTTP_dataset-name");
	if (!dsname) {
		return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
			CATEGORY_SERVICE, RC_ERROR, REASON_INVALID_ALLOC_PARAMS,
			ERR_MSG_INVALID_ALLOC_PARAMS, NULL, 0);
	}

	if (take_dsname(session, dsname, dsn_buf, sizeof(dsn_buf), &rc) != 0) {
		return rc;
	}
	dsname = dsn_buf;

	/* ALTER before the catalog is even consulted (issue #228). The order is
	   deliberate: authorizing after the locate would make the 404 an existence
	   oracle for anyone who may not delete the name -- they would learn whether
	   it exists from which error came back. Authorizing first, a caller without
	   ALTER learns nothing either way. */
	if (require_access(session, dsname, RACF_ATTR_ALTER) != 0) {
		return 0;
	}
	if (volume_gate(session, dsname) != 0) {
		return 0;
	}

	/* Check if dataset exists via catalog locate */
	memset(dsn44, ' ', sizeof(dsn44));
	memcpy(dsn44, dsname, dsn44_len(dsname));
	memset(&locwork, 0, sizeof(locwork));

	rc = __locate(dsn44, &locwork);
	if (rc != 0) {
		return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
			CATEGORY_SERVICE, RC_ERROR, REASON_DATASET_NOT_FOUND,
			ERR_MSG_DATASET_NOT_FOUND, NULL, 0);
	}

	/* remove() uncatalogs and scratches the dataset */
	rc = user_remove(session, dsname);
	if (rc != 0) {
		wtof(MSG_DS_DELETE_FAILED, dsname, rc, errno);
		return sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
			CATEGORY_SERVICE, RC_ERROR, REASON_DELETE_FAILED,
			ERR_MSG_DELETE_FAILED, NULL, 0);
	}

	/* Send HTTP 204 No Content */
	rc = sendDefaultHeaders(session, 204, "application/json", 0);

	return rc;
}

/* DELETE of one member, under the write lock of the PDS (#674);
 * memberDeleteHandler() releases it for every way out of here. */
__asm__("\n&FUNC    SETC 'member_delete'");
static int member_delete(Session *session)
{
	int rc = 0;
	char *dsname = NULL;
	char *member = NULL;
	char dataset[MAX_QUALIFIED_DSN] = {0};
	FILE *fp = NULL;

	char		dsn_buf[MAX_DATASET_NAME + 1];
	char		mbr_buf[MAX_MEMBER_NAME + 1];
	if (take_member_url(session, dsn_buf, mbr_buf, &rc) != 0) {
		return rc;
	}
	dsname = dsn_buf;
	member = mbr_buf;

	snprintf(dataset, sizeof(dataset), "%s(%s)", dsname, member);

	/* Deleting a member is a STOW against the directory, so UPDATE on the
	   library -- not ALTER, which is the attribute for scratching the data set
	   itself (issue #228). Before the existence probe, same oracle argument as
	   datasetDeleteHandler. */
	if (require_access(session, dsname, RACF_ATTR_UPDATE) != 0) {
		return 0;
	}
	if (volume_gate(session, dsname) != 0) {
		return 0;
	}

	/* A delete rewrites the directory, so it takes its turn with the writers
	   of this PDS (#674). A data set that is not cataloged keeps the answer the
	   open below gave it. */
	if (!dataset_cataloged(dsname)) {
		return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
			CATEGORY_SERVICE, RC_ERROR, REASON_MEMBER_NOT_FOUND,
			ERR_MSG_MEMBER_NOT_FOUND, NULL, 0);
	}
	if (ds_write_lock(session, dsname) != 0) {
		return 0;
	}

	/* Verify member exists by attempting to open it */
	fp = user_fopen(session, dataset, "r");
	if (!fp) {
		/* or the library is not to be had any more (#693) */
		if (ds_write_refused(session, dsname)) {
			return 0;
		}
		return sendErrorResponse(session, HTTP_STATUS_NOT_FOUND,
			CATEGORY_SERVICE, RC_ERROR, REASON_MEMBER_NOT_FOUND,
			ERR_MSG_MEMBER_NOT_FOUND, NULL, 0);
	}
	fclose(fp);

	/* remove() deletes the PDS directory entry */
	rc = user_remove(session, dataset);
	if (rc != 0) {
		wtof(MSG_DS_DELETE_FAILED, dataset, rc, errno);
		return sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
			CATEGORY_SERVICE, RC_ERROR, REASON_DELETE_FAILED,
			ERR_MSG_DELETE_FAILED, NULL, 0);
	}

	ds_write_unlock(session);

	/* Send HTTP 204 No Content */
	rc = sendDefaultHeaders(session, 204, "application/json", 0);

	return rc;
}

__asm__("\n&FUNC    SETC 'DAPI0013'");
int memberDeleteHandler(Session *session)
{
	int rc = member_delete(session);

	ds_write_unlock(session);
	return rc;
}
