#import "ui/FFColumnView.h"

#import "ui/FFGit.h"
#import "ui/FFPreviewView.h"
#import "ui/FFTagging.h"

#import <Quartz/Quartz.h>  // QLPreviewPanel

#include "core/FileSystemModel.h"
#include "core/FolderSizeCache.h"

#include <memory>
#include <set>
#include <string>

static const CGFloat kColumnWidth = 230;
static const CGFloat kCollapsedWidth = 28;  // icon + '›' only
static const CGFloat kPreviewWidth = 400;
static const CGFloat kRowHeight = 17;

@class FFColumn;

#pragma mark - Internal interfaces

@interface FFColumnView () <QLPreviewPanelDataSource, QLPreviewPanelDelegate>
- (void)columnSelectionChanged:(FFColumn*)column;
- (void)handleColumnsScrollWheel:(NSEvent*)event;
- (void)columnWantsFocusDelta:(NSInteger)delta from:(FFColumn*)column;
- (NSString*)sizeTextForEntry:(const ff::FileEntry&)e;
- (NSMenu*)contextMenuForColumn:(FFColumn*)column row:(NSInteger)row;
- (void)toggleStandardTag:(NSInteger)index forColumn:(FFColumn*)column;
- (void)toggleFilterStandardTag:(NSInteger)index;
- (void)tagFilterButtonRightClicked:(NSButton*)button;
- (void)toggleQuickLookFromColumn:(FFColumn*)column;
- (void)configureModel:(ff::FileSystemModel*)model;
- (void)dropPerformedInColumn:(FFColumn*)column;
// All moves/copies/duplicates run here — off the main thread, with a
// visible indicator — so stalls (e.g. undownloaded iCloud files) show
// a cue instead of beachballing the app.
- (void)runFileOperation:(NSString*)description
                   block:(void (^)(void))work
              completion:(void (^)(void))completion;
// Git integration
- (void)gitDecorationForPath:(NSString*)path
                 isDirectory:(BOOL)isDirectory
                     missing:(BOOL)missing
                     outline:(NSColor* __strong*)outlineColor
                      strike:(BOOL*)strike;
- (void)refreshGitStatus;
- (void)gitPanelTogglePaths:(NSArray<NSString*>*)paths currentlyStaged:(BOOL)staged;
- (void)gitCommitWithMessage:(NSString*)message completion:(void (^)(BOOL ok))completion;
- (void)revealGitPath:(NSString*)path;
@end

// Little row of colored tag dots.
@interface FFTagDotsView : NSView
@property(nonatomic, copy) NSArray<NSColor*>* colors;
@end

@implementation FFTagDotsView
- (void)setColors:(NSArray<NSColor*>*)colors {
    _colors = [colors copy];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    CGFloat d = 7, pad = 2;
    CGFloat x = self.bounds.size.width;
    for (NSColor* c in _colors) {
        x -= d;
        NSBezierPath* p = [NSBezierPath bezierPathWithOvalInRect:
            NSMakeRect(x, (self.bounds.size.height - d) / 2, d, d)];
        [c setFill];
        [p fill];
        [[NSColor.blackColor colorWithAlphaComponent:0.2] setStroke];
        [p stroke];
        x -= pad;
    }
}
@end

// Manually laid-out compact row: icon · name · tag dots · size.
// When the row is selected (emphasized background) the dots and size
// yield their space so the full file name is shown highlighted.
@interface FFCompactCell : NSTableCellView
@property(nonatomic, strong) NSTextField* sizeField;
@property(nonatomic, strong) FFTagDotsView* dots;
@property(nonatomic, assign) BOOL collapsedMode;
// First tag's color, drawn as a Finder-style pill around the file name.
@property(nonatomic, strong) NSColor* labelColor;
// Git status outline around the whole row (gold/green/blue).
@property(nonatomic, strong) NSColor* gitOutlineColor;
- (void)layoutFields;
@end

@implementation FFCompactCell

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    NSImageView* iv = [[NSImageView alloc] initWithFrame:NSZeroRect];
    [self addSubview:iv];
    self.imageView = iv;

    NSTextField* tf = [NSTextField labelWithString:@""];
    tf.font = [NSFont systemFontOfSize:11];
    tf.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [self addSubview:tf];
    self.textField = tf;

    _sizeField = [NSTextField labelWithString:@""];
    _sizeField.font = [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightRegular];
    _sizeField.textColor = NSColor.secondaryLabelColor;
    _sizeField.alignment = NSTextAlignmentRight;
    [self addSubview:_sizeField];

    _dots = [[FFTagDotsView alloc] initWithFrame:NSZeroRect];
    [self addSubview:_dots];
    return self;
}

- (void)setBackgroundStyle:(NSBackgroundStyle)style {
    [super setBackgroundStyle:style];
    [self layoutFields];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [self layoutFields];
}

- (void)setLabelColor:(NSColor*)labelColor {
    _labelColor = labelColor;
    [self setNeedsDisplay:YES];
}

- (void)setGitOutlineColor:(NSColor*)color {
    _gitOutlineColor = color;
    [self setNeedsDisplay:YES];
}

// Label pill: rounded rect in the tag's color wrapped around the whole
// visible name. Drawn before subviews, so the text sits on top.
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (_labelColor && !_collapsedMode && self.textField.stringValue.length) {
        NSString* s = self.textField.stringValue;
        CGFloat textW =
            [s sizeWithAttributes:@{NSFontAttributeName : self.textField.font}].width;
        NSRect tf = self.textField.frame;
        CGFloat w = MIN(textW + 10, tf.size.width + 6);
        NSRect pill = NSMakeRect(tf.origin.x - 4, tf.origin.y - 1.5, w, tf.size.height + 3);
        [[_labelColor colorWithAlphaComponent:0.4] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:7.5 yRadius:7.5] fill];
    }
    if (_gitOutlineColor) {
        NSRect r = NSInsetRect(self.bounds, 1, 0.5);
        NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4];
        p.lineWidth = 1.2;
        [_gitOutlineColor setStroke];
        [p stroke];
    }
}

- (void)layoutFields {
    NSRect b = self.bounds;
    BOOL selected = (self.backgroundStyle == NSBackgroundStyleEmphasized);
    BOOL extras = !selected && !_collapsedMode;
    _sizeField.hidden = !extras;
    _dots.hidden = !extras;

    if (_collapsedMode) {
        // Exact icon + '›' framing — nothing may overflow the strip.
        self.imageView.frame = NSMakeRect(2, (b.size.height - 14) / 2, 14, 14);
        self.textField.frame = NSMakeRect(17, (b.size.height - 15) / 2, 8, 15);
        return;
    }

    self.imageView.frame = NSMakeRect(2, (b.size.height - 14) / 2, 14, 14);
    CGFloat right = b.size.width - 3;
    if (extras) {
        _sizeField.frame = NSMakeRect(right - 52, (b.size.height - 12) / 2, 52, 12);
        right -= 54;
        _dots.frame = NSMakeRect(right - 28, 0, 28, b.size.height);
        right -= 30;
    }
    CGFloat tfH = 15;
    self.textField.frame =
        NSMakeRect(19, (b.size.height - tfH) / 2, MAX(right - 19, 10), tfH);
}

@end

// Tag filter button that distinguishes left click (solo) from right
// click (hide this color).
@interface FFTagFilterButton : NSButton
@end

@implementation FFTagFilterButton
- (void)rightMouseDown:(NSEvent*)event {
    (void)event;
    id target = self.target;
    if ([target respondsToSelector:@selector(tagFilterButtonRightClicked:)]) {
        [target performSelector:@selector(tagFilterButtonRightClicked:) withObject:self];
    }
}
@end

// The Pocket: a shelf in the bottom-right corner holding *references*
// to files. Dropping files in changes nothing on disk — they're just
// held so they can be dragged back out somewhere else (possibly after
// re-rooting / navigating the columns). Dragging an item out removes
// it from the pocket once the drop actually lands somewhere.
@interface FFPocketView : NSView <NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation FFPocketView {
    NSMutableArray<NSString*>* _paths;
    NSTableView* _table;
    NSScrollView* _scroll;
    NSTextField* _title;
    NSLayoutConstraint* _heightConstraint;
    NSIndexSet* _draggingRows;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _paths = [NSMutableArray array];

    self.wantsLayer = YES;
    self.layer.cornerRadius = 9;
    self.layer.masksToBounds = YES;
    self.layer.borderWidth = 1;

    _title = [NSTextField labelWithString:@""];
    _title.font = [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold];
    _title.textColor = NSColor.secondaryLabelColor;
    _title.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_title];

    _table = [[NSTableView alloc] initWithFrame:NSZeroRect];
    _table.dataSource = self;
    _table.delegate = self;
    _table.headerView = nil;
    _table.rowHeight = 18;
    _table.backgroundColor = NSColor.clearColor;
    NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:@"item"];
    col.width = 180;
    [_table addTableColumn:col];
    [_table setDraggingSourceOperationMask:NSDragOperationEvery forLocal:YES];
    [_table setDraggingSourceOperationMask:NSDragOperationEvery forLocal:NO];
    [_table registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];

    NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
    NSMenuItem* remove = [[NSMenuItem alloc] initWithTitle:@"Remove from Pocket"
                                                    action:@selector(removeClicked:)
                                             keyEquivalent:@""];
    remove.target = self;
    [menu addItem:remove];
    NSMenuItem* clear = [[NSMenuItem alloc] initWithTitle:@"Clear Pocket"
                                                   action:@selector(clearAll:)
                                            keyEquivalent:@""];
    clear.target = self;
    [menu addItem:clear];
    _table.menu = menu;

    _scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _scroll.documentView = _table;
    _scroll.hasVerticalScroller = YES;
    _scroll.drawsBackground = NO;
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_scroll];

    [self registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];

    _heightConstraint = [self.heightAnchor constraintEqualToConstant:26];
    [NSLayoutConstraint activateConstraints:@[
        _heightConstraint,
        [_title.topAnchor constraintEqualToAnchor:self.topAnchor constant:5],
        [_title.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:9],
        [_title.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-9],
        [_scroll.topAnchor constraintEqualToAnchor:_title.bottomAnchor constant:3],
        [_scroll.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:3],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-3],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-3],
    ]];
    [self refreshAppearance];
    return self;
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self refreshAppearance];
}

- (void)refreshAppearance {
    self.layer.backgroundColor =
        [[NSColor.windowBackgroundColor colorWithAlphaComponent:0.92] CGColor];
    self.layer.borderColor = [NSColor.separatorColor CGColor];
    _title.stringValue = _paths.count == 0
        ? @"Pocket — drop files here"
        : [NSString stringWithFormat:@"Pocket (%lu) — drag out to place",
                                     (unsigned long)_paths.count];
}

- (void)updateHeight {
    NSUInteger shown = MIN(_paths.count, (NSUInteger)6);
    _heightConstraint.constant = _paths.count == 0 ? 26 : 26 + (CGFloat)shown * 19 + 4;
    [self refreshAppearance];
}

- (void)addPaths:(NSArray<NSString*>*)paths {
    NSFileManager* fm = [NSFileManager defaultManager];
    for (NSString* p in paths) {
        if (![_paths containsObject:p] && [fm fileExistsAtPath:p]) {
            [_paths addObject:p];
        }
    }
    [_table reloadData];
    [self updateHeight];
}

- (void)removeRows:(NSIndexSet*)rows {
    [_paths removeObjectsAtIndexes:rows];
    [_table reloadData];
    [self updateHeight];
}

- (void)removeClicked:(id)sender {
    (void)sender;
    NSInteger row = _table.clickedRow;
    if (row >= 0) [self removeRows:[NSIndexSet indexSetWithIndex:(NSUInteger)row]];
}

- (void)clearAll:(id)sender {
    (void)sender;
    [_paths removeAllObjects];
    [_table reloadData];
    [self updateHeight];
}

#pragma mark Drop in (references only — files untouched)

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if ([sender.draggingPasteboard canReadObjectForClasses:@[ [NSURL class] ] options:nil]) {
        return NSDragOperationLink;
    }
    return NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray<NSURL*>* urls = [sender.draggingPasteboard
        readObjectsForClasses:@[ [NSURL class] ]
                      options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    if (urls.count == 0) return NO;
    NSMutableArray<NSString*>* paths = [NSMutableArray array];
    for (NSURL* u in urls) [paths addObject:u.path];
    [self addPaths:paths];
    return YES;
}

- (NSDragOperation)tableView:(NSTableView*)tv
                validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)op {
    (void)tv; (void)info; (void)row; (void)op;
    [_table setDropRow:-1 dropOperation:NSTableViewDropOn];
    return NSDragOperationLink;
}

- (BOOL)tableView:(NSTableView*)tv
       acceptDrop:(id<NSDraggingInfo>)info
              row:(NSInteger)row
    dropOperation:(NSTableViewDropOperation)op {
    (void)tv; (void)row; (void)op;
    return [self performDragOperation:info];
}

#pragma mark Drag out (real drop happens at the destination)

- (id<NSPasteboardWriting>)tableView:(NSTableView*)tv pasteboardWriterForRow:(NSInteger)row {
    (void)tv;
    if (row < 0 || row >= (NSInteger)_paths.count) return nil;
    NSString* p = _paths[(NSUInteger)row];
    if (![[NSFileManager defaultManager] fileExistsAtPath:p]) return nil;
    return [NSURL fileURLWithPath:p];
}

- (void)tableView:(NSTableView*)tv
    draggingSession:(NSDraggingSession*)session
     willBeginAtPoint:(NSPoint)point
        forRowIndexes:(NSIndexSet*)rowIndexes {
    (void)tv; (void)session; (void)point;
    _draggingRows = [rowIndexes copy];
}

- (void)tableView:(NSTableView*)tv
    draggingSession:(NSDraggingSession*)session
       endedAtPoint:(NSPoint)point
          operation:(NSDragOperation)operation {
    (void)tv; (void)session; (void)point;
    if (operation != NSDragOperationNone && _draggingRows) {
        [self removeRows:_draggingRows];
    }
    _draggingRows = nil;
}

#pragma mark Table data

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tv {
    (void)tv;
    return (NSInteger)_paths.count;
}

- (NSView*)tableView:(NSTableView*)tv viewForTableColumn:(NSTableColumn*)tc row:(NSInteger)row {
    (void)tc;
    if (row < 0 || row >= (NSInteger)_paths.count) return nil;
    NSString* path = _paths[(NSUInteger)row];

    FFCompactCell* cell = [tv makeViewWithIdentifier:@"pocket" owner:self];
    if (!cell) {
        cell = [[FFCompactCell alloc] initWithFrame:NSMakeRect(0, 0, 180, 18)];
        cell.identifier = @"pocket";
    }
    cell.collapsedMode = NO;
    cell.labelColor = nil;
    cell.sizeField.stringValue = @"";
    cell.dots.colors = @[];
    cell.textField.stringValue = path.lastPathComponent;
    cell.imageView.image = [[NSWorkspace sharedWorkspace] iconForFile:path];
    cell.toolTip = path;
    [cell layoutFields];
    return cell;
}

@end

#pragma mark - Git source-control panel

static NSString* const kGitStagedSection = @"STAGED CHANGES";
static NSString* const kGitChangesSection = @"CHANGES";

// A row in one section; the same file may appear in both sections
// (partially staged), so rows wrap statuses per-section — NSOutlineView
// needs unique item objects.
@interface FFGitRow : NSObject
@property(nonatomic, strong) FFGitFileStatus* status;
@property(nonatomic, assign) BOOL inStagedSection;
@end
@implementation FFGitRow
@end

// Tree-view node: a folder (status nil, children) or a leaf (status).
@interface FFGitTreeNode : NSObject
@property(nonatomic, copy) NSString* name;
@property(nonatomic, copy) NSString* path;
@property(nonatomic, strong) FFGitFileStatus* status;  // nil = folder
@property(nonatomic, assign) BOOL inStagedSection;
@property(nonatomic, strong) NSMutableArray<FFGitTreeNode*>* children;
@end
@implementation FFGitTreeNode
@end

static void FFSortTree(FFGitTreeNode* node) {
    [node.children sortUsingComparator:^NSComparisonResult(FFGitTreeNode* a, FFGitTreeNode* b) {
        BOOL fa = (a.status == nil), fb = (b.status == nil);
        if (fa != fb) return fa ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    for (FFGitTreeNode* c in node.children) {
        if (!c.status) FFSortTree(c);
    }
}

static void FFGatherLeafPaths(FFGitTreeNode* node, NSMutableArray<NSString*>* out) {
    if (node.status) [out addObject:node.status.path];
    for (FFGitTreeNode* c in node.children) FFGatherLeafPaths(c, out);
}

static FFGitTreeNode* FFBuildTree(NSArray<FFGitRow*>* rows, NSString* root, BOOL staged) {
    FFGitTreeNode* top = [FFGitTreeNode new];
    top.children = [NSMutableArray array];
    for (FFGitRow* r in rows) {
        NSString* rel = r.status.path;
        if (root && [rel hasPrefix:root] && rel.length > root.length) {
            rel = [rel substringFromIndex:root.length + 1];
        }
        NSArray<NSString*>* comps = [rel componentsSeparatedByString:@"/"];
        FFGitTreeNode* cur = top;
        NSString* acc = root ?: @"";
        for (NSUInteger i = 0; i < comps.count; ++i) {
            acc = [acc stringByAppendingPathComponent:comps[i]];
            if (i + 1 == comps.count) {
                FFGitTreeNode* leaf = [FFGitTreeNode new];
                leaf.name = comps[i];
                leaf.path = acc;
                leaf.status = r.status;
                leaf.inStagedSection = staged;
                leaf.children = [NSMutableArray array];
                [cur.children addObject:leaf];
            } else {
                FFGitTreeNode* found = nil;
                for (FFGitTreeNode* c in cur.children) {
                    if (!c.status && [c.name isEqualToString:comps[i]]) {
                        found = c;
                        break;
                    }
                }
                if (!found) {
                    found = [FFGitTreeNode new];
                    found.name = comps[i];
                    found.path = acc;
                    found.inStagedSection = staged;
                    found.children = [NSMutableArray array];
                    [cur.children addObject:found];
                }
                cur = found;
            }
        }
    }
    FFSortTree(top);
    return top;
}

@interface FFGitOutlineView : NSOutlineView
@property(nonatomic, copy) NSMenu* (^menuProvider)(NSInteger row);
@end

@implementation FFGitOutlineView
- (NSMenu*)menuForEvent:(NSEvent*)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger row = [self rowAtPoint:p];
    if (row >= 0) {
        [self selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
            byExtendingSelection:NO];
    }
    return self.menuProvider ? self.menuProvider(row) : nil;
}
@end

@interface FFGitPanelView : NSView <NSOutlineViewDataSource, NSOutlineViewDelegate>
@property(nonatomic, weak) FFColumnView* owner;
- (void)reloadFromGit:(FFGit*)git;
@end

@implementation FFGitPanelView {
    FFGitOutlineView* _outline;
    NSTextField* _title;
    NSTextField* _commitField;
    NSButton* _commitButton;
    NSTextField* _userLabel;  // the identity git resolves — no app login
    NSButton* _listButton;    // view-as-list
    NSButton* _treeButton;    // view-as-tree
    BOOL _treeMode;
    NSArray<FFGitRow*>* _staged;
    NSArray<FFGitRow*>* _changes;
    FFGitTreeNode* _stagedRoot;
    FFGitTreeNode* _changesRoot;
    NSString* _root;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _staged = @[];
    _changes = @[];

    _title = [NSTextField labelWithString:@"SOURCE CONTROL"];
    _title.font = [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold];
    _title.textColor = NSColor.secondaryLabelColor;
    _title.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _title.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_title];

    _listButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"list.bullet"
                                                      accessibilityDescription:@"View as list"]
                                     target:self
                                     action:@selector(viewModeClicked:)];
    _treeButton = [NSButton
        buttonWithImage:[NSImage imageWithSystemSymbolName:@"list.bullet.indent"
                                  accessibilityDescription:@"View as tree"]
                 target:self
                 action:@selector(viewModeClicked:)];
    for (NSButton* b in @[ _listButton, _treeButton ]) {
        b.bordered = NO;
        b.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:b];
    }
    _listButton.toolTip = @"View as list";
    _treeButton.toolTip = @"View as tree";

    _outline = [[FFGitOutlineView alloc] initWithFrame:NSZeroRect];
    _outline.dataSource = self;
    _outline.delegate = self;
    _outline.headerView = nil;
    _outline.rowHeight = 17;
    _outline.indentationPerLevel = 10;
    _outline.target = self;
    _outline.doubleAction = @selector(rowDoubleClicked:);
    NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:@"file"];
    col.width = 230;
    [_outline addTableColumn:col];
    _outline.outlineTableColumn = col;

    __weak FFGitPanelView* weakSelf = self;
    _outline.menuProvider = ^NSMenu*(NSInteger row) {
        return [weakSelf menuForRow:row];
    };

    _commitField = [NSTextField textFieldWithString:@""];
    _commitField.placeholderString = @"Commit message";
    _commitField.font = [NSFont systemFontOfSize:11];
    _commitField.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_commitField];

    _commitButton = [NSButton buttonWithTitle:@"Commit"
                                       target:self
                                       action:@selector(commitClicked:)];
    _commitButton.bezelStyle = NSBezelStyleRounded;
    _commitButton.controlSize = NSControlSizeSmall;
    _commitButton.font = [NSFont systemFontOfSize:11];
    _commitButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_commitButton];

    _userLabel = [NSTextField labelWithString:@""];
    _userLabel.font = [NSFont systemFontOfSize:9];
    _userLabel.textColor = NSColor.secondaryLabelColor;
    _userLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _userLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_userLabel];

    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.documentView = _outline;
    scroll.hasVerticalScroller = YES;
    scroll.horizontalScrollElasticity = NSScrollElasticityNone;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:scroll];

    [NSLayoutConstraint activateConstraints:@[
        [_title.topAnchor constraintEqualToAnchor:self.topAnchor constant:5],
        [_title.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
        [_title.trailingAnchor constraintLessThanOrEqualToAnchor:_listButton.leadingAnchor
                                                         constant:-6],

        [_treeButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
        [_treeButton.centerYAnchor constraintEqualToAnchor:_title.centerYAnchor],
        [_listButton.trailingAnchor constraintEqualToAnchor:_treeButton.leadingAnchor constant:-3],
        [_listButton.centerYAnchor constraintEqualToAnchor:_title.centerYAnchor],

        [_commitField.topAnchor constraintEqualToAnchor:_title.bottomAnchor constant:4],
        [_commitField.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
        [_commitField.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],

        [_commitButton.topAnchor constraintEqualToAnchor:_commitField.bottomAnchor constant:3],
        [_commitButton.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],

        [_userLabel.centerYAnchor constraintEqualToAnchor:_commitButton.centerYAnchor],
        [_userLabel.leadingAnchor constraintEqualToAnchor:_commitButton.trailingAnchor constant:6],
        [_userLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-8],

        [scroll.topAnchor constraintEqualToAnchor:_commitButton.bottomAnchor constant:5],
        [scroll.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];
    return self;
}

- (void)commitClicked:(id)sender {
    (void)sender;
    NSString* msg = [_commitField.stringValue stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (msg.length == 0 || _staged.count == 0) {
        NSBeep();
        return;
    }
    _commitButton.enabled = NO;
    [self.owner gitCommitWithMessage:msg completion:^(BOOL ok) {
        self->_commitButton.enabled = YES;
        if (ok) self->_commitField.stringValue = @"";
        else NSBeep();
    }];
}

- (void)reloadFromGit:(FFGit*)git {
    _root = git.repoRoot;
    NSMutableArray<FFGitRow*>* staged = [NSMutableArray array];
    for (FFGitFileStatus* s in [git stagedStatuses]) {
        FFGitRow* r = [FFGitRow new];
        r.status = s;
        r.inStagedSection = YES;
        [staged addObject:r];
    }
    NSMutableArray<FFGitRow*>* changes = [NSMutableArray array];
    for (FFGitFileStatus* s in [git changedStatuses]) {
        FFGitRow* r = [FFGitRow new];
        r.status = s;
        r.inStagedSection = NO;
        [changes addObject:r];
    }
    _staged = staged;
    _changes = changes;
    _stagedRoot = FFBuildTree(staged, git.repoRoot, YES);
    _changesRoot = FFBuildTree(changes, git.repoRoot, NO);
    _title.stringValue = _root
        ? [NSString stringWithFormat:@"SOURCE CONTROL — %@", _root.lastPathComponent]
        : @"SOURCE CONTROL — no repository";
    [self updateModeButtons];
    // Identity comes straight from git's own config (what the terminal
    // would commit as) — shown, never asked for.
    _userLabel.stringValue = git.userName
        ? [NSString stringWithFormat:@"as %@", git.userName]
        : (_root ? @"no user.name set" : @"");
    _commitField.enabled = (_root != nil);
    _commitButton.enabled = (_root != nil);
    [_outline reloadData];
    [_outline expandItem:nil expandChildren:YES];
}

- (void)viewModeClicked:(NSButton*)sender {
    _treeMode = (sender == _treeButton);
    [self updateModeButtons];
    [_outline reloadData];
    [_outline expandItem:nil expandChildren:YES];
}

- (void)updateModeButtons {
    _listButton.contentTintColor =
        _treeMode ? NSColor.tertiaryLabelColor : NSColor.controlAccentColor;
    _treeButton.contentTintColor =
        _treeMode ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor;
}

#pragma mark Outline data

- (NSInteger)outlineView:(NSOutlineView*)ov numberOfChildrenOfItem:(id)item {
    (void)ov;
    if (!item) return 2;
    if (item == kGitStagedSection) {
        return _treeMode ? (NSInteger)_stagedRoot.children.count : (NSInteger)_staged.count;
    }
    if (item == kGitChangesSection) {
        return _treeMode ? (NSInteger)_changesRoot.children.count : (NSInteger)_changes.count;
    }
    if ([item isKindOfClass:[FFGitTreeNode class]]) {
        return (NSInteger)((FFGitTreeNode*)item).children.count;
    }
    return 0;
}

- (id)outlineView:(NSOutlineView*)ov child:(NSInteger)index ofItem:(id)item {
    (void)ov;
    if (!item) return index == 0 ? kGitStagedSection : kGitChangesSection;
    if (item == kGitStagedSection) {
        return _treeMode ? _stagedRoot.children[(NSUInteger)index] : _staged[(NSUInteger)index];
    }
    if (item == kGitChangesSection) {
        return _treeMode ? _changesRoot.children[(NSUInteger)index] : _changes[(NSUInteger)index];
    }
    return ((FFGitTreeNode*)item).children[(NSUInteger)index];
}

- (BOOL)outlineView:(NSOutlineView*)ov isItemExpandable:(id)item {
    (void)ov;
    if (item == kGitStagedSection || item == kGitChangesSection) return YES;
    if ([item isKindOfClass:[FFGitTreeNode class]]) {
        return ((FFGitTreeNode*)item).children.count > 0;
    }
    return NO;
}

- (NSView*)outlineView:(NSOutlineView*)ov viewForTableColumn:(NSTableColumn*)tc item:(id)item {
    (void)ov; (void)tc;
    NSTextField* label = [NSTextField labelWithString:@""];
    label.lineBreakMode = NSLineBreakByTruncatingMiddle;

    if ([item isKindOfClass:[NSString class]]) {
        NSUInteger n = (item == kGitStagedSection) ? _staged.count : _changes.count;
        label.stringValue = [NSString stringWithFormat:@"%@ (%lu)", item, (unsigned long)n];
        label.font = [NSFont systemFontOfSize:9 weight:NSFontWeightSemibold];
        label.textColor = NSColor.secondaryLabelColor;
        return label;
    }

    FFGitFileStatus* s = nil;
    BOOL staged = NO;
    BOOL showDirSuffix = NO;
    if ([item isKindOfClass:[FFGitRow class]]) {
        FFGitRow* row = item;
        s = row.status;
        staged = row.inStagedSection;
        showDirSuffix = YES;  // flat list carries the relative dir
    } else if ([item isKindOfClass:[FFGitTreeNode class]]) {
        FFGitTreeNode* node = item;
        if (!node.status) {
            // Folder node in tree mode.
            label.stringValue = [node.name stringByAppendingString:@"/"];
            label.font = [NSFont systemFontOfSize:10 weight:NSFontWeightMedium];
            label.textColor = NSColor.secondaryLabelColor;
            label.toolTip = node.path;
            return label;
        }
        s = node.status;
        staged = node.inStagedSection;
    } else {
        return label;
    }

    NSColor* color = NSColor.labelColor;
    if (staged) color = NSColor.systemBlueColor;
    else if (s.isUntracked) color = NSColor.systemGreenColor;
    else if (s.isWorktreeModified)
        color = [NSColor colorWithSRGBRed:0.83 green:0.68 blue:0.21 alpha:1.0];
    else if (s.isDeletedOnDisk) color = NSColor.secondaryLabelColor;

    NSMutableDictionary* nameAttrs = [@{
        NSFontAttributeName : [NSFont systemFontOfSize:11],
        NSForegroundColorAttributeName : color,
    } mutableCopy];
    if (s.isDeletedOnDisk) {
        nameAttrs[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
    }
    NSMutableAttributedString* text = [[NSMutableAttributedString alloc]
        initWithString:s.path.lastPathComponent
            attributes:nameAttrs];

    NSString* dir = s.path.stringByDeletingLastPathComponent;
    if (_root && [dir hasPrefix:_root]) {
        dir = dir.length > _root.length ? [dir substringFromIndex:_root.length + 1] : @"";
    }
    if (showDirSuffix && dir.length) {
        [text appendAttributedString:[[NSAttributedString alloc]
            initWithString:[@"  " stringByAppendingString:dir]
                attributes:@{
                    NSFontAttributeName : [NSFont systemFontOfSize:9],
                    NSForegroundColorAttributeName : NSColor.tertiaryLabelColor,
                }]];
    }
    label.attributedStringValue = text;
    label.toolTip = s.path;
    return label;
}

#pragma mark Actions

- (NSMenu*)menuForRow:(NSInteger)row {
    id item = row >= 0 ? [_outline itemAtRow:row] : nil;
    NSMutableArray<NSString*>* paths = [NSMutableArray array];
    BOOL staged = NO;
    NSString* revealPath = nil;

    if ([item isKindOfClass:[FFGitRow class]]) {
        FFGitRow* r = item;
        staged = r.inStagedSection;
        [paths addObject:r.status.path];
        revealPath = r.status.path;
    } else if ([item isKindOfClass:[FFGitTreeNode class]]) {
        FFGitTreeNode* n = item;
        staged = n.inStagedSection;
        FFGatherLeafPaths(n, paths);
        revealPath = n.status ? n.status.path : nil;
    } else {
        return nil;
    }
    if (paths.count == 0) return nil;

    NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
    NSString* verb = staged ? @"Unstage" : @"Stage";
    if (paths.count > 1) {
        verb = [verb stringByAppendingFormat:@" %lu Files", (unsigned long)paths.count];
    }
    NSMenuItem* op = [[NSMenuItem alloc] initWithTitle:verb
                                                action:@selector(stageMenuPicked:)
                                         keyEquivalent:@""];
    op.target = self;
    op.representedObject = @{@"paths" : paths, @"staged" : @(staged)};
    [menu addItem:op];

    if (revealPath) {
        NSMenuItem* reveal = [[NSMenuItem alloc] initWithTitle:@"Reveal in Columns"
                                                        action:@selector(revealMenuPicked:)
                                                 keyEquivalent:@""];
        reveal.target = self;
        reveal.representedObject = revealPath;
        [menu addItem:reveal];
    }
    return menu;
}

- (void)stageMenuPicked:(NSMenuItem*)item {
    NSDictionary* info = item.representedObject;
    [self.owner gitPanelTogglePaths:info[@"paths"]
                    currentlyStaged:[info[@"staged"] boolValue]];
}

- (void)revealMenuPicked:(NSMenuItem*)item {
    [self.owner revealGitPath:item.representedObject];
}

- (void)rowDoubleClicked:(id)sender {
    (void)sender;
    id item = [_outline itemAtRow:_outline.clickedRow];
    if ([item isKindOfClass:[FFGitRow class]]) {
        [self.owner revealGitPath:((FFGitRow*)item).status.path];
    } else if ([item isKindOfClass:[FFGitTreeNode class]]) {
        FFGitTreeNode* n = item;
        if (n.status) [self.owner revealGitPath:n.status.path];
    }
}

@end

@class FFColumnTableView;

@interface FFColumn : NSView <NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate>
@property(nonatomic, weak) FFColumnView* owner;
@property(nonatomic, assign) NSInteger index;
@property(nonatomic, readonly) FFColumnTableView* table;
@property(nonatomic, assign) BOOL collapsed;  // icons-and-'›' mode
- (CGFloat)desiredWidth;
- (instancetype)initWithDirectory:(NSString*)dir owner:(FFColumnView*)owner index:(NSInteger)index;
// A virtual column listing arbitrary paths (tag collection). Its
// directory is nil — directory-bound operations are disabled.
- (instancetype)initWithTagCollection:(NSArray<NSString*>*)paths
                                owner:(FFColumnView*)owner
                                index:(NSInteger)index;
// Stacked column: several folders' contents at once, with a group
// header row marking each source folder. Like tag collections, it has
// no single directory.
- (instancetype)initWithStackedDirectories:(NSArray<NSString*>*)dirs
                                     owner:(FFColumnView*)owner
                                     index:(NSInteger)index;
- (ff::FileSystemModel*)model;
- (NSString*)directory;  // nil for tag-collection columns
- (const ff::FileEntry*)selectedEntry;  // valid until next reload
- (NSArray<NSString*>*)selectedPaths;
// Paths of the selected rows iff ≥1 are selected and ALL are real
// directories; nil otherwise. Multi-folder selections stack.
- (NSArray<NSString*>*)selectedDirectoryPathsIfAllDirectories;
- (void)selectEntryNamed:(NSString*)name notify:(BOOL)notify;
- (void)refreshFromDiskPreservingSelection;
- (void)rebuildViewPreservingSelection;
// Re-prepares visible cells without touching rows, selection, or the
// shift-click anchor — for decoration-only updates (git outlines).
- (void)reloadVisibleCells;
// Last git-phantom set applied, to detect when a reload is really needed.
@property(nonatomic, copy) NSArray<NSString*>* lastPhantoms;
- (void)focusSelectingFirstIfEmpty;
- (void)openSelection;
- (void)beginRenameOfSelectedEntry;
- (void)newFolder;
- (void)moveSelectionByEmacs:(NSInteger)delta;
- (void)pageBy:(NSInteger)direction;
- (void)selectEdge:(BOOL)top;
@end

// Horizontal scroller that reports wheel events back to the column
// view, so overscrolling past the left edge can restore ancestors.
@interface FFColumnsScrollView : NSScrollView
@property(nonatomic, weak) FFColumnView* owner;
@end

@implementation FFColumnsScrollView
- (void)scrollWheel:(NSEvent*)event {
    [super scrollWheel:event];
    [self.owner handleColumnsScrollWheel:event];
}
@end

// Keeps the accent-blue selection even when the column isn't first
// responder — earlier columns' selections stay fully highlighted.
@interface FFEmphasizedRowView : NSTableRowView
@end

@implementation FFEmphasizedRowView
- (BOOL)isEmphasized {
    return YES;
}
@end

@interface FFColumnTableView : NSTableView
@property(nonatomic, weak) FFColumn* column;
@end

#pragma mark - FFColumnTableView (Emacs keys live here)

@implementation FFColumnTableView

- (void)keyDown:(NSEvent*)event {
    FFColumn* col = self.column;
    NSEventModifierFlags f = event.modifierFlags;
    BOOL ctrl = (f & NSEventModifierFlagControl) != 0;
    BOOL alt = (f & NSEventModifierFlagOption) != 0;
    NSString* chars = event.charactersIgnoringModifiers;
    unichar c = chars.length ? [chars characterAtIndex:0] : 0;

    if (ctrl && !alt) {
        switch (c) {
            case 'n': [col moveSelectionByEmacs:1]; return;
            case 'p': [col moveSelectionByEmacs:-1]; return;
            case 'f': [col.owner columnWantsFocusDelta:1 from:col]; return;
            case 'b': [col.owner columnWantsFocusDelta:-1 from:col]; return;
            case 'v': [col pageBy:1]; return;
            default: break;
        }
        if (c >= '1' && c <= '7') {
            [col.owner toggleStandardTag:(c - '1') forColumn:col];
            return;
        }
    }
    if (alt && !ctrl) {
        switch (c) {
            case 'v': [col pageBy:-1]; return;
            case '<': [col selectEdge:YES]; return;
            case '>': [col selectEdge:NO]; return;
            default: break;
        }
    }
    if (ctrl && alt && c >= '1' && c <= '7') {
        [col.owner toggleFilterStandardTag:(c - '1')];
        return;
    }
    if (c == '\r' || c == '\n') {
        [col openSelection];
        return;
    }
    if (c == ' ') {
        [col.owner toggleQuickLookFromColumn:col];
        return;
    }
    if (c == NSRightArrowFunctionKey) {
        [col.owner columnWantsFocusDelta:1 from:col];
        return;
    }
    if (c == NSLeftArrowFunctionKey) {
        [col.owner columnWantsFocusDelta:-1 from:col];
        return;
    }
    [super keyDown:event];
}

- (NSMenu*)menuForEvent:(NSEvent*)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger row = [self rowAtPoint:p];
    if (row >= 0 && ![self.selectedRowIndexes containsIndex:(NSUInteger)row]) {
        [self selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
            byExtendingSelection:NO];
    }
    return [self.column.owner contextMenuForColumn:self.column row:row];
}

@end

#pragma mark - FFColumn

@implementation FFColumn {
    std::unique_ptr<ff::FileSystemModel> _model;
    FFColumnTableView* _table;
    NSScrollView* _scroll;
    NSString* _directory;
    NSInteger _suppressSelection;
    NSDateFormatter* _dateFormatter;
    NSString* _renamePath;  // non-nil while a row is being renamed
}

@synthesize table = _table;

- (instancetype)initWithDirectory:(NSString*)dir owner:(FFColumnView*)owner index:(NSInteger)index {
    self = [super initWithFrame:NSMakeRect(0, 0, kColumnWidth, 400)];
    if (!self) return nil;
    _owner = owner;
    _index = index;
    _directory = [dir copy];
    _lastPhantoms = @[];

    _dateFormatter = [NSDateFormatter new];
    _dateFormatter.dateStyle = NSDateFormatterShortStyle;
    _dateFormatter.timeStyle = NSDateFormatterShortStyle;

    _model = std::make_unique<ff::FileSystemModel>();
    [owner configureModel:_model.get()];
    if (dir) _model->setDirectory(dir.UTF8String);

    _table = [[FFColumnTableView alloc] initWithFrame:NSZeroRect];
    _table.column = self;
    _table.dataSource = self;
    _table.delegate = self;
    _table.headerView = nil;
    _table.rowHeight = kRowHeight;
    _table.intercellSpacing = NSMakeSize(2, 1);
    _table.allowsMultipleSelection = YES;
    _table.target = self;
    _table.doubleAction = @selector(rowDoubleClicked:);

    NSTableColumn* colSpec = [[NSTableColumn alloc] initWithIdentifier:@"entry"];
    colSpec.width = kColumnWidth - 6;
    [_table addTableColumn:colSpec];

    [_table setDraggingSourceOperationMask:NSDragOperationEvery forLocal:NO];
    [_table setDraggingSourceOperationMask:NSDragOperationEvery forLocal:YES];
    [_table registerForDraggedTypes:@[ NSPasteboardTypeFileURL, NSPasteboardTypeString ]];

    _scroll = [[NSScrollView alloc] initWithFrame:self.bounds];
    _scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _scroll.hasVerticalScroller = YES;
    _scroll.hasHorizontalScroller = NO;
    _scroll.horizontalScrollElasticity = NSScrollElasticityNone;
    _scroll.autohidesScrollers = YES;
    _scroll.documentView = _table;
    [self addSubview:_scroll];
    return self;
}

- (instancetype)initWithTagCollection:(NSArray<NSString*>*)paths
                                owner:(FFColumnView*)owner
                                index:(NSInteger)index {
    self = [self initWithDirectory:nil owner:owner index:index];
    if (self) {
        std::vector<std::string> v;
        v.reserve(paths.count);
        for (NSString* p in paths) v.push_back(p.UTF8String);
        _model->setVirtualListing(std::move(v));
        [_table reloadData];
    }
    return self;
}

- (instancetype)initWithStackedDirectories:(NSArray<NSString*>*)dirs
                                     owner:(FFColumnView*)owner
                                     index:(NSInteger)index {
    self = [self initWithDirectory:nil owner:owner index:index];
    if (self) {
        std::vector<std::string> v;
        v.reserve(dirs.count);
        for (NSString* d in dirs) v.push_back(d.UTF8String);
        _model->setStackedDirectories(std::move(v));
        [_table reloadData];
    }
    return self;
}

- (ff::FileSystemModel*)model { return _model.get(); }
- (NSString*)directory { return _directory; }

- (CGFloat)desiredWidth {
    return self.collapsed ? kCollapsedWidth : kColumnWidth;
}

- (void)setCollapsed:(BOOL)collapsed {
    if (_collapsed == collapsed) return;
    _collapsed = collapsed;
    // Collapsed: column exactly frames icon + '›' (2+14+1+8 = 25);
    // horizontal scrolling/bounce is off either way.
    _table.tableColumns.firstObject.width = collapsed ? kCollapsedWidth - 3
                                                      : kColumnWidth - 6;
    [_table reloadData];
}

- (const ff::FileEntry*)selectedEntry {
    NSInteger row = _table.selectedRow;
    if (row < 0 || row >= (NSInteger)_model->entries().size()) return nullptr;
    return &_model->entries()[(size_t)row];
}

- (NSString*)selectedName {
    const ff::FileEntry* e = self.selectedEntry;
    return e ? [NSString stringWithUTF8String:e->name.c_str()] : nil;
}

- (void)selectEntryNamed:(NSString*)name notify:(BOOL)notify {
    [self selectEntriesNamed:(name ? @[ name ] : @[]) notify:notify];
}

// Reselects every named entry — multi-selections (stacks!) survive
// reloads instead of collapsing to one row.
- (void)selectEntriesNamed:(NSArray<NSString*>*)names notify:(BOOL)notify {
    if (!notify) _suppressSelection++;
    NSMutableIndexSet* indexes = [NSMutableIndexSet indexSet];
    if (names.count) {
        NSSet<NSString*>* wanted = [NSSet setWithArray:names];
        const auto& entries = _model->entries();
        for (size_t i = 0; i < entries.size(); ++i) {
            if (entries[i].isGroupHeader) continue;
            NSString* n = [NSString stringWithUTF8String:entries[i].name.c_str()];
            if ([wanted containsObject:n]) [indexes addIndex:i];
        }
    }
    if (indexes.count) {
        [_table selectRowIndexes:indexes byExtendingSelection:NO];
        [_table scrollRowToVisible:(NSInteger)indexes.firstIndex];
    } else {
        [_table deselectAll:nil];
    }
    if (!notify) _suppressSelection--;
}

- (NSArray<NSString*>*)selectedNamesList {
    NSMutableArray<NSString*>* names = [NSMutableArray array];
    [_table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL* stop) {
        (void)stop;
        if (idx < self->_model->entries().size() &&
            !self->_model->entries()[idx].isGroupHeader) {
            [names addObject:[NSString stringWithUTF8String:
                self->_model->entries()[idx].name.c_str()]];
        }
    }];
    return names;
}

- (void)refreshFromDiskPreservingSelection {
    NSArray<NSString*>* sel = [self selectedNamesList];
    _model->refresh();
    [_table reloadData];
    [self selectEntriesNamed:sel notify:NO];
}

- (void)rebuildViewPreservingSelection {
    NSArray<NSString*>* sel = [self selectedNamesList];
    _model->rebuild();
    [_table reloadData];
    [self selectEntriesNamed:sel notify:NO];
}

- (void)reloadVisibleCells {
    NSUInteger n = _model->entries().size();
    if (n == 0) return;
    [_table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, n)]
                      columnIndexes:[NSIndexSet indexSetWithIndex:0]];
}

- (void)focusSelectingFirstIfEmpty {
    [self.window makeFirstResponder:_table];
    if (_table.selectedRow < 0 && _model->entries().size() > 0) {
        NSInteger first = [self selectableRowFrom:-1 step:1];
        if (first >= 0) {
            [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)first]
                byExtendingSelection:NO];
        }
    }
}

#pragma mark Emacs-style movement

// Next selectable row from `row` walking `step` (±1); skips group
// headers; -1 when the edge is reached.
- (NSInteger)selectableRowFrom:(NSInteger)row step:(NSInteger)step {
    NSInteger count = (NSInteger)_model->entries().size();
    for (NSInteger r = row + step; r >= 0 && r < count; r += step) {
        if (!_model->entries()[(size_t)r].isGroupHeader) return r;
    }
    return -1;
}

- (void)moveSelectionByEmacs:(NSInteger)delta {
    NSInteger count = (NSInteger)_model->entries().size();
    if (count == 0 || delta == 0) return;
    NSInteger step = delta > 0 ? 1 : -1;
    NSInteger row = _table.selectedRow;
    NSInteger next = row;
    if (row < 0) {
        next = [self selectableRowFrom:(step > 0 ? -1 : count) step:step];
    } else {
        for (NSInteger i = 0; i < labs(delta); ++i) {
            NSInteger cand = [self selectableRowFrom:next step:step];
            if (cand < 0) break;
            next = cand;
        }
    }
    if (next < 0 || next == row) return;
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)next]
        byExtendingSelection:NO];
    [_table scrollRowToVisible:next];
}

- (void)pageBy:(NSInteger)direction {
    NSInteger visible = MAX(1, (NSInteger)(_scroll.contentView.bounds.size.height / (kRowHeight + 1)) - 1);
    [self moveSelectionByEmacs:direction * visible];
}

- (void)selectEdge:(BOOL)top {
    NSInteger count = (NSInteger)_model->entries().size();
    if (count == 0) return;
    NSInteger row = top ? [self selectableRowFrom:-1 step:1]
                        : [self selectableRowFrom:count step:-1];
    if (row < 0) return;
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
        byExtendingSelection:NO];
    [_table scrollRowToVisible:row];
}

- (void)openSelection {
    const ff::FileEntry* e = self.selectedEntry;
    if (!e) return;
    if (e->isDirectory) {
        [self.owner columnWantsFocusDelta:1 from:self];
    } else {
        [[NSWorkspace sharedWorkspace]
            openURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:e->path.c_str()]]];
    }
}

- (void)rowDoubleClicked:(id)sender {
    (void)sender;
    [self openSelection];
}

#pragma mark Finder-style file operations

- (NSArray<NSString*>*)selectedPaths {
    NSMutableArray<NSString*>* paths = [NSMutableArray array];
    [_table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL* stop) {
        (void)stop;
        if (idx < self->_model->entries().size() &&
            !self->_model->entries()[idx].isGroupHeader) {
            [paths addObject:[NSString stringWithUTF8String:
                self->_model->entries()[idx].path.c_str()]];
        }
    }];
    return paths;
}

- (NSArray<NSString*>*)selectedDirectoryPathsIfAllDirectories {
    NSMutableArray<NSString*>* paths = [NSMutableArray array];
    __block BOOL allDirs = YES;
    [_table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL* stop) {
        (void)stop;
        if (idx >= self->_model->entries().size()) return;
        const ff::FileEntry& e = self->_model->entries()[idx];
        if (e.isGroupHeader) return;
        if (!e.isDirectory || e.isMissing) {
            allDirs = NO;
            return;
        }
        [paths addObject:[NSString stringWithUTF8String:e.path.c_str()]];
    }];
    return (allDirs && paths.count > 0) ? paths : nil;
}

- (void)beginRenameOfSelectedEntry {
    NSInteger row = _table.selectedRow;
    const ff::FileEntry* e = self.selectedEntry;
    if (!e || row < 0) return;
    _renamePath = [NSString stringWithUTF8String:e->path.c_str()];
    NSTableCellView* cell = [_table viewAtColumn:0 row:row makeIfNecessary:YES];
    NSTextField* tf = cell.textField;
    tf.editable = YES;
    [self.window makeFirstResponder:tf];
    NSString* base = tf.stringValue.stringByDeletingPathExtension;
    [tf.currentEditor setSelectedRange:NSMakeRange(0, base.length)];
}

- (void)controlTextDidEndEditing:(NSNotification*)note {
    if (!_renamePath) return;
    NSTextField* tf = note.object;
    NSString* oldPath = _renamePath;
    _renamePath = nil;
    tf.editable = NO;

    NSString* oldName = oldPath.lastPathComponent;
    NSString* newName = tf.stringValue;
    if (newName.length == 0 || [newName isEqualToString:oldName] ||
        [newName containsString:@"/"]) {
        tf.stringValue = oldName;
        return;
    }
    NSString* newPath = [oldPath.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:newName];
    __weak FFColumn* weakSelf = self;
    [self.owner runFileOperation:[NSString stringWithFormat:@"Renaming “%@”…", oldName]
                           block:^{
        [[NSFileManager defaultManager] moveItemAtPath:oldPath toPath:newPath error:nil];
    }
                      completion:^{
        [weakSelf selectEntryNamed:newName notify:NO];
    }];
}

- (void)newFolder {
    if (!_directory) { NSBeep(); return; }
    NSFileManager* fm = [NSFileManager defaultManager];
    NSString* base = [_directory stringByAppendingPathComponent:@"untitled folder"];
    NSString* path = base;
    int i = 2;
    while ([fm fileExistsAtPath:path]) {
        path = [base stringByAppendingFormat:@" %d", i++];
    }
    if ([fm createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:nil]) {
        [self refreshFromDiskPreservingSelection];
        [self selectEntryNamed:path.lastPathComponent notify:NO];
        [self beginRenameOfSelectedEntry];
    } else {
        NSBeep();
    }
}

- (void)copy:(id)sender {
    (void)sender;
    NSArray<NSString*>* paths = self.selectedPaths;
    if (paths.count == 0) return;
    NSMutableArray<NSURL*>* urls = [NSMutableArray array];
    for (NSString* p in paths) [urls addObject:[NSURL fileURLWithPath:p]];
    NSPasteboard* pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    [pb writeObjects:urls];
}

- (void)paste:(id)sender {
    (void)sender;
    NSArray<NSURL*>* urls = [NSPasteboard.generalPasteboard
        readObjectsForClasses:@[ [NSURL class] ]
                      options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    if (urls.count == 0 || !_directory) {
        NSBeep();
        return;
    }
    NSString* dir = _directory;
    NSString* desc = [NSString stringWithFormat:@"Pasting %lu item%s…",
                                                (unsigned long)urls.count,
                                                urls.count == 1 ? "" : "s"];
    [self.owner runFileOperation:desc
                           block:^{
        NSFileManager* fm = [NSFileManager defaultManager];
        for (NSURL* u in urls) {
            NSString* dest = [dir stringByAppendingPathComponent:u.lastPathComponent];
            if ([fm fileExistsAtPath:dest]) continue;
            [fm copyItemAtPath:u.path toPath:dest error:nil];
        }
    }
                      completion:nil];
}

#pragma mark Trash (responder chain)

- (void)moveSelectionToTrash:(id)sender {
    (void)sender;
    NSMutableArray<NSURL*>* urls = [NSMutableArray array];
    [_table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL* stop) {
        (void)stop;
        if (idx < self->_model->entries().size()) {
            [urls addObject:[NSURL fileURLWithPath:
                [NSString stringWithUTF8String:self->_model->entries()[idx].path.c_str()]]];
        }
    }];
    if (urls.count == 0) return;
    FFColumnView* owner = self.owner;
    [[NSWorkspace sharedWorkspace] recycleURLs:urls completionHandler:^(NSDictionary* n, NSError* e) {
        (void)n;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (e) NSBeep();
            [owner reloadAll];
        });
    }];
}

- (void)keyDown:(NSEvent*)event {
    if ((event.modifierFlags & NSEventModifierFlagCommand) && event.keyCode == 51) {
        [self moveSelectionToTrash:nil];
        return;
    }
    [super keyDown:event];
}

#pragma mark Table data

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tv {
    (void)tv;
    return (NSInteger)_model->entries().size();
}

- (NSView*)tableView:(NSTableView*)tv viewForTableColumn:(NSTableColumn*)tc row:(NSInteger)row {
    (void)tc;
    if (row < 0 || row >= (NSInteger)_model->entries().size()) return nil;
    const ff::FileEntry& e = _model->entries()[(size_t)row];

    FFCompactCell* cell = [tv makeViewWithIdentifier:@"compact" owner:self];
    if (!cell) {
        cell = [[FFCompactCell alloc] initWithFrame:NSMakeRect(0, 0, kColumnWidth, kRowHeight)];
        cell.identifier = @"compact";
    }
    cell.textField.delegate = self;  // rename-in-place commits via end-editing
    cell.collapsedMode = self.collapsed;

    NSString* path = [NSString stringWithUTF8String:e.path.c_str()];
    NSString* name = [NSString stringWithUTF8String:e.name.c_str()];

    if (e.isGroupHeader) {
        // Stacked-column group marker: the source folder's name.
        cell.imageView.image = [[NSWorkspace sharedWorkspace] iconForFile:path];
        cell.toolTip = path;
        cell.labelColor = nil;
        cell.gitOutlineColor = nil;
        cell.sizeField.stringValue = @"";
        cell.dots.colors = @[];
        cell.textField.attributedStringValue = [[NSAttributedString alloc]
            initWithString:self.collapsed ? @"" : name
                attributes:@{
                    NSFontAttributeName : [NSFont systemFontOfSize:10 weight:NSFontWeightBold],
                    NSForegroundColorAttributeName : NSColor.secondaryLabelColor,
                }];
        [cell layoutFields];
        return cell;
    }

    cell.imageView.image = [[NSWorkspace sharedWorkspace] iconForFile:path];
    cell.toolTip = name;

    NSColor* gitColor = nil;
    BOOL gitStrike = NO;
    [self.owner gitDecorationForPath:path
                         isDirectory:e.isDirectory
                             missing:e.isMissing
                             outline:&gitColor
                              strike:&gitStrike];
    cell.gitOutlineColor = gitColor;

    if (self.collapsed) {
        cell.textField.stringValue = e.isDirectory ? @"›" : @"";
        cell.labelColor = nil;
    } else if (gitStrike) {
        cell.textField.attributedStringValue = [[NSAttributedString alloc]
            initWithString:name
                attributes:@{
                    NSFontAttributeName : [NSFont systemFontOfSize:11],
                    NSForegroundColorAttributeName : NSColor.secondaryLabelColor,
                    NSStrikethroughStyleAttributeName : @(NSUnderlineStyleSingle),
                }];
        cell.sizeField.stringValue = [self.owner sizeTextForEntry:e];
        cell.dots.colors = @[];
        cell.labelColor = nil;
    } else {
        cell.textField.stringValue = name;
        cell.sizeField.stringValue = [self.owner sizeTextForEntry:e];
        NSMutableArray<NSColor*>* colors = [NSMutableArray array];
        for (size_t i = 0; i < e.tags.size() && colors.count < 4; ++i) {
            [colors addObject:[FFTagging colorForTag:
                [NSString stringWithUTF8String:e.tags[i].c_str()]]];
        }
        // First tag wraps the name as a pill; further tags stay dots.
        cell.labelColor = colors.firstObject;
        cell.dots.colors = colors.count > 1
            ? [colors subarrayWithRange:NSMakeRange(1, colors.count - 1)]
            : @[];
    }
    [cell layoutFields];
    return cell;
}

- (NSTableRowView*)tableView:(NSTableView*)tv rowViewForRow:(NSInteger)row {
    (void)tv; (void)row;
    return [FFEmphasizedRowView new];
}

- (BOOL)tableView:(NSTableView*)tv isGroupRow:(NSInteger)row {
    (void)tv;
    if (row < 0 || row >= (NSInteger)_model->entries().size()) return NO;
    return _model->entries()[(size_t)row].isGroupHeader;
}

- (BOOL)tableView:(NSTableView*)tv shouldSelectRow:(NSInteger)row {
    (void)tv;
    if (row < 0 || row >= (NSInteger)_model->entries().size()) return NO;
    return !_model->entries()[(size_t)row].isGroupHeader;
}

- (void)tableViewSelectionDidChange:(NSNotification*)note {
    (void)note;
    if (_suppressSelection > 0) return;
    [self.owner columnSelectionChanged:self];
}

#pragma mark Drag source / drop target

- (id<NSPasteboardWriting>)tableView:(NSTableView*)tv pasteboardWriterForRow:(NSInteger)row {
    (void)tv;
    if (row < 0 || row >= (NSInteger)_model->entries().size()) return nil;
    const ff::FileEntry& e = _model->entries()[(size_t)row];
    if (e.isGroupHeader || e.isMissing) return nil;
    return [NSURL fileURLWithPath:[NSString stringWithUTF8String:e.path.c_str()]];
}

- (NSDragOperation)tableView:(NSTableView*)tv
                validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)op {
    (void)tv; (void)row; (void)op;
    return (info.draggingSourceOperationMask == NSDragOperationCopy) ? NSDragOperationCopy
                                                                     : NSDragOperationMove;
}

- (NSString*)dropTargetForRow:(NSInteger)row operation:(NSTableViewDropOperation)op {
    if (op == NSTableViewDropOn && row >= 0 && row < (NSInteger)_model->entries().size()) {
        const ff::FileEntry& e = _model->entries()[(size_t)row];
        if (e.isDirectory) return [NSString stringWithUTF8String:e.path.c_str()];
    }
    return _directory;
}

- (BOOL)tableView:(NSTableView*)tv
       acceptDrop:(id<NSDraggingInfo>)info
              row:(NSInteger)row
    dropOperation:(NSTableViewDropOperation)op {
    (void)tv;
    NSString* destDir = [self dropTargetForRow:row operation:op];
    if (!destDir) return NO;  // tag-collection column: folder rows only
    BOOL copy = (info.draggingSourceOperationMask == NSDragOperationCopy);

    NSMutableArray<NSString*>* sources = [NSMutableArray array];
    NSArray<NSURL*>* urls = [info.draggingPasteboard
        readObjectsForClasses:@[ [NSURL class] ]
                      options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    for (NSURL* u in urls) [sources addObject:u.path];

    if (sources.count == 0) {
        // Plain text (e.g. dragged out of the terminal): absolute paths
        // or names relative to this column's directory.
        NSString* text = [info.draggingPasteboard stringForType:NSPasteboardTypeString];
        for (NSString* rawLine in [text componentsSeparatedByString:@"\n"]) {
            NSString* line = [rawLine stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (line.length == 0) continue;
            NSString* candidate = [line hasPrefix:@"/"]
                ? line
                : [_directory stringByAppendingPathComponent:line];
            candidate = candidate.stringByExpandingTildeInPath;
            if ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
                [sources addObject:candidate];
            }
        }
    }
    if (sources.count == 0) return NO;

    // Off the main thread: undownloaded iCloud files can stall moves
    // for a long time — the header shows a cue instead of a beachball.
    NSString* desc = [NSString stringWithFormat:@"%@ %lu item%s to %@…",
                                                copy ? @"Copying" : @"Moving",
                                                (unsigned long)sources.count,
                                                sources.count == 1 ? "" : "s",
                                                destDir.lastPathComponent];
    [self.owner runFileOperation:desc
                           block:^{
        NSFileManager* fm = [NSFileManager defaultManager];
        for (NSString* src in sources) {
            NSString* dest = [destDir stringByAppendingPathComponent:src.lastPathComponent];
            if ([src isEqualToString:dest]) continue;
            NSError* error = nil;
            if (copy) [fm copyItemAtPath:src toPath:dest error:&error];
            else [fm moveItemAtPath:src toPath:dest error:&error];
        }
    }
                      completion:nil];
    return YES;
}

@end

#pragma mark - FFColumnView

@implementation FFColumnView {
    ff::FolderSizeCache* _sizeCache;
    NSMutableArray<FFColumn*>* _columns;
    FFPreviewView* _preview;
    BOOL _previewVisible;

    NSScrollView* _columnsScroll;
    NSView* _container;
    NSPathControl* _pathBar;
    NSPopUpButton* _sortPopup;
    NSStackView* _tagBar;
    NSTextField* _opsLabel;        // "Moving 3 items…" cue
    NSProgressIndicator* _opsSpinner;
    FFPocketView* _pocket;         // bottom-right file shelf

    FFGit* _git;
    FFGitPanelView* _gitPanel;
    NSButton* _gitButton;
    NSLayoutConstraint* _gitPanelWidth;
    BOOL _gitRefreshInFlight;
    BOOL _gitRefreshQueued;
    dispatch_queue_t _fileOpsQueue;
    NSInteger _pendingOps;

    NSString* _currentDirectory;
    NSString* _rootPath;                 // leftmost column's directory
    CGFloat _leftOverscroll;             // accumulated pull past the left edge
    BOOL _leftRestoreFired;              // one restore per gesture
    NSString* _activeTagCollection;      // non-nil while showing a tag column
    NSMetadataQuery* _metaQuery;
    id _metaObserver;
    NSMutableSet<NSString*>* _collapsedDirs;  // collapse survives rebuilds
    NSArray<NSString*>* _menuPaths;      // selection the open context menu targets
    __weak FFColumn* _menuColumn;
    NSArray<NSURL*>* _quickLookURLs;

    ff::SortMode _sortMode;
    std::set<std::string>* _tagFilter;  // solo set (usually 0 or 1 tag)
    std::set<std::string>* _tagHidden;  // excluded colors
    BOOL _showHidden;
}

- (instancetype)initWithFrame:(NSRect)frame sizeCache:(ff::FolderSizeCache*)cache {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _sizeCache = cache;
    _columns = [NSMutableArray array];
    _rootPath = @"/";
    _collapsedDirs = [NSMutableSet set];
    _sortMode = ff::SortMode::Name;
    _tagFilter = new std::set<std::string>();
    _tagHidden = new std::set<std::string>();
    _fileOpsQueue = dispatch_queue_create("fullfinder.fileops", DISPATCH_QUEUE_SERIAL);

    _pathBar = [[NSPathControl alloc] initWithFrame:NSZeroRect];
    _pathBar.pathStyle = NSPathStyleStandard;
    _pathBar.target = self;
    _pathBar.action = @selector(pathBarClicked:);
    _pathBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_pathBar];

    _sortPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [_sortPopup addItemsWithTitles:@[ @"Name", @"Date Created", @"Date Modified", @"Size" ]];
    _sortPopup.target = self;
    _sortPopup.action = @selector(sortChanged:);
    _sortPopup.controlSize = NSControlSizeSmall;
    _sortPopup.font = [NSFont systemFontOfSize:11];
    _sortPopup.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_sortPopup];

    _tagBar = [[NSStackView alloc] initWithFrame:NSZeroRect];
    _tagBar.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    _tagBar.spacing = 4;
    _tagBar.alignment = NSLayoutAttributeCenterY;
    _tagBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_tagBar];

    _container = [[NSView alloc] initWithFrame:NSZeroRect];
    FFColumnsScrollView* columnsScroll = [[FFColumnsScrollView alloc] initWithFrame:NSZeroRect];
    columnsScroll.owner = self;
    _columnsScroll = columnsScroll;
    _columnsScroll.hasHorizontalScroller = YES;
    _columnsScroll.hasVerticalScroller = NO;
    _columnsScroll.documentView = _container;
    _columnsScroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_columnsScroll];

    _preview = [[FFPreviewView alloc] initWithFrame:NSMakeRect(0, 0, kPreviewWidth, 400)];

    // The Pocket floats above the columns in the bottom-right corner.
    _pocket = [[FFPocketView alloc] initWithFrame:NSZeroRect];
    _pocket.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_pocket];

    _git = [FFGit new];
    _gitPanel = [[FFGitPanelView alloc] initWithFrame:NSZeroRect];
    _gitPanel.owner = self;
    _gitPanel.hidden = YES;
    _gitPanel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_gitPanel];

    _gitButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.triangle.branch"
                                                     accessibilityDescription:@"Source control"]
                                    target:self
                                    action:@selector(toggleGitPanel:)];
    _gitButton.bordered = NO;
    [_gitButton setButtonType:NSButtonTypePushOnPushOff];
    _gitButton.toolTip = @"Show/hide git changes";
    _gitButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_gitButton];

    _opsSpinner = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
    _opsSpinner.style = NSProgressIndicatorStyleSpinning;
    _opsSpinner.controlSize = NSControlSizeSmall;
    _opsSpinner.displayedWhenStopped = NO;
    _opsSpinner.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_opsSpinner];

    _opsLabel = [NSTextField labelWithString:@""];
    _opsLabel.font = [NSFont systemFontOfSize:10];
    _opsLabel.textColor = NSColor.secondaryLabelColor;
    _opsLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_opsLabel];

    // Single header line: [path bar —flex—][sort][color filters]  [ops cue]
    [_pathBar setContentCompressionResistancePriority:240
                                       forOrientation:NSLayoutConstraintOrientationHorizontal];
    [NSLayoutConstraint activateConstraints:@[
        [_pathBar.topAnchor constraintEqualToAnchor:self.topAnchor constant:4],
        [_pathBar.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
        [_pathBar.trailingAnchor constraintLessThanOrEqualToAnchor:_sortPopup.leadingAnchor
                                                           constant:-8],

        [_sortPopup.centerYAnchor constraintEqualToAnchor:_pathBar.centerYAnchor],
        [_sortPopup.widthAnchor constraintEqualToConstant:120],
        [_sortPopup.trailingAnchor constraintEqualToAnchor:_tagBar.leadingAnchor constant:-8],

        [_tagBar.centerYAnchor constraintEqualToAnchor:_pathBar.centerYAnchor],
        [_tagBar.trailingAnchor constraintEqualToAnchor:_gitButton.leadingAnchor constant:-8],

        [_gitButton.centerYAnchor constraintEqualToAnchor:_pathBar.centerYAnchor],
        [_gitButton.trailingAnchor constraintEqualToAnchor:_opsLabel.leadingAnchor constant:-8],

        [_opsSpinner.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
        [_opsSpinner.centerYAnchor constraintEqualToAnchor:_pathBar.centerYAnchor],
        [_opsLabel.trailingAnchor constraintEqualToAnchor:_opsSpinner.leadingAnchor constant:-4],
        [_opsLabel.centerYAnchor constraintEqualToAnchor:_pathBar.centerYAnchor],

        [_columnsScroll.topAnchor constraintEqualToAnchor:_pathBar.bottomAnchor constant:4],
        [_columnsScroll.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_columnsScroll.trailingAnchor constraintEqualToAnchor:_gitPanel.leadingAnchor],
        [_columnsScroll.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],

        [_gitPanel.topAnchor constraintEqualToAnchor:_columnsScroll.topAnchor],
        [_gitPanel.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [_gitPanel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],

        [_pocket.trailingAnchor constraintEqualToAnchor:_columnsScroll.trailingAnchor constant:-10],
        [_pocket.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10],
        [_pocket.widthAnchor constraintEqualToConstant:200],
    ]];
    _gitPanelWidth = [_gitPanel.widthAnchor constraintEqualToConstant:0];
    _gitPanelWidth.active = YES;
    return self;
}

- (void)toggleGitPanel:(id)sender {
    (void)sender;
    BOOL show = (_gitPanelWidth.constant == 0);
    _gitPanelWidth.constant = show ? 260 : 0;
    _gitPanel.hidden = !show;
    _gitButton.state = show ? NSControlStateValueOn : NSControlStateValueOff;
    if (show) [self refreshGitStatus];
}

- (void)dealloc {
    delete _tagFilter;
    delete _tagHidden;
}

- (NSString*)currentDirectory { return _currentDirectory; }

#pragma mark Model configuration shared by all columns

- (void)configureModel:(ff::FileSystemModel*)model {
    model->setShowHidden(_showHidden);
    model->setSortMode(_sortMode);
    model->setTagFilter(*_tagFilter);
    model->setTagHidden(*_tagHidden);
    model->setTagProvider([](const std::string& path) {
        std::vector<std::string> out;
        @autoreleasepool {
            NSArray<NSString*>* tags =
                [FFTagging tagsForPath:[NSString stringWithUTF8String:path.c_str()]];
            for (NSString* t in tags) out.push_back(t.UTF8String);
        }
        return out;
    });
    ff::FolderSizeCache* cache = _sizeCache;
    model->setFolderSizeLookup([cache](const ff::FileEntry& e) {
        return cache->cached(e.path, e.modified);
    });
}

#pragma mark Navigation / column stack

- (void)openDirectory:(NSString*)path {
    _activeTagCollection = nil;
    [self stopMetaQuery];
    NSString* std = path.stringByStandardizingPath;
    if (std.length == 0) std = @"/";

    // The column stack is rooted at _rootPath (set via "Root"/"Climb"
    // in the column context menu). A target outside the root resets
    // the root to "/".
    NSString* root = _rootPath ?: @"/";
    BOOL underRoot = [std isEqualToString:root] || [root isEqualToString:@"/"] ||
                     [std hasPrefix:[root stringByAppendingString:@"/"]];
    if (!underRoot) {
        root = @"/";
        _rootPath = root;
    }

    NSMutableArray<NSString*>* comps = [NSMutableArray array];
    if (![std isEqualToString:root]) {
        NSString* rel = [root isEqualToString:@"/"]
                            ? [std substringFromIndex:1]
                            : [std substringFromIndex:root.length + 1];
        [comps addObjectsFromArray:[rel componentsSeparatedByString:@"/"]];
    }

    for (FFColumn* c in _columns) [c removeFromSuperview];
    [_columns removeAllObjects];
    [self hidePreview];

    NSMutableArray<NSString*>* chain = [NSMutableArray arrayWithObject:root];
    NSString* dir = root;
    for (NSString* comp in comps) {
        dir = [dir stringByAppendingPathComponent:comp];
        [chain addObject:dir];
    }

    for (NSUInteger i = 0; i < chain.count; ++i) {
        FFColumn* col = [[FFColumn alloc] initWithDirectory:chain[i]
                                                      owner:self
                                                      index:(NSInteger)i];
        col.collapsed = [_collapsedDirs containsObject:chain[i]];
        [_columns addObject:col];
        [_container addSubview:col];
        if (i < comps.count) {
            [col selectEntryNamed:comps[i] notify:NO];
        }
    }

    [self setLocation:chain.lastObject];
    [self layoutColumns];
    [self updateTagBar];
    [_columns.lastObject focusSelectingFirstIfEmpty];
    [self refreshGitStatus];
}

- (void)setRootPath:(NSString*)root {
    NSString* std = (root.length ? root : @"/").stringByStandardizingPath;
    if (std.length == 0) std = @"/";
    _rootPath = [std copy];
    [self openDirectory:_currentDirectory ?: std];
}

#pragma mark Tag collections (Finder-style: everything with that tag)

- (void)stopMetaQuery {
    if (_metaObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:_metaObserver];
        _metaObserver = nil;
    }
    if (_metaQuery) {
        [_metaQuery stopQuery];
        _metaQuery = nil;
    }
}

// Spotlight-collect every item carrying the tag, hierarchy-independent,
// and present the results as a new leftmost column.
- (void)openTagCollection:(NSString*)tag {
    [self stopMetaQuery];
    _opsLabel.stringValue = [NSString stringWithFormat:@"Collecting “%@”…", tag];
    [_opsSpinner startAnimation:nil];

    NSMetadataQuery* query = [NSMetadataQuery new];
    query.predicate = [NSPredicate predicateWithFormat:@"kMDItemUserTags == %@", tag];
    query.searchScopes = @[ NSMetadataQueryUserHomeScope ];
    _metaQuery = query;

    __weak FFColumnView* weakSelf = self;
    _metaObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:NSMetadataQueryDidFinishGatheringNotification
                    object:query
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification* note) {
        (void)note;
        FFColumnView* self = weakSelf;
        if (!self) return;
        [query disableUpdates];
        NSMutableArray<NSString*>* paths = [NSMutableArray array];
        NSUInteger count = MIN(query.resultCount, (NSUInteger)5000);
        for (NSUInteger i = 0; i < count; ++i) {
            NSMetadataItem* item = [query resultAtIndex:i];
            NSString* p = [item valueForAttribute:NSMetadataItemPathKey];
            if (p) [paths addObject:p];
        }
        [self stopMetaQuery];
        if (self->_pendingOps == 0) {
            self->_opsLabel.stringValue = @"";
            [self->_opsSpinner stopAnimation:nil];
        }
        [self presentTagCollection:tag paths:paths];
    }];
    [query startQuery];
}

- (void)presentTagCollection:(NSString*)tag paths:(NSArray<NSString*>*)paths {
    _activeTagCollection = [tag copy];

    for (FFColumn* c in _columns) [c removeFromSuperview];
    [_columns removeAllObjects];
    [self hidePreview];

    FFColumn* col = [[FFColumn alloc] initWithTagCollection:paths owner:self index:0];
    [_columns addObject:col];
    [_container addSubview:col];

    [self layoutColumns];
    [self updateTagBar];
    [col focusSelectingFirstIfEmpty];
    _opsLabel.stringValue = paths.count
        ? @""
        : [NSString stringWithFormat:@"No “%@” items found", tag];
}

- (void)setLocation:(NSString*)path {
    _currentDirectory = [path copy];
    _pathBar.URL = [NSURL fileURLWithPath:path];
    [self.delegate columnView:self didChangeLocation:path];
}

- (void)truncateColumnsAfter:(NSInteger)index {
    while ((NSInteger)_columns.count > index + 1) {
        [_columns.lastObject removeFromSuperview];
        [_columns removeLastObject];
    }
}

- (void)hidePreview {
    _previewVisible = NO;
    [_preview clear];
    [_preview removeFromSuperview];
}

- (void)showPreviewForPath:(NSString*)path {
    if (!_previewVisible) {
        [_container addSubview:_preview];
        _previewVisible = YES;
    }
    [_preview previewFileAtPath:path];
}

- (void)columnSelectionChanged:(FFColumn*)column {
    [self truncateColumnsAfter:column.index];

    // Multiple folders selected: stack them all into the next column,
    // grouped in their current (sorted) order.
    NSArray<NSString*>* stackDirs = [column selectedDirectoryPathsIfAllDirectories];
    if (stackDirs.count > 1) {
        [self hidePreview];
        FFColumn* next = [[FFColumn alloc] initWithStackedDirectories:stackDirs
                                                                owner:self
                                                                index:column.index + 1];
        [_columns addObject:next];
        [_container addSubview:next];
        [self setLocation:stackDirs.firstObject];
        [self layoutColumns];
        [self updateTagBar];
        [self refreshGitStatus];
        return;
    }

    const ff::FileEntry* e = [column selectedEntry];
    if (!e) {
        [self hidePreview];
        if (column.directory) [self setLocation:column.directory];
        [self layoutColumns];
        return;
    }
    NSString* path = [NSString stringWithUTF8String:e->path.c_str()];
    if (e->isDirectory) {
        [self hidePreview];
        FFColumn* next = [[FFColumn alloc] initWithDirectory:path
                                                       owner:self
                                                       index:column.index + 1];
        next.collapsed = [_collapsedDirs containsObject:path];
        [_columns addObject:next];
        [_container addSubview:next];
        [self setLocation:path];
        [self refreshGitStatus];
    } else {
        [self showPreviewForPath:path];
        // Tag-collection columns have no directory: sync to the file's
        // real containing folder instead.
        [self setLocation:column.directory ?: path.stringByDeletingLastPathComponent];
    }
    [self layoutColumns];
    [self updateTagBar];
}

- (void)columnWantsFocusDelta:(NSInteger)delta from:(FFColumn*)column {
    NSInteger target = column.index + delta;
    if (target < 0) return;
    if (target >= (NSInteger)_columns.count) {
        // Descend: only meaningful when a folder is selected (the next
        // column already exists then); otherwise nothing to focus.
        return;
    }
    [_columns[(NSUInteger)target] focusSelectingFirstIfEmpty];
    [self scrollColumnToVisible:_columns[(NSUInteger)target]];
}

- (void)scrollColumnToVisible:(FFColumn*)col {
    [_container scrollRectToVisible:col.frame];
}

- (BOOL)focusCurrentColumn {
    if (_columns.count == 0) return NO;
    [_columns.lastObject focusSelectingFirstIfEmpty];
    return YES;
}

- (NSView*)previewKeyView {
    return _previewVisible ? [_preview keyboardFocusView] : nil;
}

- (void)togglePreviewRawDocument {
    if (_previewVisible) [_preview toggleRawDocument];
}

#pragma mark Layout

- (void)layout {
    [super layout];
    [self layoutColumnsScrollToEnd:NO];  // resizes must not yank the scroll
}

- (void)layoutColumns {
    [self layoutColumnsScrollToEnd:YES];
}

- (void)layoutColumnsScrollToEnd:(BOOL)scrollToEnd {
    CGFloat h = _columnsScroll.contentView.bounds.size.height;
    CGFloat x = 0;
    for (FFColumn* col in _columns) {
        CGFloat w = [col desiredWidth];
        col.frame = NSMakeRect(x, 0, w, h);
        x += w + 1;
    }
    if (_previewVisible) {
        // The preview absorbs all leftover viewport width (HTML and
        // other documents want the room), never less than its minimum.
        CGFloat avail = _columnsScroll.contentView.bounds.size.width - x;
        CGFloat w = MAX(kPreviewWidth, avail);
        _preview.frame = NSMakeRect(x, 0, w, h);
        x += w;
    }
    CGFloat w = MAX(x, _columnsScroll.contentView.bounds.size.width);
    [_container setFrameSize:NSMakeSize(w, h)];
    if (scrollToEnd) {
        // Keep the rightmost (deepest) column in view.
        [_container scrollRectToVisible:NSMakeRect(w - 1, 0, 1, h)];
    }
}

#pragma mark Overscroll-left restores ancestors

// Pull left past the edge: the parent of the leftmost column slides
// back in as the new leftmost (inverse of "Root Here").
- (void)handleColumnsScrollWheel:(NSEvent*)event {
    if (event.phase == NSEventPhaseBegan) {
        _leftOverscroll = 0;
        _leftRestoreFired = NO;
    }
    CGFloat x = _columnsScroll.contentView.bounds.origin.x;
    if (x > 1 || event.scrollingDeltaX < 0) {
        _leftOverscroll = 0;
        _leftRestoreFired = NO;
        return;
    }
    if (_leftRestoreFired || event.scrollingDeltaX <= 0) return;
    _leftOverscroll += event.scrollingDeltaX;
    if (_leftOverscroll > 70) {
        _leftRestoreFired = YES;
        _leftOverscroll = 0;
        [self restoreParentColumnOnLeft];
    }
}

- (void)restoreParentColumnOnLeft {
    FFColumn* first = _columns.firstObject;
    NSString* dir = first.directory;
    if (!dir || [dir isEqualToString:@"/"]) return;  // stack leftmost or filesystem root
    NSString* parent = dir.stringByDeletingLastPathComponent;
    if (parent.length == 0) parent = @"/";

    FFColumn* col = [[FFColumn alloc] initWithDirectory:parent owner:self index:0];
    col.collapsed = [_collapsedDirs containsObject:parent];
    [col selectEntryNamed:dir.lastPathComponent notify:NO];
    [_columns insertObject:col atIndex:0];
    [_container addSubview:col];
    for (NSUInteger i = 0; i < _columns.count; ++i) {
        _columns[i].index = (NSInteger)i;
    }
    _rootPath = parent;
    [self layoutColumnsScrollToEnd:NO];
    [_container scrollRectToVisible:NSMakeRect(0, 0, 1, 1)];
    [self refreshGitStatus];
}

#pragma mark Reload / toggles

- (void)reloadAll {
    for (FFColumn* col in _columns) [col refreshFromDiskPreservingSelection];
    [self updateTagBar];
    [self refreshGitStatus];
}

- (void)toggleHiddenFiles:(id)sender {
    (void)sender;
    _showHidden = !_showHidden;
    for (FFColumn* col in _columns) {
        NSArray<NSString*>* sel = [col selectedNamesList];
        [col model]->setShowHidden(_showHidden);  // triggers refresh
        [col.table reloadData];
        [col selectEntriesNamed:sel notify:NO];
    }
}

- (void)dropPerformedInColumn:(FFColumn*)column {
    (void)column;
    [self reloadAll];
}

#pragma mark Git status

- (void)gitDecorationForPath:(NSString*)path
                 isDirectory:(BOOL)isDirectory
                     missing:(BOOL)missing
                     outline:(NSColor* __strong*)outlineColor
                      strike:(BOOL*)strike {
    if (isDirectory) {
        // Folders roll up what they contain, bounded by the repo root.
        switch ([_git aggregateForDirectory:path]) {
            case FFGitAggregateModified:
                *outlineColor = [NSColor colorWithSRGBRed:0.83 green:0.68 blue:0.21 alpha:1.0];
                break;
            case FFGitAggregateUntracked:
                *outlineColor = NSColor.systemGreenColor;
                break;
            case FFGitAggregateStaged:
                *outlineColor = NSColor.systemBlueColor;
                break;
            case FFGitAggregateNone:
                break;
        }
        return;
    }
    FFGitFileStatus* s = [_git statusForPath:path];
    if (missing || s.isDeletedOnDisk) {
        *strike = YES;
        return;
    }
    if (!s) return;
    if (s.isUntracked) {
        *outlineColor = NSColor.systemGreenColor;
    } else if (s.isWorktreeModified) {
        *outlineColor = [NSColor colorWithSRGBRed:0.83 green:0.68 blue:0.21 alpha:1.0];  // gold
    } else if (s.hasStagedChange) {
        *outlineColor = NSColor.systemBlueColor;
    }
}

- (void)refreshGitStatus {
    if (_gitRefreshInFlight) {
        _gitRefreshQueued = YES;
        return;
    }
    _gitRefreshInFlight = YES;
    NSString* dir = _currentDirectory ?: NSHomeDirectory();
    __weak FFColumnView* weakSelf = self;
    [_git refreshForDirectory:dir completion:^(BOOL hasRepo) {
        FFColumnView* self = weakSelf;
        if (!self) return;
        self->_gitRefreshInFlight = NO;
        self->_gitButton.contentTintColor =
            hasRepo ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor;
        for (FFColumn* col in self->_columns) {
            if (!col.directory) {
                // Virtual/stacked columns: decoration refresh only —
                // reloadData here would nuke selection + shift anchor.
                [col reloadVisibleCells];
                continue;
            }
            NSArray<NSString*>* phantoms =
                hasRepo ? [self->_git deletedPathsInDirectory:col.directory] : @[];
            if ([phantoms isEqualToArray:col.lastPhantoms]) {
                [col reloadVisibleCells];
                continue;
            }
            col.lastPhantoms = phantoms;
            std::vector<std::string> ph;
            for (NSString* p in phantoms) ph.push_back(p.UTF8String);
            [col model]->setPhantomPaths(std::move(ph));
            [col refreshFromDiskPreservingSelection];
        }
        [self->_gitPanel reloadFromGit:self->_git];
        if (self->_gitRefreshQueued) {
            self->_gitRefreshQueued = NO;
            [self refreshGitStatus];
        }
    }];
}

- (void)gitPanelTogglePaths:(NSArray<NSString*>*)paths currentlyStaged:(BOOL)staged {
    __weak FFColumnView* weakSelf = self;
    void (^done)(void) = ^{
        [weakSelf refreshGitStatus];
    };
    if (staged) [_git unstagePaths:paths completion:done];
    else [_git stagePaths:paths completion:done];
}

- (void)gitCommitWithMessage:(NSString*)message completion:(void (^)(BOOL))completion {
    __weak FFColumnView* weakSelf = self;
    [_git commitWithMessage:message completion:^(BOOL ok) {
        [weakSelf refreshGitStatus];
        if (completion) completion(ok);
    }];
}

- (void)revealGitPath:(NSString*)path {
    [self openDirectory:path.stringByDeletingLastPathComponent];
    [_columns.lastObject selectEntryNamed:path.lastPathComponent notify:YES];
}

- (void)menuGitStage:(id)sender {
    (void)sender;
    __weak FFColumnView* weakSelf = self;
    [_git stagePaths:_menuPaths completion:^{
        [weakSelf refreshGitStatus];
    }];
}

- (void)menuGitUnstage:(id)sender {
    (void)sender;
    __weak FFColumnView* weakSelf = self;
    [_git unstagePaths:_menuPaths completion:^{
        [weakSelf refreshGitStatus];
    }];
}

#pragma mark Background file operations

- (void)runFileOperation:(NSString*)description
                   block:(void (^)(void))work
              completion:(void (^)(void))completion {
    _pendingOps++;
    _opsLabel.stringValue = description ?: @"Working…";
    [_opsSpinner startAnimation:nil];

    dispatch_async(_fileOpsQueue, ^{
        work();
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_pendingOps--;
            if (self->_pendingOps <= 0) {
                self->_pendingOps = 0;
                self->_opsLabel.stringValue = @"";
                [self->_opsSpinner stopAnimation:nil];
            } else {
                self->_opsLabel.stringValue = [NSString
                    stringWithFormat:@"%ld file operation%s pending…",
                                     (long)self->_pendingOps,
                                     self->_pendingOps == 1 ? "" : "s"];
            }
            [self reloadAll];
            if (completion) completion();
        });
    });
}

- (void)pathBarClicked:(id)sender {
    (void)sender;
    NSPathControlItem* item = _pathBar.clickedPathItem;
    if (item.URL.path.length > 0) [self openDirectory:item.URL.path];
}

#pragma mark Sorting

- (void)sortChanged:(id)sender {
    (void)sender;
    switch (_sortPopup.indexOfSelectedItem) {
        case 1: _sortMode = ff::SortMode::Created; break;
        case 2: _sortMode = ff::SortMode::Modified; break;
        case 3: _sortMode = ff::SortMode::Size; break;
        default: _sortMode = ff::SortMode::Name; break;
    }
    for (FFColumn* col in _columns) {
        NSArray<NSString*>* sel = [col selectedNamesList];
        [col model]->setSortMode(_sortMode);
        [col.table reloadData];
        [col selectEntriesNamed:sel notify:NO];
    }
}

#pragma mark Folder sizes

- (NSString*)sizeTextForEntry:(const ff::FileEntry&)e {
    if (e.isMissing) return @"gone";
    if (!e.isDirectory) {
        return [NSByteCountFormatter stringFromByteCount:(long long)e.size
                                              countStyle:NSByteCountFormatterCountStyleFile];
    }
    if (auto s = _sizeCache->cached(e.path, e.modified)) {
        NSString* str = [NSByteCountFormatter stringFromByteCount:(long long)*s
                                                       countStyle:NSByteCountFormatterCountStyleFile];
        return [@"~" stringByAppendingString:str];
    }
    _sizeCache->request(e.path, e.modified);
    return @"–";
}

- (void)noteFolderSizeReadyForPath:(NSString*)path {
    NSString* parent = path.stringByDeletingLastPathComponent;
    for (FFColumn* col in _columns) {
        if ([col.directory isEqualToString:parent]) {
            if (_sortMode == ff::SortMode::Size) {
                [col rebuildViewPreservingSelection];
            } else {
                [col.table reloadData];
            }
        }
    }
}

#pragma mark Tags

// Swatch states: plain circle; active (solo) = checkmark; hidden =
// dimmed circle with a slash through it.
static NSImage* FFSwatchImage3(NSColor* color, BOOL active, BOOL hidden) {
    return [NSImage imageWithSize:NSMakeSize(18, 18)
                          flipped:NO
                   drawingHandler:^BOOL(NSRect r) {
        NSRect c = NSInsetRect(r, 2.5, 2.5);
        [(hidden ? [color colorWithAlphaComponent:0.3] : color) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:c] fill];
        [[NSColor.blackColor colorWithAlphaComponent:0.25] setStroke];
        [[NSBezierPath bezierPathWithOvalInRect:c] stroke];
        if (active) {
            [NSColor.whiteColor setStroke];
            NSBezierPath* check = [NSBezierPath bezierPath];
            check.lineWidth = 1.8;
            [check moveToPoint:NSMakePoint(5.5, 9)];
            [check lineToPoint:NSMakePoint(8, 6.5)];
            [check lineToPoint:NSMakePoint(12.5, 11.5)];
            [check stroke];
        }
        if (hidden) {
            [[NSColor.systemRedColor colorWithAlphaComponent:0.9] setStroke];
            NSBezierPath* slash = [NSBezierPath bezierPath];
            slash.lineWidth = 1.8;
            [slash moveToPoint:NSMakePoint(3.5, 3.5)];
            [slash lineToPoint:NSMakePoint(14.5, 14.5)];
            [slash stroke];
        }
        return YES;
    }];
}

static NSImage* FFSwatchImage(NSColor* color, BOOL active) {
    return FFSwatchImage3(color, active, NO);
}

static NSString* FFDuplicateDestination(NSString* path) {
    NSString* dir = path.stringByDeletingLastPathComponent;
    NSString* ext = path.pathExtension;
    NSString* base = path.lastPathComponent.stringByDeletingPathExtension;
    NSFileManager* fm = [NSFileManager defaultManager];
    NSString* cand;
    int i = 1;
    do {
        NSString* name = (i == 1) ? [base stringByAppendingString:@" copy"]
                                  : [base stringByAppendingFormat:@" copy %d", i];
        if (ext.length) name = [name stringByAppendingPathExtension:ext];
        cand = [dir stringByAppendingPathComponent:name];
        ++i;
    } while ([fm fileExistsAtPath:cand]);
    return cand;
}

- (void)addItem:(NSMenu*)menu title:(NSString*)title action:(SEL)action {
    NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    [menu addItem:item];
}

- (NSMenu*)contextMenuForColumn:(FFColumn*)column row:(NSInteger)row {
    _menuColumn = column;
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
    NSArray<NSString*>* paths = column.selectedPaths;

    if (row < 0 || paths.count == 0) {
        // Background (no item under the mouse): directory-level menu.
        _menuPaths = @[];
        if (column.directory) {
            [self addItem:menu title:@"New Folder" action:@selector(menuNewFolder:)];
            [self addItem:menu title:@"Paste" action:@selector(menuPaste:)];
            [menu addItem:[NSMenuItem separatorItem]];
            [self addItem:menu title:@"Show in Finder" action:@selector(menuShowDirInFinder:)];
        }
        [self addItem:menu
                title:_showHidden ? @"Hide Hidden Files" : @"Show Hidden Files"
               action:@selector(toggleHiddenFiles:)];
        [self appendColumnSectionToMenu:menu forColumn:column];
        return menu;
    }
    _menuPaths = paths;
    BOOL single = (paths.count == 1);

    // Tiny tag color buttons at the top, Finder-style.
    NSMenuItem* swatches = [[NSMenuItem alloc] initWithTitle:@"Tags" action:nil keyEquivalent:@""];
    swatches.view = [self tagSwatchRowForPaths:paths];
    [menu addItem:swatches];
    NSMenuItem* tagsSub = [[NSMenuItem alloc] initWithTitle:@"Tags…" action:nil keyEquivalent:@""];
    tagsSub.submenu = [self namedTagsMenuForPaths:paths];
    [menu addItem:tagsSub];
    [menu addItem:[NSMenuItem separatorItem]];

    [self addItem:menu title:@"Open" action:@selector(menuOpen:)];
    if (single) {
        NSMenuItem* ow = [[NSMenuItem alloc] initWithTitle:@"Open With" action:nil keyEquivalent:@""];
        ow.submenu = [self openWithMenuForPath:paths.firstObject];
        [menu addItem:ow];
        if ([FFPreviewView isProbablyTextPath:paths.firstObject]) {
            [self addItem:menu title:@"Open Below" action:@selector(menuOpenBelow:)];
        }
    }
    [menu addItem:[NSMenuItem separatorItem]];
    [self addItem:menu title:@"Move to Trash" action:@selector(menuTrash:)];
    [menu addItem:[NSMenuItem separatorItem]];
    [self addItem:menu title:@"Get Info" action:@selector(menuGetInfo:)];
    if (single) [self addItem:menu title:@"Rename" action:@selector(menuRename:)];
    [self addItem:menu title:@"Duplicate" action:@selector(menuDuplicate:)];
    [self addItem:menu
            title:single ? [NSString stringWithFormat:@"Quick Look “%@”",
                                                      paths.firstObject.lastPathComponent]
                         : @"Quick Look"
           action:@selector(menuQuickLook:)];
    [menu addItem:[NSMenuItem separatorItem]];
    [self addItem:menu title:@"Copy" action:@selector(menuCopy:)];
    [self addItem:menu
            title:single ? [NSString stringWithFormat:@"Compress “%@”",
                                                      paths.firstObject.lastPathComponent]
                         : [NSString stringWithFormat:@"Compress %lu Items",
                                                      (unsigned long)paths.count]
           action:@selector(menuCompress:)];
    // Git: stage/unstage when the selection has changes.
    BOOL anyUnstaged = NO, anyStaged = NO;
    for (NSString* p in paths) {
        FFGitFileStatus* s = [_git statusForPath:p];
        if (!s) continue;
        if (s.isUntracked || s.worktreeStatus == 'M' || s.worktreeStatus == 'D') anyUnstaged = YES;
        if (s.hasStagedChange) anyStaged = YES;
    }
    if (anyUnstaged || anyStaged) {
        [menu addItem:[NSMenuItem separatorItem]];
        if (anyUnstaged) [self addItem:menu title:@"Stage" action:@selector(menuGitStage:)];
        if (anyStaged) [self addItem:menu title:@"Unstage" action:@selector(menuGitUnstage:)];
    }

    [menu addItem:[NSMenuItem separatorItem]];
    [self addItem:menu title:@"New Folder" action:@selector(menuNewFolder:)];
    [self addItem:menu title:@"Show in Finder" action:@selector(menuShowInFinder:)];
    [self appendColumnSectionToMenu:menu forColumn:column];
    return menu;
}

// Column-level operations, present on every column menu — including
// stacked/collection columns (where "parent" means the column left of it).
- (void)appendColumnSectionToMenu:(NSMenu*)menu forColumn:(FFColumn*)column {
    [menu addItem:[NSMenuItem separatorItem]];
    NSString* title;
    if (column.directory) {
        title = [NSString stringWithFormat:@"Column “%@”",
                                           column.directory.lastPathComponent.length
                                               ? column.directory.lastPathComponent
                                               : @"/"];
    } else {
        title = [column model]->isStacked() ? @"Stacked Column" : @"Collection Column";
    }
    NSMenuItem* header = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    header.enabled = NO;
    [menu addItem:header];
    if (column.index > 0) {
        [self addItem:menu title:@"Root Here (Make Leftmost)" action:@selector(menuRootColumn:)];
    }
    if (column.directory || column.index > 0) {
        [self addItem:menu title:@"Climb (Root at Parent)" action:@selector(menuClimbColumn:)];
    }
    [self addItem:menu
            title:column.collapsed ? @"Expand Column" : @"Collapse Column"
           action:@selector(menuToggleCollapseColumn:)];
}

// Non-destructive root: drop the columns left of `col` (keeps whatever
// is to its right — stacks included) and reindex.
- (void)makeColumnLeftmost:(FFColumn*)col {
    NSUInteger pos = [_columns indexOfObject:col];
    if (pos == NSNotFound || pos == 0) return;
    for (NSUInteger i = 0; i < pos; ++i) {
        [_columns.firstObject removeFromSuperview];
        [_columns removeObjectAtIndex:0];
    }
    for (NSUInteger i = 0; i < _columns.count; ++i) {
        _columns[(NSUInteger)i].index = (NSInteger)i;
    }
    if (_columns.firstObject.directory) {
        _rootPath = _columns.firstObject.directory;
    }
    [self layoutColumns];
}

- (void)menuRootColumn:(id)sender {
    (void)sender;
    FFColumn* col = _menuColumn;
    if (col) [self makeColumnLeftmost:col];
}

- (void)menuClimbColumn:(id)sender {
    (void)sender;
    FFColumn* col = _menuColumn;
    if (!col) return;
    if (col.directory) {
        [self setRootPath:col.directory.stringByDeletingLastPathComponent];
        return;
    }
    // Stacked/collection column: its "parent" is the column to its left.
    NSUInteger pos = [_columns indexOfObject:col];
    if (pos != NSNotFound && pos > 0) {
        [self makeColumnLeftmost:_columns[pos - 1]];
    } else {
        NSBeep();
    }
}

- (void)menuToggleCollapseColumn:(id)sender {
    (void)sender;
    FFColumn* col = _menuColumn;
    if (!col) return;
    col.collapsed = !col.collapsed;
    if (col.directory) {  // persistence is per-directory; stacks collapse transiently
        if (col.collapsed) [_collapsedDirs addObject:col.directory];
        else [_collapsedDirs removeObject:col.directory];
    }
    [self layoutColumns];
}

#pragma mark Tag swatch row

- (NSView*)tagSwatchRowForPaths:(NSArray<NSString*>*)paths {
    NSArray<NSString*>* current = [FFTagging tagsForPath:paths.firstObject];
    NSArray<NSString*>* std = [FFTagging standardTags];
    NSView* row = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 14 + 22 * (CGFloat)std.count + 8, 26)];
    CGFloat x = 14;
    for (NSUInteger i = 0; i < std.count; ++i) {
        NSString* name = std[i];
        NSButton* b = [[NSButton alloc] initWithFrame:NSMakeRect(x, 4, 18, 18)];
        b.bordered = NO;
        b.title = @"";
        b.image = FFSwatchImage([FFTagging colorForTag:name], [current containsObject:name]);
        b.tag = (NSInteger)i;
        b.target = self;
        b.action = @selector(swatchClicked:);
        b.toolTip = name;
        [row addSubview:b];
        x += 22;
    }
    return row;
}

- (void)swatchClicked:(NSButton*)button {
    NSString* name = [FFTagging standardTags][(NSUInteger)button.tag];
    for (NSString* p in _menuPaths) [FFTagging toggleTag:name forPath:p];
    [button.enclosingMenuItem.menu cancelTracking];
    [self reloadAll];
}

- (NSMenu*)namedTagsMenuForPaths:(NSArray<NSString*>*)paths {
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Tags"];
    NSArray<NSString*>* current = [FFTagging tagsForPath:paths.firstObject];
    NSMutableArray<NSString*>* names = [[FFTagging standardTags] mutableCopy];
    for (FFColumn* col in _columns) {
        for (const std::string& t : [col model]->allTags()) {
            NSString* s = [NSString stringWithUTF8String:t.c_str()];
            if (![names containsObject:s]) [names addObject:s];
        }
    }
    for (NSString* name in names) {
        NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:name
                                                      action:@selector(tagMenuItemPicked:)
                                               keyEquivalent:@""];
        item.target = self;
        item.representedObject = name;
        item.state = [current containsObject:name] ? NSControlStateValueOn
                                                   : NSControlStateValueOff;
        item.image = FFSwatchImage([FFTagging colorForTag:name], NO);
        [menu addItem:item];
    }
    return menu;
}

- (void)tagMenuItemPicked:(NSMenuItem*)item {
    for (NSString* p in _menuPaths) [FFTagging toggleTag:item.representedObject forPath:p];
    [self reloadAll];
}

#pragma mark Context menu actions

- (NSArray<NSURL*>*)menuURLs {
    NSMutableArray<NSURL*>* urls = [NSMutableArray array];
    for (NSString* p in _menuPaths) [urls addObject:[NSURL fileURLWithPath:p]];
    return urls;
}

- (void)menuOpen:(id)sender {
    (void)sender;
    if (_menuPaths.count == 1) {
        [_menuColumn openSelection];
        return;
    }
    for (NSURL* u in [self menuURLs]) [[NSWorkspace sharedWorkspace] openURL:u];
}

- (NSMenu*)openWithMenuForPath:(NSString*)path {
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Open With"];
    NSURL* url = [NSURL fileURLWithPath:path];
    NSWorkspace* ws = [NSWorkspace sharedWorkspace];
    NSURL* defaultApp = [ws URLForApplicationToOpenURL:url];

    void (^add)(NSURL*, BOOL) = ^(NSURL* appURL, BOOL isDefault) {
        NSString* name = [[NSFileManager defaultManager] displayNameAtPath:appURL.path];
        if (isDefault) name = [name stringByAppendingString:@" (default)"];
        NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:name
                                                      action:@selector(menuOpenWithApp:)
                                               keyEquivalent:@""];
        item.target = self;
        item.representedObject = appURL;
        NSImage* icon = [ws iconForFile:appURL.path];
        icon.size = NSMakeSize(16, 16);
        item.image = icon;
        [menu addItem:item];
    };

    if (defaultApp) add(defaultApp, YES);
    if (@available(macOS 12.0, *)) {
        for (NSURL* app in [ws URLsForApplicationsToOpenURL:url]) {
            if (defaultApp && [app isEqual:defaultApp]) continue;
            add(app, NO);
        }
    }
    if (menu.numberOfItems == 0) {
        [menu addItemWithTitle:@"No Available Applications" action:nil keyEquivalent:@""];
    }
    return menu;
}

- (void)menuOpenWithApp:(NSMenuItem*)item {
    [[NSWorkspace sharedWorkspace] openURLs:[self menuURLs]
                       withApplicationAtURL:item.representedObject
                              configuration:[NSWorkspaceOpenConfiguration configuration]
                          completionHandler:nil];
}

- (void)menuOpenBelow:(id)sender {
    (void)sender;
    if (_menuPaths.count) {
        [self.delegate columnView:self openFileBelow:_menuPaths.firstObject];
    }
}

- (void)menuTrash:(id)sender {
    (void)sender;
    [_menuColumn moveSelectionToTrash:nil];
}

- (void)menuGetInfo:(id)sender {
    (void)sender;
    NSMutableString* src =
        [NSMutableString stringWithString:@"tell application \"Finder\"\nactivate\n"];
    for (NSString* p in _menuPaths) {
        NSString* esc = [p stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
        esc = [esc stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
        [src appendFormat:@"open information window of (POSIX file \"%@\" as alias)\n", esc];
    }
    [src appendString:@"end tell"];
    NSAppleScript* script = [[NSAppleScript alloc] initWithSource:src];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [script executeAndReturnError:nil];
    });
}

- (void)menuRename:(id)sender {
    (void)sender;
    [_menuColumn beginRenameOfSelectedEntry];
}

- (void)menuDuplicate:(id)sender {
    (void)sender;
    NSArray<NSString*>* paths = _menuPaths;
    NSString* desc = [NSString stringWithFormat:@"Duplicating %lu item%s…",
                                                (unsigned long)paths.count,
                                                paths.count == 1 ? "" : "s"];
    [self runFileOperation:desc
                     block:^{
        NSFileManager* fm = [NSFileManager defaultManager];
        for (NSString* p in paths) {
            [fm copyItemAtPath:p toPath:FFDuplicateDestination(p) error:nil];
        }
    }
                completion:nil];
}

- (void)menuQuickLook:(id)sender {
    (void)sender;
    [self toggleQuickLookFromColumn:_menuColumn];
}

- (void)menuCopy:(id)sender {
    (void)sender;
    [_menuColumn copy:nil];
}

- (void)menuCompress:(id)sender {
    (void)sender;
    NSArray<NSString*>* paths = _menuPaths;
    FFColumn* column = _menuColumn;
    if (paths.count == 0 || !column) return;
    NSString* dir = column.directory;

    NSString* base = paths.count == 1
        ? [paths.firstObject.lastPathComponent stringByAppendingString:@".zip"]
        : @"Archive.zip";
    NSString* dest = [dir stringByAppendingPathComponent:base];
    int i = 2;
    while ([[NSFileManager defaultManager] fileExistsAtPath:dest]) {
        dest = [dir stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@ %d.zip", base.stringByDeletingPathExtension, i++]];
    }

    NSMutableArray<NSString*>* args = [NSMutableArray arrayWithObjects:@"-r", @"-q", dest, nil];
    for (NSString* p in paths) [args addObject:p.lastPathComponent];

    NSTask* task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/zip"];
    task.currentDirectoryURL = [NSURL fileURLWithPath:dir];
    task.arguments = args;
    __weak FFColumnView* weakSelf = self;
    task.terminationHandler = ^(NSTask* t) {
        (void)t;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf reloadAll];
        });
    };
    [task launchAndReturnError:nil];
}

- (void)menuNewFolder:(id)sender {
    (void)sender;
    [_menuColumn newFolder];
}

- (void)menuPaste:(id)sender {
    (void)sender;
    [_menuColumn paste:nil];
}

- (void)menuShowInFinder:(id)sender {
    (void)sender;
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:[self menuURLs]];
}

- (void)menuShowDirInFinder:(id)sender {
    (void)sender;
    NSString* dir = _menuColumn.directory ?: _currentDirectory;
    [[NSWorkspace sharedWorkspace]
        activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:dir] ]];
}

#pragma mark Quick Look panel

- (void)toggleQuickLookFromColumn:(FFColumn*)column {
    NSArray<NSString*>* paths = column.selectedPaths;
    if (paths.count == 0) return;
    NSMutableArray<NSURL*>* urls = [NSMutableArray array];
    for (NSString* p in paths) [urls addObject:[NSURL fileURLWithPath:p]];
    _quickLookURLs = urls;

    QLPreviewPanel* panel = [QLPreviewPanel sharedPreviewPanel];
    if ([QLPreviewPanel sharedPreviewPanelExists] && panel.isVisible) {
        [panel orderOut:nil];
    } else {
        [panel makeKeyAndOrderFront:nil];
        [panel reloadData];
    }
}

- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel*)panel {
    (void)panel;
    return YES;
}

- (void)beginPreviewPanelControl:(QLPreviewPanel*)panel {
    panel.dataSource = self;
    panel.delegate = self;
}

- (void)endPreviewPanelControl:(QLPreviewPanel*)panel {
    (void)panel;
}

- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel*)panel {
    (void)panel;
    return (NSInteger)_quickLookURLs.count;
}

- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel*)panel previewItemAtIndex:(NSInteger)index {
    (void)panel;
    return _quickLookURLs[(NSUInteger)index];
}

- (void)toggleStandardTag:(NSInteger)index forColumn:(FFColumn*)column {
    const ff::FileEntry* e = [column selectedEntry];
    if (!e || index < 0 || index >= 7) return;
    NSString* path = [NSString stringWithUTF8String:e->path.c_str()];
    [FFTagging toggleTag:[FFTagging standardTags][(NSUInteger)index] forPath:path];
    [column refreshFromDiskPreservingSelection];
    [self updateTagBar];
}

- (void)toggleFilterStandardTag:(NSInteger)index {
    if (index < 0 || index >= 7) return;
    [self toggleTagCollectionNamed:[FFTagging standardTags][(NSUInteger)index]];
}

- (void)applyTagFilters {
    for (FFColumn* col in _columns) {
        NSArray<NSString*>* sel = [col selectedNamesList];
        [col model]->setTagFilter(*_tagFilter);
        [col model]->setTagHidden(*_tagHidden);
        [col.table reloadData];
        [col selectEntriesNamed:sel notify:NO];
    }
    [self updateTagBar];
}

// Left click: Finder-style collection — a new leftmost column showing
// EVERY item with this tag, regardless of hierarchy. Clicking the
// active color again returns to normal browsing.
- (void)toggleTagCollectionNamed:(NSString*)name {
    if ([_activeTagCollection isEqualToString:name]) {
        [self openDirectory:_currentDirectory ?: NSHomeDirectory()];
        return;
    }
    _tagHidden->erase(std::string(name.UTF8String));  // collecting overrides a hide
    [self openTagCollection:name];
}

// Right click: hide everything carrying this tag (toggle).
- (void)hideFilterTagNamed:(NSString*)name {
    std::string key = name.UTF8String;
    if (_tagHidden->count(key)) {
        _tagHidden->erase(key);
    } else {
        _tagHidden->insert(key);
        _tagFilter->erase(key);
    }
    [self applyTagFilters];
}

- (void)tagFilterButtonClicked:(NSButton*)button {
    [self toggleTagCollectionNamed:button.identifier];
}

- (void)tagFilterButtonRightClicked:(NSButton*)button {
    [self hideFilterTagNamed:button.identifier];
}

- (void)updateTagBar {
    for (NSView* v in [_tagBar.arrangedSubviews copy]) {
        [_tagBar removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    // The seven standard colors are always present as tiny buttons.
    // Left click solos the color, right click hides it.
    for (NSString* name in [FFTagging standardTags]) {
        BOOL active = [_activeTagCollection isEqualToString:name];
        BOOL hidden = _tagHidden->count(name.UTF8String) > 0;
        FFTagFilterButton* b = [[FFTagFilterButton alloc] initWithFrame:NSMakeRect(0, 0, 18, 18)];
        b.bordered = NO;
        b.title = @"";
        b.target = self;
        b.action = @selector(tagFilterButtonClicked:);
        b.image = FFSwatchImage3([FFTagging colorForTag:name], active, hidden);
        b.identifier = name;
        b.toolTip = [NSString
            stringWithFormat:@"“%@” — click to collect all tagged items (⌃⌥%lu), right-click to hide",
                             name,
                             (unsigned long)([[FFTagging standardTags] indexOfObject:name] + 1)];
        [NSLayoutConstraint activateConstraints:@[
            [b.widthAnchor constraintEqualToConstant:18],
            [b.heightAnchor constraintEqualToConstant:18],
        ]];
        [_tagBar addArrangedSubview:b];
    }

    // Custom (named) tags found in the current columns, plus any
    // active filters, as labelled buttons.
    NSMutableArray<NSString*>* names = [NSMutableArray array];
    for (FFColumn* col in _columns) {
        for (const std::string& t : [col model]->allTags()) {
            NSString* s = [NSString stringWithUTF8String:t.c_str()];
            if (![names containsObject:s] && ![[FFTagging standardTags] containsObject:s]) {
                [names addObject:s];
            }
        }
    }
    for (const std::string& t : *_tagFilter) {
        NSString* s = [NSString stringWithUTF8String:t.c_str()];
        if (![names containsObject:s] && ![[FFTagging standardTags] containsObject:s]) {
            [names addObject:s];
        }
    }
    for (const std::string& t : *_tagHidden) {
        NSString* s = [NSString stringWithUTF8String:t.c_str()];
        if (![names containsObject:s] && ![[FFTagging standardTags] containsObject:s]) {
            [names addObject:s];
        }
    }
    for (NSString* name in names) {
        BOOL solo = [_activeTagCollection isEqualToString:name];
        BOOL hidden = _tagHidden->count(name.UTF8String) > 0;
        FFTagFilterButton* b = [[FFTagFilterButton alloc] initWithFrame:NSZeroRect];
        [b setButtonType:NSButtonTypePushOnPushOff];
        b.bezelStyle = NSBezelStyleInline;
        b.controlSize = NSControlSizeSmall;
        b.target = self;
        b.action = @selector(tagFilterButtonClicked:);
        b.identifier = name;
        NSMutableAttributedString* title = [[NSMutableAttributedString alloc]
            initWithString:@"● "
                attributes:@{NSForegroundColorAttributeName : [FFTagging colorForTag:name],
                             NSFontAttributeName : [NSFont systemFontOfSize:10]}];
        NSMutableDictionary* nameAttrs = [@{
            NSFontAttributeName : [NSFont systemFontOfSize:10],
            NSForegroundColorAttributeName :
                hidden ? NSColor.tertiaryLabelColor : NSColor.labelColor,
        } mutableCopy];
        if (hidden) nameAttrs[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
        [title appendAttributedString:[[NSAttributedString alloc] initWithString:name
                                                                      attributes:nameAttrs]];
        b.attributedTitle = title;
        b.state = solo ? NSControlStateValueOn : NSControlStateValueOff;
        b.toolTip = @"Click to collect all items with this tag, right-click to hide it";
        [_tagBar addArrangedSubview:b];
    }
}

@end
