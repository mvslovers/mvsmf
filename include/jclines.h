#ifndef JCLINES_H
#define JCLINES_H

#include <stddef.h>

/**
 * @file jclines.h
 * @brief The JCL line table used by the job-submission paths: its growth, and
 * the check for the one byte it cannot carry.
 *
 * The submit paths in jobsapi.c hold a JCL deck as two allocations:
 *
 *   - `lines_buf` — one contiguous block of `capacity` fixed 81-byte slots
 *     (an 80-byte card image plus its NUL terminator), and
 *   - `lines` — an array of `capacity` pointers, where `lines[i]` always
 *     addresses `lines_buf + i * 81`.
 *
 * The pair is a single logical object: the pointer array is only meaningful
 * while every entry addresses the live buffer at the recorded capacity.
 * grow_lines_arrays() is the only place that resizes it, and it is therefore
 * the only place that can tear it apart.
 *
 * See issue #220.
 */

/**
 * Grow the line table so it holds at least `required` lines.
 *
 * On success returns 0 with all three out-params updated in step.
 *
 * On failure returns -1 leaving the caller's view of the table exactly as it
 * was: `*capacity_p` and `*lines_buf_p` are untouched, and entries
 * [0, *capacity_p) of `*lines_p` still address that same live buffer. The
 * caller may keep using the table at its old capacity, and frees `*lines_p`
 * and `*lines_buf_p` as usual. (`*lines_p` may have been replaced by a larger
 * -- harmlessly over-allocated -- array; see the ordering note in jclines.c.)
 *
 * A no-op returning 0 when `required` already fits.
 */
int grow_lines_arrays(char ***lines_p, char **lines_buf_p,
                      int *capacity_p, int required)          asm("MFJCLGRW");

/*
 * A card goes to the internal reader as a C string (jesirput()), so a X'00'
 * inside it would submit a shorter job than the one that was sent. The two
 * functions below let both submit paths refuse such a request. See issue #699.
 */

/**
 * Look for a X'00' in the `len` bytes of `jcl`, whose lines end in `eol`.
 *
 * Returns 0 if there is none, otherwise the number of the line that holds the
 * first one, counted from 1. Empty lines count.
 */
int jcl_nul_line(const char *jcl, size_t len, char eol)    asm("MFJCLNUL");

/**
 * Number of bytes fgets() stored in `buf`, the terminator not counted.
 * `size` is the size given to fgets() and is at least 1.
 *
 * strlen() cannot tell this when the data holds a X'00'. fgets() stops behind
 * the first '\n', and a text stream puts one behind every record, so there is
 * none only when the buffer is full. The buffer needs no clearing between
 * calls, and the cost follows the record, not `size`.
 */
size_t jcl_fgets_len(const char *buf, size_t size)         asm("MFJCLFGL");

#endif /* JCLINES_H */
