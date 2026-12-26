#ifndef DSNCHK_H
#define DSNCHK_H

/**
 * @file dsnchk.h
 * @brief The characters an MVS data set or member name may hold.
 *
 * `normalize_dsn()` (dsapi.c) and `submit_dsname()` (subdsn.c) fold a name
 * from the request to upper case and bound its length, but neither looked at
 * what is actually in it: a quote, a parenthesis, a colon or a leading `*`
 * passed through unchanged, all the way to `fopen()`. libc370's `__fpopn()`
 * reads some of those forms itself, before it ever treats the text as a data
 * set name -- a name starting `DD:` opens an already-allocated DD of the
 * server's own address space, and `*` opens a SYSOUT stream -- neither goes
 * through the DATASET authorization check `require_access()` performs, and a
 * caller who may not read the data set they asked for by name may still reach
 * whatever the server itself has allocated under one of those other names.
 *
 * These two functions are the one place that checks the alphabet, so a host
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
 * One to eight qualifiers (an uncataloged or temporary name is not this
 * function's concern -- it only reads the text), separated by single dots, no
 * leading or trailing dot and no two dots running together. Each qualifier is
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

#endif /* DSNCHK_H */
