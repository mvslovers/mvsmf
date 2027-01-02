#ifndef CATMOVE_H
#define CATMOVE_H

/**
 * @file catmove.h
 * @brief May a data set be renamed to a name of another catalog (#667)?
 *
 * The rename moves the catalog entry only when libc370 does it itself, with
 * CATALOG, RENAME and UNCATALOG. In every other case it runs IDCAMS ALTER,
 * which keeps the entry in the catalog of the old name and ends with 0: the
 * data set can then be reached under neither name.
 *
 * This file and catmove.c read what LISTCAT ENTRIES(name) ALL prints and
 * decide; dsapi.c asks IDCAMS, the VTOC and RACF. They are free of project
 * and MVS headers so a host unit test drives them (test/host/tstcatmv.c).
 */

/* 44 characters of a name and the NUL */
#define CATMOVE_NAME_SIZE 45

#define CATMOVE_NONE        0   /* LISTCAT listed no entry of the name   */
#define CATMOVE_NONVSAM     1
#define CATMOVE_ALIAS       2
#define CATMOVE_USERCATALOG 3
#define CATMOVE_OTHER       4   /* cluster, GDG base, page space, ...    */

/** @brief What LISTCAT ENTRIES(name) ALL said about one name. */
typedef struct catmove_entry {
	const char	*name;      /* the name that was asked for       */
	int		type;       /* CATMOVE_*                         */
	int		aliased;    /* alias names point at the entry    */
	int		notfound;   /* IDC3012I: there is no such entry  */
	int		current;    /* the lines read are of this entry  */
	char		catalog[CATMOVE_NAME_SIZE];  /* IN-CAT           */
	char		related[CATMOVE_NAME_SIZE];  /* what an alias
	                                          stands for       */
} CATMOVE_ENTRY;

/** Start reading; `name` must stay valid while lines are read. */
void catmove_init(CATMOVE_ENTRY *entry, const char *name)    asm("CMV0001");

/**
 * @brief Read one SYSPRINT line of LISTCAT ENTRIES(name) ALL.
 *
 * `text` and `len` are what an IDCAMS_SYSPRINT exit is handed: one carriage
 * control byte, then the text, not NUL-terminated.
 */
void catmove_line(CATMOVE_ENTRY *entry, int msgno, const char *text,
	int len)                                              asm("CMV0002");

/** 1 when both names have the same first qualifier, and so one catalog. */
int catmove_same_qualifier(const char *a, const char *b)     asm("CMV0003");

/** 1 when the last qualifier of the name is GnnnnVnn. */
int catmove_generation(const char *dsn)                      asm("CMV0004");

/**
 * @brief The catalog for the names under a first qualifier.
 *
 * @param entry   what LISTCAT said about the qualifier as a name of its own
 * @param master  the name of the master catalog
 *
 * @return the user catalog (an alias of one, or its own name), else `master`;
 *         NULL when LISTCAT did not answer.
 */
const char *catmove_catalog_for(const CATMOVE_ENTRY *entry,
	const char *master)                                   asm("CMV0005");

#endif /* CATMOVE_H */
