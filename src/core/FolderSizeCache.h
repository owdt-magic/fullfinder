#pragma once

#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>

namespace ff {

// Background computer + cache of recursive folder sizes. Results are
// estimates: a cached value is reused until the folder's own mtime
// changes (which deliberately ignores deep-nested edits — cheap and
// usually right). The ready callback fires on the worker thread.
class FolderSizeCache {
public:
    using ReadyCallback = std::function<void(const std::string& path, uint64_t bytes)>;

    FolderSizeCache();
    ~FolderSizeCache();

    FolderSizeCache(const FolderSizeCache&) = delete;
    FolderSizeCache& operator=(const FolderSizeCache&) = delete;

    void setCallback(ReadyCallback cb);

    std::optional<uint64_t> cached(const std::string& path, double mtime) const;

    // Queue a compute if not cached/pending. Safe to call repeatedly.
    void request(const std::string& path, double mtime);

private:
    void workerLoop();
    static uint64_t computeSize(const std::string& root);

    struct Entry {
        uint64_t bytes;
        double mtime;
    };

    mutable std::mutex mu_;
    std::condition_variable cv_;
    std::unordered_map<std::string, Entry> cache_;
    std::unordered_set<std::string> pending_;
    std::deque<std::pair<std::string, double>> queue_;
    ReadyCallback cb_;
    bool stop_ = false;
    std::thread worker_;
};

}  // namespace ff
