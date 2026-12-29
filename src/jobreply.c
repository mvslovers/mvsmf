/*
 * jobreply.c - what to answer once a job has been looked up for its status.
 * See jobreply.h.
 */
#include <ctype.h>
#include <stdio.h>
#include <string.h>

#include "jobreply.h"
#include "jwn.h"

#define JOBREPLY_URL_SIZE	256

/* A job id as JES2 assigns it to a batch job: "JOB" and five digits. */
static int
is_batch_jobid(const char *jobid)
{
	int ii;

	if (!jobid || strlen(jobid) != 8 || strncmp(jobid, "JOB", 3) != 0) {
		return 0;
	}

	for (ii = 3; ii < 8; ii++) {
		if (!isdigit((unsigned char)jobid[ii])) {
			return 0;
		}
	}

	return 1;
}

int
jobreply_kind(int found, int submitted, const char *jobid)
{
	if (found) {
		return JOBREPLY_STATUS;
	}

	if (submitted && is_batch_jobid(jobid)) {
		return JOBREPLY_ACCEPTED;
	}

	return JOBREPLY_NOT_FOUND;
}

int
jobreply_urls(char *url, size_t url_size, char *files_url, size_t files_size,
              const char *scheme, const char *host, const char *jobname,
              const char *jobid)
{
	if (snprintf(url, url_size, "%s://%s/zosmf/restjobs/jobs/%s/%s",
	             scheme, host ? host : "127.0.0.1:8080",
	             jobname, jobid) < 0) {
		return -1;
	}

	if (snprintf(files_url, files_size, "%s/files", url) < 0) {
		return -1;
	}

	return 0;
}

int
jobreply_accepted(JsonBuilder *builder, const char *jobname, const char *jobid,
                  const char *owner, const char *scheme, const char *host)
{
	int rc = 0;

	char url[JOBREPLY_URL_SIZE];
	char files_url[JOBREPLY_URL_SIZE];
	char jobname_p[JWN_PRTSZ];
	char jobid_p[JWN_PRTSZ];
	char owner_p[JWN_PRTSZ];
	char type[4];

	jwn_printable(jobname_p, sizeof(jobname_p), jobname);
	jwn_printable(jobid_p, sizeof(jobid_p), jobid);
	jwn_printable(owner_p, sizeof(owner_p), owner);

	/* the type is the first three characters of the job id */
	snprintf(type, sizeof(type), "%.3s", jobid_p);

	if (jobreply_urls(url, sizeof(url), files_url, sizeof(files_url),
	                  scheme, host, jobname_p, jobid_p) < 0) {
		return -1;
	}

	rc |= startJsonObject(builder);
	rc |= addJsonString(builder, "subsystem", "JES2");
	rc |= addJsonString(builder, "jobname", jobname_p);
	rc |= addJsonString(builder, "jobid", jobid_p);
	rc |= addJsonString(builder, "owner", owner_p);
	rc |= addJsonString(builder, "type", type);
	/* the class JES2 gave the job is not known: a card without CLASS= takes
	   the reader's default */
	rc |= addJsonString(builder, "class", NULL);
	rc |= addJsonString(builder, "url", url);
	rc |= addJsonString(builder, "files-url", files_url);
	rc |= addJsonString(builder, "status", NULL);
	rc |= addJsonString(builder, "retcode", NULL);
	rc |= endJsonObject(builder);

	return rc < 0 ? -1 : 0;
}
