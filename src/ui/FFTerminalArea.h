#import <Cocoa/Cocoa.h>

// Tabbed terminal area with cwd-lock semantics:
//  - One live tab silently follows column navigation.
//  - The moment a command runs in it, that tab LOCKS to its cwd (🔒).
//  - The next navigation spawns a fresh tab, which becomes the live one.
//  - Drag a tab into the terminal body to pin it as a right-hand split
//    (tmux-style); the left pane keeps showing the selected tab.
@interface FFTerminalArea : NSView

- (instancetype)initWithFrame:(NSRect)frame;

// Column navigation changed location: sync the live tab, or create a
// new tab if the live one is locked (or absent).
- (void)navigateTo:(NSString*)path;

// "Open Below": run emacs -nw (or nano if emacs isn't installed) on
// the file in a new locked tab; the tab closes itself when the editor
// exits.
- (void)openEditorForFile:(NSString*)path;

// The currently visible terminal views (left pane, then right split if
// present) — for the C-x o pane cycle.
- (NSArray<NSView*>*)focusableTerminals;

- (void)shutdownAll;

@end
