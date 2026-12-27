#import <Cocoa/Cocoa.h>

namespace ff { class TerminalSession; }

// Real terminal emulation backed by libvterm: colors, attributes,
// cursor movement, alt-screen TUIs. Custom grid renderer with
// scrollback (scroll wheel), mouse text selection, drag-out of the
// selected text (how paths travel terminal → file panes), and
// file-URL drop-in as shell-quoted paths (panes → terminal).
@interface FFVTermView : NSView

- (instancetype)initWithFrame:(NSRect)frame session:(ff::TerminalSession*)session;

// Raw pty output; must be called on the main thread.
- (void)feedOutput:(NSData*)data;

// Fires when the user submits a command (typed/pasted input + Return).
// The terminal area uses this to LOCK a tab to its cwd.
@property(nonatomic, copy) void (^onCommandRun)(void);

@end
