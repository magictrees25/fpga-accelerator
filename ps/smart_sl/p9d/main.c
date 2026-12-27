#include "p9a_tile.h"
#include "fixture.h"

enum {
    BASE = 0x43c00000u, ID = 0x01c, EVENTS = 0x060, STREAM = 0x064, COUNTS = 0x068,
    DDR_INPUT = 0x01000000u, DDR_OUTPUT = 0x01400000u, OCM_REPORT = 0x20000u,
    SIDE = 7, CHANNELS = 512, PLANE = SIDE * SIDE * CHANNELS, CHUNK = 64, TAPS = 9,
    GROUPS = CHANNELS / P9A_LANES, FULL_TILES = 4 * GROUPS,
    SMOKE_TILES = sizeof(smoke_origins) / sizeof(smoke_origins[0]),
    INPUT_WORDS = P9A_POSITIONS * TAPS * CHANNELS / 4 + TAPS * CHANNELS * P9A_LANES / 4 + P9A_OUTPUT_COUNT,
    BUSY = 0x42555359u, PASS = 0x50415353u, FAIL = 0x4641494cu
};

/* The DDR tensors retain their original layout. Four INT8 values share each word. */
struct input {
    uint32_t fmap[PLANE / 4];
    uint32_t weights[TAPS][CHANNELS][CHANNELS / 4];
    int32_t shortcut[PLANE];
    int32_t bias[CHANNELS], multiplier[CHANNELS];
};
_Static_assert(sizeof(struct input) == 2488832, "DDR input layout");
_Static_assert(sizeof(expected) == PLANE && sizeof(tail_reference) == CHANNELS, "Reference layout");

/* XSDB writes the requested Tile count in state before the CPU takes ownership. */
struct report {
    uint32_t state, result, target, completed, starts, dones, reads, words;
    uint32_t valid, tail, valid_matches, tail_matches;
};

static int transfer(void *context, unsigned int write, uint32_t offset, uint32_t *value)
{
    (void)context;
    volatile uint32_t *reg = (volatile uint32_t *)(uintptr_t)(BASE + offset);
    if (write)
        *reg = *value;
    else
        *value = *reg;
    __asm__ volatile("dsb sy" ::: "memory");
    return 0;
}

static uint32_t read_reg(uint32_t offset)
{
    uint32_t value;
    transfer(0, 0, offset, &value);
    return value;
}

static struct p9a_tile_origin origin_for(unsigned int index, unsigned int target)
{
    if (target == SMOKE_TILES)
        return smoke_origins[index];
    struct p9a_tile_origin origin;
    origin.y = 4 * (index / (2 * GROUPS));
    origin.x = 4 * ((index / GROUPS) % 2);
    origin.channel_base = (index % GROUPS) * P9A_LANES;
    return origin;
}

static void load_tile(const volatile struct input *in, const struct p9a_tile_origin *origin)
{
    volatile uint32_t *const stream = (volatile uint32_t *)(uintptr_t)(BASE + STREAM);
    for (unsigned int pos = 0; pos < P9A_POSITIONS; ++pos) {
        unsigned int row = origin->y + pos / 4;
        unsigned int col = origin->x + pos % 4;
        for (unsigned int chunk = 0; chunk < CHANNELS; chunk += CHUNK) {
            for (unsigned int tap = 0; tap < TAPS; ++tap) {
                int y = (int)(row + tap / 3) - 1;
                int x = (int)(col + tap % 3) - 1;
                /* A padded output has a zero window, even if its halo would be in bounds. */
                int valid = row < SIDE && col < SIDE && y >= 0 && x >= 0 && y < SIDE && x < SIDE;
                for (unsigned int c = 0; c < CHUNK; c += 4) {
                    uint32_t word = 0;
                    if (valid)
                        word = in->fmap[((y * SIDE + x) * CHANNELS + chunk + c) / 4];
                    *stream = word;
                }
            }
        }
    }
    for (unsigned int chunk = 0; chunk < CHANNELS; chunk += CHUNK) {
        for (unsigned int tap = 0; tap < TAPS; ++tap) {
            for (unsigned int c = 0; c < CHUNK; ++c) {
                unsigned int word = origin->channel_base / 4;
                *stream = in->weights[tap][chunk + c][word];
                *stream = in->weights[tap][chunk + c][word + 1];
            }
        }
    }
    for (unsigned int pos = 0; pos < P9A_POSITIONS; ++pos) {
        unsigned int y = origin->y + pos / 4;
        unsigned int x = origin->x + pos % 4;
        unsigned int base = (y * SIDE + x) * CHANNELS + origin->channel_base;
        for (unsigned int lane = 0; lane < P9A_LANES; ++lane)
            *stream = y < SIDE && x < SIDE ? (uint32_t)in->shortcut[base + lane] : 0;
    }
    __asm__ volatile("dsb sy" ::: "memory");
}

static void store_tile(volatile struct report *out, const struct p9a_conv2_job *job)
{
    volatile int8_t *const scores = (volatile int8_t *)DDR_OUTPUT;
    for (unsigned int pos = 0; pos < P9A_POSITIONS; ++pos) {
        unsigned int y = job->origin.y + pos / 4;
        unsigned int x = job->origin.x + pos % 4;
        for (unsigned int lane = 0; lane < P9A_LANES; ++lane) {
            unsigned int channel = job->origin.channel_base + lane;
            int8_t value = job->output[pos * P9A_LANES + lane];
            if (y < SIDE && x < SIDE) {
                unsigned int index = (y * SIDE + x) * CHANNELS + channel;
                scores[index] = value;
                out->valid++;
                if (value == expected[index])
                    out->valid_matches++;
            } else {
                out->tail++;
                if (value == tail_reference[channel])
                    out->tail_matches++;
            }
        }
    }
}

static int run_layer(volatile struct report *out)
{
    const struct p9a_register_io io = {0, transfer};
    const volatile struct input *const in = (const volatile struct input *)DDR_INPUT;
    struct p9a_conv2_job job;
    job.poll_limit = 150000;
    if ((out->target != SMOKE_TILES && out->target != FULL_TILES) ||
        read_reg(ID) != 0x50394431u || read_reg(STREAM) != 0)
        return -1;

    for (unsigned int tile = 0; tile < out->target; ++tile) {
        job.origin = origin_for(tile, out->target);
        for (unsigned int lane = 0; lane < P9A_LANES; ++lane) {
            unsigned int channel = job.origin.channel_base + lane;
            job.config.bias[lane] = in->bias[channel];
            job.config.multiplier[lane] = in->multiplier[channel];
        }
        load_tile(in, &job.origin);
        uint32_t words = read_reg(STREAM);
        out->words += words;
        if (words != INPUT_WORDS) {
            out->result = P9A_REGISTER_ERROR;
            return -1;
        }
        unsigned int completed;
        out->result = p9a_run_conv2_tiles(&io, &job, 1, &completed);
        uint32_t counts = read_reg(COUNTS);
        out->starts = counts & 0xffffu;
        out->dones = counts >> 16;
        out->reads = read_reg(EVENTS) >> 16;
        if (out->result != P9A_OK || completed != 1 || out->starts != tile + 1 ||
            out->dones != tile + 1 || out->reads != (tile + 1) * P9A_OUTPUT_COUNT ||
            read_reg(STREAM) != 0)
            return -1;
        store_tile(out, &job);
        out->completed = tile + 1;
    }
    unsigned int required = out->target == FULL_TILES ? PLANE : SIDE * SIDE * 2 * P9A_LANES;
    return out->valid == required && out->valid_matches == required &&
           out->tail == out->reads - required && out->tail_matches == out->tail ? 0 : -1;
}

void board_main(void)
{
    volatile struct report *const out = (volatile struct report *)OCM_REPORT;
    out->target = out->state;
    out->state = BUSY;
    out->result = P9A_REGISTER_ERROR;
    out->completed = 0;
    out->starts = 0;
    out->dones = 0;
    out->reads = 0;
    out->words = 0;
    out->valid = 0;
    out->tail = 0;
    out->valid_matches = 0;
    out->tail_matches = 0;
    int code = run_layer(out);
    __asm__ volatile("dsb sy" ::: "memory");
    out->state = code == 0 ? PASS : FAIL;
    __asm__ volatile("dsb sy" ::: "memory");
}
