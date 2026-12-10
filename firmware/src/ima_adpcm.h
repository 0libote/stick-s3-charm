#pragma once

#include <algorithm>
#include <cstdint>

namespace charm {
class ImaAdpcm {
public:
    uint8_t encode(int16_t sample) {
        static constexpr int steps[] = {
            7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37,
            41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173,
            190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
            724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
            2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894,
            6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289,
            16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
        };
        static constexpr int adjustment[] = {-1, -1, -1, -1, 2, 4, 6, 8};
        int difference = sample - predictor;
        const uint8_t sign = difference < 0 ? 8 : 0;
        if (sign) difference = -difference;
        int step = steps[index];
        int delta = step >> 3;
        uint8_t code = 0;
        for (uint8_t bit = 4; bit; bit >>= 1, step >>= 1) {
            if (difference >= step) {
                code |= bit;
                difference -= step;
                delta += step;
            }
        }
        predictor = std::max(-32768, std::min(32767, predictor + (sign ? -delta : delta)));
        index = std::max(0, std::min(88, index + adjustment[code]));
        return sign | code;
    }

private:
    int predictor = 0;
    int index = 0;
};
}
