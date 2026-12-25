#include <cassert>
#include "avatar_motion.h"

int main() {
    using namespace charm;
    for (const auto& motion : motions) {
        const auto& base = motion.frames[0];
        bool changed = false;
        for (unsigned time = 0; time < motionDuration; time += 100) {
            auto frame = avatarFrame(base, time);
            assert(validAvatar(frame.pixels));
            assert(frame.pixels[1] == base[1]);
            changed |= frame.pixels != base;
        }
        assert(changed);
        auto rest = avatarFrame(base, motionDuration);
        assert(rest.pixels == base && !rest.x && !rest.y);
    }
    assert(reactionOffset(Reaction::Listening, 250, 0) < 0);
    assert(reactionOffset(Reaction::Success, 250, 0) < reactionOffset(Reaction::Listening, 250, 0));
    assert(reactionOffset(Reaction::Charging, 1000, 0) < 0);
    assert(reactionOffset(Reaction::LowBattery, 0, 0) > 0);
    assert(reactionOffset(Reaction::Idle, 0, 1000) == 0);
    assert(reactionOffset(Reaction::Idle, 0, 3000) > 0);
    Avatar custom{avatarCommand, 1, 0xff};
    auto jump = avatarFrame(custom, 600);
    assert(jump.pixels == custom && jump.y < 0);
}
