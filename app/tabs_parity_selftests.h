// Arc parity checks for Spaces, tabs (pinned, favorites, folders, archive), dragging, Little Arc and Peek
// (arc-parity.md sections 4, 5, 6, 11 and 12), kept out of main.mm and parity_selftests.mm.
//   CFFIXED_USER_HOME=<test home> NOTARC_SELFTEST_ONLY=tabsparity NotArc --selftest
// runs them all; NOTARC_SELFTEST_ONLY=<name in lower case> (e.g. pinnedaway) runs one. The parity part of the suite
// runs them after its own checks.
#pragma once
#import <Cocoa/Cocoa.h>

@class MainWindowController;

// Every check in order, then `done`.
void RunTabsParityChecks(MainWindowController* window, void (^done)(void));
// The two halves of RunTabsParityChecks, one in each parity half (parity1, parity2).
void RunTabsParityChecksFirstHalf(MainWindowController* window, void (^done)(void));
void RunTabsParityChecksSecondHalf(MainWindowController* window, void (^done)(void));

// Runs the check named by NOTARC_SELFTEST_ONLY, if it's one of ours, and calls `done` at the end.
// Returns NO (and does nothing) for any other name.
BOOL RunTabsParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void));
