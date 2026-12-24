#include "p9a_tile.h"

/* Byte offsets and bit assignments match p9a_tile_regs.sv. */
enum {
    REG_CONTROL = 0x000,
    REG_STATUS = 0x004,
    REG_MODE = 0x008,
    REG_ORIGIN_Y = 0x00c,
    REG_ORIGIN_X = 0x010,
    REG_CHANNEL_BASE = 0x014,
    REG_BIAS = 0x020,
    REG_MULTIPLIER = 0x040,
    REG_OUTPUT = 0x100,
    CONTROL_START = 1u << 0,
    STATUS_DONE = 1u << 1,
    STATUS_OVERFLOW = 1u << 2,
    MODE_CONV2 = 2
};

static int write_reg(const struct p9a_register_io *io, uint32_t offset, uint32_t value)
{
    return io->transfer(io->context, 1, offset, &value);
}

static enum p9a_result run_tile(const struct p9a_register_io *io,
                                const struct p9a_tile_origin *origin,
                                const struct p9a_conv2_config *config,
                                unsigned int poll_limit,
                                int8_t output[P9A_OUTPUT_COUNT])
{
    uint32_t status = 0;

    if (poll_limit == 0)
        return P9A_TIMEOUT;
    if (write_reg(io, REG_MODE, MODE_CONV2) ||
        write_reg(io, REG_ORIGIN_Y, origin->y) ||
        write_reg(io, REG_ORIGIN_X, origin->x) ||
        write_reg(io, REG_CHANNEL_BASE, origin->channel_base))
        return P9A_REGISTER_ERROR;

    for (unsigned int lane = 0; lane < P9A_LANES; ++lane) {
        if (write_reg(io, REG_BIAS + 4u * lane, (uint32_t)config->bias[lane]) ||
            write_reg(io, REG_MULTIPLIER + 4u * lane, (uint32_t)config->multiplier[lane]))
            return P9A_REGISTER_ERROR;
    }
    if (write_reg(io, REG_CONTROL, CONTROL_START))
        return P9A_REGISTER_ERROR;

    for (unsigned int poll = 0; poll < poll_limit; ++poll) {
        if (io->transfer(io->context, 0, REG_STATUS, &status))
            return P9A_REGISTER_ERROR;
        if (status & STATUS_OVERFLOW)
            return P9A_OVERFLOW;
        if (status & STATUS_DONE)
            break;
    }
    if (!(status & STATUS_DONE))
        return P9A_TIMEOUT;

    for (unsigned int index = 0; index < P9A_OUTPUT_COUNT; ++index) {
        uint32_t word;
        if (io->transfer(io->context, 0, REG_OUTPUT + 4u * index, &word))
            return P9A_REGISTER_ERROR;
        if (word <= INT8_MAX)
            output[index] = (int8_t)word;
        else if (word >= UINT32_MAX - INT8_MAX)
            output[index] = (int8_t)(-1 - (int32_t)(UINT32_MAX - word));
        else
            return P9A_RESULT_RANGE;
    }
    return P9A_OK;
}

enum p9a_result p9a_run_conv2(const struct p9a_register_io *io,
                             const struct p9a_conv2_config *config,
                             unsigned int poll_limit,
                             int8_t output[P9A_OUTPUT_COUNT])
{
    const struct p9a_tile_origin top_left = {0, 0, 0};
    return run_tile(io, &top_left, config, poll_limit, output);
}

enum p9a_result p9a_run_conv2_tiles(const struct p9a_register_io *io,
                                   struct p9a_conv2_job jobs[],
                                   unsigned int count, unsigned int *completed)
{
    *completed = 0;
    for (unsigned int index = 0; index < count; ++index) {
        struct p9a_conv2_job *job = &jobs[index];
        enum p9a_result result = run_tile(io, &job->origin, &job->config,
                                          job->poll_limit, job->output);
        if (result != P9A_OK)
            return result;
        *completed = index + 1;
    }
    return P9A_OK;
}
