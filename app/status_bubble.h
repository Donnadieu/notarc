// The status bubble: the hovered link's address in a small capsule at the page card's bottom-left, as in Arc (and
// Chromium, whose status bubble Arc keeps). It is a borderless child window, so it shows above Chrome-style pages
// (their own child windows) as well as plain ones.
#pragma once
#import <Cocoa/Cocoa.h>

// The text the bubble shows for a link: Chromium's way, "http://" and a lone trailing "/" dropped, "https://" kept.
NSString* StatusBubbleText(NSString* url);

@interface StatusBubble : NSObject
// Shows `url` (a link's address) at the bottom-left of `card` (screen coordinates) over `parent`. An empty url hides
// the bubble after Chromium's short delay, so moving from one link to the next doesn't flicker.
- (void)showURL:(NSString*)url inCard:(NSRect)card parent:(NSWindow*)parent;
- (void)hideNow;
@property(nonatomic, readonly) NSPanel* window;      // nil until first shown
@property(nonatomic, readonly) BOOL shown;
@property(nonatomic, readonly) NSString* text;
@end
