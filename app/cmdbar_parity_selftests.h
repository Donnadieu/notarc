// Self-tests for Arc parity of the command bar (checklist section 7), apart from parity_selftests.mm so the builders
// working on other sections don't collide.
//   CFFIXED_USER_HOME=<test home> NOTARC_CHROME_PAGES=1 NOTARC_SELFTEST_ONLY=cmdbar7 NotArc --selftest
// The parity part (NOTARC_SELFTEST_ONLY=parity) runs them too.
#pragma once
#import <Cocoa/Cocoa.h>

@class MainWindowController;

// Every command bar parity check in a row (the parity part calls this), then `done`.
void RunCommandBarParityChecks(MainWindowController* window, void (^done)(void));
// Runs the check named by NOTARC_SELFTEST_ONLY if it's one of ours; NO for any other name.
BOOL RunCommandBarParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void));
