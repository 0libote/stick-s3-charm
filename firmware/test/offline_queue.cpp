#include "offline_queue.h"
#include <cassert>
#include <cstdlib>
#include <unistd.h>
#include <vector>

int main() {
    using Queue = charm::OfflineQueue;
    char path[] = "/tmp/charm-queue-XXXXXX";
    assert(mkdtemp(path));
    Queue q(path);
    assert(q.load() && !q.first());
    std::vector<uint8_t> data(Queue::maxBytes, 0x42);
    Queue::Header entry{};
    assert(!q.save(entry, data.data()));
    entry.length = Queue::maxBytes;
    for (unsigned i = 1; i <= Queue::capacity; ++i) {
        entry.id[0] = i;
        assert(q.save(entry, data.data()));
    }
    assert(!q.save(entry, data.data()));
    const auto temp = std::string(path) + "/recording.tmp";
    auto *partial = fopen(temp.c_str(), "wb");
    assert(partial);
    fclose(partial);
    Queue restored(path);
    assert(restored.load() && restored.size() == 5 && access(temp.c_str(), F_OK) != 0);
    assert(!restored.acknowledge(entry.id));
    uint8_t out[480];
    assert(!restored.read(entry.id, 0, out, sizeof(out)));
    entry.id[0] = 1;
    assert(restored.read(entry.id, 0, out, sizeof(out)) == 480 && out[0] == 0x42);
    assert(restored.read(entry.id, entry.length - 160, out, sizeof(out)) == 160);
    assert(!restored.read(entry.id, entry.length, out, sizeof(out)));
    assert(restored.acknowledge(entry.id) && !restored.acknowledge(entry.id));
    entry.id[0] = 6;
    assert(restored.save(entry, data.data()));
    assert(q.load());
    for (unsigned i = 2; i <= 6; ++i) {
        entry.id[0] = i;
        assert(q.first() && q.first()->id[0] == i && q.acknowledge(entry.id));
    }
    assert(!q.first() && !q.size());
    assert(rmdir(path) == 0);
}
