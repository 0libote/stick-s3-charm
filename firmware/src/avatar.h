#pragma once

#include <array>
#include <cstdint>

namespace charm {
using Avatar = std::array<uint8_t, 20>;
constexpr uint8_t avatarCommand = 0xA1;

inline bool validAvatar(const Avatar& avatar) {
    if (avatar[0] != avatarCommand || avatar[1] > 3) return false;
    for (unsigned i = 2; i < avatar.size(); ++i) {
        if (avatar[i]) return true;
    }
    return avatar[1] == 0;
}

inline bool classicAvatar(const Avatar& avatar) {
    for (unsigned i = 2; i < avatar.size(); ++i) {
        if (avatar[i]) return false;
    }
    return true;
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
