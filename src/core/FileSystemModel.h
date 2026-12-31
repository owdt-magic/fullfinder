#pragma once

#include <cstdint>
#include <functional>
#include <optional>
#include <set>
#include <string>
#include <vector>

namespace ff {

enum class SortMode { Name, Created, Modified, Size };

struct FileEntry {
    std::string name;
    std::string path;      // absolute
    bool isDirectory = false;
    bool isSymlink = false;
    bool isHidden = false;
    uint64_t size = 0;     // bytes; 0 for directories
    double modified = 0;   // seconds since epoch
    double created = 0;    // seconds since epoch (st_birthtime)
    bool isMissing = false;  // phantom entry (e.g. git-deleted file)
    int groupIndex = -1;     // stacked mode: which source directory
    bool isGroupHeader = false;  // marker row naming the group's folder
    std::vector<std::string> tags;
};

// Snapshot model of one directory's contents, with sorting and tag
// filtering applied as a view over the raw listing. Pure C++; platform
// specifics (tag reading, folder-size cache) are injected as callbacks.
class FileSystemModel {
public:
    using TagProvider = std::function<std::vector<std::string>(const std::string& path)>;
    using FolderSizeLookup = std::function<std::optional<uint64_t>(const FileEntry&)>;

    bool setDirectory(const std::string& path);  // false if unreadable
    void refresh();   // re-list from disk
    void rebuild();   // re-apply filter + sort without touching disk

    // Virtual mode: the model lists an arbitrary set of paths (e.g. a
    // tag collection) instead of one directory. refresh() re-stats
    // them and drops ones that vanished.
    void setVirtualListing(std::vector<std::string> paths);
    bool isVirtual() const { return virtual_; }

    // Stacked mode: the model lists several directories at once,
    // grouped in the given order. Entries sort within their group;
    // a header row (isGroupHeader) precedes each group.
    void setStackedDirectories(std::vector<std::string> dirs);
    bool isStacked() const { return stacked_; }

    // Phantom rows appended on the next refresh() for paths that no
    // longer exist on disk (git-deleted files, shown crossed out).
    void setPhantomPaths(std::vector<std::string> paths) { phantomPaths_ = std::move(paths); }

    const std::string& currentDirectory() const { return cwd_; }
    const std::vector<FileEntry>& entries() const { return entries_; }

    // Union of tags present in the (unfiltered) listing.
    std::vector<std::string> allTags() const;

    bool showHidden() const { return showHidden_; }
    void setShowHidden(bool v) { showHidden_ = v; refresh(); }

    SortMode sortMode() const { return sortMode_; }
    void setSortMode(SortMode m) { sortMode_ = m; rebuild(); }

    const std::set<std::string>& tagFilter() const { return tagFilter_; }
    void setTagFilter(std::set<std::string> f) { tagFilter_ = std::move(f); rebuild(); }

    // Entries carrying any of these tags are excluded.
    const std::set<std::string>& tagHidden() const { return tagHidden_; }
    void setTagHidden(std::set<std::string> h) { tagHidden_ = std::move(h); rebuild(); }

    void setTagProvider(TagProvider p) { tagProvider_ = std::move(p); }
    void setFolderSizeLookup(FolderSizeLookup l) { folderSize_ = std::move(l); }

private:
    uint64_t effectiveSize(const FileEntry& e) const;
    void insertGroupHeaders();

    std::string cwd_;
    bool virtual_ = false;
    std::vector<std::string> virtualPaths_;
    bool stacked_ = false;
    std::vector<std::string> stackedDirs_;
    std::vector<std::string> phantomPaths_;
    std::vector<FileEntry> all_;      // unfiltered listing
    std::vector<FileEntry> entries_;  // filtered + sorted view
    bool showHidden_ = false;
    SortMode sortMode_ = SortMode::Name;
    std::set<std::string> tagFilter_;
    std::set<std::string> tagHidden_;
    TagProvider tagProvider_;
    FolderSizeLookup folderSize_;
};

}  // namespace ff
