#ifndef DSNCHK_H
#define DSNCHK_H

/**
 * @file dsnchk.h
 * @brief The characters an MVS data set or member name may hold.
 *
 * `normalize_dsn()` (dsapi.c) and `submit_dsname()` (subdsn.c) fold a name
 * from the request and bound its length. These functions check the characters
 * and the shape, so that only a well-formed MVS name reaches RACF, the catalog
 * and the open, delete and rename calls.
 *
 * These functions are the one place that checks the alphabet, so a host
 * test can drive every byte value without MVS. Call AFTER the fold (the
 * checked alphabet is upper case only) and BEFORE `require_access()` and
 * before the name reaches a catalog call or `fopen()`/`remove()`/`rename()`.
 *
 * Scope: the character set and the qualifier shape, nothing about whether the
 * data set exists or who may use it -- that is `require_access()`'s job, and
 * it must run after this, not instead of it.
 *
 * Deliberately spelled out as literal character sets rather than asked of
 * `isalnum()`/`isupper()`: see volser.c, which does the same for the same
 * reason -- an EBCDIC alphabet has gaps, so a range comparison or a locale
 * table is the wrong tool for "is this one of the 36 MVS name characters".
 */

/**
 * Does `dsname` hold only the characters a cataloged MVS data set name may
 * have?
 *
 * Qualifiers (an uncataloged or temporary name is not this function's
 * concern -- it only reads the text) separated by single dots, no leading or
 * trailing dot and no two dots running together. Their number is not limited
 * here: the 44 characters of the whole name bound it. Each qualifier is
 * one to eight characters: the first a letter or a national character
 * ($ # @), the rest those plus a digit or a hyphen.
 *
 * This is the shape check only -- it says nothing about the overall length
 * (`normalize_dsn()` and `submit_dsname()` already bound that to 44) and
 * nothing about whether the name is cataloged.
 *
 * @param dsname  a NUL-terminated name, already folded to upper case. NULL or
 *                empty is refused.
 * @return 1 when every qualifier is well formed, 0 otherwise.
 */
int dsname_chars_ok(const char *dsname) asm("MFDSNCHK");

/**
 * Does `member` hold only the characters an MVS member name may have?
 *
 * One to eight characters: the first a letter or a national character
 * ($ # @), the rest those plus a digit, or `{` -- measured in a container: a
 * handful of SYS1.LPALIB members (error-recovery exits) end in it, never as
 * the first character, and it does not occur in SYS1.LINKLIB, SYS1.SVCLIB,
 * SYS1.NUCLEUS or SYS1.CMDLIB. No dot, no hyphen -- a member name is not a
 * qualifier and does not take either.
 *
 * @param member  a NUL-terminated name, already folded to upper case. NULL or
 *                empty is refused.
 * @return 1 when the name is well formed, 0 otherwise.
 */
int member_chars_ok(const char *member) asm("MFMBRCHK");

/**
 * Does `dslevel` hold only the characters a data set list level may have?
 *
 * Those of a data set name (letters, digits, $ # @, hyphen), the dot, and the
 * pattern characters * ? %. A level is a pattern, so there are no qualifier or
 * length rules here; `normalize_dsn()` bounds the length to 44.
 *
 * @param dslevel  a NUL-terminated value, already folded to upper case. NULL
 *                 or empty is refused; a caller that accepts an absent level
 *                 does not ask.
 * @return 1 when every character is allowed, 0 otherwise.
 */
int dslevel_chars_ok(const char *dslevel) asm("MFDSLCHK");

#endif /* DSNCHK_H */
