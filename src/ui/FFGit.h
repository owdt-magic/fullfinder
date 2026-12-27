#import <Cocoa/Cocoa.h>

// One file's porcelain status. indexStatus = staged column (X),
// worktreeStatus = working-tree column (Y) of `git status --porcelain`.
@interface FFGitFileStatus : NSObject
@property(nonatomic, copy) NSString* path;  // absolute
@property(nonatomic, assign) char indexStatus;
@property(nonatomic, assign) char worktreeStatus;
- (BOOL)hasStagedChange;    // X staged something
- (BOOL)isUntracked;        // ??
- (BOOL)isWorktreeModified; // Y == M
- (BOOL)isDeletedOnDisk;    // Y == D, or staged deletion
@end

// Async git status for whatever repo contains the browsed directory.
// Shells out to /usr/bin/git on a serial background queue; results are
// read on the main thread.
@interface FFGit : NSObject

@property(nonatomic, readonly) NSString* repoRoot;  // nil = no repo

// The identity git itself resolves for this repo (user.name — local
// config overriding global), i.e. whoever the terminal would commit
// as. No separate login exists.
@property(nonatomic, readonly) NSString* userName;

- (void)refreshForDirectory:(NSString*)dir completion:(void (^)(BOOL hasRepo))completion;

- (void)commitWithMessage:(NSString*)message completion:(void (^)(BOOL ok))completion;

// Folder rollup, bounded by the repo: strongest state among statuses
// under `dir`. Returns None for any directory above the repo root — a
// folder that merely *contains* a repo never lights up.
typedef NS_ENUM(NSInteger, FFGitAggregate) {
    FFGitAggregateNone = 0,
    FFGitAggregateStaged,
    FFGitAggregateUntracked,
    FFGitAggregateModified,
};
- (FFGitAggregate)aggregateForDirectory:(NSString*)dir;

- (FFGitFileStatus*)statusForPath:(NSString*)path;
- (NSArray<FFGitFileStatus*>*)stagedStatuses;
- (NSArray<FFGitFileStatus*>*)changedStatuses;  // unstaged + untracked
- (NSArray<NSString*>*)deletedPathsInDirectory:(NSString*)dir;

- (void)stagePaths:(NSArray<NSString*>*)paths completion:(void (^)(void))completion;
- (void)unstagePaths:(NSArray<NSString*>*)paths completion:(void (^)(void))completion;

@end
