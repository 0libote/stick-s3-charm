#pragma once

#include <array>
#include <cstdint>

namespace charm {
using Avatar = std::array<uint8_t, 20>;
constexpr uint8_t avatarCommand = 0xA1;

// Matches avatars/sprout.json.
constexpr Avatar defaultAvatar{avatarCommand, 0x01, 0x01, 0x80, 0x38, 0x06, 0x00, 0x40, 0x1f, 0x83,
    0xfc, 0x7f, 0xe6, 0xf6, 0x6f, 0x67, 0xfe, 0x39, 0xc1, 0xf8};

inline bool validAvatar(const Avatar& avatar) {
    if (avatar[0] != avatarCommand || avatar[1] > 3) return false;
    for (unsigned i = 2; i < avatar.size(); ++i) {
        if (avatar[i]) return true;
    }
    return false;
}

inline uint16_t avatarChecksum(const Avatar& avatar) {
    uint16_t crc = 0xffff;
    for (uint8_t byte : avatar) {
        crc ^= uint16_t(byte) << 8;
        for (int bit = 0; bit < 8; ++bit) {
            crc = (crc << 1) ^ ((crc & 0x8000) ? 0x1021 : 0);
        }
    }
    return crc;
}
}
