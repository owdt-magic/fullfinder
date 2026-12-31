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
    stacked_ = false;
    stackedDirs_.clear();
    cwd_ = canonical.string();
    refresh();
    return true;
}

void FileSystemModel::setVirtualListing(std::vector<std::string> paths) {
    virtual_ = true;
    virtualPaths_ = std::move(paths);
    stacked_ = false;
    stackedDirs_.clear();
    cwd_.clear();
    refresh();
}

void FileSystemModel::setStackedDirectories(std::vector<std::string> dirs) {
    stacked_ = true;
    stackedDirs_ = std::move(dirs);
    virtual_ = false;
    virtualPaths_.clear();
    phantomPaths_.clear();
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

    if (stacked_) {
        for (size_t i = 0; i < stackedDirs_.size(); ++i) {
            std::error_code ec;
            for (const auto& de : fs::directory_iterator(
                     stackedDirs_[i], fs::directory_options::skip_permission_denied, ec)) {
                FileEntry e;
                if (!buildEntry(de.path().string(), e)) continue;
                if (e.isHidden && !showHidden_) continue;
                if (tagProvider_) e.tags = tagProvider_(e.path);
                e.groupIndex = static_cast<int>(i);
                all_.push_back(std::move(e));
            }
        }
        rebuild();
        return;
    }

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
        // Stacked: groups keep their given order; sorting applies inside.
        if (a.groupIndex != b.groupIndex) return a.groupIndex < b.groupIndex;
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

    if (stacked_) insertGroupHeaders();
}

void FileSystemModel::insertGroupHeaders() {
    std::vector<FileEntry> withHeaders;
    withHeaders.reserve(entries_.size() + stackedDirs_.size());
    size_t idx = 0;
    for (size_t g = 0; g < stackedDirs_.size(); ++g) {
        FileEntry h;
        h.isGroupHeader = true;
        h.groupIndex = static_cast<int>(g);
        h.path = stackedDirs_[g];
        size_t slash = h.path.find_last_of('/');
        h.name = (slash == std::string::npos || slash + 1 >= h.path.size())
                     ? h.path
                     : h.path.substr(slash + 1);
        h.isDirectory = true;
        withHeaders.push_back(std::move(h));
        while (idx < entries_.size() && entries_[idx].groupIndex == static_cast<int>(g)) {
            withHeaders.push_back(std::move(entries_[idx]));
            ++idx;
        }
    }
    entries_ = std::move(withHeaders);
}

std::vector<std::string> FileSystemModel::allTags() const {
    std::set<std::string> uniq;
    for (const FileEntry& e : all_) {
        for (const auto& t : e.tags) uniq.insert(t);
    }
    return std::vector<std::string>(uniq.begin(), uniq.end());
}

}  // namespace ff
