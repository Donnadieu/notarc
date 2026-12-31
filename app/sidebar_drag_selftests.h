// SELFTEST-SIDEBARDRAGEND: the end of every drag in the tab list, sent the way AppKit sends it, must never throw.
//   CFFIXED_USER_HOME=<test home> NOTARC_SELFTEST_ONLY=sidebardragend NotArc --selftest
// The parity part (parity4, after the tab checks) runs it too.
#pragma once
#import <Cocoa/Cocoa.h>

@class MainWindowController;

// Runs the check, then `done`.
void RunSidebarDragEndCheck(MainWindowController* window, void (^done)(void));
// Runs it when NOTARC_SELFTEST_ONLY names it; NO for any other name.
BOOL RunSidebarDragSelfTest(MainWindowController* window, NSString* only, void (^done)(void));
