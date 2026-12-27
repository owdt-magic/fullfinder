#import "ui/FFTerminalArea.h"

#import "ui/FFVTermView.h"

#include "core/TerminalSession.h"

#include <memory>
#include <string>
#include <vector>

#include <unistd.h>

static NSString* const kTabDragType = @"com.fullfinder.terminal-tab";
static const CGFloat kTabBarHeight = 22;

#pragma mark - zsh shim (silent cwd sync)

// ZDOTDIR shim: sources the user's real zsh config, then installs a
// SIGUSR1 trap that silently cd's to wherever the file panes are.
static NSString* const kShimZshrc =
    @"[[ -f \"$HOME/.zshrc\" ]] && source \"$HOME/.zshrc\"\n"
    @"ZDOTDIR=\"$HOME\"\n"
    @"__fullfinder_sync_cwd() {\n"
    @"  local t\n"
    @"  [[ -n \"$FULLFINDER_CWD_FILE\" && -r \"$FULLFINDER_CWD_FILE\" ]] || return 0\n"
    @"  t=\"$(<\"$FULLFINDER_CWD_FILE\")\"\n"
    @"  [[ -n \"$t\" && -d \"$t\" && \"$t\" != \"$PWD\" ]] || return 0\n"
    @"  builtin cd -- \"$t\"\n"
    @"  if zle; then zle reset-prompt; fi\n"
    @"  return 0\n"
    @"}\n"
    @"TRAPUSR1() { __fullfinder_sync_cwd }\n"
    @"__fullfinder_sync_cwd\n";  // catch up on syncs sent during startup

static NSString* FFWriteZshShim(void) {
    NSString* appSup = [NSSearchPathForDirectoriesInDomains(
        NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
    NSString* dir = [appSup stringByAppendingPathComponent:@"fullfinder/zdot"];
    NSFileManager* fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    NSDictionary<NSString*, NSString*>* files = @{
        @".zshenv" : @"trap ':' USR1\n"
                     @"[[ -f \"$HOME/.zshenv\" ]] && source \"$HOME/.zshenv\"\n",
        @".zprofile" : @"[[ -f \"$HOME/.zprofile\" ]] && source \"$HOME/.zprofile\"\n",
        @".zlogin" : @"[[ -f \"$HOME/.zlogin\" ]] && source \"$HOME/.zlogin\"\n",
        @".zshrc" : kShimZshrc,
    };
    for (NSString* name in files) {
        [files[name] writeToFile:[dir stringByAppendingPathComponent:name]
                      atomically:YES
                        encoding:NSUTF8StringEncoding
                           error:nil];
    }
    return dir;
}

#pragma mark - FFTerminalTab

@interface FFTerminalTab : NSObject
@property(nonatomic, copy) NSString* tabId;
@property(nonatomic, strong) FFVTermView* view;
@property(nonatomic, assign) BOOL locked;
@property(nonatomic, copy) NSString* cwd;
@property(nonatomic, copy) NSString* titleOverride;  // e.g. "✎ file.txt"
- (ff::TerminalSession*)session;
- (void)startWithShell:(NSString*)shell shimDir:(NSString*)shimDir cwd:(NSString*)cwd;
- (void)startProgram:(NSString*)program args:(NSArray<NSString*>*)args cwd:(NSString*)cwd;
- (void)stop;
@end

@implementation FFTerminalTab {
    std::unique_ptr<ff::TerminalSession> _session;
}

- (instancetype)init {
    self = [super init];
    if (self) _session = std::make_unique<ff::TerminalSession>();
    return self;
}

- (ff::TerminalSession*)session {
    return _session.get();
}

- (void)startWithShell:(NSString*)shell shimDir:(NSString*)shimDir cwd:(NSString*)cwd {
    std::vector<ff::TerminalSession::EnvVar> env;
    if (shimDir) {
        NSString* ctl = [NSTemporaryDirectory()
            stringByAppendingPathComponent:
                [NSString stringWithFormat:@"fullfinder-cwd-%d-%@", getpid(), self.tabId]];
        env.push_back({"ZDOTDIR", shimDir.UTF8String});
        env.push_back({"FULLFINDER_CWD_FILE", ctl.UTF8String});
        _session->enableCwdSync(ctl.UTF8String);
    }
    __weak FFVTermView* weakView = self.view;
    _session->start(shell.UTF8String, cwd.UTF8String,
                    [weakView](const char* data, size_t len) {
        NSData* chunk = [NSData dataWithBytes:data length:len];
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakView feedOutput:chunk];
        });
    }, env);
}

- (void)startProgram:(NSString*)program args:(NSArray<NSString*>*)args cwd:(NSString*)cwd {
    std::vector<std::string> argv;
    for (NSString* a in args) argv.push_back(a.UTF8String);
    __weak FFVTermView* weakView = self.view;
    _session->startProgram(program.UTF8String, argv, cwd.UTF8String,
                           [weakView](const char* data, size_t len) {
        NSData* chunk = [NSData dataWithBytes:data length:len];
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakView feedOutput:chunk];
        });
    }, {});
}

- (void)stop {
    if (_session) _session->stop();
}

@end

#pragma mark - FFTabButton

@class FFTerminalArea;

@interface FFTerminalArea ()
- (void)selectTabId:(NSString*)tabId;
- (void)closeTabId:(NSString*)tabId;
- (void)pinTabIdRight:(NSString*)tabId;
- (void)unpinSplit;
- (BOOL)tabIdIsPinned:(NSString*)tabId;
@end

@interface FFTabButton : NSView <NSDraggingSource>
@property(nonatomic, weak) FFTerminalArea* area;
@property(nonatomic, copy) NSString* tabId;
@property(nonatomic, strong) NSTextField* label;
@end

@implementation FFTabButton {
    NSPoint _downPoint;
    BOOL _dragged;
}

- (instancetype)initWithTitle:(NSString*)title {
    self = [super initWithFrame:NSMakeRect(0, 0, 10, kTabBarHeight - 4)];
    if (!self) return nil;
    self.wantsLayer = YES;
    self.layer.cornerRadius = 5;
    _label = [NSTextField labelWithString:title];
    _label.font = [NSFont systemFontOfSize:10];
    _label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_label];
    [NSLayoutConstraint activateConstraints:@[
        [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:7],
        [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-7],
        [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [self.widthAnchor constraintLessThanOrEqualToConstant:160],
    ]];
    return self;
}

- (void)mouseDown:(NSEvent*)event {
    _downPoint = [self convertPoint:event.locationInWindow fromView:nil];
    _dragged = NO;
}

- (void)mouseDragged:(NSEvent*)event {
    if (_dragged) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (hypot(p.x - _downPoint.x, p.y - _downPoint.y) < 5) return;
    _dragged = YES;

    NSPasteboardItem* item = [NSPasteboardItem new];
    [item setString:self.tabId forType:kTabDragType];
    NSDraggingItem* drag = [[NSDraggingItem alloc] initWithPasteboardWriter:item];

    NSBitmapImageRep* rep = [self bitmapImageRepForCachingDisplayInRect:self.bounds];
    [self cacheDisplayInRect:self.bounds toBitmapImageRep:rep];
    NSImage* img = [[NSImage alloc] initWithSize:self.bounds.size];
    [img addRepresentation:rep];
    [drag setDraggingFrame:self.bounds contents:img];

    [self beginDraggingSessionWithItems:@[ drag ] event:event source:self];
}

- (void)mouseUp:(NSEvent*)event {
    (void)event;
    if (!_dragged) [self.area selectTabId:self.tabId];
}

- (NSDragOperation)draggingSession:(NSDraggingSession*)session
    sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    return context == NSDraggingContextWithinApplication ? NSDragOperationGeneric
                                                         : NSDragOperationNone;
}

- (void)rightMouseDown:(NSEvent*)event {
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
    if ([self.area tabIdIsPinned:self.tabId]) {
        NSMenuItem* unpin = [[NSMenuItem alloc] initWithTitle:@"Remove from Split"
                                                       action:@selector(unpinClicked:)
                                                keyEquivalent:@""];
        unpin.target = self;
        [menu addItem:unpin];
    } else {
        NSMenuItem* pin = [[NSMenuItem alloc] initWithTitle:@"Open in Split"
                                                     action:@selector(pinClicked:)
                                              keyEquivalent:@""];
        pin.target = self;
        [menu addItem:pin];
    }
    NSMenuItem* close = [[NSMenuItem alloc] initWithTitle:@"Close Tab"
                                                   action:@selector(closeClicked:)
                                            keyEquivalent:@""];
    close.target = self;
    [menu addItem:close];
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}

- (void)pinClicked:(id)sender {
    (void)sender;
    [self.area pinTabIdRight:self.tabId];
}

- (void)unpinClicked:(id)sender {
    (void)sender;
    [self.area unpinSplit];
}

- (void)closeClicked:(id)sender {
    (void)sender;
    [self.area closeTabId:self.tabId];
}

@end

#pragma mark - FFTerminalArea

@implementation FFTerminalArea {
    NSMutableArray<FFTerminalTab*>* _tabs;
    FFTerminalTab* _selected;    // left pane
    FFTerminalTab* _pinned;      // right split pane (nil = unsplit)
    __weak FFTerminalTab* _live; // follows navigation until locked
    NSStackView* _tabBar;
    NSSplitView* _split;
    NSView* _leftContainer;
    NSView* _rightContainer;
    NSString* _shell;
    NSString* _shimDir;  // nil for non-zsh shells
    NSString* _lastLocation;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _tabs = [NSMutableArray array];

    _shell = NSProcessInfo.processInfo.environment[@"SHELL"] ?: @"/bin/zsh";
    BOOL isZsh = [_shell.lastPathComponent isEqualToString:@"zsh"];
    _shimDir = isZsh ? FFWriteZshShim() : nil;

    _tabBar = [[NSStackView alloc] initWithFrame:NSZeroRect];
    _tabBar.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    _tabBar.spacing = 4;
    _tabBar.alignment = NSLayoutAttributeCenterY;
    _tabBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_tabBar];

    _leftContainer = [[NSView alloc] initWithFrame:NSZeroRect];
    _rightContainer = [[NSView alloc] initWithFrame:NSZeroRect];

    _split = [[NSSplitView alloc] initWithFrame:NSZeroRect];
    _split.vertical = YES;
    _split.dividerStyle = NSSplitViewDividerStyleThin;
    _split.translatesAutoresizingMaskIntoConstraints = NO;
    [_split addArrangedSubview:_leftContainer];
    [self addSubview:_split];

    [NSLayoutConstraint activateConstraints:@[
        [_tabBar.topAnchor constraintEqualToAnchor:self.topAnchor constant:2],
        [_tabBar.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
        [_tabBar.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-6],
        [_tabBar.heightAnchor constraintEqualToConstant:kTabBarHeight - 4],
        [_split.topAnchor constraintEqualToAnchor:self.topAnchor constant:kTabBarHeight],
        [_split.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_split.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_split.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];

    [self registerForDraggedTypes:@[ kTabDragType ]];
    return self;
}

#pragma mark Navigation / lock semantics

- (void)navigateTo:(NSString*)path {
    _lastLocation = [path copy];
    FFTerminalTab* live = _live;
    if (live && !live.locked && live.session->running()) {
        live.cwd = path;
        live.session->syncDirectory(path.UTF8String);
        [self rebuildTabBar];
        return;
    }
    [self createTabAt:path];
}

- (FFTerminalTab*)createTabAt:(NSString*)path {
    FFTerminalTab* tab = [FFTerminalTab new];
    tab.tabId = [NSUUID UUID].UUIDString;
    tab.cwd = path;

    FFVTermView* view = [[FFVTermView alloc] initWithFrame:_leftContainer.bounds
                                                   session:tab.session];
    tab.view = view;
    __weak FFTerminalArea* weakSelf = self;
    __weak FFTerminalTab* weakTab = tab;
    view.onCommandRun = ^{
        [weakSelf tabDidRunCommand:weakTab];
    };
    [tab startWithShell:_shell shimDir:_shimDir cwd:path];

    [_tabs addObject:tab];
    _live = tab;
    [self selectTab:tab];
    return tab;
}

#pragma mark "Open Below" editor tabs

- (NSString*)findExecutable:(NSString*)name {
    NSMutableArray<NSString*>* dirs = [NSMutableArray array];
    NSString* pathEnv = NSProcessInfo.processInfo.environment[@"PATH"];
    if (pathEnv) [dirs addObjectsFromArray:[pathEnv componentsSeparatedByString:@":"]];
    // GUI launches get a minimal PATH; cover the usual homes too.
    [dirs addObjectsFromArray:@[ @"/usr/local/bin", @"/opt/homebrew/bin", @"/usr/bin" ]];
    NSFileManager* fm = [NSFileManager defaultManager];
    for (NSString* dir in dirs) {
        NSString* candidate = [dir stringByAppendingPathComponent:name];
        if ([fm isExecutableFileAtPath:candidate]) return candidate;
    }
    return nil;
}

- (void)openEditorForFile:(NSString*)path {
    NSString* editor = [self findExecutable:@"emacs"];
    NSArray<NSString*>* args;
    if (editor) {
        args = @[ @"-nw", path ];
    } else {
        editor = @"/usr/bin/nano";
        args = @[ path ];
    }

    FFTerminalTab* tab = [FFTerminalTab new];
    tab.tabId = [NSUUID UUID].UUIDString;
    tab.cwd = path.stringByDeletingLastPathComponent;
    tab.locked = YES;  // editors never follow navigation
    tab.titleOverride = [@"✎ " stringByAppendingString:path.lastPathComponent];

    FFVTermView* view = [[FFVTermView alloc] initWithFrame:_leftContainer.bounds
                                                   session:tab.session];
    tab.view = view;

    // Editor quit → the tab removes itself.
    __weak FFTerminalArea* weakSelf = self;
    NSString* tabId = tab.tabId;
    tab.session->setExitHandler([weakSelf, tabId] {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf closeTabId:tabId];
        });
    });

    [tab startProgram:editor args:args cwd:tab.cwd];
    [_tabs addObject:tab];
    [self selectTab:tab];  // deliberately NOT _live
}

- (void)tabDidRunCommand:(FFTerminalTab*)tab {
    if (!tab || tab.locked) return;
    tab.locked = YES;  // this shell now owns its cwd
    if (_live == tab) _live = nil;
    [self rebuildTabBar];
}

#pragma mark Tab management

- (FFTerminalTab*)tabForId:(NSString*)tabId {
    for (FFTerminalTab* t in _tabs) {
        if ([t.tabId isEqualToString:tabId]) return t;
    }
    return nil;
}

- (void)showTab:(FFTerminalTab*)tab inContainer:(NSView*)container {
    for (NSView* v in [container.subviews copy]) [v removeFromSuperview];
    tab.view.frame = container.bounds;
    tab.view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [container addSubview:tab.view];
}

- (void)selectTab:(FFTerminalTab*)tab {
    if (!tab) return;
    if (tab == _pinned) {  // already visible on the right; just focus
        [self.window makeFirstResponder:tab.view];
        return;
    }
    _selected = tab;
    [self showTab:tab inContainer:_leftContainer];
    [self rebuildTabBar];
    [self.window makeFirstResponder:tab.view];
}

- (void)selectTabId:(NSString*)tabId {
    [self selectTab:[self tabForId:tabId]];
}

- (BOOL)tabIdIsPinned:(NSString*)tabId {
    return _pinned && [_pinned.tabId isEqualToString:tabId];
}

// Adds the right pane to the split and gives it real space — a freshly
// added arranged subview starts at zero width, which rendered the
// pinned terminal invisible.
- (void)installRightContainer {
    if (_rightContainer.superview == _split) return;
    [_split addArrangedSubview:_rightContainer];
    [_split layoutSubtreeIfNeeded];
    CGFloat w = _split.bounds.size.width;
    if (w > 100) [_split setPosition:w / 2 ofDividerAtIndex:0];
}

- (void)pinTabIdRight:(NSString*)tabId {
    FFTerminalTab* tab = [self tabForId:tabId];
    if (!tab) return;
    if (tab == _selected) {
        // Pinning the visible tab: move it right, show another on the left.
        FFTerminalTab* other = nil;
        for (FFTerminalTab* t in _tabs) {
            if (t != tab) { other = t; break; }
        }
        if (!other) { NSBeep(); return; }
        _pinned = tab;
        [self installRightContainer];
        [self showTab:tab inContainer:_rightContainer];
        [self selectTab:other];
        return;
    }
    _pinned = tab;
    [self installRightContainer];
    [self showTab:tab inContainer:_rightContainer];
    [self rebuildTabBar];
}

- (void)unpinSplit {
    if (!_pinned) return;
    for (NSView* v in [_rightContainer.subviews copy]) [v removeFromSuperview];
    _pinned = nil;
    if (_rightContainer.superview == _split) [_rightContainer removeFromSuperview];
    [self rebuildTabBar];
}

- (void)closeTabId:(NSString*)tabId {
    FFTerminalTab* tab = [self tabForId:tabId];
    if (!tab) return;
    [tab stop];
    if (_pinned == tab) [self unpinSplit];
    if (_live == tab) _live = nil;
    [tab.view removeFromSuperview];
    [_tabs removeObject:tab];
    if (_selected == tab) {
        _selected = nil;
        if (_tabs.count) [self selectTab:_tabs.lastObject];
    }
    if (_tabs.count == 0) {
        [self createTabAt:_lastLocation ?: NSHomeDirectory()];
    }
    [self rebuildTabBar];
}

- (void)rebuildTabBar {
    for (NSView* v in [_tabBar.arrangedSubviews copy]) {
        [_tabBar removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    for (FFTerminalTab* tab in _tabs) {
        NSMutableString* title = [NSMutableString string];
        if (tab.titleOverride) {
            [title appendString:tab.titleOverride];
        } else {
            NSString* name =
                tab.cwd.lastPathComponent.length ? tab.cwd.lastPathComponent : @"/";
            if (tab.locked) [title appendString:@"🔒 "];
            [title appendString:name];
        }
        if (tab == _pinned) [title appendString:@"  ◫"];
        FFTabButton* b = [[FFTabButton alloc] initWithTitle:title];
        b.area = self;
        b.tabId = tab.tabId;
        BOOL highlighted = (tab == _selected || tab == _pinned);
        b.layer.backgroundColor =
            highlighted
                ? [[NSColor.controlAccentColor colorWithAlphaComponent:0.28] CGColor]
                : [[NSColor.separatorColor colorWithAlphaComponent:0.25] CGColor];
        b.toolTip = [NSString
            stringWithFormat:@"%@%@\nClick to show · drag into the terminal to split · right-click for options",
                             tab.cwd, tab.locked ? @" (locked to cwd)" : @" (follows navigation)"];
        [_tabBar addArrangedSubview:b];
    }
}

#pragma mark Tab drop → split

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if ([sender.draggingPasteboard.types containsObject:kTabDragType]) {
        return NSDragOperationGeneric;
    }
    return NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSString* tabId = [sender.draggingPasteboard stringForType:kTabDragType];
    if (!tabId) return NO;
    [self pinTabIdRight:tabId];
    return YES;
}

#pragma mark Focus / teardown

- (NSArray<NSView*>*)focusableTerminals {
    NSMutableArray<NSView*>* views = [NSMutableArray array];
    if (_selected.view) [views addObject:_selected.view];
    if (_pinned && _pinned.view) [views addObject:_pinned.view];
    return views;
}

- (void)shutdownAll {
    for (FFTerminalTab* tab in _tabs) [tab stop];
}

@end
