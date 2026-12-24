#include "../ps/p9a_tile.h"

/* XSim DPI exports. Imported/exported SV tasks return a disable status in C. */
extern int p9a_sim_transfer(unsigned int write, unsigned int offset, unsigned int value,
                           unsigned int *read_value, unsigned int *access_error);
extern int p9a_fixture_bias(unsigned int channel);
extern int p9a_fixture_multiplier(unsigned int channel);
extern void p9a_capture_result(unsigned int index, int value);

static int sim_transfer(void *context, unsigned int write, uint32_t offset, uint32_t *value)
{
    unsigned int read_value, access_error;
    (void)context;
    if (p9a_sim_transfer(write, offset, write ? *value : 0, &read_value, &access_error))
        return -1;
    if (access_error)
        return -1;
    if (!write)
        *value = read_value;
    return 0;
}

/* Keep the same origin and channel order as the P8-C eight-Tile reference. */
static const struct p9a_tile_origin origins[] = {
    {0, 0, 0}, {4, 0, 504}, {0, 4, 0}, {4, 4, 504},
    {4, 0, 0}, {0, 0, 504}, {4, 4, 0}, {0, 4, 504}
};

int p9a_sim_run(unsigned int count, unsigned int poll_limit, unsigned int stall_tile,
                unsigned int timeout_polls, int *result, unsigned int *completed)
{
    const struct p9a_register_io io = {0, sim_transfer};
    struct p9a_conv2_job jobs[sizeof(origins) / sizeof(origins[0])];

    if (count == 0 || count > sizeof(origins) / sizeof(origins[0]) || stall_tile > count) {
        *completed = 0;
        *result = P9A_REGISTER_ERROR;
        return 0;
    }
    for (unsigned int tile = 0; tile < count; ++tile) {
        struct p9a_conv2_job *job = &jobs[tile];
        job->origin = origins[tile];
        job->poll_limit = (tile + 1 == stall_tile) ? timeout_polls : poll_limit;
        for (unsigned int lane = 0; lane < P9A_LANES; ++lane) {
            unsigned int channel = job->origin.channel_base + lane;
            job->config.bias[lane] = p9a_fixture_bias(channel);
            job->config.multiplier[lane] = p9a_fixture_multiplier(channel);
        }
    }
    if (count == 1) {
        *result = p9a_run_conv2(&io, &jobs[0].config, jobs[0].poll_limit, jobs[0].output);
        *completed = (*result == P9A_OK);
    } else {
        *result = p9a_run_conv2_tiles(&io, jobs, count, completed);
    }
    for (unsigned int tile = 0; tile < *completed; ++tile) {
        for (unsigned int index = 0; index < P9A_OUTPUT_COUNT; ++index)
            p9a_capture_result(tile * P9A_OUTPUT_COUNT + index, jobs[tile].output[index]);
    }
    return 0;
}
