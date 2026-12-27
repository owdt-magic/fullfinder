#import "ui/FFGit.h"

@implementation FFGitFileStatus
- (BOOL)hasStagedChange {
    return self.indexStatus != ' ' && self.indexStatus != '?';
}
- (BOOL)isUntracked {
    return self.indexStatus == '?' && self.worktreeStatus == '?';
}
- (BOOL)isWorktreeModified {
    return self.worktreeStatus == 'M';
}
- (BOOL)isDeletedOnDisk {
    return self.worktreeStatus == 'D' ||
           (self.indexStatus == 'D' && self.worktreeStatus == ' ');
}
@end

static NSString* FFRunGit(NSArray<NSString*>* args, NSString* cwd) {
    NSTask* task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/git"];
    task.arguments = args;
    if (cwd) task.currentDirectoryURL = [NSURL fileURLWithPath:cwd];
    NSPipe* out = [NSPipe pipe];
    task.standardOutput = out;
    task.standardError = [NSPipe pipe];
    if (![task launchAndReturnError:nil]) return nil;
    NSData* data = [out.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (task.terminationStatus != 0) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

@implementation FFGit {
    dispatch_queue_t _queue;
    NSString* _root;                                      // main-thread
    NSString* _userName;                                  // main-thread
    NSDictionary<NSString*, FFGitFileStatus*>* _byPath;   // main-thread
    NSArray<FFGitFileStatus*>* _ordered;                  // main-thread
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("fullfinder.git", DISPATCH_QUEUE_SERIAL);
        _byPath = @{};
        _ordered = @[];
    }
    return self;
}

- (NSString*)repoRoot {
    return _root;
}

- (NSString*)userName {
    return _userName;
}

- (void)refreshForDirectory:(NSString*)dir completion:(void (^)(BOOL))completion {
    dispatch_async(_queue, ^{
        NSString* root = [FFRunGit(@[ @"rev-parse", @"--show-toplevel" ], dir)
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSMutableDictionary<NSString*, FFGitFileStatus*>* byPath = [NSMutableDictionary dictionary];
        NSMutableArray<FFGitFileStatus*>* ordered = [NSMutableArray array];
        NSString* user = nil;

        if (root.length) {
            user = [FFRunGit(@[ @"config", @"user.name" ], root)
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            NSString* out = FFRunGit(@[
                @"-c", @"core.quotePath=false", @"status", @"--porcelain=v1", @"-z",
                @"--untracked-files=all"
            ], root);
            NSArray<NSString*>* fields = [out componentsSeparatedByString:@"\0"];
            NSUInteger i = 0;
            while (i < fields.count) {
                NSString* entry = fields[i++];
                if (entry.length < 4) continue;
                char x = (char)[entry characterAtIndex:0];
                char y = (char)[entry characterAtIndex:1];
                NSString* rel = [entry substringFromIndex:3];
                if ((x == 'R' || x == 'C') && i < fields.count) i++;  // skip rename source
                FFGitFileStatus* s = [FFGitFileStatus new];
                s.indexStatus = x;
                s.worktreeStatus = y;
                s.path = [root stringByAppendingPathComponent:rel];
                byPath[s.path] = s;
                [ordered addObject:s];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_root = root.length ? root : nil;
            self->_userName = user.length ? user : nil;
            self->_byPath = byPath;
            self->_ordered = ordered;
            if (completion) completion(self->_root != nil);
        });
    });
}

- (FFGitFileStatus*)statusForPath:(NSString*)path {
    return _byPath[path];
}

- (FFGitAggregate)aggregateForDirectory:(NSString*)dir {
    if (!_root || _ordered.count == 0) return FFGitAggregateNone;
    // Bounded by the repository: the root itself may roll up, but
    // nothing above it (a folder holding repos stays unmarked).
    BOOL inRepo = [dir isEqualToString:_root] ||
                  [dir hasPrefix:[_root stringByAppendingString:@"/"]];
    if (!inRepo) return FFGitAggregateNone;

    NSString* prefix = [dir stringByAppendingString:@"/"];
    FFGitAggregate agg = FFGitAggregateNone;
    for (FFGitFileStatus* s in _ordered) {
        if (![s.path hasPrefix:prefix]) continue;
        if (s.worktreeStatus == 'M' || s.worktreeStatus == 'D') {
            return FFGitAggregateModified;  // strongest; stop early
        }
        if (s.isUntracked) agg = MAX(agg, FFGitAggregateUntracked);
        else if (s.hasStagedChange) agg = MAX(agg, FFGitAggregateStaged);
    }
    return agg;
}

- (NSArray<FFGitFileStatus*>*)stagedStatuses {
    NSMutableArray* out = [NSMutableArray array];
    for (FFGitFileStatus* s in _ordered) {
        if (s.hasStagedChange) [out addObject:s];
    }
    return out;
}

- (NSArray<FFGitFileStatus*>*)changedStatuses {
    NSMutableArray* out = [NSMutableArray array];
    for (FFGitFileStatus* s in _ordered) {
        if (s.isUntracked || s.worktreeStatus == 'M' || s.worktreeStatus == 'D') {
            [out addObject:s];
        }
    }
    return out;
}

- (NSArray<NSString*>*)deletedPathsInDirectory:(NSString*)dir {
    NSMutableArray* out = [NSMutableArray array];
    for (FFGitFileStatus* s in _ordered) {
        if (s.isDeletedOnDisk &&
            [s.path.stringByDeletingLastPathComponent isEqualToString:dir]) {
            [out addObject:s.path];
        }
    }
    return out;
}

- (void)runCommand:(NSArray<NSString*>*)args completion:(void (^)(void))completion {
    NSString* root = _root;
    if (!root) {
        if (completion) completion();
        return;
    }
    dispatch_async(_queue, ^{
        FFRunGit(args, root);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion();
        });
    });
}

- (void)commitWithMessage:(NSString*)message completion:(void (^)(BOOL))completion {
    NSString* root = _root;
    if (!root || message.length == 0) {
        if (completion) completion(NO);
        return;
    }
    dispatch_async(_queue, ^{
        BOOL ok = FFRunGit(@[ @"commit", @"-m", message ], root) != nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(ok);
        });
    });
}

- (void)stagePaths:(NSArray<NSString*>*)paths completion:(void (^)(void))completion {
    [self runCommand:[@[ @"add", @"--" ] arrayByAddingObjectsFromArray:paths]
          completion:completion];
}

- (void)unstagePaths:(NSArray<NSString*>*)paths completion:(void (^)(void))completion {
    // reset works for repos with commits; rm --cached covers the
    // pre-first-commit case. Errors are ignored by design.
    NSArray* args = [@[ @"reset", @"-q", @"HEAD", @"--" ] arrayByAddingObjectsFromArray:paths];
    NSString* root = _root;
    if (!root) {
        if (completion) completion();
        return;
    }
    dispatch_async(_queue, ^{
        if (FFRunGit(args, root) == nil) {
            FFRunGit([@[ @"rm", @"-q", @"--cached", @"--" ] arrayByAddingObjectsFromArray:paths],
                     root);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion();
        });
    });
}

@end
