#ifndef P9A_TILE_H
#define P9A_TILE_H

#include <stdint.h>

enum {
    P9A_POSITIONS = 16,
    P9A_LANES = 8,
    P9A_OUTPUT_COUNT = P9A_POSITIONS * P9A_LANES
};

enum p9a_result {
    P9A_OK,
    P9A_TIMEOUT,
    P9A_REGISTER_ERROR,
    P9A_OVERFLOW,
    P9A_RESULT_RANGE
};

struct p9a_conv2_config {
    int32_t bias[P9A_LANES];
    int32_t multiplier[P9A_LANES];
};

struct p9a_tile_origin {
    uint32_t y;
    uint32_t x;
    uint32_t channel_base;
};

struct p9a_conv2_job {
    struct p9a_tile_origin origin;
    struct p9a_conv2_config config;
    unsigned int poll_limit;
    int8_t output[P9A_OUTPUT_COUNT];
};

struct p9a_register_io {
    void *context;
    /* Return zero on a completed access. A read fills in *value. */
    int (*transfer)(void *context, unsigned int write, uint32_t offset, uint32_t *value);
};

/* Results are position-major, then output channel. The caller resets the device
 * before retrying a timed-out operation that may still be active. */
enum p9a_result p9a_run_conv2(const struct p9a_register_io *io,
                             const struct p9a_conv2_config *config,
                             unsigned int poll_limit,
                             int8_t output[P9A_OUTPUT_COUNT]);

/* Stop at the first error. Only the first *completed jobs have valid output.
 * Each job has its own status-poll budget and a 4x4x8 position-major result. */
enum p9a_result p9a_run_conv2_tiles(const struct p9a_register_io *io,
                                   struct p9a_conv2_job jobs[],
                                   unsigned int count, unsigned int *completed);

#endif
