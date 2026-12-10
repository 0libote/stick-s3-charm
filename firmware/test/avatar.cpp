#include <cassert>
#include "avatar.h"

int main() {
    charm::Avatar classic{charm::avatarCommand, 0};
    assert(charm::validAvatar(classic) && charm::classicAvatar(classic));
    charm::Avatar sprout{0xa1, 0x01, 0x01, 0x80, 0x38, 0x06, 0x00, 0x40, 0x1f, 0x83,
        0xfc, 0x7f, 0xe6, 0xf6, 0x6f, 0x67, 0xfe, 0x39, 0xc1, 0xf8};
    assert(charm::validAvatar(sprout) && !charm::classicAvatar(sprout));
    assert(charm::avatarChecksum(sprout) == 0xd4fa);
    sprout[1] = 4;
    assert(!charm::validAvatar(sprout));
    classic[1] = 1;
    assert(!charm::validAvatar(classic));
}
