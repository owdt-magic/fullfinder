#include "core/FolderSizeCache.h"

#include <fts.h>
#include <sys/stat.h>

namespace ff {

FolderSizeCache::FolderSizeCache() {
    worker_ = std::thread([this] { workerLoop(); });
}

FolderSizeCache::~FolderSizeCache() {
    {
        std::lock_guard<std::mutex> lock(mu_);
        stop_ = true;
    }
    cv_.notify_all();
    if (worker_.joinable()) worker_.join();
}

void FolderSizeCache::setCallback(ReadyCallback cb) {
    std::lock_guard<std::mutex> lock(mu_);
    cb_ = std::move(cb);
}

std::optional<uint64_t> FolderSizeCache::cached(const std::string& path, double mtime) const {
    std::lock_guard<std::mutex> lock(mu_);
    auto it = cache_.find(path);
    if (it == cache_.end()) return std::nullopt;
    if (it->second.mtime != mtime) return std::nullopt;
    return it->second.bytes;
}

void FolderSizeCache::request(const std::string& path, double mtime) {
    {
        std::lock_guard<std::mutex> lock(mu_);
        auto it = cache_.find(path);
        if (it != cache_.end() && it->second.mtime == mtime) return;
        if (pending_.count(path)) return;
        pending_.insert(path);
        queue_.emplace_back(path, mtime);
    }
    cv_.notify_one();
}

void FolderSizeCache::workerLoop() {
    for (;;) {
        std::pair<std::string, double> job;
        {
            std::unique_lock<std::mutex> lock(mu_);
            cv_.wait(lock, [this] { return stop_ || !queue_.empty(); });
            if (stop_) return;
            job = std::move(queue_.front());
            queue_.pop_front();
        }

        uint64_t bytes = computeSize(job.first);

        ReadyCallback cb;
        {
            std::lock_guard<std::mutex> lock(mu_);
            cache_[job.first] = Entry{bytes, job.second};
            pending_.erase(job.first);
            cb = cb_;
        }
        if (cb) cb(job.first, bytes);
    }
}

uint64_t FolderSizeCache::computeSize(const std::string& root) {
    char* argv[] = {const_cast<char*>(root.c_str()), nullptr};
    FTS* fts = fts_open(argv, FTS_PHYSICAL | FTS_NOCHDIR, nullptr);
    if (!fts) return 0;

    uint64_t total = 0;
    while (FTSENT* ent = fts_read(fts)) {
        if (ent->fts_info == FTS_F || ent->fts_info == FTS_SL) {
            total += static_cast<uint64_t>(ent->fts_statp->st_size);
        }
    }
    fts_close(fts);
    return total;
}

}  // namespace ff
