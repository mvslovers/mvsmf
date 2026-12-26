#ifndef ALLOCVAL_H
#define ALLOCVAL_H

/**
 * @file allocval.h
 * @brief The values a data set create accepts for dsorg, recfm and alcunit.
 *
 * Only these values go into the allocation. Upper and lower case are accepted.
 *
 * NULL and the empty string are refused; a caller for which an absent or empty
 * field means "not given" does not ask.
 *
 * The longest accepted value has five characters. A caller that reads a longer
 * one into a buffer of six bytes or more may therefore hand over the cut value:
 * it is still refused.
 */

/** @return 1 for PS, PSU, PO, POU, DA or DAU, 0 otherwise. */
int dsorg_value_ok(const char *value) asm("MFDSORGV");

/**
 * @return 1 for F, V or U, followed by any of B, S, T, A and M, each at most
 *         once and A and M not together; 0 otherwise.
 */
int recfm_value_ok(const char *value) asm("MFRECFMV");

/** @return 1 for TRK or CYL, 0 otherwise. */
int alcunit_value_ok(const char *value) asm("MFALCUNV");

#endif /* ALLOCVAL_H */
