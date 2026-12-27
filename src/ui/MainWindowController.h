#import <Cocoa/Cocoa.h>

// Owns the window, the C++ core objects (file model, terminal
// session), and wires the three panes together:
//
//   ┌───────────────────────────┬──────────────┐
//   │  file list (navigable)    │   preview    │
//   ├───────────────────────────┴──────────────┤
//   │  embedded terminal (follows navigation)  │
//   └──────────────────────────────────────────┘
@interface MainWindowController : NSWindowController

- (instancetype)init;
- (void)shutdown;

@end
