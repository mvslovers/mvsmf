/*
 * tstdslk.c - #674: the name of the data set write lock, the order of the
 * waiting writers and the wait loop.
 *
 * Two writers into one PDS overwrote each other's blocks. They now take turns
 * through an ENQ that FTPD takes under the same name, so the name is checked
 * byte by byte: libc370's __enqdeq() takes the RNAME length from strlen(), and
 * a name that is one byte short is a different resource that nobody notices.
 *
 * The TU #includes src/dslock.c and drives the real loop.
 *
 * Runs on host via `mbt test`.
 */
#include <stdio.h>
#include <string.h>

#include <mbtcheck.h>

#include "../../src/dslock.c"

typedef struct fake {
	int busy;		/* requests answered "busy" before the grant */
	int final_rc;		/* answer after those */
	int stop_after;		/* stopping once this many pauses, -1 never */
	int expire_after;	/* clock runs out after this many, 0 never */
	int requests;
	int pauses;
} FAKE;

static int fake_request(void *ctx, const char *rname)
{
	FAKE *f = ctx;

	(void) rname;
	if (f->requests++ < f->busy) {
		return DSLOCK_ENQ_BUSY;
	}
	return f->final_rc;
}

static void fake_pause(void *ctx)
{
	((FAKE *) ctx)->pauses++;
}

static int fake_stopping(void *ctx)
{
	FAKE *f = ctx;

	return f->stop_after >= 0 && f->pauses >= f->stop_after;
}

static int fake_expired(void *ctx)
{
	FAKE *f = ctx;

	return f->expire_after > 0 && f->pauses >= f->expire_after;
}

static const DSLOCK_OPS ops = {
	fake_request, fake_pause, fake_stopping, fake_expired
};

static void test_rname(void)
{
	const char *longest =
		"ABCDEFGH.ABCDEFGH.ABCDEFGH.ABCDEFGH.ABCDEFGH";
	char rname[DSLOCK_RNAME_SIZE];
	char jfcbdsnm[44];

	CHECK(strlen(longest) == 44, "test name has 44 characters");

	CHECK(dslock_rname(rname, "SYS1.PARMLIB", 12) == 0, "short name");
	CHECK(strlen(rname) == 44, "short name: strlen is 44");
	CHECK(memcmp(rname, "SYS1.PARMLIB    ", 16) == 0,
		"short name: blank padded");
	CHECK(rname[43] == ' ', "short name: last position is a blank");

	CHECK(dslock_rname(rname, longest, 44) == 0, "44 character name");
	CHECK(strlen(rname) == 44, "44 character name: strlen is 44");
	CHECK(strcmp(rname, longest) == 0, "44 character name unchanged");

	/* JFCBDSNM: blank padded, no NUL */
	memset(jfcbdsnm, ' ', sizeof(jfcbdsnm));
	memcpy(jfcbdsnm, "IBMUSER.SOURCE", 14);
	CHECK(dslock_rname(rname, jfcbdsnm, sizeof(jfcbdsnm)) == 0,
		"blank padded field");
	CHECK(strlen(rname) == 44, "blank padded field: strlen is 44");
	CHECK(memcmp(rname, "IBMUSER.SOURCE ", 15) == 0,
		"blank padded field: the name");

	CHECK(dslock_rname(rname, "ibmuser.source", 14) == 0, "lower case");
	CHECK(memcmp(rname, "IBMUSER.SOURCE ", 15) == 0, "upper cased");

	CHECK(dslock_rname(rname, "", 0) == -1, "empty name refused");
	CHECK(rname[0] == '\0', "empty name: rname empty");
	CHECK(dslock_rname(rname, "   ", 3) == -1, "blank name refused");
	CHECK(dslock_rname(rname, NULL, 4) == -1, "no name refused");
	CHECK(dslock_rname(rname,
		"ABCDEFGH.ABCDEFGH.ABCDEFGH.ABCDEFGH.ABCDEFGHI", 45) == -1,
		"45 characters refused, not cut");
}

static void test_busy_message(void)
{
	const char *longest =
		"ABCDEFGH.ABCDEFGH.ABCDEFGH.ABCDEFGH.ABCDEFGH";
	char message[DSLOCK_BUSY_MSG_SIZE];
	char rname[DSLOCK_RNAME_SIZE];
	char expected[200];

	dslock_busy_message(message, longest);
	snprintf(expected, sizeof(expected), "Data set %s is in use by "
		"another write request; try again later", longest);
	CHECK(strcmp(message, expected) == 0,
		"503 text complete with a 44 character name");
	CHECK(strlen(message) == sizeof(message) - 1,
		"503 text: the buffer fits the longest name exactly");

	dslock_rname(rname, "SYS1.PARMLIB", 12);
	CHECK(dslock_name_len(rname) == 12, "name length without padding");
	dslock_rname(rname, longest, 44);
	CHECK(dslock_name_len(rname) == 44, "name length of 44 characters");
}

static void test_wait(void)
{
	FAKE f;
	int rc;

	memset(&f, 0, sizeof(f));
	f.stop_after = -1;
	CHECK(dslock_wait(&f, &ops, "X", &rc) == DSLOCK_HELD, "free: held");
	CHECK(f.requests == 1 && f.pauses == 0, "free: one request, no pause");

	memset(&f, 0, sizeof(f));
	f.stop_after = -1;
	f.busy = 7;
	CHECK(dslock_wait(&f, &ops, "X", &rc) == DSLOCK_HELD,
		"busy 7 times: held");
	CHECK(f.pauses == 7, "busy 7 times: 7 pauses");

	memset(&f, 0, sizeof(f));
	f.stop_after = -1;
	f.busy = DSLOCK_PAUSES;
	CHECK(dslock_wait(&f, &ops, "X", &rc) == DSLOCK_HELD,
		"freed after the last pause: held");

	memset(&f, 0, sizeof(f));
	f.stop_after = -1;
	f.busy = 100000;
	CHECK(dslock_wait(&f, &ops, "X", &rc) == DSLOCK_BUSY,
		"held all the time: busy");
	CHECK(f.pauses == DSLOCK_PAUSES, "gives up after 100 pauses");
	CHECK(f.requests == DSLOCK_PAUSES + 1, "asks once more than it pauses");
	CHECK(rc == DSLOCK_ENQ_BUSY, "busy: rc 4 reported");

	/* a loaded system: 10 s are over long before the 100th pause */
	memset(&f, 0, sizeof(f));
	f.stop_after = -1;
	f.busy = 100000;
	f.expire_after = 55;
	CHECK(dslock_wait(&f, &ops, "X", &rc) == DSLOCK_BUSY,
		"clock ran out: busy");
	CHECK(f.pauses == 55, "clock ran out: no further pause");

	memset(&f, 0, sizeof(f));
	f.stop_after = -1;
	f.final_rc = 8;
	CHECK(dslock_wait(&f, &ops, "X", &rc) == DSLOCK_ERROR,
		"rc 8: error, never write");
	CHECK(rc == 8 && f.pauses == 0, "rc 8: at once");

	memset(&f, 0, sizeof(f));
	f.stop_after = -1;
	f.final_rc = 20;
	CHECK(dslock_wait(&f, &ops, "X", &rc) == DSLOCK_ERROR,
		"rc 20: error");

	memset(&f, 0, sizeof(f));
	f.busy = 100000;
	f.stop_after = 3;
	CHECK(dslock_wait(&f, &ops, "X", &rc) == DSLOCK_STOPPING,
		"server stopping: give up");
	CHECK(f.pauses == 3, "stopping: no further pause");

	memset(&f, 0, sizeof(f));
	f.stop_after = 0;
	CHECK(dslock_wait(&f, &ops, "X", &rc) == DSLOCK_HELD,
		"stopping server, free lock: still served");
}

static void test_queue(void)
{
	static DSLOCK_QUEUE q;
	char a[DSLOCK_RNAME_SIZE];
	char b[DSLOCK_RNAME_SIZE];
	unsigned first, second, other, third, t;
	int i;

	dslock_rname(a, "A.PDS", 5);
	dslock_rname(b, "B.PDS", 5);
	memset(&q, 0, sizeof(q));

	first = dslock_join(&q, a, 100, 1100);
	second = dslock_join(&q, a, 101, 1101);
	other = dslock_join(&q, b, 102, 1102);
	third = dslock_join(&q, a, 103, 1103);
	CHECK(first != 0 && second != 0 && other != 0 && third != 0,
		"four places");

	CHECK(dslock_turn(&q, first, a, 200) == 1, "longest waiter asks");
	CHECK(dslock_turn(&q, second, a, 200) == 0, "second waits");
	CHECK(dslock_turn(&q, third, a, 200) == 0, "third waits");
	CHECK(dslock_turn(&q, other, b, 200) == 1,
		"another data set is not held up");

	dslock_leave(&q, first);
	CHECK(dslock_turn(&q, second, a, 200) == 1, "second is next");
	CHECK(dslock_turn(&q, third, a, 200) == 0, "third still waits");

	/* a freed slot lies before the older entries: order is the ticket */
	t = dslock_join(&q, a, 201, 1201);
	CHECK(dslock_turn(&q, t, a, 202) == 0, "newcomer does not overtake");
	CHECK(dslock_turn(&q, second, a, 202) == 1,
		"newcomer in an early slot holds nobody up");

	/* second never comes back */
	CHECK(dslock_turn(&q, third, a, 1101) == 1,
		"an expired place is not counted");

	CHECK(dslock_turn(&q, 0, a, 200) == 1, "no place: asks");
	dslock_leave(&q, 0);
	CHECK(dslock_turn(&q, third, a, 200) == 0, "leave(0) frees nothing");

	memset(&q, 0, sizeof(q));
	for (i = 0; i < DSLOCK_QUEUE_SLOTS; i++) {
		CHECK(dslock_join(&q, a, 100, 1100) != 0, "place in the table");
	}
	CHECK(dslock_join(&q, a, 100, 1100) == 0, "table full");
	CHECK(dslock_join(&q, a, 2000, 3000) != 0,
		"expired places are used again");

	memset(&q, 0, sizeof(q));
	q.last_ticket = 0xFFFFFFFEu;
	first = dslock_join(&q, a, 100, 1100);
	second = dslock_join(&q, a, 100, 1100);
	CHECK(first == 0xFFFFFFFFu && second == 1, "wrap steps over 0");
	CHECK(dslock_turn(&q, first, a, 200) == 1, "wrap: order kept");
	CHECK(dslock_turn(&q, second, a, 200) == 0, "wrap: later one waits");
}

/* One SYSPRINT record: the carriage control byte, then the text. */
static void listcat(DSLOCK_LISTCAT *lc, int msgno, const char *text)
{
	dslock_listcat_line(lc, msgno, text, (int) strlen(text));
}

static void test_listcat(void)
{
	DSLOCK_LISTCAT lc;
	char rname[DSLOCK_RNAME_SIZE];
	char want[DSLOCK_RNAME_SIZE];

	dslock_rname(want, "IBMUSER.REAL.SEQ", 16);

	memset(&lc, 0, sizeof(lc));
	listcat(&lc, 0, " NONVSAM ------- IBMUSER.REAL.SEQ");
	listcat(&lc, 0, "      IN-CAT --- SYS1.UCAT.TSO");
	listcat(&lc, 0, "        ALIAS----IBMUSER.OTHER.NAME");
	CHECK(dslock_listcat_name(rname, &lc, "IBMUSER.REAL.SEQ") == 0
		&& strcmp(rname, want) == 0,
		"listcat: a data set keeps its own name, aliases of it or not");

	memset(&lc, 0, sizeof(lc));
	listcat(&lc, 0, "1IDCAMS  SYSTEM SERVICES");
	listcat(&lc, 0, " ALIAS --------- IBMUSER.AN.ALIAS");
	listcat(&lc, 0, "      IN-CAT --- SYS1.UCAT.TSO");
	listcat(&lc, 0, "      ASSOCIATIONS");
	listcat(&lc, 0, "        NONVSAM--IBMUSER.REAL.SEQ      ");
	CHECK(dslock_listcat_name(rname, &lc, "IBMUSER.AN.ALIAS") == 0
		&& strcmp(rname, want) == 0,
		"listcat: an alias gives the name behind it");

	memset(&lc, 0, sizeof(lc));
	listcat(&lc, 0, " ALIAS --------- IBMUSER.AN.ALIAS");
	CHECK(dslock_listcat_name(rname, &lc, "IBMUSER.AN.ALIAS") == -1
		&& rname[0] == '\0',
		"listcat: an alias without its association is no name");

	memset(&lc, 0, sizeof(lc));
	listcat(&lc, 0, " ALIAS --------- IBMUSER.AN.ALIAS");
	listcat(&lc, 0, "        NONVSAM--ABCDEFGH.ABCDEFGH.ABCDEFGH."
		"ABCDEFGH.ABCDEFGHX");
	CHECK(dslock_listcat_name(rname, &lc, "IBMUSER.AN.ALIAS") == -1,
		"listcat: a name of more than 44 characters is not cut");

	memset(&lc, 0, sizeof(lc));
	listcat(&lc, 3012, " IDC3012I ENTRY IBMUSER.GONE NOT FOUND");
	listcat(&lc, 1, " IDC0001I FUNCTION COMPLETED, HIGHEST CONDITION CODE WAS 8");
	CHECK(dslock_listcat_name(rname, &lc, "IBMUSER.GONE") == -1,
		"listcat: no entry, no name");

	memset(&lc, 0, sizeof(lc));
	listcat(&lc, 0, " GDG BASE ------ IBMUSER.GROUP");
	CHECK(dslock_listcat_name(rname, &lc, "IBMUSER.GROUP") == -1,
		"listcat: a generation data group is no data set");
}

int main(void)
{
	test_rname();
	test_busy_message();
	test_wait();
	test_queue();
	test_listcat();

	return mbt_test_summary("TSTDSLK");
}
