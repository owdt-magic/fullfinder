#import "ui/MainWindowController.h"

#import "ui/FFColumnView.h"
#import "ui/FFTerminalArea.h"

#include "core/FolderSizeCache.h"

#include <memory>
#include <string>

@interface MainWindowController () <FFColumnViewDelegate, NSWindowDelegate>
@end

@implementation MainWindowController {
    std::unique_ptr<ff::FolderSizeCache> _sizeCache;
    FFColumnView* _columnView;
    FFTerminalArea* _terminalArea;
    id _keyMonitor;
    BOOL _prefixActive;  // C-x pressed, waiting for the next key
}

- (instancetype)init {
    NSRect frame = NSMakeRect(0, 0, 1320, 860);
    NSWindow* window = [[NSWindow alloc]
        initWithContentRect:frame
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                            NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    window.title = @"fullfinder";
    window.minSize = NSMakeSize(760, 480);

    self = [super initWithWindow:window];
    if (!self) return nil;
    window.delegate = self;

    _sizeCache = std::make_unique<ff::FolderSizeCache>();

    NSString* home = NSHomeDirectory();

    _columnView = [[FFColumnView alloc] initWithFrame:NSMakeRect(0, 0, 1320, 580)
                                            sizeCache:_sizeCache.get()];
    _columnView.delegate = self;

    __weak FFColumnView* weakColumns = _columnView;
    _sizeCache->setCallback([weakColumns](const std::string& path, uint64_t bytes) {
        (void)bytes;
        NSString* p = [NSString stringWithUTF8String:path.c_str()];
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakColumns noteFolderSizeReadyForPath:p];
        });
    });

    _terminalArea = [[FFTerminalArea alloc] initWithFrame:NSMakeRect(0, 0, 1320, 260)];

    NSSplitView* outerSplit = [[NSSplitView alloc] initWithFrame:frame];
    outerSplit.vertical = NO;
    outerSplit.dividerStyle = NSSplitViewDividerStyleThin;
    [outerSplit addArrangedSubview:_columnView];
    [outerSplit addArrangedSubview:_terminalArea];
    outerSplit.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    window.contentView = outerSplit;
    [outerSplit setPosition:580 ofDividerAtIndex:0];

    // First tab immediately, so the terminal isn't empty at launch.
    [_terminalArea navigateTo:home];
    [_columnView openDirectory:home];
    [self installKeymap];

    [window center];
    return self;
}

#pragma mark - Emacs pane keymap (C-x prefix)

- (void)installKeymap {
    __weak MainWindowController* weakSelf = self;
    _keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                        handler:^NSEvent*(NSEvent* event) {
        MainWindowController* self = weakSelf;
        if (!self || event.window != self.window) return event;
        return [self handleKeymapEvent:event];
    }];
}

- (NSEvent*)handleKeymapEvent:(NSEvent*)event {
    BOOL ctrl = (event.modifierFlags & NSEventModifierFlagControl) != 0;
    BOOL cmd = (event.modifierFlags & NSEventModifierFlagCommand) != 0;
    NSString* chars = event.charactersIgnoringModifiers;
    unichar c = chars.length ? [chars characterAtIndex:0] : 0;

    // ⌘O cycles panes from anywhere — Cmd chords never reach the pty,
    // so this is always conflict-free, terminals included.
    if (cmd && !ctrl && c == 'o') {
        [self cyclePaneFocus];
        return nil;
    }

    // Inside a terminal, C-x belongs to whatever runs there — emacs,
    // nano ("Open Below"), shell C-x bindings — so pass it through raw.
    NSResponder* r = self.window.firstResponder;
    NSView* current = [r isKindOfClass:[NSView class]] ? (NSView*)r : nil;
    if (current && [current isDescendantOf:_terminalArea]) {
        _prefixActive = NO;
        return event;
    }

    if (_prefixActive) {
        _prefixActive = NO;
        if (c == 'o') {
            [self cyclePaneFocus];
            return nil;
        }
        if (c == 'v') {  // C-x v: flip rendered ↔ raw document preview
            [_columnView togglePreviewRawDocument];
            return nil;
        }
        if (ctrl && c == 'g') return nil;  // C-g cancels the prefix
        NSBeep();
        return nil;  // swallow unknown C-x sequences
    }
    if (ctrl && c == 'x') {
        _prefixActive = YES;
        return nil;
    }
    return event;
}

- (void)cyclePaneFocus {
    // Cycle order: columns → preview (when focusable) → each visible
    // terminal pane. "columns" is a placeholder token; the others are
    // actual views.
    NSView* previewKey = [_columnView previewKeyView];
    NSMutableArray* targets = [NSMutableArray arrayWithObject:@"columns"];
    if (previewKey) [targets addObject:previewKey];
    [targets addObjectsFromArray:[_terminalArea focusableTerminals]];

    NSResponder* r = self.window.firstResponder;
    NSView* current = [r isKindOfClass:[NSView class]] ? (NSView*)r : nil;

    NSUInteger index = 0;
    if (current) {
        for (NSUInteger i = 1; i < targets.count; ++i) {
            if ([current isDescendantOf:targets[i]]) {
                index = i;
                break;
            }
        }
        if (index == 0 && ![current isDescendantOf:_columnView] &&
            [current isDescendantOf:_terminalArea]) {
            // Inside the terminal area but not a listed pane (e.g. tab
            // bar): treat as the first terminal.
            index = targets.count - 1;
        }
    }

    id next = targets[(index + 1) % targets.count];
    if ([next isKindOfClass:[NSString class]]) {
        [_columnView focusCurrentColumn];
    } else {
        [self.window makeFirstResponder:next];
    }
}

#pragma mark - FFColumnViewDelegate

- (void)columnView:(FFColumnView*)view didChangeLocation:(NSString*)path {
    (void)view;
    // Coalesce rapid selection changes into one silent sync.
    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(syncTerminalTo:)
                                               object:nil];
    [self performSelector:@selector(syncTerminalTo:) withObject:path afterDelay:0.15];
}

- (void)syncTerminalTo:(NSString*)path {
    [_terminalArea navigateTo:path];
}

- (void)columnView:(FFColumnView*)view openFileBelow:(NSString*)path {
    (void)view;
    [_terminalArea openEditorForFile:path];
}

#pragma mark - Teardown

- (void)shutdown {
    if (_keyMonitor) {
        [NSEvent removeMonitor:_keyMonitor];
        _keyMonitor = nil;
    }
    [_terminalArea shutdownAll];
}

- (void)windowWillClose:(NSNotification*)notification {
    (void)notification;
    [self shutdown];
    [NSApp terminate:nil];
}

@end
