#pragma once

#include "avatar.h"

namespace charm {
struct AvatarStep {
    uint8_t pose;
    int8_t x, y;
};

struct AvatarMotion {
    Avatar frames[4];
    AvatarStep steps[20];
};

constexpr AvatarMotion motions[] = {
#include "avatar_frames.inc"
};

constexpr const Avatar& defaultAvatar = motions[0].frames[0];

struct AvatarFrame {
    const Avatar& pixels;
    int x, y;
};

constexpr unsigned motionDuration = 2000;
constexpr unsigned motionPeriod = 6000;

enum class Reaction { Idle, Listening, Success, Charging, LowBattery };

inline int reactionOffset(Reaction reaction, uint32_t now, unsigned motionTime) {
    switch (reaction) {
        case Reaction::Listening: return now / 250 % 2 ? -3 : 0;
        case Reaction::Success: return now / 250 % 2 ? -6 : -1;
        case Reaction::LowBattery: return 5;
        case Reaction::Charging: return now / 1000 % 2 ? -4 : 0;
        case Reaction::Idle: return motionTime >= motionDuration && motionTime / 1000 % 2 ? 2 : 0;
    }
    return 0;
}

inline AvatarFrame avatarFrame(const Avatar& avatar, unsigned elapsed) {
    if (elapsed >= motionDuration) return {avatar, 0, 0};
    const unsigned index = elapsed / 100;
    for (const auto& motion : motions) {
        if (motion.frames[0] == avatar) {
            const auto step = motion.steps[index];
            return {motion.frames[step.pose], step.x, step.y};
        }
    }
    constexpr int8_t hop[] = {0, 2, 3, -2, -7, -10, -11, -10, -7, -2, 2, 1, 0};
    return {avatar, 0, index < sizeof(hop) ? hop[index] : 0};
}
}
