#include <errno.h>
#include <ext/array.h>
#include <mvs/dscb.h>
#include <mvs/ecb.h>
#include <mvs/env.h>
#include <mvs/crt.h>
#include <mvs/jes2.h>
#include <mvs/dslist.h>
#include <mvs/mtt.h>
#include <mvs/wto.h>
#include <mvs/racf.h>
#include <mvs/recovery.h>
#include <mvs/link.h>     /* clib_find_cde -- fn=textsum (#425) */
#include <ibm/mvs/ihacde.h>
#include <ibm/mvs/ihaxtlst.h>
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <buildstamp.h>

#include "common.h"
#include "httpcgi.h"
#include "testapi.h"
#include "dsapi.h"            /* dslist_locked -- fn=listds (#436) */
#include "identity.h"
#include "dsnchk.h"           /* dslevel_chars_ok -- fn=listds */
#include "blkptrk.h"          /* blocks_per_track -- fn=dscb (#439) */
#include "listfail.h"         /* list_outcome -- fn=listds (#360) */
#include "jobauth.h"
#include "consauth.h"
#include "consapi.h"        /* console_lock_acquire/release -- fn=cmd shares it (#214) */
#include "mvsmfmsg.h"
#include "zosmferr.h"          /* CATEGORY_SERVICE, REASON_SERVER_ERROR */
#include "abendmsg.h"          /* abend_in_range -- fn=textsum/textdump (#425) */
#include "textsum.h"
#include "ussapi.h"           /* ussTestIdentity -- fn=ufsuser (#607) */

/* fn=checkauth reply sentinels.  Kept out of the SAF rc range (0/4/8/12...) and
 * out of http_check_auth()'s -1 so a probe answer is never ambiguous. */
#define PROBE_NOT_RUN   (-901)  /* this call was not made for the given &via= */
#define PROBE_NO_ACEE   (-902)  /* unauthenticated: nothing to check against */
#define PROBE_BAD_ATTR  (-903)  /* unknown &attr=; nothing was called at all */

/* --- fn=syslog diagnostic ----------------------------------------------
 * Probe whether we can read the system log (SYSLOG) off the JES2 spool from
 * inside the httpd address space, reusing the same clibjes2 path jobsapi.c
 * uses for ordinary job spool.  Read-only.
 */
/* NOTE: MVSMF is link-edited RENT (loaded into read-only storage), so this
 * module must carry NO writable static/global data -- any write to one S0C4s
 * (protection).  The jesprint callback therefore keeps no counter; it just
 * streams each line, exactly like jobsapi.c's do_print_sysout_line().
 *
 * The Session arrives through jesprint()'s arg (libc370 #21/#22, issue #187);
 * before that signature existed the callback had to fish httpd/httpc out of
 * the per-task GRT anchors.                                                */
__asm__("\n&FUNC	SETC 'print_syslog_line'");
static int print_syslog_line(const char *line, unsigned linelen, void *arg) {
  Session *session = (Session *)arg; /* the httpx macro reads session->httpd */

  return http_printf(session->httpc, "%-*.*s\r\n", linelen, linelen, line);
}

/* JESPR_* as text, so the probe reports why a walk stopped rather than just
 * how much came out -- that distinction is the whole point of issue #186. */
__asm__("\n&FUNC	SETC 'jespr_reason_name'");
static const char *jespr_reason_name(int reason) {
  switch (reason) {
  case JESPR_END:     return "END";
  case JESPR_EMPTY:   return "EMPTY";
  case JESPR_IOERR:   return "IOERR";
  case JESPR_FOREIGN: return "FOREIGN";
  case JESPR_DSID:    return "DSID";
  case JESPR_LOOP:    return "LOOP";
  case JESPR_CAP:     return "CAP";
  case JESPR_STOPPED: return "STOPPED";
  case JESPR_NOBUF:   return "NOBUF";
  case JESPR_NOMEM:   return "NOMEM";
  case JESPR_OPENEND: return "OPENEND";
  }

  return "?";
}

/* --- fn=abend (ESTAE recovery test hook) --------------------------------
 * Deliberately faults INSIDE this CGI handler so the router's inner ESTAE
 * (libc370 @@try.c failed() -> tryrc()) catches it and emits MVSMF99E. This
 * exercises the CGI-level recovery path that a genuine handler abend takes
 * (e.g. the 2026-07-22 console crash) -- distinct from httpd's worker-level
 * recovery() path, which /abend in httpd already covers.
 *
 * It used to be gated on MVSMF_ABEND_TEST in the server environment, back
 * when a CGI abend cost the address space its storage permanently
 * (mvslovers/httpd#154): one deliberate abend could wedge every endpoint
 * with S80A until the STC was restarted.  That is measured gone -- httpd#175
 * made CGI storage request-lifetime (ten fn=abend cost 4096 bytes between
 * them, #287) and mvslovers/libc370#126 closed the last path where a handler
 * abend leaked what it had built.  The gate also guarded the weakest
 * function here: fn=cmd issues operator commands through SVC 34 in
 * supervisor state and never had one, and every caller is authenticated
 * anyway.  The boundary that means something is the route -- see
 * MVSMF_NO_TEST_ENDPOINT and the -dev version test in mvsmf.c (issues #343,
 * #508).
 */
/* --- fn=denyopen (issue #315) -------------------------------------------
 * Take a real S913 through the real ESTAE, to check that the router answers a
 * denial OPEN caught with the reference's authorization report rather than the
 * generic abend body.
 *
 * It exists because #228 made the natural way unreachable. That issue's own
 * live check was "MVSCE02 against SYS1.SECURE.CNTL(PROFILES)", which used to
 * abend -- the pre-checks now refuse it before the fopen(), which is the entire
 * point of them. So the only remaining way into this branch on a healthy system
 * is to open a data set without asking first, which is what this does.
 *
 * That is not a hole: the branch it verifies is a safety net for the cases the
 * pre-checks do not cover -- a pre-check and OPEN disagreeing, and the handlers
 * outside dsapi.c -- and a net nobody can reach is a net nobody can test.
 *
 * Handled before any response byte is written, so headers_sent is still 0 and
 * the router can send its recovery response.
 */
__asm__("\n&FUNC	SETC 'testDenyOpen'");
static int testDenyOpen(Session *session) {
  char *dsn = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_DSN");
  FILE *fp;

  if (!dsn)
    dsn = "SYS1.SECURE.CNTL(PROFILES)";

  /* No authorization check on purpose -- that is what is being bypassed. If
   * the caller may read this, nothing abends and the handle is closed again;
   * the probe is only meaningful with an id that may not. */
  fp = user_fopen(session, dsn, "r");
  if (fp) {
    fclose(fp);
    return sendErrorResponse(
        session, HTTP_STATUS_BAD_REQUEST, CATEGORY_SERVICE, RC_ERROR,
        REASON_SERVER_ERROR,
        "fn=denyopen: the data set opened, so nothing was denied. Use an id "
        "that may not read it.",
        NULL, 0);
  }

  /* fopen() returned NULL without abending: the open failed for some other
   * reason (not cataloged, wrong DSORG). Also not what this probe is for. */
  return sendErrorResponse(
      session, HTTP_STATUS_BAD_REQUEST, CATEGORY_SERVICE, RC_ERROR,
      REASON_SERVER_ERROR,
      "fn=denyopen: the open failed without abending, so it was not a denial.",
      NULL, 0);
}

__asm__("\n&FUNC	SETC 'testAbend'");
static int testAbend(Session *session) {
  (void)session;
  wtof(MSG_ABEND_TEST);

  /* Deliberate operation exception (S0C1): execute an invalid opcode
   * (a zero halfword, same idiom as httpd's /abend). This faults regardless
   * of PSW state and key and stores nothing -- unlike a wild store, which is
   * only harmless in problem state (testapi.c also runs MODESET SUP,KEY=ZERO
   * for fn=cmd). Caught by the router's try()/failed() ESTAE, which handles
   * any abend code identically. */
  __asm__ volatile("  DC	H'0'");

  return 0; /* not reached */
}

/* fn=abendbody -- abend after the response has started (issue #570).
 *
 * fn=abend faults with headers_sent still 0, so the router answers a 500. This
 * one is the other branch: the status line and a few body lines are already on
 * the wire, as in a data set GET that abends mid-read, and the router can no
 * longer send an error. What the client must see then is a broken response --
 * no terminating chunk, no keep-alive -- not a 200 that looks complete.
 * Deterministic on purpose: the VBS read that first showed it depends on a
 * libc370 fault (libc370#757).
 */
__asm__("\n&FUNC	SETC 'testAbendBody'");
static int testAbendBody(Session *session) {
  int i;

  session->headers_sent = 1;
  if (http_resp(session->httpc, 200) < 0)
    return -1;
  if (http_printf(session->httpc, "Content-Type: text/plain\r\n") < 0)
    return -1;
  /* separate call -- see the note at testHandler (#355) */
  if (http_printf(session->httpc, "\r\n") < 0)
    return -1;

  for (i = 0; i < 5; i++) {
    if (http_printf(session->httpc, "LINE %03d\n", i) < 0)
      return -1;
  }

  wtof(MSG_ABEND_TEST);

  __asm__ volatile("  DC	H'0'");

  return 0; /* not reached */
}

/* fn=jesabend -- abend with a JES handle open, the shape of issue #282.
 *
 * fn=abend proves the ESTAE catches; this proves the catch also releases the
 * JES2 spool data sets. Recovery must answer with MVSMF908I; without the
 * registration in session_register_jes() the handle is simply lost and the DCBs
 * stay open for the life of the address space (issue #286).
 */
__asm__("\n&FUNC	SETC 'testJesAbend'");
static int testJesAbend(Session *session) {
  JES *jes = NULL;

  jes = user_jesopen(session);
  if (!jes) {
    return sendErrorResponse(session, HTTP_STATUS_INTERNAL_SERVER_ERROR,
                             CATEGORY_SERVICE, RC_SEVERE, REASON_SERVER_ERROR,
                             "jesopen() failed, nothing to leak", NULL, 0);
  }
  session_register_jes(session, jes);

  wtof(MSG_ABEND_TEST);

  __asm__ volatile("  DC	H'0'");

  return 0; /* not reached */
}

/* --- fn=storage (issue #287) --------------------------------------------
 * Sample the address space's free storage, so the degradation that ends in
 * S80A can be measured between load runs instead of reconstructed from a
 * console log that has already rolled out of the Master Trace Table.
 *
 * Two numbers, answering different questions:
 *
 *   largest  the biggest contiguous block GETMAIN would hand out right now.
 *            httpd LINKs MVSMF fresh per request and libc370's C startup
 *            takes a GETMAIN of the C stack (link_stack, from PPASTKLN) for
 *            the main stack, so once `largest` drops below that the next
 *            request cannot start -- S80A, before mvsMF's ESTAE exists.
 *   total    everything still free, counted in blocks of >= STG_GRAN
 *            (&total=1 only; see the warning on stg_comb()).
 *
 * `total` flat while `largest` shrinks is the fragmentation signature; both
 * falling together is an ordinary leak.  Either number alone cannot tell the
 * two apart, which is the whole reason the comb exists.
 *
 * Both are measured from *inside* a CGI request, so this task's own C stack
 * is already carved out of what is being reported, and each
 * sample is itself one more LINK.  Read the numbers accordingly.
 *
 * Probing uses the register form of GETMAIN/FREEMAIN, issued inline: MVSMF
 * is RENT, and the list forms (GETMAIN VC and friends) build their parameter
 * list in the code stream and store into it -- an S0C4 here.  The register
 * form is register setup plus SVC 10, which is also why the size has to be
 * bisected: VC would report the largest available block in one call, the R
 * form only ever answers yes or no.
 *
 * libc370's getmain() is deliberately not used: it WTOs on every failed
 * request, and a bisect fails by design on about half its probes -- that
 * would feed the instrument's own noise into the Master Trace Table that
 * consapi.c reads back out.
 */
#define STG_GRAN       4096u          /* probe resolution                   */
#define STG_MAX        0x00FFF000u    /* 16 MB - 4 K: the 24-bit ceiling    */
/* What one LINK actually asks for, per libc370 asm/@@crt0.asm: STACKLEN
 * (X'040088' = 262280, the whole STACK area, not just MAINSTK's 65536F) plus
 * L'CLIBPPA+7, then ANDed with X'00FFFFF8' -- rounded *down* to a doubleword,
 * which is why it lands on X'0400B8' and not one word higher.  262144 is the
 * round number this was first written against and it is too low: a largest
 * block between the two reads "fits" and does not. */
/* Measured, not recomputed: @@crt0/@@crt1 store the length they GETMAINed in
 * PPASTKLN (`ST R8,PPASTKLN`), so this reports what this very task's stack
 * actually cost and follows any `__stklen` change (mvsmf.c, #290) with no
 * second source of truth to drift.  0 when the PPA is unreachable. */
__asm__("\n&FUNC	SETC 'stg_link_stack'");
static unsigned stg_link_stack(void) {
  CLIBPPA *ppa = __ppaget();

  return ppa ? ppa->ppastkln : 0;
}
#define STG_COMB_MAX   256            /* blocks the &total=1 comb may hold  */
#define STG_SIZES_MAX  32             /* block sizes reported in the JSON   */

/* Conditional GETMAIN.  Returns NULL on any non-zero return code -- never
 * abends, never writes a message. */
__asm__("\n&FUNC	SETC 'stg_getmain'");
static void *stg_getmain(unsigned lv, unsigned sp) {
  int rc = 0;
  void *r1 = (void *)0;

  __asm__("GETMAIN RC,LV=(%2),SP=(%3)\n\t"
          "LR\t%0,15\n\t"
          "LR\t%1,1"
          : "=r"(rc), "=r"(r1)
          : "r"(lv), "r"(sp)
          : "0", "1", "14", "15");

  return rc ? (void *)0 : r1;
}

/* Conditional FREEMAIN.  Returns the return code: a non-zero one means this
 * probe just leaked what it took, which the caller reports rather than
 * swallows. */
__asm__("\n&FUNC	SETC 'stg_freemain'");
static int stg_freemain(void *addr, unsigned lv, unsigned sp) {
  int rc = 0;

  __asm__("FREEMAIN RC,A=(%1),LV=(%2),SP=(%3)\n\t"
          "LR\t%0,15"
          : "=r"(rc)
          : "r"(addr), "r"(lv), "r"(sp)
          : "0", "1", "14", "15");

  return rc;
}

/* Largest obtainable block, bisected to STG_GRAN.  `hi` is a size known (or
 * assumed) to fail; the return value is the largest multiple of STG_GRAN
 * that succeeded, 0 if not even one page is left.  Every probe gives its
 * block straight back, so the subpool is left exactly as it was found. */
__asm__("\n&FUNC	SETC 'stg_largest'");
static unsigned stg_largest(unsigned sp, unsigned hi, int *probes,
                            int *free_errors) {
  unsigned lo = 0; /* largest size known to succeed */

  while (hi - lo > STG_GRAN) {
    unsigned mid = (lo + (hi - lo) / 2) & ~(STG_GRAN - 1);
    void *p;

    if (mid <= lo)
      break;

    (*probes)++;
    p = stg_getmain(mid, sp);
    if (p) {
      if (stg_freemain(p, mid, sp) != 0)
        (*free_errors)++;
      lo = mid;
    } else {
      hi = mid;
    }
  }

  return lo;
}

/* Total free storage, by taking the largest block over and over until
 * nothing of STG_GRAN is left, then giving all of it back.
 *
 * WARNING: for the length of the loop this task holds every free byte in the
 * subpool.  A request arriving in that window fails its startup GETMAIN --
 * S80A, and per mvslovers/httpd#154 that abend leaks storage permanently,
 * i.e. the instrument would corrupt the very quantity it measures.  Sample
 * with &total=1 only between load runs, never during one.
 *
 * Nothing here may allocate between the take loop and the give-back loop.
 * The block table is on the stack for that reason (and because MVSMF is
 * RENT), which is what bounds it at STG_COMB_MAX. */
__asm__("\n&FUNC	SETC 'stg_comb'");
static void stg_comb(unsigned sp, unsigned *sizes, int max_sizes, int *nsizes,
                     unsigned *total, int *nblocks, int *truncated,
                     int *probes, int *free_errors) {
  void *addr[STG_COMB_MAX];
  unsigned len[STG_COMB_MAX];
  unsigned hi = STG_MAX + STG_GRAN;
  unsigned sum = 0;
  int n = 0;
  int i;

  while (n < STG_COMB_MAX) {
    unsigned sz = stg_largest(sp, hi, probes, free_errors);
    void *p;

    if (sz < STG_GRAN)
      break;

    p = stg_getmain(sz, sp);
    if (!p)
      break; /* lost the race against another task; stop with what we hold */

    addr[n] = p;
    len[n] = sz;
    sum += sz;
    hi = sz + STG_GRAN; /* nothing left can be larger than this block */
    n++;
  }

  *truncated = (n == STG_COMB_MAX);
  *nblocks = n;
  *total = sum;

  *nsizes = (n < max_sizes) ? n : max_sizes;
  for (i = 0; i < *nsizes; i++)
    sizes[i] = len[i];

  while (n-- > 0) {
    if (stg_freemain(addr[n], len[n], sp) != 0)
      (*free_errors)++;
  }
}

/* --- fn=textsum / fn=textdump (issue #425) ------------------------------
 * Is MVSMF's loaded code still what was linked?  See textsum.h.
 *
 * The extent comes from the CDE named MVSMF, and only when this very
 * function lies inside it -- the same gate MVSMF914I uses, for the same
 * reason: a dump of anything outside our own module could be a buffer with
 * another session's request or credentials.  No such CDE, no extent: both
 * functions then answer with an error and read nothing.
 */
__asm__("\n&FUNC	SETC 'text_extent'");
static int text_extent(unsigned *start, unsigned *len, unsigned *entry,
                       unsigned *cdeaddr, unsigned *use) {
  CDE *cde = clib_find_cde("MVSMF");
  unsigned self = (unsigned)(unsigned long)text_extent;

  if (!cde || (cde->CDATTR & CDMIN) || !cde->xtlst)
    return -1;
  *start = cde->xtlst->xtlmsbad;
  *len = cde->xtlst->xtlmsbln;
  *entry = cde->CDENTPT & 0x00FFFFFF;
  *cdeaddr = (unsigned)(unsigned long)cde & 0x00FFFFFF;
  *use = cde->CDUSE;
  if (!abend_in_range(self, *start, *len))
    return -1;
  return 0;
}

/* Thunk for the fn=textdump read: copy, ESTAE-protected by the caller. */
struct text_copy {
  const unsigned char *from;
  unsigned char *to;
  unsigned len;
};

__asm__("\n&FUNC	SETC 'text_copy_thunk'");
static int text_copy_thunk(struct text_copy *tc) {
  memcpy(tc->to, tc->from, tc->len);
  return 0;
}

/* Fold the level of fn=listds into out and check its length and characters.
 * An empty level stays valid, as it is for the data set list. */
__asm__("\n&FUNC	SETC 'take_list_level'");
static int take_list_level(const char *level, char *out, size_t outlen) {
  size_t n = strlen(level);
  size_t i;

  if (n > outlen - 1)
    return -1;
  for (i = 0; i < n; i++)
    out[i] = (char)toupper((unsigned char)level[i]);
  out[n] = '\0';

  return (n == 0 || dslevel_chars_ok(out)) ? 0 : -1;
}

int testHandler(Session *session) {
  int rc = 0;
  char *fn = NULL;
  char level_buf[45] = "SYS1"; /* fn=listds */

  /* The whole endpoint is one surface behind one profile (#460): fn=cmd and
   * fn=mtt reach the console, fn=abend and fn=denyopen fault the worker, and a
   * function added later is covered without anyone remembering to. Before any
   * output, and before fn=abend, which must run with headers_sent still 0. */
  if (console_authorize(session) != 0)
    return -1;

  fn = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_FN");
  if (!fn)
    fn = "help";

  /* fn=abend must be handled before any response bytes are written: on the
   * enabled path it faults with headers_sent still 0, so the router can send
   * its 500 recovery response after failed() retries. */
  if (strcmp(fn, "abend") == 0)
    return testAbend(session);

  if (strcmp(fn, "abendbody") == 0)
    return testAbendBody(session);

  if (strcmp(fn, "jesabend") == 0)
    return testJesAbend(session);

  if (strcmp(fn, "denyopen") == 0)
    return testDenyOpen(session);

  /* answers for itself, a refused session included */
  if (strcmp(fn, "ufsuser") == 0)
    return ussTestIdentity(session);

  /* fn=listds checks its level like the data set list does, while a 400 can
   * still be sent. */
  if (strcmp(fn, "listds") == 0) {
    char *level =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_LEVEL");

    if (level && take_list_level(level, level_buf, sizeof(level_buf)) != 0)
      return sendErrorResponse(session, HTTP_STATUS_BAD_REQUEST,
                               CATEGORY_SERVICE, RC_ERROR, 1,
                               "Invalid level", NULL, 0);
  }

  session->headers_sent = 1;
  if ((rc = http_resp(session->httpc, 200)) < 0)
    goto quit;
  if ((rc = http_printf(session->httpc,
                        "Content-Type: application/json\r\n")) < 0)
    goto quit;
  /* The blank line goes out on its own call, and that is load-bearing (#355):
     httpd recognises the header terminator by shape -- httpprtv.c tests
     len == 2 && "\r\n" -- and only then injects Transfer-Encoding: chunked.
     Glued to the header above it, this response went out with no framing at
     all while still announcing keep-alive, and every client waited out the
     idle timeout for an EOF that told it the body had ended. */
  if ((rc = http_printf(session->httpc, "\r\n")) < 0)
    goto quit;

  /* --- fn=listds ------------------------------------------------ */
  if (strcmp(fn, "listds") == 0) {
    const char *level = level_buf;
    char *filter =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_FILTER");
    DSLIST **dslist = NULL;
    unsigned i, count;
    int nomem;

    dslist = dslist_locked(session, level, filter);
    /* NULL with ENOMEM is a storage shortage, not an empty level (#360) */
    nomem = (list_outcome(dslist, errno) == LIST_NOSTOR);

    rc = http_printf(
        session->httpc,
        "{ \"fn\": \"listds\", \"level\": \"%s\", \"filter\": \"%s\","
        " \"nomem\": %d,\n", level,
        filter ? filter : "(null)", nomem);
    if (rc < 0)
      goto quit;

    rc = http_printf(session->httpc, "  \"items\": [\n");
    if (rc < 0)
      goto quit;

    count = dslist ? array_count(&dslist) : 0;
    for (i = 0; i < count; i++) {
      DSLIST *ds = dslist[i];
      if (!ds)
        continue;
      rc = http_printf(session->httpc,
                       "    %s{ \"dsn\": \"%s\", \"vol\": \"%.6s\","
                       " \"dsorg\": \"%.4s\", \"recfm\": \"%.4s\","
                       " \"lrecl\": %d, \"blksize\": %d }\n",
                       i > 0 ? "," : " ", ds->dsn, ds->volser, ds->dsorg,
                       ds->recfm, ds->lrecl, ds->blksize);
      if (rc < 0)
        goto quit;
    }

    rc = http_printf(session->httpc, "  ], \"count\": %u }\n", count);

    if (dslist)
      __freeds(&dslist);

    /* --- fn=locate ------------------------------------------------ */
  } else if (strcmp(fn, "locate") == 0) {
    char *dsn =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_DSN");
    LOCWORK locwork;
    int loc_rc;

    memset(&locwork, 0, sizeof(locwork));
    if (!dsn)
      dsn = "SYS1.MACLIB";

    loc_rc = __locate(dsn, &locwork);

    rc = http_printf(session->httpc,
                     "{ \"fn\": \"locate\", \"dsn\": \"%s\","
                     " \"rc\": %d, \"volser\": \"%.6s\" }\n",
                     dsn, loc_rc, locwork.volser);

    /* --- fn=dscb ---------------------------------------------------- */
    /*
     * Raw format-1 DSCB space fields for a data set.
     *
     * The listing endpoint reports the space UNIT (spacu) but never the
     * secondary QUANTITY, and that gap is not academic: a create modelled with
     * like= derives the secondary in tracks, and emitting that under a
     * client-supplied CYL is a fifteen-fold over-allocation that nothing in the
     * API can see (mvsmf#338). This exposes scal1/scal3 so a test can assert
     * the number that actually reached the DSCB.
     *
     * Read-only: __locate() and __dscbdv() consult the catalog and the VTOC.
     */
  } else if (strcmp(fn, "dscb") == 0) {
    char *dsn =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_DSN");
    LOCWORK locwork;
    DSCB dscb;
    DSCB1 *d1 = &dscb.dscb1;
    char vol[7] = {0};
    char dsn44[44];
    unsigned sec = 0;
    int loc_rc, dscb_rc = -1;

    memset(&locwork, 0, sizeof(locwork));
    memset(&dscb, 0, sizeof(dscb));
    if (!dsn)
      dsn = "SYS1.MACLIB";

    memset(dsn44, ' ', sizeof(dsn44));
    {
      size_t n = strlen(dsn);
      if (n > sizeof(dsn44))
        n = sizeof(dsn44);
      memcpy(dsn44, dsn, n);
    }

    loc_rc = __locate(dsn44, &locwork);
    if (loc_rc == 0) {
      memcpy(vol, locwork.volser, 6);
      dscb_rc = __dscbdv(dsn44, vol, &dscb);
    }

    if (dscb_rc == 0) {
      sec = ((unsigned)d1->scal3[0] << 16) | ((unsigned)d1->scal3[1] << 8) |
            (unsigned)d1->scal3[2];
    }

    /* The device geometry of the volume (format-4 DSCB) and the last-block
     * pointer DS1LSTAR, with the blocks per track dsapi.c's record-count
     * estimate derives from them (#439): what a test needs to compare the
     * estimate with what the access method really wrote. */
    {
      DSCB dscb4;
      unsigned tt = 0;
      unsigned r = 0;
      unsigned bpt = 0;
      int d4_rc = -1;

      memset(&dscb4, 0, sizeof(dscb4));
      if (dscb_rc == 0) {
        d4_rc = __dscbv(vol, &dscb4);
        tt = ((unsigned)d1->lstar[0] << 8) | (unsigned)d1->lstar[1];
        r = d1->lstar[2];
      }
      if (d4_rc == 0)
        bpt = blocks_per_track(dscb4.dscb4.devtk, dscb4.dscb4.devov,
                               dscb4.dscb4.devk, dscb4.dscb4.devfg,
                               d1->blksz);

      rc = http_printf(
          session->httpc,
          "{ \"fn\": \"dscb\", \"dsn\": \"%s\", \"locate_rc\": %d,"
          " \"dscb_rc\": %d, \"volser\": \"%.6s\","
          " \"lrecl\": %d, \"blksize\": %d, \"extents\": %d,"
          " \"spacu\": \"%s\", \"secondary\": %u,"
          " \"lstar_tt\": %u, \"lstar_r\": %u, \"dscb4_rc\": %d,"
          " \"devtk\": %u, \"devov\": %u, \"devk\": %u, \"devfg\": %u,"
          " \"dstrk\": %u, \"blocks_per_track\": %u }\n",
          dsn, loc_rc, dscb_rc, vol, dscb_rc == 0 ? d1->lrecl : 0,
          dscb_rc == 0 ? d1->blksz : 0, dscb_rc == 0 ? d1->noepv : 0,
          (dscb_rc == 0 && (d1->scal1 & 0xC0) == CYL) ? "CYL" : "TRK", sec,
          tt, r, d4_rc, (unsigned)dscb4.dscb4.devtk,
          (unsigned)dscb4.dscb4.devov, (unsigned)dscb4.dscb4.devk,
          (unsigned)dscb4.dscb4.devfg, (unsigned)dscb4.dscb4.dstrk, bpt);
    }

    /* --- fn=syslog (stepped probe) -------------------------------- */
    /* Bisect via &step=N.  Each step that returns normally flushes its
     * output; the highest step still producing output is the last that
     * worked, the next (empty body) is the call that abends.            */
  } else if (strcmp(fn, "syslog") == 0) {
    char *stepv =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_STEP");
    int step = stepv ? atoi(stepv) : 0;
    JES *jes = NULL;
    JESJOB **jobs = NULL;
    unsigned jc = 0;
    JOBAUTH ja;

    /* the probes below show job data: the spool policy applies (#440) */
    jobauth_init(session, &ja);

    http_printf(session->httpc, "syslog probe step=%d: START\r\n", step);

    if (step >= 1) {
      jes = user_jesopen(session);
      session_register_jes(session, jes);
      http_printf(session->httpc, "step1 jesopen -> %s\r\n",
                  jes ? "OK" : "NULL");
    }

    if (step >= 2 && jes) {
      jobs = jesjob(jes, "SYSLOG", FILTER_JOBNAME, 1);
      jc = jobs ? array_count(&jobs) : 0;
      {
        unsigned ji, shown = 0;
        for (ji = 0; ji < jc; ji++) {
          if (jobs[ji] && jobauth_job(&ja, JWN_OP_READ, jobs[ji]) == JWN_ALLOW)
            shown++;
        }
        http_printf(session->httpc, "step2 jesjob -> %s count=%u\r\n",
                    jobs ? "OK" : "NULL", shown);
      }
    }

    if (step >= 3 && jobs) {
      unsigned ji;
      for (ji = 0; ji < jc; ji++) {
        JESJOB *job = jobs[ji];
        if (!job || jobauth_job(&ja, JWN_OP_READ, job) != JWN_ALLOW)
          continue;
        http_printf(session->httpc, "step3 entry %u jobid=%-8.8s jesdd=%s\r\n",
                    ji, job ? (char *)job->jobid : "(null)",
                    (job && job->jesdd) ? "set" : "NULL");
      }
    }

    if (step >= 4 && jobs) {
      unsigned ji, di;
      for (ji = 0; ji < jc; ji++) {
        JESJOB *job = jobs[ji];
        unsigned dc;
        if (!job || !job->jesdd ||
            jobauth_job(&ja, JWN_OP_READ, job) != JWN_ALLOW)
          continue;
        dc = array_count(&job->jesdd);
        for (di = 0; di < dc; di++) {
          JESDD *dd = job->jesdd[di];
          if (!dd)
            continue;
          http_printf(session->httpc,
                      "step4 entry %u dd %u dsid=%u mttr=%u records=%u\r\n", ji,
                      di, dd->dsid, dd->mttr, dd->records);
        }
      }
    }

    if (step >= 5 && jobs) {
      unsigned ji, di;
      for (ji = 0; ji < jc; ji++) {
        JESJOB *job = jobs[ji];
        unsigned dc;
        if (!job || !job->jesdd ||
            jobauth_job(&ja, JWN_OP_READ, job) != JWN_ALLOW)
          continue;
        dc = array_count(&job->jesdd);
        for (di = 0; di < dc; di++) {
          JESDD *dd = job->jesdd[di];
          JESPRST st;
          int prc;
          if (!dd || !dd->mttr)
            continue;
          http_printf(session->httpc,
                      "----- jobid=%-8.8s dd=%-8.8s dsid=%u -----\r\n",
                      (char *)job->jobid, (char *)dd->ddname, dd->dsid);
          prc = jesprint(jes, job, dd->dsid, print_syslog_line, session, &st);
          http_printf(session->httpc,
                      "----- rc=%d reason=%s blocks=%u lines=%u mttr=%08X "
                      "records=%u -----\r\n",
                      prc, jespr_reason_name(st.reason), st.blocks, st.lines,
                      st.mttr, dd->records);
        }
      }
    }

    if (jobs)
      jesjobfr(&jobs);
    session_jesclose(session, &jes);

    rc = http_printf(session->httpc, "DONE step=%d\r\n", step);

    /* --- fn=mtt (master trace table = LIVE console data) ---------- */
    /* The real source for the console feature: clibmtt snapshots the
     * Master Trace Table (live WTOs + commands) -- no spin needed.     */
  } else if (strcmp(fn, "mtt") == 0) {
    char *stepv =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_STEP");
    int step = stepv ? atoi(stepv) : 3;
    CMTT *cmtt = NULL;
    MTENTRY **arr = NULL;
    unsigned n = 0, i;

    http_printf(session->httpc, "mtt probe step=%d START\r\n", step);

    if (step >= 1) {
      cmtt = cmtt_new();
      http_printf(session->httpc, "step1 cmtt_new -> %s\r\n",
                  cmtt ? "OK" : "NULL");
    }

    if (step >= 2 && cmtt) {
      arr = cmtt_get_array(cmtt);
      n = arr ? array_count(&arr) : 0;
      http_printf(session->httpc, "step2 get_array -> %s count=%u\r\n",
                  arr ? "OK" : "NULL", n);
    }

    if (step >= 3 && arr) {
      /* &hdr=1 prefixes each line with the MTENTRY header nobody had read:
       * mtentflg (FLGS SET BY CALLER) / mtenttag (IDENTIFIES CALLER) /
       * mtentimm (CALLER'S IMMEDIATE DATA), per IEEZB806. The question it
       * exists for is whether a command echo can be told from a WTO without
       * guessing at the text (#214). */
      char *hdrv =
          (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_HDR");
      int hdr = hdrv ? atoi(hdrv) : 0;

      for (i = 0; i < n; i++) {
        MTENTRY *e = arr[i];
        if (!e)
          continue;
        if (hdr) {
          const unsigned char *h = (const unsigned char *)e->mtenthdr;
          http_printf(session->httpc,
                      "%02X%02X %02X%02X %02X%02X%02X%02X %04d |", h[0], h[1],
                      h[2], h[3], h[4], h[5], h[6], h[7], (int)e->mtentlen);
        }
        http_printf(session->httpc, "%-*.*s\r\n", (int)e->mtentlen,
                    (int)e->mtentlen, e->mtentdat);
      }
    }

    if (cmtt)
      cmtt_free(&cmtt);

    rc = http_printf(session->httpc, "DONE step=%d\r\n", step);

    /* --- fn=cmd (round-trip: issue MVS command + find it in MTT) -- */
    /* Issues an operator command via SVC 34 (MGCR, like brexx R_console),
     * then polls the MTT until the echo shows up, and dumps the tail so
     * we can see the command + its responses.  Default 'D T' (harmless). */
  } else if (strcmp(fn, "cmd") == 0) {
    char *cmdtext =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_CMD");
    unsigned char cmdbuf[128];
    unsigned char *cmdp = cmdbuf;
    unsigned cmdlen, i, n = 0, from;
    int tries;
    CMTT *cmtt = NULL;
    MTENTRY **arr = NULL;

    if (!cmdtext)
      cmdtext = "D T";
    cmdlen = strlen(cmdtext);
    if (cmdlen > 100)
      cmdlen = 100;

    /* Same correlation lock the console API takes (#214): this is a second
     * SVC 34 caller in the same address space and under the same MTT source, so
     * an unbracketed echo here lands inside an open /restconsoles block. */
    if (console_lock_acquire(session) != 0) {
      rc = http_printf(session->httpc,
                       "cmd probe: console lock busy, not issuing\r\n");
      goto quit;
    }

    http_printf(session->httpc, "cmd probe: issuing '%s' via SVC 34 (MGCR)\r\n",
                cmdtext);

    /* build SVC 34 command buffer (IEECDCM dcminlgn/mcsfl/dcminput) */
    memset(cmdbuf, 0, sizeof(cmdbuf));
    cmdbuf[1] = 104;
    memset(&cmdbuf[4], ' ', 124);
    memcpy(&cmdbuf[4], cmdtext, cmdlen);

    if (identity_enter(session) != 0) {
      console_lock_release(session);
      rc = http_printf(session->httpc, "cmd probe: not issued\r\n");
      goto quit;
    }

    /* issue: supervisor/key0 -> SVC 34 -> back to problem/key8 */
    __asm__("MODESET MODE=SUP,KEY=ZERO");
    __asm__ volatile("  L   1,%0\n"
                     "  SLR 0,0\n"
                     "  SVC 34"
                     :
                     : "m"(cmdp)
                     : "0", "1", "14", "15");
    __asm__("MODESET MODE=PROB,KEY=NZERO");
    identity_leave(session);

    /* poll the MTT until our command echo appears (each cmtt_new()
     * re-snapshots and gives the responses time to land) */
    for (tries = 0; tries < 15; tries++) {
      int hit = 0;
      if (cmtt)
        cmtt_free(&cmtt);
      cmtt = cmtt_new();
      arr = cmtt ? cmtt_get_array(cmtt) : NULL;
      n = arr ? array_count(&arr) : 0;
      for (i = (n > 40 ? n - 40 : 0); i < n; i++) {
        MTENTRY *e = arr[i];
        char tmp[128];
        int len = e ? (int)e->mtentlen : 0;
        if (!e)
          continue;
        if (len > 127)
          len = 127;
        memcpy(tmp, e->mtentdat, len);
        tmp[len] = '\0';
        if (strstr(tmp, cmdtext)) {
          hit = 1;
          break;
        }
      }
      if (hit)
        break;
    }

    http_printf(session->httpc, "MTT count=%u after %d poll(s), tail:\r\n", n,
                tries + 1);
    from = (n > 50) ? n - 50 : 0;
    for (i = from; i < n; i++) {
      MTENTRY *e = arr[i];
      if (!e)
        continue;
      http_printf(session->httpc, "%-*.*s\r\n", (int)e->mtentlen,
                  (int)e->mtentlen, e->mtentdat);
    }

    if (cmtt)
      cmtt_free(&cmtt);

    console_lock_release(session);

    rc = http_printf(session->httpc, "DONE\r\n");

    /* --- fn=version (deployed build marker) ----------------------- */
    /* MBT_COMMIT is the short HEAD the module was built from, with "-dirty"
     * when a tracked file differed from it -- so a deploy check that expects
     * the plain hash also catches a build from a modified tree. */
  } else if (strcmp(fn, "version") == 0) {
    rc = http_printf(
        session->httpc,
        "{ \"fn\": \"version\", \"version\": \"%s\", \"build\": \"%s\" }\n",
        MBT_VERSION, MBT_COMMIT);

    /* --- fn=userid (diagnose http_get_userid() vs. direct ACEE decode) */
    /* Cross-checks httpd's HTTPX http_get_userid() export against a manual
     * ACEE decode -- the same length-prefixed aceeuser field ussapi.c
     * already reads successfully for UFS ownership -- to isolate the
     * garbage-userid behavior seen from http_get_userid() during #164
     * job-submission testing. No secrets here: just a userid either way. */
  } else if (strcmp(fn, "userid") == 0) {
    ACEE *acee = http_get_acee(session->httpc);
    UCHAR buf[64] = {0};
    UCHAR *ret;
    char direct[9] = {0};
    char hex[64 * 2 + 1] = {0};
    unsigned i;

    ret = http_get_userid(session->httpc, buf, sizeof(buf));

    if (acee) {
      unsigned char ulen = (unsigned char)acee->aceeuser[0];
      if (ulen > 8)
        ulen = 8;
      memcpy(direct, acee->aceeuser + 1, ulen);
    }

    for (i = 0; i < sizeof(buf); i++) {
      sprintf(&hex[i * 2], "%02X", buf[i]);
    }

    rc = http_printf(
        session->httpc,
        "{ \"fn\": \"userid\", \"acee\": \"%s\","
        " \"direct_from_acee\": \"%s\","
        " \"http_get_userid_ret\": \"%s\", \"strlen\": %d,"
        " \"hex\": \"%s\" }\n",
        acee ? "non-null" : "NULL", direct, ret ? "non-null" : "NULL",
        (int)strlen((char *)buf), hex);

    /* --- fn=token (does httpd mint a session token for every request?) */
    /* C1 of #324: the reference z/OSMF hands out its LtpaToken2 on ANY
     * Basic-authenticated request, not only at the login endpoint. Whether
     * mvsMF can do the same depends on something authapi.c only documents:
     * http_get_token() is said to return "the resulting session token" from
     * httpd's credential resolution, which happens before every CGI dispatch.
     * If that holds outside /zosmf/services/authenticate, C1 is a local
     * change; if it does not, it needs httpd.
     *
     * The token itself is a live session ticket and is NEVER printed -- this
     * endpoint lands in logs and terminal scrollback. Only its length, plus
     * how the caller authenticated, so the three cases (Basic / cookie only /
     * neither) can be told apart. */
  } else if (strcmp(fn, "token") == 0) {
    UCHAR token[64] = {0};
    int toklen = http_get_token(session->httpc, token, sizeof(token));
    const char *authz =
        (const char *)http_get_env(session->httpc,
                                   (const UCHAR *)"HTTP_Authorization");
    const char *cookie =
        (const char *)http_get_env(session->httpc,
                                   (const UCHAR *)"HTTP_Cookie");

    rc = http_printf(
        session->httpc,
        "{ \"fn\": \"token\", \"toklen\": %d, \"have_token\": %s,"
        " \"sent_authorization\": %s, \"sent_cookie\": %s,"
        " \"note\": \"token value withheld on purpose\" }\n",
        toklen, toklen > 0 ? "true" : "false",
        authz ? "true" : "false", cookie ? "true" : "false");

    /* --- fn=env (what environment did this CGI load?) -------------- */
    /* httpd and the CGI do NOT share an environment, despite what this
     * comment claimed until #343.  Every LINK builds its own CLIBGRT with
     * its own empty env array (it has to: grtapp2 holds the per-request
     * HTTPC), and cgistart.c then runs loadenv("dd:SYSENV") into it -- so
     * what the CGI sees comes from re-reading the DD on this very request,
     * not from httpd's copy.  What the two share is the address space's DD,
     * which is why the member must stay allocated for the life of the STC
     * and why FREE=CLOSE on it leaves every CGI with an empty environment.
     *
     * That makes this function the direct read-out of that per-request load:
     * an empty list means the DD or member was not there when this request
     * ran; names present means loadenv() found and parsed it.
     *
     * Names are always safe to show; values are not (the environment is the
     * server operator's, not the caller's), so only MVSMF_* values are
     * printed -- those are our own test flags and carry no secrets.
     *
     * Read grt->grtenv, which is where the environment actually lives. The
     * __envvar/__envsiz pair exported by clibenv.h is a legacy symbol that
     * stays 0 (libc370 @@envvar.c), so reading it reports an empty
     * environment no matter what is loaded -- a false negative that reads
     * exactly like "the CGI does not see httpd's environment". getenv()
     * resolves through __findenv() -> __grtget()->grtenv (@@finden.c:18), so
     * walking that array answers the same question getenv() does. */
  } else if (strcmp(fn, "env") == 0) {
    CLIBGRT *grt = __grtget();
    unsigned count = (grt && grt->grtenv) ? arraycount(&grt->grtenv) : 0;
    unsigned i;
    int shown = 0;

    rc = http_printf(session->httpc,
                     "{ \"fn\": \"env\", \"grt\": \"%s\","
                     " \"grtenv\": \"%s\", \"count\": %u, \"items\": [",
                     grt ? "non-null" : "NULL",
                     (grt && grt->grtenv) ? "non-null" : "NULL", count);
    if (rc < 0)
      goto quit;

    for (i = 0; i < count; i++) {
      __ENVVAR *ev = (__ENVVAR *)grt->grtenv[i];
      const char *name;

      if (!ev || !ev->name)
        continue;
      name = ev->name;

      if (strncmp(name, "MVSMF_", 6) == 0) {
        rc = http_printf(session->httpc,
                         "%s{ \"name\": \"%s\", \"value\": \"%s\" }",
                         shown ? ", " : " ", name, ev->value ? ev->value : "");
      } else {
        rc = http_printf(session->httpc, "%s{ \"name\": \"%s\" }",
                         shown ? ", " : " ", name);
      }
      if (rc < 0)
        goto quit;
      shown++;
    }

    rc = http_printf(session->httpc, " ] }\n");

    /* --- fn=storage (free storage sample, issue #287) -------------- */
  } else if (strcmp(fn, "storage") == 0) {
    char *spv = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_SP");
    char *totalv =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_TOTAL");
    int spn = spv ? atoi(spv) : 0;
    unsigned sp = (unsigned)spn;
    int want_total = totalv && (totalv[0] == '1' || totalv[0] == 'y' ||
                                totalv[0] == 'Y');
    /* There used to be an &hold=<seconds> here: it kept the largest block
     * allocated for up to ten seconds so a concurrent request had to build
     * its C stack in what remained, which is how both halves of the #287
     * fragmentation claim were proven live.  It is gone with #343.  Unlike
     * every other function on this endpoint it degraded OTHER requests, and
     * what it was built to establish is established -- #287 is closed and
     * its cause fixed (mvslovers/libc370#115 and __stklen).  Reinstate it
     * from the history if an investigation ever needs it again. */
    if (spn < 0 || spn > 127) {
      rc = http_printf(session->httpc,
                       "{ \"fn\": \"storage\", \"error\": \"sp must be 0..127;"
                       " subpools above 127 need supervisor state\" }\n");
    } else {
      unsigned largest;
      unsigned sizes[STG_SIZES_MAX];
      unsigned total = 0;
      int probes = 0, free_errors = 0;
      int nblocks = 0, nsizes = 0, truncated = 0;
      char largest_at[16] = "";
      char stack_at[16] = "";
      void *p;
      int i;

      /* This request's own stack: where in the region the current LINK
       * landed, and hence which end of it the 262 K came out of. */
      sprintf(stack_at, "0x%06X", (unsigned)(unsigned long)&probes);

      largest = stg_largest(sp, STG_MAX + STG_GRAN, &probes, &free_errors);
      if (largest) {
        p = stg_getmain(largest, sp);
        if (p) {
          sprintf(largest_at, "0x%06X", (unsigned)(unsigned long)p);
          if (stg_freemain(p, largest, sp) != 0)
            free_errors++;
        }
      }

      if (want_total)
        stg_comb(sp, sizes, STG_SIZES_MAX, &nsizes, &total, &nblocks,
                 &truncated, &probes, &free_errors);

      rc = http_printf(session->httpc,
                       "{ \"fn\": \"storage\", \"sp\": %u, \"largest\": %u,"
                       " \"largest_at\": \"%s\", \"link_stack\": %u,"
                       " \"granularity\": %u, \"stack_at\": \"%s\"",
                       sp, largest, largest_at, stg_link_stack(), STG_GRAN,
                       stack_at);
      if (rc < 0)
        goto quit;

      if (want_total) {
        rc = http_printf(session->httpc,
                         ", \"total\": %u, \"blocks\": %d,"
                         " \"truncated\": %s, \"sizes\": [",
                         total, nblocks, truncated ? "true" : "false");
        if (rc < 0)
          goto quit;

        for (i = 0; i < nsizes; i++) {
          rc = http_printf(session->httpc, "%s%u", i > 0 ? ", " : "",
                           sizes[i]);
          if (rc < 0)
            goto quit;
        }

        rc = http_printf(session->httpc, "]");
        if (rc < 0)
          goto quit;
      }

      rc = http_printf(session->httpc, ", \"probes\": %d, \"free_errors\": %d"
                                       " }\n",
                       probes, free_errors);
    }

    /* --- fn=job (raw JCT termination bits, issue #305) -------------- */
    /* A job that fails allocation is reported "CC 0000": the step never ran,
     * so no condition code was ever set, and the converter RC is 0 because
     * the JCL passed conversion.  What MVS reports as IEF453I JOB FAILED
     * lives in JCTJTFLG, which process_job() reads only for JESJOB_ABD.
     * This dumps the raw bytes so the discriminator can be chosen from a
     * measurement instead of from the header comment.  Read-only. */
  } else if (strcmp(fn, "job") == 0) {
    char *jn = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_JOBNAME");
    JES *jes = NULL;
    JESJOB **jobs = NULL;
    unsigned jc = 0;
    unsigned ji, shown = 0;
    int first = 1;
    JOBAUTH ja;

    if (!jn || !*jn) {
      rc = http_printf(session->httpc,
                       "{ \"fn\": \"job\", \"error\": \"jobname= required\" }\n");
      goto quit;
    }

    jes = user_jesopen(session);
    if (!jes) {
      rc = http_printf(session->httpc,
                       "{ \"fn\": \"job\", \"error\": \"jesopen failed\" }\n");
      goto quit;
    }
    session_register_jes(session, jes);

    jobauth_init(session, &ja);
    jobs = jesjob(jes, jn, FILTER_JOBNAME, 0);
    jc = jobs ? array_count(&jobs) : 0;
    for (ji = 0; ji < jc; ji++) {
      if (jobs[ji] && jobauth_job(&ja, JWN_OP_READ, jobs[ji]) == JWN_ALLOW)
        shown++;
    }

    if ((rc = http_printf(session->httpc,
                          "{ \"fn\": \"job\", \"jobname\": \"%s\","
                          " \"count\": %u, \"items\": [\n", jn, shown)) < 0)
      goto quit_job;

    for (ji = 0; ji < jc; ji++) {
      JESJOB *job = jobs[ji];
      unsigned comp;
      unsigned hi, abend, maxcc;
      unsigned char jtflg;
      char retcode[16];

      if (!job || jobauth_job(&ja, JWN_OP_READ, job) != JWN_ALLOW)
        continue;

      comp  = job->completion;
      hi    = (comp >> 24) & 0xFF;
      abend = (comp >> 12) & 0xFFF;
      maxcc =  comp        & 0xFFF;
      jtflg = job->jtflg;

      /* mirrors process_job() in jobsapi.c -- keep the two in step */
      if (!(job->q_type & (_OUTPUT | _HARDCPY))) {
        snprintf(retcode, sizeof(retcode), "%s", "(null)");
      } else if (hi == 0x77) {
        if (abend)
          snprintf(retcode, sizeof(retcode), "ABEND S%03X", abend);
        else if ((jtflg & JESJOB_ABD) && maxcc)
          snprintf(retcode, sizeof(retcode), "ABEND U%04d", maxcc);
        else if (jtflg == JESJOB_JF)
          snprintf(retcode, sizeof(retcode), "%s", "JCL ERROR");
        else
          snprintf(retcode, sizeof(retcode), "CC %04d", maxcc);
      } else if (comp == 4 || comp == 8 || comp == 36) {
        snprintf(retcode, sizeof(retcode), "%s", "JCL ERROR");
      } else if (jtflg == JESJOB_JF) {
        snprintf(retcode, sizeof(retcode), "%s", "JCL ERROR");
      } else {
        snprintf(retcode, sizeof(retcode), "%s", "(null)");
      }

      if ((rc = http_printf(session->httpc,
              "%s  { \"jobid\": \"%-8.8s\", \"q_type\": \"%02X\","
              " \"q_flag1\": \"%02X\", \"q_flag2\": \"%02X\","
              " \"completion\": \"%08X\", \"comp_hi\": \"%02X\","
              " \"abend\": %u, \"maxcc\": %u,"
              " \"jtflg\": \"%02X\", \"JF\": %s, \"CF\": %s, \"ABD\": %s,"
              " \"retcode\": \"%s\" }\n",
              first ? " " : " ,",
              (char *)job->jobid,
              (unsigned)job->q_type, (unsigned)job->q_flag1,
              (unsigned)job->q_flag2, comp, hi, abend, maxcc,
              (unsigned)jtflg,
              (jtflg & JESJOB_JF)  ? "true" : "false",
              (jtflg & JESJOB_CF)  ? "true" : "false",
              (jtflg & JESJOB_ABD) ? "true" : "false",
              retcode)) < 0)
        goto quit_job;

      first = 0;
    }

    rc = http_printf(session->httpc, " ] }\n");

  quit_job:
    if (jobs)
      jesjobfr(&jobs);
    session_jesclose(session, &jes);
    if (rc < 0)
      goto quit;

    /* --- fn=spool (raw spool block dump, issue #314) ---------------- */
    /* JESJCLIN holds records that are not card images: JES2 writes a pointer
     * record behind every in-stream DD * card, and the PDDB record count does
     * not include them.  Nothing of that is visible through the jobs API --
     * jesprint() hands out the record DATA only, already blank-trimmed, and
     * esc_print()'s TR has folded every byte below 0x40 to a blank by the time
     * it reaches the wire.  So the record header (len/flags/len2) and the
     * binary fields of the pointer cannot be read from a response at all.
     *
     * This dumps the raw block chain of one dsid, header bytes included.
     * Read-only: spool_read() is the same BDAM read jesprint() walks with, and
     * nothing here writes to the spool or the checkpoint. */
  } else if (strcmp(fn, "spool") == 0) {
    char *jn = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_JOBNAME");
    char *ji = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_JOBID");
    char *dsv = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_DSID");
    char *bkv = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_MAXBLK");
    char *lnv = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_LEN");
    unsigned dsid = dsv ? (unsigned)atoi(dsv) : 1;
    unsigned maxblk = bkv ? (unsigned)atoi(bkv) : 4;
    unsigned want = lnv ? (unsigned)atoi(lnv) : 1024;
    JES *jes = NULL;
    JESJOB **jobs = NULL;
    JESJOB *job = NULL;
    JESDD *dd = NULL;
    unsigned char *buf = NULL;
    unsigned bufsize = 0;
    unsigned mttr = 0;
    unsigned nblk = 0;
    unsigned count = 0;
    unsigned ii;
    int first = 1;
    JOBAUTH ja;

    if (!jn || !*jn || !ji || !*ji) {
      rc = http_printf(session->httpc, "{ \"fn\": \"spool\","
                                       " \"error\": \"jobname= and jobid= required\" }\n");
      goto quit;
    }

    /* the chain is followed from the block just read, so it is bounded here
     * as well as by jesprint()'s own JESPR_MAXBLK -- this probe reads a chain
     * that may be exactly what is malformed */
    if (maxblk < 1)
      maxblk = 1;
    if (maxblk > 16)
      maxblk = 16;

    jes = user_jesopen(session);
    if (!jes) {
      rc = http_printf(session->httpc, "{ \"fn\": \"spool\","
                                       " \"error\": \"jesopen failed\" }\n");
      goto quit;
    }
    session_register_jes(session, jes);

    if (!jes->cp || !jes->js || !jes->js[0]) {
      rc = http_printf(session->httpc, "{ \"fn\": \"spool\","
                                       " \"error\": \"no checkpoint or spool handle\" }\n");
      goto quit_spool;
    }
    bufsize = jes->cp->hct._BUFSIZE;

    /* dd=1: without the DD list there is no PDDB to take the first MTTR
     * from, and every dsid looks absent. */
    jobauth_init(session, &ja);
    jobs = jesjob(jes, jn, FILTER_JOBNAME, 1);
    count = jobs ? array_count(&jobs) : 0;
    for (ii = 0; ii < count; ii++) {
      if (jobs[ii] && strcmp((char *)jobs[ii]->jobid, ji) == 0 &&
          jobauth_job(&ja, JWN_OP_READ, jobs[ii]) == JWN_ALLOW) {
        job = jobs[ii];
        break;
      }
    }
    if (!job) {
      rc = http_printf(session->httpc, "{ \"fn\": \"spool\", \"jobname\": \"%s\","
                                       " \"jobid\": \"%s\", \"error\": \"job not found\" }\n",
                       jn, ji);
      goto quit_spool;
    }

    count = array_count(&job->jesdd);
    for (ii = 0; ii < count; ii++) {
      if (job->jesdd[ii] && job->jesdd[ii]->dsid == dsid) {
        dd = job->jesdd[ii];
        break;
      }
    }
    if (!dd) {
      rc = http_printf(session->httpc, "{ \"fn\": \"spool\", \"jobname\": \"%s\","
                                       " \"jobid\": \"%s\", \"dsid\": %u,"
                                       " \"error\": \"no such dsid\" }\n",
                       jn, ji, dsid);
      goto quit_spool;
    }

    if (!bufsize || bufsize > 32768) {
      rc = http_printf(session->httpc, "{ \"fn\": \"spool\","
                                       " \"error\": \"implausible BUFSIZE %u\" }\n",
                       bufsize);
      goto quit_spool;
    }
    if (want > bufsize)
      want = bufsize;

    buf = (unsigned char *)malloc(bufsize);
    if (!buf) {
      wtof(MSG_STORAGE_FAILED, ALLOC_SPOOL_BLOCK);
      rc = http_printf(session->httpc, "{ \"fn\": \"spool\","
                                       " \"error\": \"out of storage\" }\n");
      goto quit_spool;
    }

    if ((rc = http_printf(session->httpc,
                          "{ \"fn\": \"spool\", \"jobname\": \"%s\", \"jobid\": \"%s\","
                          " \"jobkey\": \"%08X\", \"bufsize\": %u, \"dumped\": %u,\n"
                          "  \"dd\": { \"ddname\": \"%s\", \"dsid\": %u, \"recfm\": \"%02X\","
                          " \"lrecl\": %u, \"records\": %u, \"mttr\": \"%08X\","
                          " \"flag\": \"%02X\" },\n"
                          "  \"blocks\": [\n",
                          jn, ji, job->jobkey, bufsize, want,
                          (char *)dd->ddname, dd->dsid, (unsigned)dd->recfm,
                          (unsigned)dd->lrecl, dd->records, dd->mttr,
                          (unsigned)dd->flag)) < 0)
      goto quit_spool;

    for (mttr = dd->mttr; mttr && nblk < maxblk;) {
      unsigned next;
      unsigned jobkey;
      unsigned bdsid;
      unsigned off;

      if (spool_read(jes->js[0], mttr, buf, bufsize)) {
        rc = http_printf(session->httpc, "%s { \"mttr\": \"%08X\","
                                         " \"error\": \"spool_read failed\" }\n",
                         first ? " " : " ,", mttr);
        break;
      }

      /* PRBLOCK: next(4) jobkey(4) dsid(2), records start at offset 10 */
      next = *(unsigned *)buf;
      jobkey = *(unsigned *)(buf + 4);
      bdsid = *(unsigned short *)(buf + 8);

      if ((rc = http_printf(session->httpc,
                            "%s { \"mttr\": \"%08X\", \"next\": \"%08X\","
                            " \"jobkey\": \"%08X\", \"dsid\": %u, \"hex\": \"",
                            first ? " " : " ,", mttr, next, jobkey, bdsid)) < 0)
        goto quit_spool;

      for (off = 0; off < want; off += 32) {
        char hex[65];
        unsigned n = (want - off) < 32 ? (want - off) : 32;
        unsigned k;

        for (k = 0; k < n; k++) {
          sprintf(hex + (k * 2), "%02X", (unsigned)buf[off + k]);
        }
        hex[n * 2] = '\0';

        if ((rc = http_printf(session->httpc, "%s", hex)) < 0)
          goto quit_spool;
      }

      if ((rc = http_printf(session->httpc, "\" }\n")) < 0)
        goto quit_spool;

      first = 0;
      nblk++;

      if (next == mttr) /* a block chaining to itself would spin forever */
        break;
      mttr = next;
    }

    rc = http_printf(session->httpc, "  ], \"blocks_read\": %u }\n", nblk);

  quit_spool:
    if (buf)
      free(buf);
    if (jobs)
      jesjobfr(&jobs);
    session_jesclose(session, &jes);
    if (rc < 0)
      goto quit;

    /* --- fn=intrdr (internal-reader open/close cycles, issue #294) -- */
  } else if (strcmp(fn, "intrdr") == 0) {
    /* Bisect for mvslovers/libc370#115: a job submit permanently costs the
     * address space one 4 K page (mvslovers/httpd#195).  This runs only the
     * open/close half -- jesiropn() dynallocs a fresh INTRDR SYSOUT DD and
     * opens the JES2 ACB, jesircls() ENDREQs and closes it -- and never
     * writes a record, so JES2 discards the input and no job is created.
     *
     * Deliberately NO storage measurement in here: sample from outside with
     * fn=storage&total=1 around this call, so the request-subpool reclaim
     * (#175) runs between the cycles and the measurement -- the same
     * conditions under which the submit page was shown to survive.
     *
     * An open failure stops the loop: every further cycle would fail the
     * same way, and each attempt costs a dynalloc.  A close rc is counted
     * but stops nothing -- jesircls() releases the handle regardless. */
    char *nv = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_N");
    int want = nv ? atoi(nv) : 1;
    int ok = 0;
    int open_rc = 0;
    int close_errors = 0;
    int first_close_rc = 0;
    int i;

    if (want < 1)
      want = 1;
    if (want > 25)
      want = 25;

    for (i = 0; i < want; i++) {
      VSFILE *ir = NULL;
      int crc;

      open_rc = user_jesiropn(session, &ir);
      if (open_rc || !ir) {
        if (!open_rc)
          open_rc = -1; /* NULL handle with rc 0: report it as a failure */
        break;
      }

      crc = jesircls(ir);
      if (crc) {
        close_errors++;
        if (!first_close_rc)
          first_close_rc = crc;
      }
      ok++;
    }

    rc = http_printf(session->httpc,
                     "{ \"fn\": \"intrdr\", \"cycles\": %d, \"ok\": %d,"
                     " \"open_rc\": %d, \"close_errors\": %d,"
                     " \"first_close_rc\": %d }\n",
                     want, ok, open_rc, close_errors, first_close_rc);

    /* --- fn=checkauth (issue #228) --------------------------------- */
    /* First CGI consumer of httpd's http_check_auth() vector entry, and the
     * measurement tool for #228's attribute column. It exists before any
     * handler is gated, for two reasons that both fail late otherwise.
     *
     * The vector resolves into the RUNNING httpd (httpx is
     * http_get_httpx(session->httpd)), so a live build older than the entry
     * makes the macro dereference past what the server actually filled. That
     * is an abend, not a link error, and `mbt deps` cannot see it -- the same
     * shape as the httpstat() lesson.
     *
     * And the attribute a given operation needs is a claim about what RAKF
     * enforces, not about what this code intends. RAKF is not RACF and is not
     * in the mvslovers org; measuring what it answers beats proposing a table.
     *
     * &via=raw (the default) calls libc370's racf_auth() directly -- no vector,
     * so it cannot be taken down by the half being verified -- and shows the
     * UNNORMALIZED SAF rc, the only way to see rc 4 ("no profile covers this")
     * as distinct from rc 0. &via=vector adds the httpd call; &via=both runs
     * raw first so its answer is already on the wire if the vector call dies.
     *
     * Read-only: RACHECK answers a question, it changes nothing. A denial does
     * write the security log entry RAKF writes for any refusal.
     */
  } else if (strcmp(fn, "checkauth") == 0) {
    char *dsn =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_DSN");
    char *cls =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_CLASS");
    char *attrname =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_ATTR");
    char *via =
        (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_VIA");
    ACEE *acee = http_get_acee(session->httpc);
    int attr = RACF_ATTR_READ;
    int raw_rc = PROBE_NOT_RUN;
    int vec_rc = PROBE_NOT_RUN;

    if (!dsn)
      dsn = "SYS1.PARMLIB";
    if (!cls)
      cls = "DATASET";
    if (!via)
      via = "raw";
    if (!attrname)
      attrname = "read";

    /* An unknown &attr= must not silently mean READ: racf_auth() maps an
     * invalid value to ALTER, so a typo would measure the strictest attribute
     * while the reply claimed the one that was asked for. */
    if (strcmp(attrname, "read") == 0) {
      attr = RACF_ATTR_READ;
    } else if (strcmp(attrname, "update") == 0) {
      attr = RACF_ATTR_UPDATE;
    } else if (strcmp(attrname, "control") == 0) {
      attr = RACF_ATTR_CONTROL;
    } else if (strcmp(attrname, "alter") == 0) {
      attr = RACF_ATTR_ALTER;
    } else {
      attr = PROBE_BAD_ATTR;
    }

    if (attr != PROBE_BAD_ATTR) {
      if (strcmp(via, "raw") == 0 || strcmp(via, "both") == 0) {
        raw_rc = acee ? racf_auth(acee, cls, dsn, attr) : PROBE_NO_ACEE;
      }
      if (strcmp(via, "vector") == 0 || strcmp(via, "both") == 0) {
        vec_rc = http_check_auth(session->httpc, cls, dsn, attr);
      }
    }

    rc = http_printf(session->httpc,
                     "{ \"fn\": \"checkauth\", \"class\": \"%s\","
                     " \"resource\": \"%s\", \"attr\": \"%s\","
                     " \"attr_value\": %d, \"via\": \"%s\","
                     " \"acee\": \"%s\","
                     " \"racf_auth_rc\": %d, \"http_check_auth_rc\": %d }\n",
                     cls, dsn, attrname, attr, via,
                     acee ? "non-null" : "NULL", raw_rc, vec_rc);

    /* --- fn=textsum (is the loaded MVSMF still what was linked? #425) */
    /* One FNV-1a sum per TEXTSUM_BLOCK of the module, plus the load point.
     * Two samples of one build at one load point must agree block for
     * block; a block that does not was written to.  Only at one load point:
     * relocated address constants make every block that holds one differ
     * between two loads.  A different load point or CDE address proves a
     * reload; the same ones do not prove the same copy: MVS deletes the
     * module whenever its use count drops to 0 (measured, #425), and the
     * next LINK usually gets the same free block and CDE cell.  A damaged
     * copy survives only while requests overlap.
     * The last block is shorter when the module length is not a multiple
     * of the block. */
  } else if (strcmp(fn, "textsum") == 0) {
    unsigned start, len, entry, cdeaddr, use, off;

    if (text_extent(&start, &len, &entry, &cdeaddr, &use) != 0) {
      rc = http_printf(session->httpc,
                       "{ \"fn\": \"textsum\", \"error\": \"no CDE for this"
                       " copy of MVSMF\" }\n");
      goto quit;
    }
    rc = http_printf(session->httpc,
                     "{ \"fn\": \"textsum\", \"build\": \"%s\","
                     " \"load\": \"0x%06X\", \"len\": %u,"
                     " \"entry\": \"0x%06X\", \"cde\": \"0x%06X\","
                     " \"use\": %u, \"block\": %u, \"sums\": [",
                     MBT_COMMIT, start, len, entry, cdeaddr, use,
                     TEXTSUM_BLOCK);
    if (rc < 0)
      goto quit;
    for (off = 0; off < len; off += TEXTSUM_BLOCK) {
      unsigned n = len - off < TEXTSUM_BLOCK ? len - off : TEXTSUM_BLOCK;

      rc = http_printf(session->httpc, "%s\"%08X\"", off ? ", " : "",
                       text_sum((const unsigned char *)(start + off), n));
      if (rc < 0)
        goto quit;
    }
    rc = http_printf(session->httpc, " ] }\n");

    /* --- fn=textdump&off=HEX&len=N (bytes of the loaded MVSMF, #425) -- */
    /* off is relative to the load point, as fn=textsum's blocks are, and
     * so is the link map's module offset.  From an MVSMF913I EP+X'n':
     * off = (entry - load, file370's entry=) + n.  len is at most
     * TEXTDUMP_MAX.  Only inside MVSMF's own extent (see text_extent),
     * read under try() so a fault costs this answer only. */
  } else if (strcmp(fn, "textdump") == 0) {
    char *offv = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_OFF");
    char *lenv = (char *)http_get_env(session->httpc, (const UCHAR *)"QUERY_LEN");
    unsigned start, mlen, entry, cdeaddr, use, i;
    char *end = NULL;
    unsigned off = offv ? (unsigned)strtoul(offv, &end, 16) : 0;
    unsigned n = lenv ? (unsigned)atoi(lenv) : 64;
    int badoff = offv && (end == offv || *end != '\0');
    unsigned char buf[TEXTDUMP_MAX];
    struct text_copy tc;

    if (text_extent(&start, &mlen, &entry, &cdeaddr, &use) != 0) {
      rc = http_printf(session->httpc,
                       "{ \"fn\": \"textdump\", \"error\": \"no CDE for this"
                       " copy of MVSMF\" }\n");
      goto quit;
    }
    /* a non-hex off must not quietly dump offset 0 */
    if (badoff || n == 0 || n > TEXTDUMP_MAX || off >= mlen ||
        n > mlen - off) {
      rc = http_printf(session->httpc,
                       "{ \"fn\": \"textdump\", \"error\": \"off (hex) and"
                       " len (1..%u) must lie inside the module, length %u\" }\n",
                       TEXTDUMP_MAX, mlen);
      goto quit;
    }
    tc.from = (const unsigned char *)(start + off);
    tc.to = buf;
    tc.len = n;
    if (try(text_copy_thunk, &tc) != 0) {
      rc = http_printf(session->httpc,
                       "{ \"fn\": \"textdump\", \"error\": \"read abended,"
                       " %06X\" }\n", tryrc());
      goto quit;
    }
    rc = http_printf(session->httpc,
                     "{ \"fn\": \"textdump\", \"build\": \"%s\","
                     " \"load\": \"0x%06X\", \"off\": \"0x%06X\","
                     " \"len\": %u, \"hex\": \"",
                     MBT_COMMIT, start, off, n);
    if (rc < 0)
      goto quit;
    for (i = 0; i < n; i++) {
      rc = http_printf(session->httpc, "%02X", buf[i]);
      if (rc < 0)
        goto quit;
    }
    rc = http_printf(session->httpc, "\" }\n");

    /* --- fn=help (default) ---------------------------------------- */
  } else {
    rc = http_printf(
        session->httpc,
        "{ \"fn\": \"help\", \"usage\": ["
        " \"?fn=version             (deployed version + git build id)\","
        " \"?fn=listds&level=HLQ&filter=HLQ.X*\","
        " \"?fn=locate&dsn=SYS1.MACLIB\","
        " \"?fn=dscb&dsn=DS        (format-1 DSCB space fields incl. secondary)\","
        " \"?fn=syslog&step=0..5  (JES2 spool SYSLOG probe)\","
        " \"?fn=mtt&step=1..3     (Master Trace Table dump)\","
        " \"?fn=cmd&cmd=D+T       (issue MVS command via SVC34, find in MTT)\","
        " \"?fn=storage&sp=0&total=0|1 (free storage sample; total=1 briefly holds all of it)\","
        " \"?fn=intrdr&n=1..25      (internal-reader open/close cycles, no records; libc370#115 bisect)\","
        " \"?fn=job&jobname=NAME    (raw JCT completion + JCTJTFLG bits per job; mvsmf#305)\","
        " \"?fn=spool&jobname=NAME&jobid=JOBnnnnn&dsid=1&maxblk=4&len=1024"
        " (raw spool block dump incl. record headers; mvsmf#314)\","
        " \"?fn=userid              (http_get_userid() vs. direct ACEE decode)\","
        " \"?fn=token               (session token length; value withheld)\","
        " \"?fn=checkauth&dsn=DS&attr=read|update|control|alter&via=raw|vector|both  (RACHECK probe; mvsmf#228)\","
        " \"?fn=textsum             (load point + FNV-1a per 4K block of the loaded MVSMF; mvsmf#425)\","
        " \"?fn=textdump&off=HEX&len=1..256 (bytes of the loaded MVSMF, off from the load point = entry-load + MVSMF913I EP offset; mvsmf#425)\","
        " \"?fn=abend               (force S0C1 -> ESTAE recovery test)\","
        " \"?fn=abendbody           (200 and five lines, then S0C1 -> broken response)\","
        " \"?fn=denyopen&dsn=DS      (open without authorizing -> S913 -> denial recovery)\""
        " ] }\n");
  }

quit:
  return rc;
}

int testWildcardHandler(Session *session) {
  int rc = 0;
  char *filepath = NULL;

  if (console_authorize(session) != 0)
    return -1;

  filepath =
      (char *)http_get_env(session->httpc, (const UCHAR *)"HTTP_filepath");
  if (!filepath)
    filepath = "(null)";

  session->headers_sent = 1;
  if ((rc = http_resp(session->httpc, 200)) < 0)
    goto quit2;
  if ((rc = http_printf(session->httpc,
                        "Content-Type: application/json\r\n")) < 0)
    goto quit2;
  /* separate call -- see the note at the dispatcher above (#355) */
  if ((rc = http_printf(session->httpc, "\r\n")) < 0)
    goto quit2;

  rc = http_printf(session->httpc,
                   "{ \"handler\": \"testWildcard\", \"filepath\": \"%s\" }\n",
                   filepath);

quit2:
  return rc;
}
