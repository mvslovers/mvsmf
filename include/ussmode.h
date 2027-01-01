#ifndef USSMODE_H
#define USSMODE_H

/**
 * @file ussmode.h
 * @brief The "mode" of POST /zosmf/restfiles/fs (issue #731).
 *
 * A "mode" the server cannot read must not be answered like a request without
 * one: the client may have asked for a private file and would get the default
 * permissions with a 201. The three cases are told apart here, apart from
 * ussapi.c, so the host test can drive the real reader (ussapi.c pulls in the
 * httpd session headers and libufs, neither of which exists on the host).
 */

/** The body has no "mode": UFSD's default permissions apply. */
#define USS_MODE_NONE  0

/** A readable "mode"; the permission bits are in @p *perm. */
#define USS_MODE_SET   1

/** There is a "mode" and it cannot be read. 400, nothing is created. */
#define USS_MODE_BAD   2

/**
 * @brief Read the "mode" of a create request.
 *
 * Readable is a JSON string of nine characters, three times "rwx" with "-"
 * for each permission that is not given, for example "rwxr-x---". The letters
 * count in either case.
 *
 * @param body  The request body as a C string, already in EBCDIC.
 * @param perm  Out: the bits, 0 to 0777; written on USS_MODE_SET only.
 * @return one of the USS_MODE_* codes above.
 */
int uss_body_mode(const char *body, unsigned int *perm) asm("UMD0001");

#endif /* USSMODE_H */
