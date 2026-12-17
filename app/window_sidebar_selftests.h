// Self-tests for the window, sidebar, animation and icon items of the Arc parity list (sections 2, 3, 20, 21 of
// arc-parity.md), kept apart from the other parity builders' files.
//   CFFIXED_USER_HOME=<test home> NOTARC_SELFTEST_ONLY=winside NotArc --selftest   (all of them)
//   NOTARC_SELFTEST_ONLY=statusbubble ...                                          (one)
// The suite runs them at the end of the parity part (Chrome-style pages on).
#pragma once
#import <Cocoa/Cocoa.h>

@class MainWindowController;

// Runs the check named by `only` if it's one of ours, then calls `done`. Returns NO for any other name.
BOOL RunWindowSidebarSelfTest(MainWindowController* window, NSString* only, void (^done)(void));
// Every check of ours, one after another, then `then` (used to chain them into the parity part).
void RunWindowSidebarChecks(MainWindowController* window, void (^then)(void));
