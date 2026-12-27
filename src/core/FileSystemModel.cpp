#include "core/FileSystemModel.h"

#include <algorithm>
#include <cctype>
#include <filesystem>

#include <sys/stat.h>

namespace fs = std::filesystem;

namespace ff {

static bool caseInsensitiveLess(const std::string& a, const std::string& b) {
    return std::lexicographical_compare(
        a.begin(), a.end(), b.begin(), b.end(), [](unsigned char x, unsigned char y) {
            return std::tolower(x) < std::tolower(y);
        });
}

bool FileSystemModel::setDirectory(const std::string& path) {
    std::error_code ec;
    fs::path canonical = fs::canonical(path, ec);
    if (ec || !fs::is_directory(canonical, ec) || ec) return false;
    virtual_ = false;
    virtualPaths_.clear();
    cwd_ = canonical.string();
    refresh();
    return true;
}

void FileSystemModel::setVirtualListing(std::vector<std::string> paths) {
    virtual_ = true;
    virtualPaths_ = std::move(paths);
    cwd_.clear();
    refresh();
}

static bool buildEntry(const std::string& path, FileEntry& e) {
    struct stat st = {};
    if (lstat(path.c_str(), &st) != 0) return false;
    e.path = path;
    size_t slash = path.find_last_of('/');
    e.name = (slash == std::string::npos) ? path : path.substr(slash + 1);
    e.isHidden = !e.name.empty() && e.name.front() == '.';
    e.isSymlink = S_ISLNK(st.st_mode);
    e.isDirectory = S_ISDIR(st.st_mode);
    e.modified = static_cast<double>(st.st_mtime);
    e.created = static_cast<double>(st.st_birthtimespec.tv_sec);
    if (!e.isDirectory) e.size = static_cast<uint64_t>(st.st_size);
    return true;
}

void FileSystemModel::refresh() {
    all_.clear();

    if (virtual_) {
        for (const std::string& p : virtualPaths_) {
            FileEntry e;
            if (!buildEntry(p, e)) continue;
            if (e.isHidden && !showHidden_) continue;
            if (tagProvider_) e.tags = tagProvider_(e.path);
            all_.push_back(std::move(e));
        }
        rebuild();
        return;
    }

    if (cwd_.empty()) {
        entries_.clear();
        return;
    }

    std::error_code ec;
    for (const auto& de : fs::directory_iterator(
             cwd_, fs::directory_options::skip_permission_denied, ec)) {
        FileEntry e;
        if (!buildEntry(de.path().string(), e)) continue;
        if (e.isHidden && !showHidden_) continue;
        if (tagProvider_) e.tags = tagProvider_(e.path);
        all_.push_back(std::move(e));
    }

    // Phantom rows for paths gone from disk (git-deleted files).
    for (const std::string& p : phantomPaths_) {
        bool present = false;
        for (const FileEntry& e : all_) {
            if (e.path == p) { present = true; break; }
        }
        if (present) continue;
        FileEntry e;
        e.path = p;
        size_t slash = p.find_last_of('/');
        e.name = (slash == std::string::npos) ? p : p.substr(slash + 1);
        e.isMissing = true;
        all_.push_back(std::move(e));
    }
    rebuild();
}

uint64_t FileSystemModel::effectiveSize(const FileEntry& e) const {
    if (!e.isDirectory) return e.size;
    if (folderSize_) {
        if (auto s = folderSize_(e)) return *s;
    }
    return 0;
}

void FileSystemModel::rebuild() {
    entries_.clear();
    for (const FileEntry& e : all_) {
        if (!tagHidden_.empty()) {
            bool hidden = false;
            for (const auto& t : e.tags) {
                if (tagHidden_.count(t)) { hidden = true; break; }
            }
            if (hidden) continue;
        }
        if (!tagFilter_.empty()) {
            bool match = false;
            for (const auto& t : e.tags) {
                if (tagFilter_.count(t)) { match = true; break; }
            }
            if (!match) continue;
        }
        entries_.push_back(e);
    }

    SortMode mode = sortMode_;
    std::sort(entries_.begin(), entries_.end(),
              [this, mode](const FileEntry& a, const FileEntry& b) {
        if (a.isDirectory != b.isDirectory) return a.isDirectory;  // folders first
        switch (mode) {
            case SortMode::Created:
                if (a.created != b.created) return a.created > b.created;
                break;
            case SortMode::Modified:
                if (a.modified != b.modified) return a.modified > b.modified;
                break;
            case SortMode::Size: {
                uint64_t sa = effectiveSize(a), sb = effectiveSize(b);
                if (sa != sb) return sa > sb;
                break;
            }
            case SortMode::Name:
                break;
        }
        return caseInsensitiveLess(a.name, b.name);
    });
}

std::vector<std::string> FileSystemModel::allTags() const {
    std::set<std::string> uniq;
    for (const FileEntry& e : all_) {
        for (const auto& t : e.tags) uniq.insert(t);
    }
    return std::vector<std::string>(uniq.begin(), uniq.end());
}

}  // namespace ff
