/*
 * tstjrply.c - #625: a submit JES2 accepted must not be answered with 404.
 *
 * The submit handler looks the new job up once more to build its answer. A
 * short job whose output is printed and purged at once can be gone by then,
 * and the answer used to be 404. The client then has every reason to submit
 * the job a second time.
 *
 * The race cannot be provoked on demand, so this test hands the decision the
 * outcome of it: a submitted job id and no job found.
 *
 * The TU #includes src/jobreply.c, so it drives the real decision and the real
 * answer jobsapi.c sends.
 *
 * Runs on host via `mbt test`, and on MVS via `mbt test --mvs`.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/json.c"
#include "../../src/jwn.c"
#include "../../src/jobreply.c"

static void
check_object(const char *what, const char *host, const char *jobname,
             const char *want)
{
	unsigned char printable[256];
	JsonBuilder *builder;
	int rc;

	/* The builder escapes by the byte the client will receive. Nothing here
	   needs an escape (that is tstjson's subject), so every byte is declared
	   printable and the same expectation holds on an EBCDIC host. */
	memset(printable, 0x41, sizeof(printable));
	builder = createJsonBuilder(printable);

	CHECK(builder != NULL, "builder");
	if (!builder) {
		return;
	}

	rc = jobreply_accepted(builder, jobname, "JOB00123", "IBMUSER",
	                       "http", host);
	CHECK(rc == 0, what);
	CHECK(strcmp(builder->buffer, want) == 0, what);
	if (strcmp(builder->buffer, want) != 0) {
		printf("got:  %s\nwant: %s\n", builder->buffer, want);
	}

	freeJsonBuilder(builder);
}

int
main(void)
{
	/* the case of #625 */
	CHECK(jobreply_kind(0, 1, "JOB00123") == JOBREPLY_ACCEPTED,
	      "submitted job that cannot be looked up is not a 404");

	/* a status request knows nothing beyond what the spool says */
	CHECK(jobreply_kind(0, 0, "JOB00123") == JOBREPLY_NOT_FOUND,
	      "status of an unknown job stays 404");

	CHECK(jobreply_kind(1, 1, "JOB00123") == JOBREPLY_STATUS,
	      "submitted job that is found is reported");
	CHECK(jobreply_kind(1, 0, "JOB00123") == JOBREPLY_STATUS,
	      "status of a found job is reported");

	/* without a job id from JES2 nothing confirms the submit */
	CHECK(jobreply_kind(0, 1, "") == JOBREPLY_NOT_FOUND, "empty job id");
	CHECK(jobreply_kind(0, 1, "        ") == JOBREPLY_NOT_FOUND,
	      "blank job id");
	CHECK(jobreply_kind(0, 1, "JOB0012") == JOBREPLY_NOT_FOUND,
	      "short job id");
	CHECK(jobreply_kind(0, 1, "JOB0012X") == JOBREPLY_NOT_FOUND,
	      "job id with a letter in the number");
	CHECK(jobreply_kind(0, 1, NULL) == JOBREPLY_NOT_FOUND, "no job id");

	check_object("answer for an accepted job", "mvs:1080", "DUPNOTF",
		"{\"subsystem\":\"JES2\",\"jobname\":\"DUPNOTF\","
		"\"jobid\":\"JOB00123\",\"owner\":\"IBMUSER\","
		"\"type\":\"JOB\",\"class\":null,"
		"\"url\":\"http://mvs:1080/zosmf/restjobs/jobs/DUPNOTF/JOB00123\","
		"\"files-url\":\"http://mvs:1080/zosmf/restjobs/jobs/DUPNOTF/JOB00123/files\","
		"\"status\":null,\"retcode\":null}");

	/* no Host header, and a name that is not printable as it stands */
	check_object("default host and printable name", NULL, "BAD\"NAME",
		"{\"subsystem\":\"JES2\",\"jobname\":\"BAD?NAME\","
		"\"jobid\":\"JOB00123\",\"owner\":\"IBMUSER\","
		"\"type\":\"JOB\",\"class\":null,"
		"\"url\":\"http://127.0.0.1:8080/zosmf/restjobs/jobs/BAD?NAME/JOB00123\","
		"\"files-url\":\"http://127.0.0.1:8080/zosmf/restjobs/jobs/BAD?NAME/JOB00123/files\","
		"\"status\":null,\"retcode\":null}");

	return mbt_test_summary("TSTJRPLY");
}
