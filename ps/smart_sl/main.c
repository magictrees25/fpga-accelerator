#include "p9a_tile.h"
#include "fixture.h"

enum {
    BASE = 0x43c00000u,
    CONTROL = 0x000,
    STATUS = 0x004,
    STALL_AT = 0x018,
    ID = 0x01c,
    EVENTS = 0x060,
    OUTPUT = 0x100,
    TILE_COUNT = sizeof(origins) / sizeof(origins[0]),
    MAX_POLLS = 150000,
    TIMEOUT_POLLS = 32,
    PASS = 0x50415353u,
    FAIL = 0x4641494cu,
    BUSY = 0x42555359u
};

/* XSDB supplies the stall target in the first word before starting the CPU.
 * The CPU then publishes a 16-word header followed by completed results. */
struct report {
    uint32_t state, result, starts, dones, completed, reads, valid_matches, tail_matches;
    uint32_t polls[TILE_COUNT];
    int32_t output[TILE_COUNT * P9A_OUTPUT_COUNT];
};

struct counters {
    unsigned int starts, reads;
    volatile uint32_t *polls;
};

static uint32_t read_reg(uint32_t offset)
{
    uint32_t word = *(volatile uint32_t *)(uintptr_t)(BASE + offset);
    __asm__ volatile("dsb sy" ::: "memory");
    return word;
}

static void write_reg(uint32_t offset, uint32_t value)
{
    *(volatile uint32_t *)(uintptr_t)(BASE + offset) = value;
    __asm__ volatile("dsb sy" ::: "memory");
}

static int access_reg(void *context, unsigned int write, uint32_t offset, uint32_t *value)
{
    struct counters *counts = context;
    if (write) {
        write_reg(offset, *value);
        if (offset == CONTROL)
            counts->starts++;
    } else {
        *value = read_reg(offset);
        if (offset == STATUS)
            counts->polls[counts->starts - 1]++;
        if (offset >= OUTPUT)
            counts->reads++;
    }
    return 0;
}

static void prepare_jobs(struct p9a_conv2_job jobs[], uint32_t stall_at)
{
    for (unsigned int tile = 0; tile < TILE_COUNT; ++tile) {
        struct p9a_conv2_job *job = &jobs[tile];
        job->origin = origins[tile];
        job->poll_limit = tile + 1 == stall_at ? TIMEOUT_POLLS : MAX_POLLS;
        const unsigned int group = job->origin.channel_base == 0 ? 0 : P9A_LANES;
        for (unsigned int lane = 0; lane < P9A_LANES; ++lane) {
            job->config.bias[lane] = bias[group + lane];
            job->config.multiplier[lane] = multiplier[group + lane];
        }
    }
}

static void collect_results(volatile struct report *out, const struct p9a_conv2_job jobs[])
{
    for (unsigned int tile = 0; tile < out->completed; ++tile) {
        const struct p9a_conv2_job *job = &jobs[tile];
        for (unsigned int i = 0; i < P9A_OUTPUT_COUNT; ++i) {
            unsigned int index = tile * P9A_OUTPUT_COUNT + i;
            unsigned int pos = i / P9A_LANES;
            unsigned int y = job->origin.y + pos / 4;
            unsigned int x = job->origin.x + pos % 4;
            out->output[index] = job->output[i];
            if (job->output[i] == expected[index]) {
                if (y < 7 && x < 7)
                    out->valid_matches++;
                else
                    out->tail_matches++;
            }
        }
    }
}

static int run_schedule(volatile struct report *out, uint32_t stall_at)
{
    struct p9a_conv2_job jobs[TILE_COUNT];
    struct counters counts = {0, 0, out->polls};
    const struct p9a_register_io io = {&counts, access_reg};
    unsigned int completed;

    if ((stall_at != 0 && stall_at != 2) || read_reg(ID) != 0x50394231u)
        return -1;
    write_reg(STALL_AT, stall_at);
    if (read_reg(STALL_AT) != stall_at)
        return -1;

    prepare_jobs(jobs, stall_at);
    out->result = p9a_run_conv2_tiles(&io, jobs, TILE_COUNT, &completed);
    out->completed = completed;
    const uint32_t events = read_reg(EVENTS);
    out->starts = events & 0xffu;
    out->dones = (events >> 8) & 0xffu;
    out->reads = events >> 16;
    collect_results(out, jobs);

    if (out->starts != counts.starts || out->dones != completed ||
        out->reads != counts.reads || out->reads != completed * P9A_OUTPUT_COUNT)
        return -1;
    if (stall_at == 2) {
        if (out->result != P9A_TIMEOUT || out->starts != 2 || completed != 1 ||
            out->polls[1] != TIMEOUT_POLLS || out->valid_matches != P9A_OUTPUT_COUNT)
            return -1;
    } else if (out->result != P9A_OK || out->starts != TILE_COUNT || completed != TILE_COUNT ||
               out->valid_matches != 784 || out->tail_matches != 240) {
        return -1;
    }
    return 0;
}

void board_main(void)
{
    volatile struct report *const out = (volatile struct report *)0x20000u;
    const uint32_t stall_at = out->state;
    out->state = BUSY;
    out->result = P9A_REGISTER_ERROR;
    out->starts = 0;
    out->dones = 0;
    out->completed = 0;
    out->reads = 0;
    out->valid_matches = 0;
    out->tail_matches = 0;
    for (unsigned int tile = 0; tile < TILE_COUNT; ++tile)
        out->polls[tile] = 0;

    int code = run_schedule(out, stall_at);
    __asm__ volatile("dsb sy" ::: "memory");
    out->state = code == 0 ? PASS : FAIL;
    __asm__ volatile("dsb sy" ::: "memory");
}
