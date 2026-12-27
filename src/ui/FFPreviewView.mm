#import "ui/FFPreviewView.h"

#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <ImageIO/ImageIO.h>
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <WebKit/WebKit.h>

#include "core/MarkdownToHtml.h"

#include <string>

static const NSUInteger kMaxTextBytes = 4 * 1024 * 1024;

#pragma mark - Terminal-matched text view with Emacs navigation

// Read-only, mouse-selectable text view styled exactly like the
// terminal panes. Cocoa's text system already handles C-n/C-p/C-f/
// C-b/C-a/C-e/C-v natively; this subclass adds the Meta family and
// shift-extended Emacs selection.
@interface FFTextPreviewTextView : NSTextView
@end

@implementation FFTextPreviewTextView

- (void)keyDown:(NSEvent*)event {
    NSEventModifierFlags f = event.modifierFlags;
    BOOL ctrl = (f & NSEventModifierFlagControl) != 0;
    BOOL alt = (f & NSEventModifierFlagOption) != 0;
    BOOL shift = (f & NSEventModifierFlagShift) != 0;
    NSString* chars = event.charactersIgnoringModifiers.lowercaseString;
    unichar c = chars.length ? [chars characterAtIndex:0] : 0;
    // alt+shift+, / alt+shift+. arrive as '<' / '>' pre-lowercasing.
    unichar raw = event.charactersIgnoringModifiers.length
                      ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;

    if (alt && !ctrl) {
        switch (raw) {
            case '<': [self doCommandBySelector:@selector(moveToBeginningOfDocument:)]; return;
            case '>': [self doCommandBySelector:@selector(moveToEndOfDocument:)]; return;
            default: break;
        }
        switch (c) {
            case 'v':
                [self doCommandBySelector:shift ? @selector(pageUpAndModifySelection:)
                                                : @selector(pageUp:)];
                return;
            case 'w': [self copy:nil]; return;
            default: break;
        }
    }
    if (ctrl && shift) {
        SEL sel = nil;
        switch (c) {
            case 'n': sel = @selector(moveDownAndModifySelection:); break;
            case 'p': sel = @selector(moveUpAndModifySelection:); break;
            case 'f': sel = @selector(moveForwardAndModifySelection:); break;
            case 'b': sel = @selector(moveBackwardAndModifySelection:); break;
            case 'a': sel = @selector(moveToBeginningOfLineAndModifySelection:); break;
            case 'e': sel = @selector(moveToEndOfLineAndModifySelection:); break;
            case 'v': sel = @selector(pageDownAndModifySelection:); break;
            default: break;
        }
        if (sel) { [self doCommandBySelector:sel]; return; }
    }
    [super keyDown:event];
}

@end

#pragma mark - FFPreviewView

@implementation FFPreviewView {
    NSScrollView* _scroll;          // image mode
    NSImageView* _imageView;
    AVPlayerView* _playerView;      // video mode
    AVQueuePlayer* _player;
    AVPlayerLooper* _looper;
    NSScrollView* _textScroll;      // text mode
    FFTextPreviewTextView* _textView;
    WKWebView* _webView;            // html / markdown mode
    NSTextField* _infoLabel;
    NSButton* _modeButton;          // rendered ↔ source flip for html/md
    BOOL _showRawDocument;
    NSString* _currentPath;
    NSInteger _generation;          // invalidates stale async results
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _infoLabel = [NSTextField labelWithString:@"No selection"];
    _infoLabel.alignment = NSTextAlignmentCenter;
    _infoLabel.textColor = NSColor.secondaryLabelColor;
    _infoLabel.font = [NSFont systemFontOfSize:11];
    _infoLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _infoLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_infoLabel];

    _imageView = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _imageView.imageScaling = NSImageScaleNone;  // 100%: every pixel visible

    _scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _scroll.documentView = _imageView;
    _scroll.hasVerticalScroller = YES;
    _scroll.hasHorizontalScroller = YES;
    _scroll.allowsMagnification = YES;
    _scroll.minMagnification = 0.05;
    _scroll.maxMagnification = 16.0;
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_scroll];

    _player = [AVQueuePlayer new];
    _player.muted = YES;  // autoplay is always silent
    _playerView = [[AVPlayerView alloc] initWithFrame:NSZeroRect];
    _playerView.player = _player;
    _playerView.controlsStyle = AVPlayerViewControlsStyleMinimal;
    _playerView.translatesAutoresizingMaskIntoConstraints = NO;
    _playerView.hidden = YES;
    [self addSubview:_playerView];

    // Text mode: styled to match FFVTermView exactly.
    _textView = [[FFTextPreviewTextView alloc] initWithFrame:NSZeroRect];
    _textView.editable = NO;
    _textView.selectable = YES;
    _textView.richText = NO;
    _textView.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    _textView.backgroundColor = [NSColor colorWithSRGBRed:18 / 255.0
                                                    green:18 / 255.0
                                                     blue:20 / 255.0
                                                    alpha:1.0];
    _textView.textColor = [NSColor colorWithSRGBRed:229 / 255.0
                                              green:229 / 255.0
                                               blue:229 / 255.0
                                              alpha:1.0];
    _textView.insertionPointColor = NSColor.systemGreenColor;
    _textView.minSize = NSMakeSize(0, 0);
    _textView.maxSize = NSMakeSize(FLT_MAX, FLT_MAX);
    _textView.verticallyResizable = YES;
    _textView.horizontallyResizable = NO;
    _textView.autoresizingMask = NSViewWidthSizable;
    _textView.textContainer.widthTracksTextView = YES;
    _textScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _textScroll.documentView = _textView;
    _textScroll.hasVerticalScroller = YES;
    _textScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _textScroll.hidden = YES;
    [self addSubview:_textScroll];

    _webView = [[WKWebView alloc] initWithFrame:NSZeroRect
                                  configuration:[WKWebViewConfiguration new]];
    _webView.translatesAutoresizingMaskIntoConstraints = NO;
    _webView.hidden = YES;
    [self addSubview:_webView];

    NSArray* fills = @[ _scroll, _playerView, _textScroll, _webView ];
    for (NSView* v in fills) {
        [NSLayoutConstraint activateConstraints:@[
            [v.topAnchor constraintEqualToAnchor:self.topAnchor],
            [v.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [v.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [v.bottomAnchor constraintEqualToAnchor:_infoLabel.topAnchor constant:-4],
        ]];
    }
    _modeButton = [NSButton buttonWithTitle:@"Source" target:self
                                     action:@selector(modeButtonPressed:)];
    _modeButton.bezelStyle = NSBezelStyleInline;
    _modeButton.controlSize = NSControlSizeSmall;
    _modeButton.font = [NSFont systemFontOfSize:10];
    _modeButton.translatesAutoresizingMaskIntoConstraints = NO;
    _modeButton.hidden = YES;
    _modeButton.toolTip = @"Flip rendered document ↔ raw source (C-x v)";
    [self addSubview:_modeButton];

    [NSLayoutConstraint activateConstraints:@[
        [_infoLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
        [_infoLabel.trailingAnchor constraintEqualToAnchor:_modeButton.leadingAnchor constant:-6],
        [_infoLabel.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-4],
        [_modeButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
        [_modeButton.centerYAnchor constraintEqualToAnchor:_infoLabel.centerYAnchor],
    ]];
    return self;
}

- (void)modeButtonPressed:(id)sender {
    (void)sender;
    [self toggleRawDocument];
}

- (void)toggleRawDocument {
    if (!_currentPath) return;
    if (![self isHtmlPath:_currentPath] && ![self isMarkdownPath:_currentPath]) return;
    _showRawDocument = !_showRawDocument;
    NSString* path = _currentPath;
    _currentPath = nil;  // force re-render
    [self previewFileAtPath:path];
}

#pragma mark Mode switching

- (void)stopVideo {
    [_player pause];
    [_player removeAllItems];
    _looper = nil;
}

- (void)showOnly:(NSView*)view {
    if (view != _playerView) [self stopVideo];
    _scroll.hidden = (view != _scroll);
    _playerView.hidden = (view != _playerView);
    _textScroll.hidden = (view != _textScroll);
    _webView.hidden = (view != _webView);
    if (view != _webView) {
        [_webView loadHTMLString:@"" baseURL:nil];
    }
}

- (NSView*)keyboardFocusView {
    if (!_textScroll.hidden) return _textView;
    if (!_webView.hidden) return _webView;
    return nil;
}

- (void)clear {
    _generation++;
    _currentPath = nil;
    _modeButton.hidden = YES;
    [self showOnly:_scroll];
    _imageView.image = nil;
    [_imageView setFrameSize:NSZeroSize];
    _textView.string = @"";
    _infoLabel.stringValue = @"No selection";
}

- (void)setImage:(NSImage*)image pixelSize:(NSSize)pixels info:(NSString*)info {
    [self showOnly:_scroll];
    _imageView.image = image;
    [_imageView setFrameSize:pixels];
    _infoLabel.stringValue = info;
    // Fit the image initially; the user can pinch/scroll-zoom to 100%+.
    if (pixels.width > 0 && pixels.height > 0) {
        [_scroll magnifyToFitRect:NSMakeRect(0, 0, pixels.width, pixels.height)];
    }
}

#pragma mark Type sniffing

- (UTType*)typeForPath:(NSString*)path {
    return [UTType typeWithFilenameExtension:path.pathExtension.lowercaseString];
}

- (BOOL)isVideoPath:(NSString*)path {
    UTType* type = [self typeForPath:path];
    return type && [type conformsToType:UTTypeAudiovisualContent] &&
           ![type conformsToType:UTTypeAudio];
}

- (BOOL)isHtmlPath:(NSString*)path {
    NSString* ext = path.pathExtension.lowercaseString;
    return [@[ @"html", @"htm", @"xhtml" ] containsObject:ext];
}

- (BOOL)isMarkdownPath:(NSString*)path {
    NSString* ext = path.pathExtension.lowercaseString;
    return [@[ @"md", @"markdown", @"mdown", @"mkd" ] containsObject:ext];
}

- (BOOL)isSvgPath:(NSString*)path {
    return [path.pathExtension.lowercaseString isEqualToString:@"svg"];
}

+ (BOOL)isProbablyTextPath:(NSString*)path {
    UTType* type = [UTType typeWithFilenameExtension:path.pathExtension.lowercaseString];
    if (type) {
        if ([type conformsToType:UTTypeText] || [type conformsToType:UTTypeSourceCode] ||
            [type conformsToType:UTTypePropertyList] || [type conformsToType:UTTypeJSON] ||
            [type conformsToType:UTTypeYAML] || [type conformsToType:UTTypeXML] ||
            [type conformsToType:UTTypeShellScript] || [type conformsToType:UTTypeLog]) {
            return YES;
        }
        if ([type conformsToType:UTTypeImage] || [type conformsToType:UTTypeAudiovisualContent] ||
            [type conformsToType:UTTypeArchive]) {
            return NO;
        }
    }
    // Unknown extension: sniff the first bytes — NULs mean binary.
    NSFileHandle* fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return NO;
    NSData* head = [fh readDataOfLength:8192];
    [fh closeFile];
    if (head.length == 0) return YES;  // empty file previews as empty text
    const uint8_t* bytes = (const uint8_t*)head.bytes;
    for (NSUInteger i = 0; i < head.length; ++i) {
        if (bytes[i] == 0) return NO;
    }
    return YES;
}

#pragma mark Mode renderers

- (void)showTextPreview:(NSString*)path {
    NSDictionary* attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    unsigned long long fileSize = [attrs[NSFileSize] unsignedLongLongValue];
    BOOL truncated = fileSize > kMaxTextBytes;

    NSFileHandle* fh = [NSFileHandle fileHandleForReadingAtPath:path];
    NSData* data = [fh readDataOfLength:kMaxTextBytes];
    [fh closeFile];

    NSString* text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    if (!text) text = @"(could not decode file)";
    if (truncated) {
        text = [text stringByAppendingFormat:@"\n\n––– truncated: showing first %lu of %llu bytes –––",
                                             (unsigned long)kMaxTextBytes, fileSize];
    }

    _textView.string = text;
    _textView.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    [_textView scrollRangeToVisible:NSMakeRange(0, 0)];
    [self showOnly:_textScroll];

    NSUInteger lines = [text componentsSeparatedByString:@"\n"].count;
    _infoLabel.stringValue = [NSString
        stringWithFormat:@"%@ — text, %lu lines%@ (click or C-x o to focus; Emacs keys navigate)",
                         path.lastPathComponent, (unsigned long)lines,
                         truncated ? @", truncated" : @""];
}

- (NSString*)documentCss {
    return @"<style>:root{color-scheme:light dark}"
            "body{font:14px -apple-system,sans-serif;max-width:46em;margin:1.2em auto;"
            "padding:0 1em;line-height:1.55}"
            "pre{background:rgba(127,127,127,.15);padding:.7em;border-radius:6px;"
            "overflow-x:auto}code{font:12px ui-monospace,monospace;"
            "background:rgba(127,127,127,.15);padding:0 3px;border-radius:3px}"
            "pre code{background:none;padding:0}img{max-width:100%}"
            "blockquote{border-left:3px solid rgba(127,127,127,.5);margin-left:0;"
            "padding-left:1em;color:rgba(127,127,127,1)}"
            "h1,h2{border-bottom:1px solid rgba(127,127,127,.3);padding-bottom:.2em}"
            "</style>";
}

- (void)showHtmlPreview:(NSString*)path {
    NSURL* url = [NSURL fileURLWithPath:path];
    [_webView loadFileURL:url
        allowingReadAccessToURL:[NSURL fileURLWithPath:url.path.stringByDeletingLastPathComponent]];
    [self showOnly:_webView];
    _infoLabel.stringValue =
        [NSString stringWithFormat:@"%@ — rendered HTML", path.lastPathComponent];
}

// SVGs render through WebKit (perfect fidelity, scales to fit); the
// Source flip shows the raw XML like any other document.
- (void)showSvgPreview:(NSString*)path {
    NSString* svgURL = [NSURL fileURLWithPath:path].absoluteString;
    NSString* html = [NSString
        stringWithFormat:
            @"<!doctype html><html><head><meta charset=\"utf-8\">"
             "<style>:root{color-scheme:light dark}"
             "body{display:flex;align-items:center;justify-content:center;"
             "min-height:96vh;margin:0;"
             "background:repeating-conic-gradient(rgba(127,127,127,.12) 0%% 25%%,"
             "transparent 0%% 50%%) 50%% / 24px 24px}"
             "img{max-width:96vw;max-height:94vh}</style></head>"
             "<body><img src=\"%@\"></body></html>",
            svgURL];
    NSString* tmp = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"fullfinder-svg-preview.html"];
    [html writeToFile:tmp atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [_webView loadFileURL:[NSURL fileURLWithPath:tmp]
        allowingReadAccessToURL:[NSURL fileURLWithPath:@"/"]];
    [self showOnly:_webView];
    _infoLabel.stringValue =
        [NSString stringWithFormat:@"%@ — rendered SVG", path.lastPathComponent];
}

- (void)showMarkdownPreview:(NSString*)path {
    NSData* data = [NSData dataWithContentsOfFile:path
                                          options:0
                                            error:nil];
    NSString* md = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
                       ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    if (!md) {
        [self showTextPreview:path];
        return;
    }
    std::string body = ff::markdownToHtml(md.UTF8String);
    NSString* baseDir = path.stringByDeletingLastPathComponent;
    NSString* html = [NSString
        stringWithFormat:@"<!doctype html><html><head><meta charset=\"utf-8\">"
                          "<base href=\"%@/\">%@</head><body>%@</body></html>",
                         [NSURL fileURLWithPath:baseDir].absoluteString,
                         [self documentCss],
                         [NSString stringWithUTF8String:body.c_str()]];

    // Written to a temp file so WKWebView may load sibling images etc.
    NSString* tmp = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"fullfinder-md-preview.html"];
    [html writeToFile:tmp atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [_webView loadFileURL:[NSURL fileURLWithPath:tmp]
        allowingReadAccessToURL:[NSURL fileURLWithPath:@"/"]];
    [self showOnly:_webView];
    _infoLabel.stringValue =
        [NSString stringWithFormat:@"%@ — rendered Markdown", path.lastPathComponent];
}

#pragma mark Entry point

- (void)previewFileAtPath:(NSString*)path {
    if ([path isEqualToString:_currentPath]) return;
    _currentPath = [path copy];
    NSInteger gen = ++_generation;
    NSURL* url = [NSURL fileURLWithPath:path];
    _modeButton.hidden = YES;  // only document previews unhide it

    // Videos: autoplay immediately, muted, looping.
    if ([self isVideoPath:path]) {
        [self showOnly:_playerView];
        [_player removeAllItems];
        AVPlayerItem* item = [AVPlayerItem playerItemWithURL:url];
        _looper = [AVPlayerLooper playerLooperWithPlayer:_player templateItem:item];
        [_player play];
        _infoLabel.stringValue =
            [NSString stringWithFormat:@"%@ — video (muted, looping)", path.lastPathComponent];
        return;
    }

    // Rendered documents (flippable to raw source with the Source
    // button or C-x v).
    BOOL isDoc = [self isHtmlPath:path] || [self isMarkdownPath:path] || [self isSvgPath:path];
    _modeButton.hidden = !isDoc;
    if (isDoc) {
        _modeButton.title = _showRawDocument ? @"Render" : @"Source";
        if (_showRawDocument) {
            [self showTextPreview:path];
            _infoLabel.stringValue = [NSString
                stringWithFormat:@"%@ — raw source (C-x v renders)", path.lastPathComponent];
        } else if ([self isHtmlPath:path]) {
            [self showHtmlPreview:path];
        } else if ([self isSvgPath:path]) {
            [self showSvgPreview:path];
        } else {
            [self showMarkdownPreview:path];
        }
        return;
    }

    // Images: full-resolution decode through ImageIO.
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (src) {
        if (CGImageSourceGetCount(src) > 0) {
            NSDictionary* opts = @{(id)kCGImageSourceShouldCacheImmediately : @YES};
            CGImageRef cg = CGImageSourceCreateImageAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
            if (cg) {
                NSSize pixels = NSMakeSize(CGImageGetWidth(cg), CGImageGetHeight(cg));
                NSImage* image = [[NSImage alloc] initWithCGImage:cg size:pixels];
                CGImageRelease(cg);
                CFRelease(src);
                NSString* info = [NSString
                    stringWithFormat:@"%@ — %.0f × %.0f px (full resolution)",
                                     path.lastPathComponent, pixels.width, pixels.height];
                [self setImage:image pixelSize:pixels info:info];
                return;
            }
        }
        CFRelease(src);
    }

    // Plain text / source code, terminal-styled.
    if ([FFPreviewView isProbablyTextPath:path]) {
        [self showTextPreview:path];
        return;
    }

    // Fallback: best Quick Look representation at high pixel density.
    [self showOnly:_scroll];
    _imageView.image = nil;
    [_imageView setFrameSize:NSZeroSize];
    _infoLabel.stringValue = [NSString stringWithFormat:@"%@ — generating preview…",
                                                        path.lastPathComponent];
    QLThumbnailGenerationRequest* req = [[QLThumbnailGenerationRequest alloc]
        initWithFileAtURL:url
                     size:CGSizeMake(1200, 1200)
                    scale:2.0
      representationTypes:QLThumbnailGenerationRequestRepresentationTypeAll];
    [[QLThumbnailGenerator sharedGenerator]
        generateBestRepresentationForRequest:req
                           completionHandler:^(QLThumbnailRepresentation* thumb, NSError* error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self->_generation) return;  // user moved on
            if (!thumb) {
                self->_infoLabel.stringValue =
                    [NSString stringWithFormat:@"%@ — no preview available (%@)",
                                               path.lastPathComponent,
                                               error.localizedDescription ?: @""];
                return;
            }
            CGImageRef cg = thumb.CGImage;
            NSSize pixels = NSMakeSize(CGImageGetWidth(cg), CGImageGetHeight(cg));
            NSImage* image = [[NSImage alloc] initWithCGImage:cg size:pixels];
            NSString* info = [NSString stringWithFormat:@"%@ — Quick Look preview",
                                                        path.lastPathComponent];
            [self setImage:image pixelSize:pixels info:info];
        });
    }];
}

@end
