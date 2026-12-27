#include "p9a_tile.h"
#include "fixture.h"

enum {
    BASE = 0x43c00000u, ID = 0x01c, EVENTS = 0x060, STREAM = 0x064,
    DDR_INPUT = 0x01000000u, DDR_OUTPUT = 0x01100000u, OCM_REPORT = 0x20000u,
    CASES = 2, SIDE = 7, CHANNELS = 512, CHUNK = 64, TAPS = 9,
    WEIGHT_WORDS = TAPS * CHANNELS * P9A_LANES / 4,
    INPUT_WORDS = P9A_POSITIONS * TAPS * CHANNELS / 4 + WEIGHT_WORDS + P9A_OUTPUT_COUNT,
    BUSY = 0x42555359u, PASS = 0x50415353u, FAIL = 0x4641494cu
};

/* Binary layout produced by prepare.py. Only the activation plane changes between runs. */
struct input {
    uint8_t fmap[CASES][SIDE * SIDE * CHANNELS];
    uint32_t weights[WEIGHT_WORDS];
    int32_t shortcut[P9A_OUTPUT_COUNT];
    struct p9a_conv2_config config;
};
_Static_assert(sizeof(struct input) == 87616, "DDR input layout");

struct report {
    uint32_t state, result, completed, starts, dones, reads;
    uint32_t words[CASES], matches[CASES];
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

/* Assemble the padded 3x3 windows from the unpadded HWC plane in PS DDR. */
static void load_tile(const volatile struct input *in, unsigned int test)
{
    volatile uint32_t *const stream = (volatile uint32_t *)(uintptr_t)(BASE + STREAM);
    for (unsigned int pos = 0; pos < P9A_POSITIONS; ++pos) {
        for (unsigned int chunk = 0; chunk < CHANNELS; chunk += CHUNK) {
            for (unsigned int tap = 0; tap < TAPS; ++tap) {
                int y = (int)(pos / 4 + tap / 3) - 1;
                int x = (int)(pos % 4 + tap % 3) - 1;
                for (unsigned int c = 0; c < CHUNK; c += 4) {
                    uint32_t word = 0;
                    if (y >= 0 && x >= 0 && y < SIDE && x < SIDE) {
                        unsigned int base = (y * SIDE + x) * CHANNELS + chunk + c;
                        for (unsigned int byte = 0; byte < 4; ++byte)
                            word |= (uint32_t)in->fmap[test][base + byte] << (byte * 8);
                    }
                    *stream = word;
                }
            }
        }
    }
    for (unsigned int chunk = 0; chunk < CHANNELS; chunk += CHUNK) {
        for (unsigned int tap = 0; tap < TAPS; ++tap) {
            unsigned int base = (tap * CHANNELS + chunk) * P9A_LANES / 4;
            for (unsigned int word = 0; word < CHUNK * P9A_LANES / 4; ++word)
                *stream = in->weights[base + word];
        }
    }
    for (unsigned int i = 0; i < P9A_OUTPUT_COUNT; ++i)
        *stream = (uint32_t)in->shortcut[i];
    __asm__ volatile("dsb sy" ::: "memory");
}

static int run_tiles(volatile struct report *out)
{
    const struct p9a_register_io io = {0, transfer};
    const volatile struct input *const in = (const volatile struct input *)DDR_INPUT;
    volatile int8_t *const scores = (volatile int8_t *)DDR_OUTPUT;
    struct p9a_conv2_config config;
    int8_t output[P9A_OUTPUT_COUNT];

    if (read_reg(ID) != 0x50394331u || read_reg(STREAM) != 0)
        return -1;
    for (unsigned int lane = 0; lane < P9A_LANES; ++lane) {
        config.bias[lane] = in->config.bias[lane];
        config.multiplier[lane] = in->config.multiplier[lane];
    }
    for (unsigned int test = 0; test < CASES; ++test) {
        load_tile(in, test);
        out->words[test] = read_reg(STREAM);
        if (out->words[test] != INPUT_WORDS) {
            out->result = P9A_REGISTER_ERROR;
            return -1;
        }
        out->result = p9a_run_conv2(&io, &config, 150000, output);
        uint32_t events = read_reg(EVENTS);
        out->starts = events & 0xffu;
        out->dones = (events >> 8) & 0xffu;
        out->reads = events >> 16;
        if (out->result != P9A_OK || out->starts != test + 1 || out->dones != test + 1 ||
            out->reads != (test + 1) * P9A_OUTPUT_COUNT || read_reg(STREAM) != 0)
            return -1;
        for (unsigned int i = 0; i < P9A_OUTPUT_COUNT; ++i) {
            scores[test * P9A_OUTPUT_COUNT + i] = output[i];
            if (output[i] == expected[test][i])
                out->matches[test]++;
        }
        out->completed = test + 1;
        if (out->matches[test] != P9A_OUTPUT_COUNT)
            return -1;
    }
    return 0;
}

void board_main(void)
{
    volatile struct report *const out = (volatile struct report *)OCM_REPORT;
    out->state = BUSY;
    out->result = P9A_REGISTER_ERROR;
    out->completed = 0;
    out->starts = 0;
    out->dones = 0;
    out->reads = 0;
    for (unsigned int i = 0; i < CASES; ++i) {
        out->words[i] = 0;
        out->matches[i] = 0;
    }
    int code = run_tiles(out);
    __asm__ volatile("dsb sy" ::: "memory");
    out->state = code == 0 ? PASS : FAIL;
    __asm__ volatile("dsb sy" ::: "memory");
}
