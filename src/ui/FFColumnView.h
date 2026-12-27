#import <Cocoa/Cocoa.h>

namespace ff { class FolderSizeCache; }

@class FFColumnView;

@protocol FFColumnViewDelegate <NSObject>
// Fired whenever the browsing location changes (folder selected or
// opened). The terminal's silent cwd-sync hangs off this.
- (void)columnView:(FFColumnView*)view didChangeLocation:(NSString*)path;
// "Open Below": run a terminal editor on the file in the terminal area.
- (void)columnView:(FFColumnView*)view openFileBelow:(NSString*)path;
@end

// Miller-column browser (the app's default and only view): tight rows,
// tag dots + tag filter bar, sort by name/created/modified/size,
// cached folder size estimates, and a preview as the last column.
// Fully keyboard operable with Emacs bindings (see docs/KEYBINDINGS.md).
@interface FFColumnView : NSView

- (instancetype)initWithFrame:(NSRect)frame sizeCache:(ff::FolderSizeCache*)cache;

@property(nonatomic, weak) id<FFColumnViewDelegate> delegate;
@property(nonatomic, readonly) NSString* currentDirectory;

- (void)openDirectory:(NSString*)path;
- (void)reloadAll;
- (BOOL)focusCurrentColumn;

// The preview's keyboard-focusable subview (text/web preview) when the
// preview column is showing one; nil otherwise. Joins the C-x o cycle.
- (NSView*)previewKeyView;

// Flip an HTML/Markdown preview between rendered and raw source (C-x v).
- (void)togglePreviewRawDocument;

// Main-thread notification that a folder size finished computing.
- (void)noteFolderSizeReadyForPath:(NSString*)path;

// Responder-chain actions (menu items / keymap).
- (void)toggleHiddenFiles:(id)sender;

@end
