#ifndef JOBSAPI_MSG_H
#define JOBSAPI_MSG_H

/**
 * @file jobsapi_msg.h
 * @brief Error messages and reason codes for Jobs API
 *
 * Defines error messages and reason codes used in the Jobs API responses.
 */

/** @brief Error message for server errors */
#define ERR_MSG_SERVER_ERROR "Internal server error occurred"

/** @brief Error message for job not found */
#define ERR_MSG_JOB_NOT_FOUND "Job '%s(%s)' not found"

/** @brief Error message for invalid query parameters */
#define ERR_MSG_INVALID_QUERY "Invalid query parameters"

/** @brief Error message for invalid request content */
#define ERR_MSG_INVALID_REQUEST "Invalid request content or format"

/** @brief Error message for STC purge attempt */
#define ERR_MSG_STC_PURGE "Cannot purge a started task"

/** @brief Detail of the refusal to purge a job the caller may read but not purge (#440) */
#define ERR_MSG_JOB_PURGE_DENIED "Authorization failed - You may not purge this job."

/** @brief Detail of the refusal to cancel a job the caller may read but not cancel (#417) */
#define ERR_MSG_JOB_CANCEL_DENIED "Authorization failed - You may not cancel this job."

/** @brief Error message for cancelling a started task or a TSO user */
#define ERR_MSG_STC_CANCEL "Cannot cancel a started task or a TSO user"

/** @brief Error message for cancelling a job that has already finished */
#define ERR_MSG_JOB_ON_OUTPUT_QUEUE "Job '%s(%s)' is on the output queue and is not running"

/** @brief Error messages for the body of PUT on a job (#417) */
#define ERR_MSG_JOB_REQUEST_MISSING "Request does not contain a valid job update request"
#define ERR_MSG_JOB_REQUEST_UNKNOWN "Update request is not 'cancel', 'hold' or 'release'"
#define ERR_MSG_JOB_REQUEST_NOT_IMPLEMENTED "Update request '%s' is not implemented"

/** @brief Purge feedback `message` when JES2 accepted the purge but the job is still on the queue (#426) */
#define MSG_PURGE_PENDING "Purge requested. JES2 keeps the job marked for purge until the output it holds is released."

/** @brief Error message for incorrect JES VSAM handle */
#define ERR_MSG_INCORRECT_JES_VSAM_HANDLE "Unable to open JES2 checkpoint and spool datasets"

/** @brief Error categories */
#define CATEGORY_SERVICE 6      /**< Service related error */
#define CATEGORY_VSAM 7         /**< VSAM related error */
#define CATEGORY_UNEXPECTED 8   /**< Unexpected error */

/** @brief Error message for missing file field in JSON body */
#define ERR_MSG_MISSING_FILE_FIELD "Missing or invalid 'file' field in request body"

/** @brief Error message for dataset open failure */
#define ERR_MSG_SUBMIT_FILE_OPEN "Cannot open dataset: %s"

/** @brief Error reason codes */
#define REASON_SERVER_ERROR 1           /**< Internal server error */
#define REASON_JOB_NOT_FOUND 2         /**< Job not found */
#define REASON_INVALID_QUERY 3         /**< Invalid query parameters */
#define REASON_INVALID_REQUEST 4       /**< Invalid request content */
#define REASON_STC_PURGE 5            /**< Cannot purge STC */
#define REASON_INCORRECT_JES_VSAM_HANDLE 6  /**< JES VSAM handle error */
#define REASON_MISSING_FILE_FIELD 7    /**< Missing file field in JSON */
#define REASON_SUBMIT_FILE_OPEN 8      /**< Cannot open dataset */
#define REASON_JES_BUSY 9             /**< JES2 resources busy */
#define REASON_SPOOL_GONE 10          /**< Spool dataset purged by JES2 */
#define REASON_SPOOL_READ 11          /**< Spool read failed or truncated */
#define REASON_JOBCARD_TOO_LONG 12    /**< JOB card leaves no room for the injected operands */

#define REASON_STC_CANCEL 13          /**< Cannot cancel a started task or TSO user */
#define REASON_JOB_ON_OUTPUT_QUEUE 14 /**< Cancel of a job that is not running */
#define REASON_JOB_REQUEST_NOT_IMPLEMENTED 15 /**< hold / release (#424) */
#define REASON_JCL_NUL_BYTE 16        /**< X'00' in the JCL to submit (#699) */
#define REASON_SUBMIT_VOLUME_NOT_MOUNTED 17 /**< data set to submit from (#707) */

/** @brief Error message for JCL holding a X'00' byte, with the line number */
#define ERR_MSG_JCL_NUL_BYTE \
  "JCL line %d holds a X'00' byte; the job was not submitted"

/** A volume of the data set to submit from is not mounted (#707) */
#define ERR_MSG_SUBMIT_VOLUME_NOT_MOUNTED "A volume of the data set is not mounted"

/** @brief Error message for JES2 busy */
#define ERR_MSG_JES_BUSY "JES2 subsystem is busy, please retry"

/** @brief Error message for spool output JES2 has already purged */
#define ERR_MSG_SPOOL_GONE                                                     \
  "Spool output for job '%.8s(%.8s)' DD id %u is no longer on the spool"

/** @brief Error message for a JOB card mvsMF cannot continue

    mvsMF adds NOTIFY= (when the card carries none), USER= and PASSWORD= on a
    continuation card of its own, so the last line of the submitted card must
    end with a comma. A line that ends before column 71 takes one; a line that
    ends in column 71 gives its last operand to a card of its own (#395). What
    is still refused is a line with no operand separator to cut at, one past
    column 71, or an operand too wide for a continuation card. Before #307 this
    was reported as "no valid JOB card found", which sent people looking for a
    missing card (#130). */
#define ERR_MSG_JOBCARD_TOO_LONG                                               \
  "JOB card cannot be continued: no room for the comma that joins it to the " \
  "NOTIFY, USER and PASSWORD operands mvsMF adds"

/** @brief Error message for a spool read that failed or was truncated */
#define ERR_MSG_SPOOL_READ                                                     \
  "Unable to read spool output for job '%.8s(%.8s)' DD id %u: %s"

#endif // JOBSAPI_MSG_H
