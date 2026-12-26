#include "p9a_tile.h"
#include "fixture.h"

enum {
    BASE = 0x43c00000u,
    STATUS = 0x004,
    STALL = 0x018,
    ID = 0x01c,
    OUTPUT = 0x100,
    MAX_POLLS = 150000,
    TIMEOUT_POLLS = 32,
    PASS = 0x50415353u,
    FAIL = 0x4641494cu,
    BUSY = 0x42555359u
};

/* Word layout shared with run_jtag.tcl. Publish the state last. */
struct report {
    uint32_t state, result, matches, polls, reads;
    uint32_t timeout_result, timeout_polls, timeout_reads;
    uint32_t output[P9A_OUTPUT_COUNT];
};

struct counters {
    unsigned int polls, reads;
};

#ifdef P9A_SIM
extern int p9a_axi_access(unsigned int write, unsigned int address, unsigned int data,
                          unsigned int *read_value, unsigned int *error);
#endif

static int access_reg(void *context, unsigned int write, uint32_t offset, uint32_t *value)
{
    struct counters *counts = context;
#ifdef P9A_SIM
    unsigned int read_value, error;
    if (p9a_axi_access(write, BASE + offset, write ? *value : 0, &read_value, &error) || error)
        return -1;
    if (!write)
        *value = read_value;
#else
    volatile uint32_t *reg = (volatile uint32_t *)(uintptr_t)(BASE + offset);
    if (write)
        *reg = *value;
    else
        *value = *reg;
    __asm__ volatile("dsb sy" ::: "memory");
#endif
    if (!write && offset == STATUS)
        counts->polls++;
    if (!write && offset >= OUTPUT)
        counts->reads++;
    return 0;
}

static int run_test(volatile struct report *out)
{
    struct counters counts = {0, 0};
    const struct p9a_register_io io = {&counts, access_reg};
    struct p9a_conv2_config config;
    int8_t output[P9A_OUTPUT_COUNT];
    uint32_t value;

    out->state = BUSY;
    out->result = P9A_REGISTER_ERROR;
    out->matches = 0;
    out->polls = 0;
    out->reads = 0;
    out->timeout_result = P9A_REGISTER_ERROR;
    out->timeout_polls = 0;
    out->timeout_reads = 0;
    if (access_reg(&counts, 0, ID, &value) || value != 0x50394131u)
        return -1;

    for (unsigned int lane = 0; lane < P9A_LANES; ++lane) {
        config.bias[lane] = bias[lane];
        config.multiplier[lane] = multiplier[lane];
    }
    out->result = p9a_run_conv2(&io, &config, MAX_POLLS, output);
    out->polls = counts.polls;
    out->reads = counts.reads;
    if (out->result != P9A_OK || counts.reads != P9A_OUTPUT_COUNT)
        return -1;

    for (unsigned int i = 0; i < P9A_OUTPUT_COUNT; ++i) {
        out->output[i] = (uint32_t)(int32_t)output[i];
        if (output[i] == expected[i])
            out->matches++;
    }
    if (out->matches != P9A_OUTPUT_COUNT)
        return -1;

    /* Leave the loader stalled until the next PL reset. */
    value = 1;
    if (access_reg(&counts, 1, STALL, &value))
        return -1;
    counts.polls = 0;
    counts.reads = 0;
    out->timeout_result = p9a_run_conv2(&io, &config, TIMEOUT_POLLS, output);
    out->timeout_polls = counts.polls;
    out->timeout_reads = counts.reads;
    if (out->timeout_result != P9A_TIMEOUT || counts.polls != TIMEOUT_POLLS || counts.reads)
        return -1;
    return 0;
}

#ifdef P9A_SIM
int p9a_sim_board(int *ok, unsigned int *polls, unsigned int *matched,
                  unsigned int *timeout_polls, unsigned int *timeout_reads)
{
    struct report result;
    *ok = run_test(&result) == 0;
    *polls = result.polls;
    *matched = result.matches;
    *timeout_polls = result.timeout_polls;
    *timeout_reads = result.timeout_reads;
    return 0;
}
#else
void p9a_main(void)
{
    volatile struct report *const report = (volatile struct report *)0x20000u;
    int code = run_test(report);
    __asm__ volatile("dsb sy" ::: "memory");
    report->state = code == 0 ? PASS : FAIL;
    __asm__ volatile("dsb sy" ::: "memory");
}
#endif
