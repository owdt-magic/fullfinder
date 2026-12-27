#import "ui/FFVTermView.h"

#include "core/PathUtils.h"
#include "core/TerminalSession.h"

#include <vterm.h>

#include <algorithm>
#include <deque>
#include <string>
#include <vector>

static const int kMaxScrollback = 5000;

struct FFGridPos {
    int row = 0;
    int col = 0;
};

static bool posLessEq(FFGridPos a, FFGridPos b) {
    return a.row < b.row || (a.row == b.row && a.col <= b.col);
}

@interface FFVTermView () <NSDraggingSource>
@end

@implementation FFVTermView {
    ff::TerminalSession* _session;
    VTerm* _vt;
    VTermScreen* _screen;

    NSFont* _font;
    NSFont* _boldFont;
    CGFloat _cellW, _cellH;
    int _rows, _cols;

    VTermPos _cursor;
    BOOL _cursorVisible;

    std::deque<std::vector<VTermScreenCell>>* _scrollback;
    int _scrollOffset;  // lines of scrollback currently shown

    BOOL _hasSelection;
    FFGridPos _selAnchor, _selEnd;  // visual coordinates
    BOOL _draggingOut;
    NSPoint _mouseDownPoint;
    BOOL _mouseDownInSelection;
    BOOL _typedSinceReset;  // input entered since the last command
}

#pragma mark - libvterm callbacks

static int ffDamage(VTermRect rect, void* user) {
    (void)rect;
    [(__bridge FFVTermView*)user setNeedsDisplay:YES];
    return 1;
}

static int ffMoveCursor(VTermPos pos, VTermPos oldpos, int visible, void* user) {
    (void)oldpos;
    FFVTermView* self = (__bridge FFVTermView*)user;
    [self setCursorPos:pos visible:visible != 0];
    return 1;
}

static int ffSettermprop(VTermProp prop, VTermValue* val, void* user) {
    FFVTermView* self = (__bridge FFVTermView*)user;
    if (prop == VTERM_PROP_CURSORVISIBLE) {
        [self setCursorVisibleProp:val->boolean != 0];
    }
    return 1;
}

static int ffBell(void* user) {
    (void)user;
    NSBeep();
    return 1;
}

static int ffSbPushline(int cols, const VTermScreenCell* cells, void* user) {
    FFVTermView* self = (__bridge FFVTermView*)user;
    [self pushScrollbackLine:cells cols:cols];
    return 1;
}

static const VTermScreenCallbacks kScreenCallbacks = {
    .damage = ffDamage,
    .moverect = nullptr,  // fall back to damage
    .movecursor = ffMoveCursor,
    .settermprop = ffSettermprop,
    .bell = ffBell,
    .resize = nullptr,
    .sb_pushline = ffSbPushline,
    .sb_popline = nullptr,
    .sb_clear = nullptr,
};

static void ffOutput(const char* s, size_t len, void* user) {
    FFVTermView* self = (__bridge FFVTermView*)user;
    [self writeToPty:s length:len];
}

#pragma mark - Setup

- (instancetype)initWithFrame:(NSRect)frame session:(ff::TerminalSession*)session {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _session = session;
    _scrollback = new std::deque<std::vector<VTermScreenCell>>();

    _font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    _boldFont = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightBold];
    NSDictionary* attrs = @{NSFontAttributeName : _font};
    // Exact advance, NOT ceil'd: text draws at the font's natural
    // fractional advance, so a rounded-up grid width makes the cursor
    // drift right of the glyphs by ~a space across a line.
    _cellW = [@"M" sizeWithAttributes:attrs].width;
    _cellH = std::ceil(_font.ascender - _font.descender + _font.leading);

    _rows = 24;
    _cols = 80;
    _vt = vterm_new(_rows, _cols);
    vterm_set_utf8(_vt, 1);
    vterm_output_set_callback(_vt, ffOutput, (__bridge void*)self);

    _screen = vterm_obtain_screen(_vt);
    vterm_screen_set_callbacks(_screen, &kScreenCallbacks, (__bridge void*)self);
    vterm_screen_set_damage_merge(_screen, VTERM_DAMAGE_SCROLL);
    vterm_screen_enable_altscreen(_screen, 1);

    VTermState* state = vterm_obtain_state(_vt);
    VTermColor fg, bg;
    vterm_color_rgb(&fg, 229, 229, 229);
    vterm_color_rgb(&bg, 18, 18, 20);
    vterm_state_set_default_colors(state, &fg, &bg);
    vterm_screen_reset(_screen, 1);

    _cursorVisible = YES;

    [self registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    return self;
}

- (void)dealloc {
    if (_vt) vterm_free(_vt);
    delete _scrollback;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)writeToPty:(const char*)s length:(size_t)len {
    if (_session) _session->write(s, len);
}

#pragma mark - Callback helpers (main thread)

- (void)setCursorPos:(VTermPos)pos visible:(BOOL)visible {
    _cursor = pos;
    _cursorVisible = visible;
    [self setNeedsDisplay:YES];
}

- (void)setCursorVisibleProp:(BOOL)visible {
    _cursorVisible = visible;
    [self setNeedsDisplay:YES];
}

- (void)pushScrollbackLine:(const VTermScreenCell*)cells cols:(int)cols {
    _scrollback->emplace_back(cells, cells + cols);
    if ((int)_scrollback->size() > kMaxScrollback) _scrollback->pop_front();
}

#pragma mark - Feeding

- (void)feedOutput:(NSData*)data {
    if (!_vt) return;
    vterm_input_write(_vt, (const char*)data.bytes, data.length);
    vterm_screen_flush_damage(_screen);
    _scrollOffset = 0;
    _hasSelection = NO;
    [self setNeedsDisplay:YES];
}

#pragma mark - Geometry

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self updateGridSize];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self updateGridSize];
}

- (void)updateGridSize {
    if (!_vt || _cellW <= 0 || _cellH <= 0) return;
    int cols = std::max(2, (int)(self.bounds.size.width / _cellW));
    int rows = std::max(2, (int)(self.bounds.size.height / _cellH));
    if (cols == _cols && rows == _rows) return;
    _cols = cols;
    _rows = rows;
    vterm_set_size(_vt, rows, cols);
    vterm_screen_flush_damage(_screen);
    if (_session) _session->setWindowSize(cols, rows);
    [self setNeedsDisplay:YES];
}

#pragma mark - Cell access (visual rows = scrollback tail + screen)

// Visual row v (0 = top of view). Returns NO if out of range.
- (BOOL)getCell:(VTermScreenCell*)cell visualRow:(int)v col:(int)col {
    if (col < 0 || col >= _cols || v < 0 || v >= _rows) return NO;
    if (v < _scrollOffset) {
        int sbIndex = (int)_scrollback->size() - _scrollOffset + v;
        if (sbIndex < 0 || sbIndex >= (int)_scrollback->size()) return NO;
        const auto& line = (*_scrollback)[(size_t)sbIndex];
        if (col >= (int)line.size()) return NO;
        *cell = line[(size_t)col];
        return YES;
    }
    VTermPos pos = {v - _scrollOffset, col};
    return vterm_screen_get_cell(_screen, pos, cell) != 0;
}

- (NSColor*)colorFromVTerm:(VTermColor)c {
    vterm_screen_convert_color_to_rgb(_screen, &c);
    return [NSColor colorWithSRGBRed:c.rgb.red / 255.0
                               green:c.rgb.green / 255.0
                                blue:c.rgb.blue / 255.0
                               alpha:1.0];
}

#pragma mark - Drawing

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    VTermState* state = vterm_obtain_state(_vt);
    VTermColor defFg, defBg;
    vterm_state_get_default_colors(state, &defFg, &defBg);
    NSColor* defaultBg = [self colorFromVTerm:defBg];
    [defaultBg setFill];
    NSRectFill(self.bounds);

    for (int v = 0; v < _rows; ++v) {
        CGFloat y = v * _cellH;
        int col = 0;
        while (col < _cols) {
            VTermScreenCell cell;
            if (![self getCell:&cell visualRow:v col:col]) break;

            // Gather a run of cells with identical attributes.
            std::string runText;
            int runStart = col;
            VTermScreenCell first = cell;
            while (col < _cols) {
                VTermScreenCell c2;
                if (![self getCell:&c2 visualRow:v col:col]) break;
                bool same = c2.attrs.bold == first.attrs.bold &&
                            c2.attrs.reverse == first.attrs.reverse &&
                            c2.attrs.underline == first.attrs.underline &&
                            vterm_color_is_equal(&c2.fg, &first.fg) &&
                            vterm_color_is_equal(&c2.bg, &first.bg);
                if (!same) break;
                for (int i = 0; i < VTERM_MAX_CHARS_PER_CELL && c2.chars[i]; ++i) {
                    uint32_t cp = c2.chars[i];
                    // UTF-32 → UTF-8
                    char utf8[4];
                    int n = 0;
                    if (cp < 0x80) { utf8[n++] = (char)cp; }
                    else if (cp < 0x800) {
                        utf8[n++] = (char)(0xC0 | (cp >> 6));
                        utf8[n++] = (char)(0x80 | (cp & 0x3F));
                    } else if (cp < 0x10000) {
                        utf8[n++] = (char)(0xE0 | (cp >> 12));
                        utf8[n++] = (char)(0x80 | ((cp >> 6) & 0x3F));
                        utf8[n++] = (char)(0x80 | (cp & 0x3F));
                    } else {
                        utf8[n++] = (char)(0xF0 | (cp >> 18));
                        utf8[n++] = (char)(0x80 | ((cp >> 12) & 0x3F));
                        utf8[n++] = (char)(0x80 | ((cp >> 6) & 0x3F));
                        utf8[n++] = (char)(0x80 | (cp & 0x3F));
                    }
                    runText.append(utf8, (size_t)n);
                }
                if (!c2.chars[0]) runText.push_back(' ');
                col += c2.width > 0 ? c2.width : 1;
            }

            NSColor* fg = [self colorFromVTerm:first.fg];
            NSColor* bg = [self colorFromVTerm:first.bg];
            if (first.attrs.reverse) std::swap(fg, bg);

            NSRect runRect = NSMakeRect(runStart * _cellW, y, (col - runStart) * _cellW, _cellH);
            if (![bg isEqual:defaultBg]) {
                [bg setFill];
                NSRectFill(runRect);
            }

            NSString* text = [[NSString alloc] initWithBytes:runText.data()
                                                      length:runText.size()
                                                    encoding:NSUTF8StringEncoding];
            if (text.length) {
                NSMutableDictionary* attrs = [@{
                    NSFontAttributeName : first.attrs.bold ? _boldFont : _font,
                    NSForegroundColorAttributeName : fg,
                } mutableCopy];
                if (first.attrs.underline) {
                    attrs[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
                }
                [text drawAtPoint:NSMakePoint(runStart * _cellW, y) withAttributes:attrs];
            }
        }
    }

    // Selection overlay.
    if (_hasSelection) {
        [[NSColor.selectedTextBackgroundColor colorWithAlphaComponent:0.35] setFill];
        FFGridPos a = _selAnchor, b = _selEnd;
        if (!posLessEq(a, b)) std::swap(a, b);
        for (int r = a.row; r <= b.row && r < _rows; ++r) {
            int c0 = (r == a.row) ? a.col : 0;
            int c1 = (r == b.row) ? b.col : _cols - 1;
            NSRectFillUsingOperation(
                NSMakeRect(c0 * _cellW, r * _cellH, (c1 - c0 + 1) * _cellW, _cellH),
                NSCompositingOperationSourceOver);
        }
    }

    // Cursor (only when at the live bottom).
    if (_cursorVisible && _scrollOffset == 0) {
        NSRect cr = NSMakeRect(_cursor.col * _cellW, _cursor.row * _cellH, _cellW, _cellH);
        [[NSColor.systemGreenColor colorWithAlphaComponent:
            (self.window.firstResponder == self ? 0.6 : 0.25)] setFill];
        NSRectFillUsingOperation(cr, NSCompositingOperationSourceOver);
    }
}

#pragma mark - Scrollback

- (void)scrollWheel:(NSEvent*)event {
    int delta = (int)std::round(event.scrollingDeltaY);
    if (delta == 0) delta = event.deltaY > 0 ? 1 : (event.deltaY < 0 ? -1 : 0);
    int maxOffset = (int)_scrollback->size();
    _scrollOffset = std::clamp(_scrollOffset + delta, 0, maxOffset);
    [self setNeedsDisplay:YES];
}

#pragma mark - Selection + drag out

- (FFGridPos)gridPosForPoint:(NSPoint)p {
    FFGridPos g;
    g.col = std::clamp((int)(p.x / _cellW), 0, _cols - 1);
    g.row = std::clamp((int)(p.y / _cellH), 0, _rows - 1);
    return g;
}

- (BOOL)pointInSelection:(NSPoint)p {
    if (!_hasSelection) return NO;
    FFGridPos g = [self gridPosForPoint:p];
    FFGridPos a = _selAnchor, b = _selEnd;
    if (!posLessEq(a, b)) std::swap(a, b);
    return posLessEq(a, g) && posLessEq(g, b);
}

- (NSString*)selectedText {
    if (!_hasSelection) return nil;
    FFGridPos a = _selAnchor, b = _selEnd;
    if (!posLessEq(a, b)) std::swap(a, b);
    NSMutableString* out = [NSMutableString string];
    for (int r = a.row; r <= b.row && r < _rows; ++r) {
        NSMutableString* line = [NSMutableString string];
        int c0 = (r == a.row) ? a.col : 0;
        int c1 = (r == b.row) ? b.col : _cols - 1;
        for (int c = c0; c <= c1; ++c) {
            VTermScreenCell cell;
            if (![self getCell:&cell visualRow:r col:c]) break;
            if (cell.chars[0]) {
                for (int i = 0; i < VTERM_MAX_CHARS_PER_CELL && cell.chars[i]; ++i) {
                    [line appendFormat:@"%C", (unichar)cell.chars[i]];
                }
            } else {
                [line appendString:@" "];
            }
            if (cell.width > 1) c += cell.width - 1;
        }
        // Trim trailing run of spaces per line.
        NSRange range = [line rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet.invertedSet
                                              options:NSBackwardsSearch];
        NSString* trimmed = (range.location == NSNotFound)
                                ? @""
                                : [line substringToIndex:range.location + 1];
        if (r > a.row) [out appendString:@"\n"];
        [out appendString:trimmed];
    }
    return out;
}

- (void)mouseDown:(NSEvent*)event {
    [self.window makeFirstResponder:self];
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    _mouseDownPoint = p;
    _mouseDownInSelection = [self pointInSelection:p];
    _draggingOut = NO;
    if (!_mouseDownInSelection) {
        _selAnchor = _selEnd = [self gridPosForPoint:p];
        _hasSelection = NO;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDragged:(NSEvent*)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (_mouseDownInSelection) {
        if (_draggingOut) return;
        if (hypot(p.x - _mouseDownPoint.x, p.y - _mouseDownPoint.y) < 4) return;
        NSString* text = [self selectedText];
        if (text.length == 0) return;
        _draggingOut = YES;
        NSDraggingItem* item =
            [[NSDraggingItem alloc] initWithPasteboardWriter:(NSString*)text];
        NSRect itemFrame = NSMakeRect(p.x, p.y, 120, _cellH);
        [item setDraggingFrame:itemFrame
                      contents:[self imageOfSelectionPlaceholder:text]];
        [self beginDraggingSessionWithItems:@[ item ] event:event source:self];
        return;
    }
    _selEnd = [self gridPosForPoint:p];
    _hasSelection = !(_selEnd.row == _selAnchor.row && _selEnd.col == _selAnchor.col);
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent*)event {
    (void)event;
    if (_mouseDownInSelection && !_draggingOut) {
        _hasSelection = NO;
        [self setNeedsDisplay:YES];
    }
}

- (NSImage*)imageOfSelectionPlaceholder:(NSString*)text {
    NSString* label = text.length > 40 ? [[text substringToIndex:40] stringByAppendingString:@"…"] : text;
    NSDictionary* attrs = @{
        NSFontAttributeName : _font,
        NSForegroundColorAttributeName : NSColor.whiteColor,
        NSBackgroundColorAttributeName : [NSColor.blackColor colorWithAlphaComponent:0.7],
    };
    NSSize size = [label sizeWithAttributes:attrs];
    NSImage* img = [[NSImage alloc] initWithSize:size];
    [img lockFocus];
    [label drawAtPoint:NSZeroPoint withAttributes:attrs];
    [img unlockFocus];
    return img;
}

- (NSDragOperation)draggingSession:(NSDraggingSession*)session
    sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session; (void)context;
    return NSDragOperationCopy;
}

#pragma mark - Copy / paste

- (void)copy:(id)sender {
    (void)sender;
    NSString* text = [self selectedText];
    if (!text.length) return;
    NSPasteboard* pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    [pb setString:text forType:NSPasteboardTypeString];
}

- (void)paste:(id)sender {
    (void)sender;
    NSString* s = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    if (s.length) [self sendPastedText:s];
}

- (void)sendPastedText:(NSString*)s {
    _typedSinceReset = YES;
    vterm_keyboard_start_paste(_vt);
    NSData* utf32 = [s dataUsingEncoding:NSUTF32LittleEndianStringEncoding];
    const uint32_t* cps = (const uint32_t*)utf32.bytes;
    for (NSUInteger i = 0; i < utf32.length / 4; ++i) {
        uint32_t cp = cps[i];
        if (cp == '\n') cp = '\r';
        vterm_keyboard_unichar(_vt, cp, VTERM_MOD_NONE);
    }
    vterm_keyboard_end_paste(_vt);
}

#pragma mark - Keyboard

- (void)keyDown:(NSEvent*)event {
    if (!_vt) return;
    _scrollOffset = 0;

    NSEventModifierFlags flags = event.modifierFlags;
    VTermModifier mod = VTERM_MOD_NONE;
    if (flags & NSEventModifierFlagControl) mod = (VTermModifier)(mod | VTERM_MOD_CTRL);
    if (flags & NSEventModifierFlagOption) mod = (VTermModifier)(mod | VTERM_MOD_ALT);
    if (flags & NSEventModifierFlagShift) mod = (VTermModifier)(mod | VTERM_MOD_SHIFT);

    NSString* chars = event.charactersIgnoringModifiers;
    if (chars.length == 0) return;
    unichar c = [chars characterAtIndex:0];

    VTermKey key = VTERM_KEY_NONE;
    switch (c) {
        case NSUpArrowFunctionKey: key = VTERM_KEY_UP; break;
        case NSDownArrowFunctionKey: key = VTERM_KEY_DOWN; break;
        case NSLeftArrowFunctionKey: key = VTERM_KEY_LEFT; break;
        case NSRightArrowFunctionKey: key = VTERM_KEY_RIGHT; break;
        case NSPageUpFunctionKey: key = VTERM_KEY_PAGEUP; break;
        case NSPageDownFunctionKey: key = VTERM_KEY_PAGEDOWN; break;
        case NSHomeFunctionKey: key = VTERM_KEY_HOME; break;
        case NSEndFunctionKey: key = VTERM_KEY_END; break;
        case NSDeleteFunctionKey: key = VTERM_KEY_DEL; break;
        case 0x7f: key = VTERM_KEY_BACKSPACE; break;
        case '\r': case '\n': key = VTERM_KEY_ENTER; break;
        case '\t': key = VTERM_KEY_TAB; break;
        case 0x19: key = VTERM_KEY_TAB; break;  // backtab; shift is in mod
        case 0x1b: key = VTERM_KEY_ESCAPE; break;
        default: break;
    }
    if (c >= NSF1FunctionKey && c <= NSF12FunctionKey) {
        key = (VTermKey)(VTERM_KEY_FUNCTION(c - NSF1FunctionKey + 1));
    }

    if (key != VTERM_KEY_NONE) {
        if (key == VTERM_KEY_ENTER && _typedSinceReset) {
            _typedSinceReset = NO;
            if (self.onCommandRun) self.onCommandRun();
        }
        vterm_keyboard_key(_vt, key, mod);
        [self setNeedsDisplay:YES];
        return;
    }

    if (!(mod & VTERM_MOD_CTRL)) _typedSinceReset = YES;
    for (NSUInteger i = 0; i < chars.length; ++i) {
        unichar u = [chars characterAtIndex:i];
        uint32_t cp = u;
        if (CFStringIsSurrogateHighCharacter(u) && i + 1 < chars.length) {
            cp = CFStringGetLongCharacterForSurrogatePair(u, [chars characterAtIndex:i + 1]);
            ++i;
        }
        vterm_keyboard_unichar(_vt, cp, mod);
    }
    [self setNeedsDisplay:YES];
}

#pragma mark - File drops (panes → terminal)

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if ([sender.draggingPasteboard canReadObjectForClasses:@[ [NSURL class] ] options:nil]) {
        return NSDragOperationCopy;
    }
    return NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray<NSURL*>* urls = [sender.draggingPasteboard
        readObjectsForClasses:@[ [NSURL class] ]
                      options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    if (urls.count == 0) return NO;
    std::string insert;
    for (NSURL* u in urls) {
        if (!insert.empty()) insert += ' ';
        insert += ff::shellQuote(u.path.UTF8String);
    }
    [self sendPastedText:[NSString stringWithUTF8String:insert.c_str()]];
    [self.window makeFirstResponder:self];
    return YES;
}

@end
