#import <Cocoa/Cocoa.h>

// High-detail preview pane. Modes by file type:
//  - images: full native-resolution decode (ImageIO), pan + zoom
//  - video:  muted autoplaying loop (AVKit)
//  - html / markdown: rendered documents (WKWebView; markdown goes
//    through the core C++ converter first)
//  - text/source: terminal-matched monospace view (same font and
//    colors as the terminal panes), mouse-selectable and Emacs-
//    navigable (C-n/C-p/C-f/C-b/C-a/C-e/C-v/M-v/M-</M->, shifted
//    variants extend the selection, M-w copies)
//  - everything else: best Quick Look representation
@interface FFPreviewView : NSView

- (void)previewFileAtPath:(NSString*)path;
- (void)clear;

// Shared text-parsability check (UTType, then a NUL-byte sniff) —
// also used by the columns to gate "Open Below".
+ (BOOL)isProbablyTextPath:(NSString*)path;

// The subview that should receive keyboard focus for this preview
// (text view or web view), or nil when the mode isn't interactive.
- (NSView*)keyboardFocusView;

// Flip HTML/Markdown previews between rendered document and raw
// source (terminal-styled text). Sticky until flipped back.
- (void)toggleRawDocument;

@end
