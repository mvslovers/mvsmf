#ifndef JOBREPLY_H
#define JOBREPLY_H

#include <stddef.h>

#include "json.h"

/**
 * @file jobreply.h
 * @brief What to answer once a job has been looked up for its status.
 *
 * A job submit builds its answer from a second look at the job on the spool.
 * That look can come back empty although JES2 took the job: a short job with a
 * printed MSGCLASS may be ended, printed and purged before it is asked for
 * (#625). Answering 404 then invites the client to submit the job again, so a
 * submit answers with what it already knows. A status request for a job that
 * cannot be found stays 404.
 *
 * This file and jobreply.c are free of MVS headers so a host unit test can
 * link them (test/host/tstjrply.c).
 */

#define JOBREPLY_STATUS		0	/* the job was found: report it       */
#define JOBREPLY_ACCEPTED	1	/* submitted, but not on the spool    */
#define JOBREPLY_NOT_FOUND	2	/* 404                                */

/* found: the lookup returned the job. submitted: the caller has just submitted
   it. jobid: what JES2 returned for the submit, or the id that was asked for.
   Without a job id there is nothing to confirm, so that stays NOT_FOUND. */
int jobreply_kind(int found, int submitted, const char *jobid)
	asm("JBR0KIND");

/* The "url" and "files-url" of a job. jobname and jobid must be printable
   already (jwn_printable()). A NULL host selects the default. Returns 0, or
   -1 if one of the two could not be formatted. */
int jobreply_urls(char *url, size_t url_size, char *files_url,
                  size_t files_size, const char *scheme, const char *host,
                  const char *jobname, const char *jobid)
	asm("JBR0URLS");

/* The job object for JOBREPLY_ACCEPTED. It has the keys of a job status; the
   values only the spool could tell are null. Returns 0 or -1. */
int jobreply_accepted(JsonBuilder *builder, const char *jobname,
                      const char *jobid, const char *owner,
                      const char *scheme, const char *host)
	asm("JBR0ACPT");

#endif /* JOBREPLY_H */
