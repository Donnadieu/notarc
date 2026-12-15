// Self-tests for the Arc parity sweep (one-to-one look and behaviour checks), kept out of main.mm.
//   CFFIXED_USER_HOME=<test home> NOTARC_CHROME_PAGES=1 NOTARC_SELFTEST_ONLY=parity NotArc --selftest
// runs every check (MENUBAR, MENUCMDS, HISTORYPAGE); scripts/selftest.sh runs that part beside the others. One at a
// time: NOTARC_SELFTEST_ONLY=menubar, menucmds or historypage.
#pragma once
#import <Cocoa/Cocoa.h>

@class MainWindowController;

// Runs the parity check named by NOTARC_SELFTEST_ONLY, if it's one of ours, and calls `done` at the end.
// Returns NO (and does nothing) for any other name.
BOOL RunParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void));
