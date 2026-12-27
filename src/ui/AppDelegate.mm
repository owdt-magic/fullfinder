#import "ui/AppDelegate.h"

#import "ui/MainWindowController.h"

@implementation AppDelegate {
    MainWindowController* _mainWindow;
}

- (void)applicationDidFinishLaunching:(NSNotification*)notification {
    (void)notification;
    [self buildMenu];
    _mainWindow = [[MainWindowController alloc] init];
    [_mainWindow showWindow:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)applicationWillTerminate:(NSNotification*)notification {
    (void)notification;
    [_mainWindow shutdown];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)sender {
    (void)sender;
    return YES;
}

- (void)buildMenu {
    NSMenu* mainMenu = [NSMenu new];

    NSMenuItem* appItem = [NSMenuItem new];
    NSMenu* appMenu = [NSMenu new];
    [appMenu addItemWithTitle:@"Quit fullfinder" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    [mainMenu addItem:appItem];

    NSMenuItem* fileItem = [NSMenuItem new];
    NSMenu* fileMenu = [[NSMenu alloc] initWithTitle:@"File"];
    [fileMenu addItemWithTitle:@"Move to Trash"
                        action:@selector(moveSelectionToTrash:)
                 keyEquivalent:@"\x7f"];  // Cmd+Delete
    fileItem.submenu = fileMenu;
    [mainMenu addItem:fileItem];

    NSMenuItem* editItem = [NSMenuItem new];
    NSMenu* editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    editItem.submenu = editMenu;
    [mainMenu addItem:editItem];

    NSMenuItem* viewItem = [NSMenuItem new];
    NSMenu* viewMenu = [[NSMenu alloc] initWithTitle:@"View"];
    NSMenuItem* hidden = [viewMenu addItemWithTitle:@"Show Hidden Files"
                                             action:@selector(toggleHiddenFiles:)
                                      keyEquivalent:@"."];
    hidden.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    viewItem.submenu = viewMenu;
    [mainMenu addItem:viewItem];

    NSApp.mainMenu = mainMenu;
}

@end
