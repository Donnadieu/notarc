// Self-tests for the Arc parity of menus, shortcuts, context menus, Settings, Find in page and New Tab (checklist
// sections 14-19), kept apart from parity_selftests.mm so parallel parity work doesn't collide.
//   CFFIXED_USER_HOME=<test home> NOTARC_SELFTEST_ONLY=exitcmd NotArc --selftest
// NOTARC_SELFTEST_ONLY=parity runs them all after the other parity checks; menusparity runs only these.
#pragma once
#import <Cocoa/Cocoa.h>

@class MainWindowController;

// Runs the check named by NOTARC_SELFTEST_ONLY, if it's one of these, and calls `done` at the end. NO for any other.
BOOL RunMenusParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void));
// Every check here, one after another.
void RunMenusParityChecks(MainWindowController* window, void (^done)(void));
