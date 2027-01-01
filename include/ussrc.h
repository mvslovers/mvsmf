#ifndef USSRC_H
#define USSRC_H

/**
 * @file ussrc.h
 * @brief What a UFSD return code is answered with (issue #607).
 *
 * The three functions turn a UFSD return code into the HTTP status, the
 * z/OSMF category and the message of the error report. They live apart from
 * ussapi.c so the host test can drive the real table: ussapi.c pulls in the
 * httpd session headers and libufs, neither of which exists on the host. The
 * codes themselves come from libufs' ufsdrc.h, which is plain #defines.
 */

/** HTTP status of a UFSD return code, one z/OSMF uses. */
int ufsd_rc_to_http(int rc) asm("URC0001");

/** z/OSMF error report category of a UFSD return code. */
int ufsd_rc_to_category(int rc) asm("URC0002");

/** Message text of a UFSD return code. */
const char *ufsd_rc_message(int rc) asm("URC0003");

#endif /* USSRC_H */
