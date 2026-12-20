#include "../ps/p9a_tile.h"

/* XSim DPI exports. Imported/exported SV tasks return a disable status in C. */
extern int p9a_sim_transfer(unsigned int write, unsigned int offset, unsigned int value,
                           unsigned int *read_value, unsigned int *access_error);
extern int p9a_fixture_bias(unsigned int lane);
extern int p9a_fixture_multiplier(unsigned int lane);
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

int p9a_sim_run(unsigned int poll_limit, int *result)
{
    const struct p9a_register_io io = {0, sim_transfer};
    struct p9a_conv2_config config;
    int8_t output[P9A_OUTPUT_COUNT];

    for (unsigned int lane = 0; lane < P9A_LANES; ++lane) {
        config.bias[lane] = p9a_fixture_bias(lane);
        config.multiplier[lane] = p9a_fixture_multiplier(lane);
    }
    *result = p9a_run_conv2(&io, &config, poll_limit, output);
    if (*result == P9A_OK) {
        for (unsigned int index = 0; index < P9A_OUTPUT_COUNT; ++index)
            p9a_capture_result(index, output[index]);
    }
    return 0;
}
