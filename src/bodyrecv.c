/*
 * bodyrecv.c - receiving a request body (issue #741).
 *
 * See include/bodyrecv.h for the limits and why they count waits instead of
 * reading a clock.
 *
 * Portable C on purpose: no httpd headers, no MVS services, no statics. The
 * host test #includes it (test/host/tstbrecv.c) so the loop it drives is the
 * one that runs on MVS, not a copy of it.
 */

#include "bodyrecv.h"

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'recv_some'");
#endif
int
recv_body_some(void *ctx, const RECV_OPS *ops, RECV_STATE *state,
	char *buf, int len)
{
	int silence = 0;

	if (state->gave_up) {
		return -1;
	}
	if (len <= 0) {
		return 0;
	}
	if (len > RECV_PIECE_MAX) {
		len = RECV_PIECE_MAX;
	}

	for (;;) {
		int n = ops->recv(ctx, buf, len);
		int over;

		if (n >= 0) {
			/* Bytes pay the budget back, but never past full. */
			state->spent = n < state->spent ? state->spent - n : 0;
			state->unyielded += n;
			if (state->yield_every &&
					state->unyielded >= state->yield_every) {
				state->unyielded = 0;
				ops->yield(ctx);
			}
			return n;
		}
		if (n == RECV_AGAIN) {
			continue;
		}
		if (n != RECV_WAIT) {
			return -1;
		}

		silence++;
		state->waits++;
		state->spent += RECV_WAIT_COST;

		over = 0;
		if (silence > RECV_SILENCE_MAX) {
			over = silence;
		} else if (state->spent > RECV_BUDGET_MAX ||
				state->waits > RECV_WAITS_MAX) {
			over = state->waits;
		}
		if (over) {
			state->gave_up = 1;
			ops->giveup(ctx, over);
			return -1;
		}

		ops->pause(ctx);
	}
}

#ifdef __MVS__
__asm__("\n&FUNC    SETC 'recv_all'");
#endif
int
recv_body_all(void *ctx, const RECV_OPS *ops, RECV_STATE *state,
	char *buf, int len)
{
	int total = 0;

	while (total < len) {
		int n = recv_body_some(ctx, ops, state, buf + total,
			len - total);

		if (n < 0) {
			return -1;
		}
		if (n == 0) {
			break;
		}
		total += n;
	}

	return total;
}
