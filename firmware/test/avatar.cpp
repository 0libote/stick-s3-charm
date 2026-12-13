#include <cassert>
#include "avatar_motion.h"

int main() {
    charm::Avatar classic{charm::avatarCommand, 0};
    assert(!charm::validAvatar(classic));
    auto sprout = charm::defaultAvatar;
    assert(charm::validAvatar(sprout));
    assert(charm::avatarChecksum(sprout) == 0xd4fa);
    sprout[1] = 4;
    assert(!charm::validAvatar(sprout));
    classic[1] = 1;
    assert(!charm::validAvatar(classic));
}
