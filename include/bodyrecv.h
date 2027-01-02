#ifndef BODYRECV_H
#define BODYRECV_H

/**
 * @file bodyrecv.h
 * @brief Receiving a request body, and how long a request may wait for it
 *        (issue #741).
 *
 * httpd sets every accepted socket non-blocking, so a recv() that finds the
 * buffer empty returns EWOULDBLOCK at once and the reader has to wait. What
 * bounds that waiting is counted per request, in the number of waits of
 * RECV_PAUSE, not in wall clock time: under load a worker can go without CPU
 * for longer than a wall clock limit would allow, while the bytes it waits for
 * have long arrived.
 *
 * Three limits, whichever is reached first:
 *
 * - RECV_SILENCE_MAX waits in a row without a byte (10 s): the client has
 *   stopped sending.
 * - A budget of RECV_BUDGET_MAX points. A wait costs RECV_WAIT_COST, every
 *   byte received gives one point back, and the budget never gets fuller than
 *   full, so it cannot be saved up. A client below about 4 KB/s is given up
 *   after about 30 s.
 * - RECV_WAITS_MAX waits for the whole request (30 minutes), also for a
 *   chunked body, whose length nobody knows in advance.
 *
 * Once a request has been given up, every further read of it fails at once:
 * no new wait and no second report.
 *
 * ====================================================================
 * The loop lives here, apart from common.c, so the host test can drive
 * the real one. Its services -- the socket read, the pause and the
 * give-up action -- are injected through RECV_OPS, so this TU is
 * portable C with no httpd session headers. common.c supplies the real
 * ops; the test supplies scripted ones (see test/host/tstbrecv.c).
 * ====================================================================
 */

/**
 * @brief The most one recv() asks for.
 *
 * Hercules moves the data of a socket read in pieces of 256 bytes, and a page
 * fault in the target buffer after the first piece restarts the copy from its
 * beginning: the data arrives doubled (mvslovers/libc370#154). A read of up to
 * 256 bytes cannot be hit. Do not raise this.
 */
#define RECV_PIECE_MAX      256

/**
 * @brief Bytes of a text upload into a data set or member after which the
 *        reader gives up the CPU once.
 *
 * Measured on one CPU with four text uploads of the same size at once: without
 * this pause one of them was left unread for more than 5 seconds. A pause every
 * 16 KB was not enough. With one every 4 KB, every round at 600 KB stayed below
 * 5 seconds; at 1 MB into data sets it was up to 5.6 seconds.
 *
 * Binary uploads have no such pause, although they can stand unread as long: a
 * single one takes clearly longer with it, and none of four parallel ones is
 * done any sooner. USS files and job submits have none either.
 */
#define RECV_YIELD_BYTES    (4 * 1024)

/** @brief That pause, in .01s units: 10 ms. Counts against no limit. */
#define RECV_YIELD_PAUSE    1

/** @brief One wait, in .01s units for cthread_timed_wait(): 50 ms. */
#define RECV_PAUSE          5

/** @brief Waits in a row without a byte that are tolerated: 10 s. */
#define RECV_SILENCE_MAX    200

/** @brief What one wait takes from the budget. */
#define RECV_WAIT_COST      205

/** @brief The budget of a request: 600 waits, 30 s, with nothing received. */
#define RECV_BUDGET_MAX     123000

/** @brief Waits of a whole request that are tolerated: 30 minutes. */
#define RECV_WAITS_MAX      36000

/** @brief RECV_OPS.recv: nothing there yet, wait for it (EWOULDBLOCK). */
#define RECV_WAIT           (-1)

/** @brief RECV_OPS.recv: interrupted, call again (EINTR). */
#define RECV_AGAIN          (-2)

/** @brief RECV_OPS.recv: the socket failed. */
#define RECV_ERROR          (-3)

/**
 * @brief What a request has used up so far.
 *
 * One per request, all zero at its start.
 */
typedef struct recv_state {
	int spent;      /**< Points taken from the budget */
	int waits;      /**< Waits of this request */
	int gave_up;    /**< Nonzero once a limit was reached */
	int unyielded;  /**< Bytes received since the last yield */
	int yield_every;/**< Yield after this many bytes; 0: never */
} RECV_STATE;

/**
 * @brief The services the receive loop needs.
 *
 * Every member is required. The instance is read-only -- keep it
 * `static const` in the caller, since MVSMF is link-edited RENT and a
 * writable static would S0C4.
 */
typedef struct recv_ops {
	/**
	 * One recv() of up to @p len bytes. Returns the number read, 0 when the
	 * client closed, or RECV_WAIT, RECV_AGAIN, RECV_ERROR.
	 */
	int  (*recv)(void *ctx, char *buf, int len);

	/** Pause one RECV_PAUSE. */
	void (*pause)(void *ctx);

	/** Pause one RECV_YIELD_PAUSE, so another task gets the CPU. */
	void (*yield)(void *ctx);

	/**
	 * Called once, when a limit is reached. @p waits is the number of waits
	 * that led to it: the ones in a row for a silent client, all waits of the
	 * request for the other two limits.
	 */
	void (*giveup)(void *ctx, int waits);
} RECV_OPS;

/**
 * @brief Read what is there, up to @p len bytes, waiting for the first one.
 *
 * Never asks recv() for more than RECV_PIECE_MAX bytes, so the result is short
 * of @p len whenever @p len is larger.
 *
 * @return Bytes read (>0), 0 when the client closed, -1 on a socket error or
 *         when the request has been given up.
 */
int recv_body_some(void *ctx, const RECV_OPS *ops, RECV_STATE *state,
	char *buf, int len) asm("BRV0001");

/**
 * @brief Read exactly @p len bytes, in pieces of at most RECV_PIECE_MAX.
 *
 * Takes what each recv() has (#594) and never asks for more than what is
 * still missing of @p len, so nothing behind it is consumed.
 *
 * @return Bytes read -- short only when the client closed -- or -1 on a socket
 *         error or when the request has been given up.
 */
int recv_body_all(void *ctx, const RECV_OPS *ops, RECV_STATE *state,
	char *buf, int len) asm("BRV0002");

#endif /* BODYRECV_H */
