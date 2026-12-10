#include "ima_adpcm.h"
#include <cassert>

int main() {
    const int16_t samples[] = {0, 1000, -1000, 22000, -22000, 32767, -32768, 500, 0, 0};
    const uint8_t expected[] = {0x70, 0x7f, 0x7f, 0x5f, 0x0a};
    charm::ImaAdpcm encoder;
    for (unsigned i = 0; i < sizeof(expected); ++i) {
        const auto low = encoder.encode(samples[2 * i]);
        const auto high = encoder.encode(samples[2 * i + 1]);
        assert((low | (high << 4)) == expected[i]);
    }
}
