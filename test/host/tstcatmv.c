/*
 * tstcatmv.c - what LISTCAT says about a name, for a rename (catmove.h, #667).
 *
 * catmove_line() reads the SYSPRINT lines of LISTCAT ENTRIES(name) ALL; the
 * lines below are as IDCAMS of MVS 3.8j writes them, without the carriage
 * control byte, which feed() puts in front. A wrong answer here lets a rename
 * end with 204 and a data set that no name reaches.
 *
 * This test drives the REAL functions: src/catmove.c is #included below.
 *
 * Runs on host via `mbt test`.
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/catmove.c"

#define MASTER "SYS1.VSAM.MASTER.CATALOG"

static void
feed(CATMOVE_ENTRY *entry, const char *const *lines)
{
	char record[134];
	int  len;

	for (; *lines; lines++) {
		int msgno = 0;

		if (strncmp(*lines, "IDC", 3) == 0) {
			sscanf(*lines + 3, "%d", &msgno);
		}
		len = snprintf(record, sizeof(record), " %s", *lines);
		catmove_line(entry, msgno, record, len);
	}
}

static const char *const data_set[] = {
	"  LISTCAT ENTRIES(IBMUSER.T.AL) ALL",
	"NONVSAM ------- IBMUSER.T.AL",
	"     IN-CAT --- UCPUB000",
	"     HISTORY",
	"       RELEASE----------------2     EXPIRATION--------00.000",
	"     VOLUMES",
	"       VOLSER------------WORK00     DEVTYPE------X'3050200B'",
	"     ASSOCIATIONS--------(NULL)",
	"         THE NUMBER OF ENTRIES PROCESSED WAS:",
	"                   ALIAS -----------------0",
	"                   NONVSAM ---------------1",
	"IDC0001I FUNCTION COMPLETED, HIGHEST CONDITION CODE WAS 0",
	NULL
};

static const char *const with_alias[] = {
	"NONVSAM ------- IBMUSER.T.AL",
	"     IN-CAT --- UCPUB000",
	"     ASSOCIATIONS",
	"       ALIAS----IBMUSER.T.ALS",
	NULL
};

static const char *const user_alias[] = {
	"ALIAS --------- IBMUSER",
	"     IN-CAT --- " MASTER,
	"     HISTORY",
	"       RELEASE----------------2",
	"     ASSOCIATIONS",
	"       USERCAT--UCPUB000",
	"                   ALIAS -----------------1",
	NULL
};

static const char *const no_entry[] = {
	"  LISTCAT ENTRIES(SYS1) ALL",
	"IDC3012I ENTRY SYS1 NOT FOUND",
	"IDC3009I ** VSAM CATALOG RETURN CODE IS 8 - REASON CODE IS IGG0CLAG-6",
	"IDC1566I ** SYS1 NOT LISTED",
	"                   ALIAS -----------------0",
	NULL
};

static const char *const user_catalog[] = {
	"USERCATALOG --- UCPUB000",
	"     IN-CAT --- " MASTER,
	NULL
};

/* a cluster lists its data component behind it, with a catalog of its own */
static const char *const cluster[] = {
	"CLUSTER ------- IBMUSER.T.VS",
	"     IN-CAT --- UCPUB000",
	"     ASSOCIATIONS",
	"       DATA-----VSAMDSET.T868B3E8",
	"   DATA ------- VSAMDSET.T868B3E8",
	"     IN-CAT --- UCPUB001",
	"     ASSOCIATIONS",
	"       CLUSTER--IBMUSER.T.VS",
	NULL
};

static const char *const generation[] = {
	"   NONVSAM ---- IBMUSER.T.GEN.G0002V00",
	"        IN-CAT --- UCPUB000",
	NULL
};

static const char *const other_name[] = {
	"NONVSAM ------- IBMUSER.T.ALX",
	"     IN-CAT --- UCPUB001",
	"     ASSOCIATIONS",
	"       ALIAS----IBMUSER.T.ALS",
	NULL
};

int
main(void)
{
	CATMOVE_ENTRY entry;

	catmove_init(&entry, "IBMUSER.T.AL");
	feed(&entry, data_set);
	CHECK_EQ(entry.type, CATMOVE_NONVSAM, "a non-VSAM data set");
	CHECK_EQ(strcmp(entry.catalog, "UCPUB000"), 0, "its catalog");
	CHECK_EQ(entry.aliased, 0, "without aliases");
	CHECK_EQ(entry.notfound, 0, "found");

	catmove_init(&entry, "IBMUSER.T.AL");
	feed(&entry, with_alias);
	CHECK_EQ(entry.aliased, 1, "a data set with an alias");

	catmove_init(&entry, "IBMUSER");
	feed(&entry, user_alias);
	CHECK_EQ(entry.type, CATMOVE_ALIAS, "a catalog alias");
	CHECK_EQ(strcmp(entry.related, "UCPUB000"), 0, "its user catalog");
	CHECK_EQ(entry.aliased, 0, "an alias is not aliased");
	CHECK_EQ(strcmp(catmove_catalog_for(&entry, MASTER), "UCPUB000"), 0,
		"names under an alias go to the user catalog");
	CHECK_EQ(strcmp(catmove_catalog_for(&entry, NULL), "UCPUB000"), 0,
		"and need no master catalog name");

	catmove_init(&entry, "SYS1");
	feed(&entry, no_entry);
	CHECK_EQ(entry.notfound, 1, "IDC3012I");
	CHECK_EQ(strcmp(catmove_catalog_for(&entry, MASTER), MASTER), 0,
		"no entry of the qualifier: the master catalog");
	CHECK(catmove_catalog_for(&entry, NULL) == NULL,
		"an unknown master catalog is no answer");

	catmove_init(&entry, "UCPUB000");
	feed(&entry, user_catalog);
	CHECK_EQ(strcmp(catmove_catalog_for(&entry, MASTER), "UCPUB000"), 0,
		"the name of a user catalog");

	catmove_init(&entry, "SYS1");
	CHECK(catmove_catalog_for(&entry, MASTER) == NULL,
		"LISTCAT said nothing: no answer");

	catmove_init(&entry, "IBMUSER.T.VS");
	feed(&entry, cluster);
	CHECK_EQ(entry.type, CATMOVE_OTHER, "a cluster");
	CHECK_EQ(strcmp(entry.catalog, "UCPUB000"), 0,
		"the catalog of the cluster, not of its component");
	CHECK_EQ(entry.aliased, 0, "the component adds nothing");

	catmove_init(&entry, "IBMUSER.T.GEN.G0002V00");
	feed(&entry, generation);
	CHECK_EQ(entry.type, CATMOVE_NONVSAM, "a generation, listed indented");
	CHECK_EQ(strcmp(entry.catalog, "UCPUB000"), 0, "its catalog");

	catmove_init(&entry, "IBMUSER.T.AL");
	feed(&entry, other_name);
	CHECK_EQ(entry.type, CATMOVE_NONE, "the entry of another name");
	CHECK_EQ(entry.catalog[0], '\0', "gives no catalog");
	CHECK_EQ(entry.aliased, 0, "and no aliases");

	CHECK_EQ(catmove_same_qualifier("A.B", "A.C.D"), 1, "same qualifier");
	CHECK_EQ(catmove_same_qualifier("A.B", "AB.C"), 0, "a longer one");
	CHECK_EQ(catmove_same_qualifier("AB.C", "A.B"), 0, "a shorter one");
	CHECK_EQ(catmove_same_qualifier("A", "A.B"), 1, "one qualifier only");

	CHECK_EQ(catmove_generation("A.B.G0001V00"), 1, "a generation name");
	CHECK_EQ(catmove_generation("G9999V99"), 1, "with one qualifier");
	CHECK_EQ(catmove_generation("A.G001V00"), 0, "three digits");
	CHECK_EQ(catmove_generation("A.G0001V0"), 0, "one version digit");
	CHECK_EQ(catmove_generation("A.G0001V00X"), 0, "nine characters");
	CHECK_EQ(catmove_generation("G0001V00.A"), 0, "not the last one");
	CHECK_EQ(catmove_generation("A.GAAAAV00"), 0, "letters");

	return mbt_test_summary("TSTCATMV");
}
