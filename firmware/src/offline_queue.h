#pragma once

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <cerrno>
#include <string>

namespace charm {
// The committed files are immutable. A reset during a save can leave only
// the temporary file, never a partially written entry in the queue.
class OfflineQueue {
public:
    static constexpr unsigned capacity = 5;
    static constexpr uint32_t maxBytes = 30 * 8000;
    struct Header {
        uint32_t sequence;
        uint8_t id[16];
        uint32_t length;
        uint8_t digest[32];
    };
    static_assert(sizeof(Header) == 56, "Unexpected header padding");

    explicit OfflineQueue(const char *root) : root(root) {}

    bool load() {
        count = 0;
        std::remove((root + "/recording.tmp").c_str());
        for (unsigned i = 0; i < capacity; ++i) {
            auto &item = items[i];
            item = {};
            FILE *file = std::fopen(path(i).c_str(), "rb");
            if (!file) {
                if (errno != ENOENT) return false;
                continue;
            }
            const bool ok = std::fread(&item, sizeof(item), 1, file) == 1 && item.sequence &&
                validLength(item.length) && std::fseek(file, 0, SEEK_END) == 0 &&
                std::ftell(file) == static_cast<long>(sizeof(item) + item.length);
            std::fclose(file);
            if (!ok) return false;
            ++count;
        }
        return true;
    }

    const Header *first() const {
        const Header *head = nullptr;
        for (const auto &item : items)
            if (item.sequence && (!head || item.sequence < head->sequence)) head = &item;
        return head;
    }

    unsigned size() const { return count; }

    bool save(Header item, const uint8_t *data) {
        if (count >= capacity || !validLength(item.length)) return false;
        unsigned slot = 0;
        uint32_t last = 0;
        for (unsigned i = 0; i < capacity; ++i) {
            if (!items[i].sequence) slot = i;
            if (items[i].sequence > last) last = items[i].sequence;
        }
        item.sequence = last + 1;
        if (!item.sequence) return false;
        const auto temp = root + "/recording.tmp";
        FILE *file = std::fopen(temp.c_str(), "wb");
        if (!file) return false;
        const bool ok = std::fwrite(&item, sizeof(item), 1, file) == 1 &&
            std::fwrite(data, item.length, 1, file) == 1 && std::fflush(file) == 0;
        if (std::fclose(file) || !ok || std::rename(temp.c_str(), path(slot).c_str())) {
            std::remove(temp.c_str());
            return false;
        }
        items[slot] = item;
        ++count;
        return true;
    }

    size_t read(const uint8_t *id, uint32_t offset, uint8_t *out, size_t limit) const {
        const auto *head = first();
        if (!head || std::memcmp(head->id, id, 16) || offset >= head->length) return 0;
        FILE *file = std::fopen(path(head - items).c_str(), "rb");
        if (!file) return 0;
        const size_t remaining = head->length - offset;
        const size_t n = std::fseek(file, sizeof(Header) + offset, SEEK_SET) == 0 ?
            std::fread(out, 1, remaining < limit ? remaining : limit, file) : 0;
        std::fclose(file);
        return n;
    }

    bool acknowledge(const uint8_t *id) {
        const auto *head = first();
        if (!head || std::memcmp(head->id, id, 16)) return false;
        const auto index = head - items;
        if (std::remove(path(index).c_str())) return false;
        items[index] = {};
        --count;
        return true;
    }

private:
    std::string root;
    Header items[capacity]{};
    unsigned count = 0;
    static bool validLength(uint32_t n) { return n && n <= maxBytes && n % 160 == 0; }
    std::string path(unsigned i) const { return root + "/clip" + static_cast<char>('0' + i); }
};
}
