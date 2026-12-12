#include <cassert>
#include "avatar_motion.h"

int main() {
    using namespace charm;
    assert(motions[0].frames[0] == defaultAvatar);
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
    Avatar custom{avatarCommand, 1, 0xff};
    auto jump = avatarFrame(custom, 600);
    assert(jump.pixels == custom && jump.y < 0);
}
