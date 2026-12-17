// Little Window: a small, separate browser window for quick looks, like Arc's Little Arc.
// Links opened from other apps land here instead of cluttering the sidebar. "Open in NotArc"
// moves the page into the current Space's Today section; closing without moving archives it.
#pragma once

#import <Cocoa/Cocoa.h>

#include "include/cef_request_context.h"

@class LittleWindowController;

// moved = YES when the page was moved into the main window (so it shouldn't be archived).
typedef void (^LittleWindowClosed)(LittleWindowController* little, NSString* url, NSString* title, BOOL moved);
typedef void (^LittleWindowMove)(NSString* url);
typedef void (^LittleWindowMoveToSpace)(NSString* url, NSUInteger spaceIndex);

@interface LittleWindowController : NSWindowController <NSWindowDelegate>
- (instancetype)initWithURL:(NSString*)url
                    context:(CefRefPtr<CefRequestContext>)context
                     onMove:(LittleWindowMove)onMove
                    onClose:(LittleWindowClosed)onClose;
- (IBAction)openInMainWindow:(id)sender;
// "Move to Space" menu next to the Open button: one entry per Space name; picking one calls onMoveToSpace.
@property(nonatomic, copy) NSArray<NSString*>* spaceNames;
@property(nonatomic, copy) LittleWindowMoveToSpace onMoveToSpace;
- (void)openInSpaceAtIndex:(NSUInteger)index;
// Peek: shown as an overlay attached to `parent`, button reads "Open as Tab", Esc closes it.
- (void)presentAsPeekOver:(NSWindow*)parent;
// `screenRect` is the area the Peek covers (the parent window's frame); the card sits in it as Arc's does.
- (void)presentAsPeekOver:(NSWindow*)parent inRect:(NSRect)screenRect;
// Arc 1.177's Peek buttons: white with the Space's accent icons in light, darker than the frame with white icons in dark.
- (void)applyPeekColoursFrame:(NSColor*)frame accent:(NSColor*)accent dark:(BOOL)dark;
// Closes a Peek: tells its owner at once (so the page underneath is usable), then fades the card away.
- (void)dismissPeek;
@property(nonatomic, copy) LittleWindowMove onSplit;  // the Peek's split button: the page beside the current tab
- (NSString*)peekStyleDescription;  // tests
- (NSString*)peekCardDescription;   // tests: the card, buttons and animations, measured (arc-parity 12)
- (NSString*)peekAnimationDescription;  // tests: the close animation and whether the window is gone
// Little Arc look: frame in the Space's colour, the page as a rounded card, the site and an "Open in" capsule on top.
- (void)applySpaceTint:(NSColor*)tint dark:(BOOL)dark;
- (NSString*)littleStyleDescription;  // tests
- (NSString*)littleBarDescription;    // tests: the bar's parts, measured (arc-parity 11)
// "Open in <Space>": the Space a moved page lands in, and its accent colour.
@property(nonatomic, copy) NSString* spaceTitle;
@property(nonatomic, strong) NSColor* accentColor;
@property(nonatomic, readonly) NSString* currentURL;
@property(nonatomic, readonly) NSString* pageTitle;
// Incognito (#40): dark window, nothing saved (in-memory profile), no history, no archive, can't move into a Space.
- (void)makeIncognito;
@property(nonatomic, readonly) BOOL incognito;
@property(nonatomic, strong) NSDate* lastUsedAt;  // last time the window was focused; drives idle archiving
@end
