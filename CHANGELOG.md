# Changelog

All NotArc releases are on [GitHub Releases](https://github.com/Donnadieu/notarc/releases). Apple Silicon, macOS 13
or later. From 0.5.0 on, NotArc updates itself.

## 0.30.26
- NotArc no longer closes when you finish dragging a tab, a folder or a pinned tab in the sidebar. Since 0.30.18 the
  end of every drag in the tab list, dropped or cancelled, hit a method the list doesn't have and macOS closed
  NotArc.
- Tests: a new check (SIDEBARDRAGEND) ends sidebar drags the way macOS does (a drop onto a folder, a reorder, a drag
  out of the window and a cancelled drag) and fails if any of them throws.

## 0.30.25
- Extensions no longer open their sign-in or welcome page every time you open NotArc or switch Spaces. NotArc used to
  hand Chromium its extensions fresh at each start, so each one thought it had just been installed (the Claude
  extension then opened its claude.ai sign-in page). Each Space's extensions are now installed once and kept, with
  their sign-ins, as in Arc. The first start after this update moves them over and closes the pages that move opens.
- Tests: the relaunch check loads an extension that opens a tab when installed, and fails if that tab comes back on a
  later start or Space switch.

## 0.30.24
- Reopening NotArc after a crash, a force quit or a shutdown brings back one window with your tabs in its sidebar.
  With Chrome-style pages on, every open tab used to come back as a window of its own too.
- For contributors and coding agents: AGENTS.md and CLAUDE.md, a formatter for the lines you change (`make format`),
  NotArc's own lint rules (file length, Keychain scope, no broad process kills, silent tests), a pre-commit hook
  (`make hooks`) and `make check`, run first in CI.
- Tests: a relaunch check (quit or crash with tabs open, start again, one window) runs in CI. The session-restore
  check now stops only its own processes.

## 0.30.23
- A Space with no colour of its own looks like Arc's in light mode too: a pale lavender sidebar with navy tab titles
  (dark mode keeps Arc's indigo with lavender titles).
- A tab whose site has no icon shows a small rounded square in the Space's colour, as in Arc, instead of a globe; in a
  split, a grey one.
- Pressing a tab row shows the selected look right away, and the sidebar's top buttons darken while held, as in Arc.
- Self-tests: STATUSBUBBLE waits for the window to settle before it starts (a CI race). No check was loosened.

## 0.30.22
- Settings look like Arc's: its eight tabs across the top, with NotArc's own options in their places, the shortcuts list
  with Reset, and "Warn before quitting".
- The find bar looks like Arc's: a small card at the top right of the page with the count as "1/3", up and down
  arrows and a close button; with no match it says "NOT FOUND" in red.
- File > Blank Window works like Arc's: a window of its own outside your Spaces, headed "This Window", with the Command
  Bar open. Its tabs stay in it and go when it closes; it uses the profile of the Space you opened it from.
- Motion matched to Arc: no more pop of the page when you switch tabs, new tab rows appear at once, closed ones slide
  away in 0.2 s, and the sidebar hides and shows in 0.3 s with no bounce.

## 0.30.21
- Split View looks like Arc's: each pane is its own card with a clear gap and a small grip between them, and the
  focused pane is outlined in the Space's colour. A split shows as one row in the sidebar, a tile per page with its
  icon and title; point at a tile to close that page.
- The Little window looks like Arc's: its size, a bar in the Space's colour with the site in a pill, Copy URL, and an
  "Open in <Space>" button (Cmd-O) that moves the page into the main window.
- Peek looks like Arc's: the page opens as a card over a frosted window, with round buttons beside it to close it,
  open it as a tab or open it in Split View, and a short fade and scale in and out.
- Right-click menus as in Arc for a Favorite (Copy Link, Rename, Edit Pinned Page, Add Split View, Move to, Close Tab,
  Remove Favorite) and for a split row (Separate All Tabs, Add Tab, Convert to Vertical or Horizontal Split View, a
  menu for each pane, Archive Item).
- Self-tests: eight timing races fixed that a busy test machine could trip (EXTPOPUP, TABROW, CMDROWS, MAXPAGE,
  SETTINGS, LOADINGBAR, MINIREOPENCLICK, PDF), and PERMBACKGROUND takes 1.5 s instead of 19.5 s. No check was
  loosened.

## 0.30.20
- Downloads look like Arc's. Library > Downloads lists files under a day heading, with each file's kind under its name
  (PDF, Image, Zip Archive), a ring with "14.7/40.0 MB · 25s" while it comes in, and a tile and a "…" menu button under
  the pointer. While a file downloads, the Library button wears a small ring that fills; when it's done, the file's
  icon stands there for 30 seconds. Point at the Library button to see the latest downloads.
- Sound in the sidebar, as in Arc: a playing tab's speaker sits right after its icon (click to mute), the mini player
  is nearly opaque and dims back and forward when the page has no previous or next track. Favorites show unread
  badges only for Gmail, Outlook, X and WhatsApp, as Arc does.
- Sidebar details matched to Arc: the tab hover card, the Favorites hint, multi-select, folder icons in the Space's
  colour, the Space dots and the site controls card size.
- Self-tests: the hang check no longer competes with the page checks for the shown tab (fixes CI flakes in NOTIFY,
  PDF, BOOST and AUTOFILL).

## 0.30.19
- With Chrome-style pages, a click into the page no longer greys out the window's menu commands: View > Show/Hide
  Sidebar (Cmd-S), New Tab, Reload and the others keep working, as in Arc. Copy, Select All and the page's own commands
  still go to the page.
- Self-tests: empty sidebar space under the tabs moves the window, as re-measured in Arc (SELFTEST-WINDOWDRAGAREAS).
- View > Show Toolbar (Shift-Cmd-D) is Arc's: a 32 pt bar on top of the page card with back, forward and reload, the
  site in the middle (click it to edit the full address), and Site Controls and Split View at the right. The sidebar
  drops its address pill and buttons meanwhile.
- File > New Incognito Window opens a whole window, as in Arc: near-black, an "Incognito Tabs" list and the Command Bar.
  Its tabs use a private profile kept in memory and forgotten when the last incognito window closes; nothing goes into
  History, the Archive or the saved windows.
- File > New Window opens 29 pt right and down from the window, as Arc does, and its empty address pill reads "Search or
  Enter URL...".
- With the sidebar hidden, the floating sidebar that slides in at the left edge has the window's close, minimise and zoom
  buttons in its top row, as in Arc (with Chrome-style pages they were covered).
- The page card sits 10 pt from the window's edges, as in Arc 1.177. In full screen with the sidebar hidden, the page
  fills the screen edge to edge, and the left edge brings the floating sidebar back every time (before, only the first
  time).
- Show/Hide Sidebar (Cmd-S) works again after a click in the sidebar.
- "+ New Tab" and the tab close buttons keep the right colour after switching between light and dark mode.
- Self-tests: the PDF viewer check opens a PDF the test serves itself instead of a live w3.org page.

## 0.30.18
- The Space menu (right-click the Space's name or its icon in the switcher) is Arc's: Change Space Icon…, Rename Space…,
  Edit Theme Color…, Set Profile | New Folder, Live Folders | Share Space…, Export "<Space>" into Folder | Manage Spaces… |
  Delete Space. Export turns the Space into a folder in another Space. Appearance shows while Option is held.
- Right-clicking a page gives Arc's menus instead of Chromium's: the page's (Back, Forward, Reload | Save As…, Print…,
  Cast…, Translate | View Page Source, Inspect), a link's (Open Link in New Tab, New Window, Split View, Little Arc,
  Incognito Window | Save Link As…, Copy Link Address), an image's (Open Image in New Tab, Save Image As…, Capture Image…,
  Copy Image, Copy Image Address, Search Google for Image) and selected text's (Look Up, Search, Copy, Print…, Speech).
  Save Link As… and Save Image As… ask where to save; Inspect opens Developer Tools on what was clicked.
- New check LITTLEOPEN: every way Arc opens a Little window works in NotArc (File > New Little Window ⌥⌘N, a typed
  address there, the command bar's New Little Window, links from other apps when Air Traffic Control sends them to a
  Little window, and both Little window settings on by default, as in Arc).
- NotArc's Dock menu is Arc's: New Window, New Incognito Window, and while Little windows are open, Show Little Windows
  and Close Little Windows (closing archives their pages). Check: LITTLEDOCK.
- Tests: the Arc parity part runs as four runs, two side by side on each of two CI Macs (was three on one Mac, which went
  past their 120 s stop on a slow CI Mac): older page and menu checks, History and command bar, menus and split view,
  tabs and Spaces.
- The Space title row behaves as Arc's: at rest only the name; on hover the row tints, a chevron fades in at its start,
  the name slides right and "…" shows. The chevron (and Arc's hidden View > Expand / Collapse Pinned Section) hides
  and shows the Space's pinned tabs, remembered per Space. Check: SPACEHEADER.
- The Space menu's profile item is Arc's "Set Profile": each profile with the Space's own ticked, a line, then New
  Profile… (profiles are renamed in Settings > Profiles, as in Arc). Check PROFILESETS also proves each profile keeps
  its own sign-ins.
- The Space theme editor is laid out as Arc's: a 356 x 506 popover whose dotted pad fills the top with automatic /
  light / dark centred above "Tap to pick a color for this space" and - / + below; Arc's single colours first, with
  arrows that stop at the ends; a thick grey intensity wave (its knob once there's a colour) and a dotted-ring grain
  dial. Check: THEMEEDITOR.
- Change Space Icon opens Arc's picker: a popover under the Space's title with Emoji and Icon tabs and a trash button
  over a 6-column grid; a Space can now have one of Arc's icons (the closest SF Symbols), shown before its name and in
  the Space switcher. Checks: SPACEICON, SPACESLIDE (the Space slide on keys, click and swipe).
- Renaming a Space looks as in Arc: the title row fills with a rounded tint, the caret sits at the start of the name,
  and "Done" sits at the right; the delete confirmation quotes the name ("Delete your “Work” Space?").
- The sidebar's right-click menus are Arc's: a tab's (Copy Link, Share, Change Icon…, Rename…, Mute, Add or Open in
  Split View, Duplicate, Move to, Archive Tab / Tabs Below, or Edit Pinned Page and Remove Pin when pinned), a folder's
  (Share Folder…, New Nested Folder…, Turn "<folder>" into Space, Change Icon…, Rename…, Duplicate, Move to, Delete) and
  several tabs' (Copy Links, Share N Items…, Open in Split View, New Folder with N Items, Archive Tabs...), with no icons.
  Change Icon… puts an emoji on a tab or folder. NotArc's extras show while Option is held.
- The sidebar's + menu is Arc's: New Space, New Folder | New Easel, New Note | New Split, New Tab, with Arc's keys, in
  Arc's panel with a tail at the + (which turns into an x), New Tab selected as it opens, arrows and Return to choose.
  Option still turns New Folder into New Live Folder. New Boost, New Profile and Split View Below stay in the menu bar.
- Check PEEKLINKS: Arc's Peek rules in one place (a Favorite or Pinned tab leaving its site peeks, the same site and
  Today tabs don't, Shift-click peeks from any tab, each setting turns its rule off).
- Spaces as in Arc: Rename Space edits the name in place in the sidebar title (Return keeps it, Escape puts it back);
  Delete Space asks in Arc's words ("Delete your Work Space?" / "This will archive all the tabs and folders inside
  it."); Space icons in the switcher drag sideways to reorder the Spaces. Checks: SPACEEDIT, SPACEREORDER.
- Arc's last drags: a sidebar tab dropped outside every window opens it in a new window (same size, cascaded), as
  Move to New Window does; split panes sit 10 pt apart (was 6), the gap being the divider, as in Arc. Checks: TABOUT,
  SPLITGAP, and FILEONPAGE (a Finder file over the page goes to the page itself, which opens it in the tab).
- Arc's Favorites and split drags: a tab held over Favorites turns into a lifted tile the size of its spot (and a
  Favorite held over the list turns back into a row); two Favorites are 102 x 47 with Arc's 8 pt gap (was 9). A tab
  held over the page now shrinks the page to its half and shows Arc's drop pane with a black card holding the tab's
  icon and title, instead of a tinted overlay. New checks: FAVINTO, SPLITPREVIEW.
- More of Arc's dragging: a link dragged from a page onto the sidebar opens as a tab at the drop line, named from the
  link (a Finder file adds nothing there); several selected rows lift as a stack with a red count badge and land
  together, in order; a tab held over another Space's icon shows "Name ⌃N", springs the sidebar to that Space after
  half a second and drops at the line there (dropped on the icon, it goes to the top of that Space's Today). Space icon
  tips now read "Name ⌃N". New checks: DRAGLINK, MULTIDRAG, SPACEDROP, SPACEKEYS (Ctrl+1-9, Cmd+Opt+arrows).
- New Space works as in Arc: the sidebar itself becomes "Create a Space" (name with an icon well, Profile, Choose a
  Theme, then Create Space, dimmed until there's a name, and Cancel); it was a sheet over the window. Return creates,
  Esc cancels. New check: NEWSPACEFLOW.
- Auto-archive reads as Arc's: Settings > General "Archive tabs after" with 12 hours (default), 24 hours, 7 days or 30
  days. A 6-hour or Never setting saved before stays as it was. New check: AUTOARCHIVE.
- Dragging tabs in the sidebar matches Arc: a folder row never lights up; on its upper half the tab lands before the
  folder, on its lower half it goes in as the first child, with the drop line at that spot. A tab dragged from Today
  into Pinned is pinned as with Cmd+D (its address becomes the pinned one). New checks: DRAGPIN, DRAGFOLDER.
- Command bar card as in Arc 1.177: 764 pt wide in a 1280 pt window (in proportion when narrower), its top 31% of the
  way down, 12 pt corners, Arc's card colours and dark hairline (with a faint light one inside in dark mode), and the
  window behind is no longer dimmed (Arc doesn't); a click outside still closes it (SELFTEST-CMDLOOK).
- Command bar results as in Arc 1.177: a strong match (an open tab whose address starts with what you typed, or an
  action like Add Split View) comes first and selected, then what you typed, then tabs, Spaces and actions, then
  history, with the engine's suggestions last; five rows at most; actions that can't run right now are left out.
  Rows are 13 pt semibold titles on their own (only history adds "— address"), "Switch to Tab" (or the other Space's
  name) on every tab, a shortcut chip on actions, a globe or split picture as the icon, Arc's lighter selected pill
  (#8f94ff / #4148d7) with a white arrow square, 9 pt in from the card's sides (SELFTEST-CMDORDER, CMDROWS, CMDSEARCH).
- Command bar field as in Arc 1.177: 18 pt medium text, a black magnifier (a globe once it holds an address) where
  Arc puts it, Arc's darker placeholder grey, inline completion of an open tab's or visited site's address ("exam" fills
  in "ple.org", selected; Backspace takes it away), and Arc's (i) button, whose footer says "We talk to your search
  engine to help us suggest results." with Search Settings… and Dismiss (SELFTEST-CMDFIELD).

## 0.30.17
- The window drags as Arc's does (recorded in Arc 1.177): from the sidebar's top, the empty sidebar below the last
  tab and the strip above the page; never from inside the page, the margin beside or below it, or a button. New check:
  WINDOWDRAG.
- Tests: the checks that failed only on GitHub's small Macs are stable (UNDO, DOWNLOADS, DOWNLOADLOOK, PINNED,
  PASSWORDS, AUTOFILL, MEDIAREPEAT, EXTPOPUP, OPEN, EMOJI): each was a race with other checks showing their own tabs
  or sharing one undo group, not a NotArc bug.
- Tests: the Arc parity part runs as two runs side by side (parity1, parity2; about 45 s each here, was 85 s as one), in
  its own CI job (Arc parity), so it stays under its 120 s stop and parts 1-4 keep their 3-core CI Macs to themselves; SITESETTINGS and HISTORYLOGO no longer flake on a slow Mac.
- New check: NEWTABKEYS (Cmd+T brings up the big command bar over the page and makes no tab until an address is
  chosen; Esc leaves none behind; Return makes one, at the top of Today).
- New checks: FINDKEYS (find in page by Arc's keys: Cmd+F, the match count, Cmd+G and Shift+Cmd+G stepping and
  wrapping, No matches, Esc closes; Use Selection to Find has no key, as in Arc) and KEYASSIGN's saved step (a key
  given in Settings > Shortcuts comes back after a relaunch).
- A key given in Settings > Shortcuts to Arc's keyless commands (Clear Cookies and Refresh, Reset all tabs in this
  Space, Duplicate, Rename Current Item) now does that command; checked by the new KEYASSIGN check.
- Arc's hidden tab keys: Ctrl+Shift+Tab opens the tab switcher from its far end, Ctrl+Cmd+Left / Right cycle back
  and forth through the tabs visited, and Tabs has Arc's hidden Duplicate and Rename Current Item (give them a key in
  Settings > Shortcuts). New checks: TABKEYS, NAVKEYS (Back, Forward, Refresh, Force Refresh, Stop by their keys).
- Spaces > Manage Spaces…, as in Arc's Space Manager: every Space side by side over the window with its Pinned and
  Today tabs and folders. Drag a Space's handle to reorder Spaces, drag a tab or folder into another Space or another
  place, click a Space's name to go there. Every one of Arc's 123 menu commands is now built. New check: SPACEMANAGER.
- Help > Restore Data, as in Arc: NotArc keeps a dated copy of the sidebar each day (the newest 20, like Arc's
  StorableSidebar copies) and lists them with their Spaces and tabs. Restore puts the chosen one back at a relaunch;
  the sidebar it replaces is kept as a copy. 122 of Arc's 123 menu commands. New check: RESTOREDATA.
- View > Exit (Esc), as in Arc: Esc closes a Peek, takes a page out of its own full screen, or leaves focus mode.
  With none of them, or while typing in a field, Esc goes to the page as before. The Services menu is back in the
  NotArc menu (it was dropped while empty at launch). 121 of Arc's 123 menu commands. New check: EXITCMD.
- History reads as Arc's: its menu says "NotArc history" (Arc's says "Arc history", stock Chromium "Chromium
  history") beside NotArc's mark instead of Chromium's logo, and Arc's own addresses work: arc://history (and any
  arc:// page) opens Chromium's page underneath. Delete browsing data opens in a NotArc tab; it opened a bare Chromium
  window. New checks: HISTORYARC (search, Cmd-click and middle-click to a new tab, click, Remove from history),
  HISTORYSELECT (select and delete rows, Delete browsing data), HISTORYLOGO.
- Command bar parity checks: CMDBARURL (Cmd+L opens the bar on the pill with the tab's address, all selected, as
  in Arc) and CMDACTIONS (every menu bar command, 222 of them, comes up by name in the bar).
- History's tab reads as Arc's: the sidebar pill says arc://history/ (it said "history") and the tab has History's
  blue clock (it had a grey globe). The command bar shows arc:// addresses for Chromium's pages. New check: HISTORYLOOK.
- In dark mode, Chromium's pages (History) show NotArc's marigold mark in the header, as Arc shows its own (it was
  Chromium's white logo). HISTORYLOGO checks it.
- Downloads have Arc's right-click menu, in Arc's order and words: Open <file>, Copy <file>, Show in Finder, then
  Hide from NotArc and Move to Trash (Cancel Download while it downloads), in Library > Downloads, the downloads
  tray and the Downloads window. A finished download drags out of the Library as its file. New check: DOWNLOADMENU.
- Close this Split Pane (^Shift-) closes the focused page, as in Arc ("Closes the Split View page that's currently in
  focus"): a Today page goes to the Archive, a pinned one unloads. It used to keep the page as its own tab, which is
  what Separate Page from Split View does. New check: SPLITCLOSE.
- Command bar parity: CMDBARURL also checks that the bar has no copy button, as in Arc, and that Cmd+C there copies the
  selected URL.
- Split view parity check: SPLITDIVIDER (the gap between panes is the divider, with Arc's left-right or up-down
  resize cursor, and a drag moves the boundary, side by side and stacked).
- Split view parity check: SPLITADD (Add Split View is ^Shift= and opens the command bar; the page opens as a pane to
  the right, or below for the horizontal command, and is shown; four panes at most, as in Arc).
- Split view parity check: SPLITFOCUS (Focus Split View Pane 1-4 count panes left to right on screen, pane 4 with
  three panes does nothing, next and previous follow the same order).


## 0.30.16
- The floating video (the one over the sidebar's bottom-left when you leave a tab that plays a video) stays in front
  of the page again. With Chrome-style pages, the next tab's page covered its right side. New check: FLOATABOVE.
- Pinned tabs, as in Arc: a pinned tab that left its pinned page shows a slash between its icon and its name, and a
  click on its icon (“Back to Pinned URL”) takes it back. The row's close button says what it does (“Archive this tab”
  on Today, “Close and Keep Pinned” on Pinned) and Clear says “Clear Today tabs”. New checks: PINNEDAWAY, ROWTIPS.
- Double-click a tab to rename it in its row, as in Arc; the row menu's Rename does the same (no more dialog).
  New check: TABRENAME.
- The command bar has Arc's Close All Folders and Reveal All Folders, for every folder in the Space, nested ones too,
  plus Arc's Duplicate current tab and Rename current item (Arc's other words find them too: "copy current tab",
  "show all folders"). New checks: FOLDERSALL, CMDTABACTIONS.
- Tabs > Reveal Tab in Sidebar opens every folder around the tab, nested ones too, as in Arc. New check: REVEALTAB.
- Dragging a tab in the sidebar looks like Arc: no gap opens and no row moves; a thin line with a small ring marks
  where it will land (lavender in light mode, near white in dark), indented inside folders. New check: DRAGLINE.
- Hovering the Today divider shows Arc's “Tidy” button (tooltip “Organize Today Tabs”) left of Clear while Tidy Tabs
  is on. New check: TODAYTIDY.
- Closing the bottom tab selects the one above it, as in Arc (it jumped to the top). New check: TABBASICS (new tab,
  close, pin, duplicate, archive others / above / below, next / previous, Cmd+1-9).
- The status bubble, as in Arc: pointing at a link shows its address in a small capsule at the page's bottom-left
  (above the page in both page modes), and it goes when the pointer leaves the link. New check: STATUSBUBBLE.
- Toasts ("Copied URL" with Undo) now show above Chrome-style pages too, fade in and out as in Arc and stay centred
  on the page when the window resizes. macOS's Reduce Motion now turns off every NotArc animation it should, and tests
  can force it either way. New checks: TOASTLOOK, REDUCEMOTION.
- Double-clicking the sidebar's empty top line does what macOS's "Double-click a window's title bar to" says (zoom,
  minimise or nothing), as in Arc. New check: SIDEBARDOUBLECLICK.
- The window can't be made smaller than Arc's (470 x 382 pt), and a saved window smaller than that comes back at it.
  New check: WINDOWMINSIZE.
- New check WINDOWDRAGAREAS: where a press drags the window matches Arc's measured map (top strip and sidebar top gaps
  move it; the pill, empty sidebar space, bottom bar, margins and page don't).
- Loading looks like Arc's: a short bar sways above the page card, reload turns into Stop (an X), and the tab keeps
  its icon (no spinner). New check: LOADINGBAR.
- Sidebar widths as in Arc 1.177: new windows open at 228 pt, the edge drags between 164 and 500 pt, dragging well
  past the minimum collapses the sidebar, and a narrow sidebar puts the toggle and reload in a "..." button.
  New check: SIDEBARWIDTH.
- The sidebar's top buttons sit where Arc's do (32 pt, 7 pt from the top) and show Arc's rounded hover square;
  their tooltips name the action and its shortcut ("Go back  ⌘["). New check: NAVBUTTONS.
- Sidebar icons are as dark as Arc's (57% black in light; disabled back / forward 22%).
- The Today header is Arc's: the Pinned/Today line sits 29.5 pt above "+ New Tab" (60 pt header, was 64) and stops
  11 pt short of "Clear" while it shows; Clear is plain 10 pt bold text (no arrow), grey, darker under the pointer;
  "+ New Tab" 14 pt regular from x 45 at 50%; the pointer on the line shows Clear without lighting the New Tab row.
  New check: TODAYHEADER.
- Tab rows are Arc's: 14 pt regular titles (were medium), 212 pt pills that follow the sidebar's width (they kept the
  list's first width and ran under the sidebar's edge after it narrowed), and the cross Arc's 13 pt bold at 57%,
  18.5 pt from the pill's end, with a 22 pt hover square; light pills as Arc 1.177 draws them (selected white 75%,
  hovered black 5%, were white 85% and 50%); pinned rows drawn as Today's, the cross at the same spot on every row.
  New check: TABROW.
- The Space title row placed as Arc 1.177 draws it: 36 pt tall, 11 pt under the Favorites; the name at 50% from Arc's
  spots (alone, and beside the chevron); a Space's icon sits in the chevron's place left of the name instead of inside
  it, and gives way to the chevron under the pointer; the chevron and "..." at Arc's spots in its 57% grey. Tab titles
  start a point further left, as Arc's do. New check: SPACETITLE.
- The Library is Arc's: the sidebar widens to 416 pt with a rail of five tiles (Media, Downloads, Easels & Notes,
  Spaces, Archived Tabs) and the open one's list beside it, searchable ("Search Media..."); no address pill, top
  buttons or bottom row while it's open, and an Exit Library button at the bottom left. It opens on the last tile
  (Media the first time); leaving it puts the sidebar back at its width. New check: LIBRARYRAIL.
- Everything in the sidebar is 8 pt in on both sides, as in Arc (rows, Favorites, cards 212 pt wide at 228): two
  Favorites side by side now split the row evenly.
- The sidebar's bottom row sits where Arc's does: 32 pt buttons 9 pt up, the Library at x 8 and "+" 40 pt in from
  the right, with Arc's icon sizes (Library 15 x 16, "+" 14 pt). New check: BOTTOMBAR.
- Tests: WINDOWDRAG presses the reload button itself; with the sidebar's new top row it pressed the window's close
  button and ended the parity run early. Mine is now WINDOWDRAGAREAS (its own name).
- The address pill matches Arc's: 8 pt in on both sides, the domain in 13 pt medium at Arc's grey, and its hover
  icons drawn like the text, 28 pt apart, with Arc's site control icon (sliders in a square). New check: PILLLOOK.
- Tests: the window and sidebar checks run as their own part, beside the parity part, so it stays inside its time.
- Three more of Arc's menu commands: File > New Profile, Spaces > Change Profile (the Space's profiles, its own
  ticked) and Help > Export Notes (every note, open or archived, as a Markdown file in a new folder). 111 of Arc's
  123 menu commands.
- View > Appearance, as in Arc: websites use Automatic (follows macOS), Light or Dark. Pages switch at once, in every
  profile, and the choice is kept. 108 of Arc's 123 menu commands. New check: VIEWAPPEARANCE.
- A video's full screen no longer also puts the page's own window into a separate full-screen Space of its own
  (Chromium asked for that with Chrome-style pages); only NotArc's window goes full screen, with the page filling it.
- Fixed a crash when the auto-archive timer looked at a tab whose page was closing (no main frame yet).
- Four more of Arc's menu commands: File > Share… (macOS's share menu), Edit > Copy URL as Quote (Ctrl+Shift+Cmd+C:
  a link that opens the page at the selected text), Edit > Find > Use Selection to Find, and View > Separate Page from
  Split View (the page stays open as its own tab). 107 of Arc's 123 commands. New check: MENUCMDS2.
- More of Arc's menu commands: Save Page As (Shift+Cmd+S), Jump to Selection (Cmd+J), Cast, Inspect Elements
  (Opt+Cmd+C), JavaScript Console (Opt+Cmd+J), Allow JavaScript from Apple Events and Open Task Manager. They're
  Chromium's own and need Chrome-style pages; without them the developer commands open Developer Tools. 103 of Arc's
  123 commands are in place. New check: JUMPSELECTION.
- Clicking into a page no longer makes the sidebar lighter (Omar, Dec 15). With Chrome-style pages a page is its own
  small window inside NotArc's, and it counted as another window taking focus. As in Arc, the sidebar now dims only
  when NotArc's window really isn't in front (another app or another window). New check: SIDEBARFOCUS.
- A page's own full screen (a video's full-screen button) now fills the whole screen, as in Arc: NotArc's window goes
  into full screen in its own Space, the sidebar, toolbar and window buttons go and the page fills it edge to edge.
  Esc or the page's button puts everything back; leaving the window's full screen leaves the page's too. Before, the
  video only filled the page card. New check: PAGEFULLSCREEN.
- The menu bar is laid out like Arc's: NotArc, File, Edit, View, Spaces, Tabs, Archive, Extensions, Window and Help,
  with Arc's names and keys (Archive Tab Cmd+W, Close Window Shift+Cmd+W, New Note Ctrl+Shift+N, New Easel
  Ctrl+Shift+E, Capture Shift+Cmd+2, Show/Hide Toolbar Shift+Cmd+D, View History Cmd+Y in Archive). NotArc's own
  commands sit next to the Arc commands they go with; Split View and Format moved into View and Edit as in Arc. A
  shortcut you set yourself follows its command. New check: MENUBAR (103 of Arc's 123 commands so far, all with Arc's
  keys and in Arc's order).
- New menu commands from Arc: Set as Default Browser, Paste and Match Style, Stop Loading, Clear Cache and Refresh,
  View Source, Reveal Tab in Sidebar, Clear Archive (asks first), View Easels & Notes, View Media, View Boosts,
  Release Notes, Reveal NotArc Data and Copy NotArc Info. View Downloads (Shift+Cmd+J) opens Downloads in the
  Library in the sidebar, as in Arc, instead of a separate window. New check: MENUCMDS. The Arc parity checks run as
  their own part of the suite, beside the others.
- History (Cmd+Y, File > Show History) opens as a page in a new Today tab, as in Arc, instead of its own window: it's
  Chromium's own history page (the one Arc shows at arc://history), with Chromium's "By group" view turned off as Arc
  does. Needs Chrome-style pages (Settings); without them History keeps its own window. New check: HISTORYPAGE.
- Test runs report that they're silent (REALPROFILE silent=1).

## 0.30.15
- A page can no longer be dragged out of the window (Omar, Dec 15: pressing and dragging on a GitHub page pulled the
  page loose from NotArc). With Chrome-style pages each page is its own window held over the page card, and it could
  be moved on its own. Now it can't, and if anything moves it, it goes straight back. A press and drag in a page
  selects text as before, and moving NotArc's window by its top bar moves the sidebar and the page together.

## 0.30.14
- The window frame is really see-through now (Omar, Dec 8: 0.30.13 showed no desktop through it). In 0.30.13 the
  sidebar's blur material already hid 80% of the desktop and the Space colour covered 84% of the rest, so about 3%
  reached the screen. The frame now uses a clearer blur and the default dark Space colour covers half of it: about a
  quarter of the desktop shows through the sidebar and around the page (at least a fifth under a full-strength Space
  colour, half in light mode with no colour). A new self-test checks it.

## 0.30.13
- A new window now has Arc's two tones: the empty page card is a lighter, greyer panel inset with rounded corners
  over the Space colour (measured against Omar's own Arc screenshot), in every Space colour.
- The window frame is see-through like Arc's: the desktop shows faintly through the blurred sidebar and frame (the
  Space colour covers 84%, or at most 90% for a themed Space), also when the window isn't in front. Pages stay opaque.
- The bottom bar's Library icon is Arc's archive box with a sparkle, and the Space dots now follow the sidebar's
  width: centred between the Library icon and "+", further apart as the sidebar widens, closer and smaller as it
  narrows (34 pt apart at Arc's default width, as before).

## 0.30.12
- NotArc as your default browser: Settings > General has a "Make NotArc my default browser" button and says which
  app opens links now (it updates when you come back from macOS's own prompt or System Settings). macOS lists NotArc
  under Desktop & Dock > Default web browser; HTML and now XHTML files open in it too.
- A link you click in Mail, Slack, One or any other app opens as a new tab in the front NotArc window, shown, whether
  NotArc was already open or not (no Little window, no extra window, no lost link). Air Traffic Control rules still
  apply; the old "Little window for links from other apps" default, copied from Arc, becomes a tab once.

## 0.30.11
- The open Favorite now looks like it does in your own Arc, measured side by side: the tile is about half white
  (it was too dim) with a light tint of the site's colour, and a solid 2 pt border in a stronger version of that
  colour (YouTube red, Brain.fm lilac). A multi-colour icon like Gmail's drifts gently between its colours instead
  of showing all four, an icon with no colour (GitHub) gets a light grey rim, and the extra inner glow is gone
  (Arc has none).

## 0.30.10
- Favorites show their site's colour, as in Arc. The open Favorite's tile gets a thin border in the colours of its
  icon (YouTube red, Brain.fm purple, Outlook blue; a multi-colour icon like Gmail's runs through its colours around
  the tile), a soft inner glow and a light tint; hovering another Favorite shows a fainter border. The border fades in
  when you open a Favorite and then stays still, like Arc's (no shimmer while idle). The colour comes from the site's
  icon (white, black and grey are skipped); an icon with no colour, like GitHub's, uses the page's own theme colour,
  else a neutral rim. Colours are worked out in the background once per icon and follow the icon when it changes.

## 0.30.9
- Camera and microphone work in Google Meet with Chrome-style pages on. After you allowed them, Meet still said
  "Camera is off" with a warning on the mic and camera buttons ("Camera not found", "Mic not found"): Chrome-style
  pages kept their own copy of your answer, which NotArc never filled in, so the page could open the camera but was
  told there were no devices. NotArc now hands your Allow to the page the way Chrome stores it. An Allow without
  "Remember" ends when you leave the site, like Chrome's "Allow this time". The notarized app is now checked for this
  in both page modes before every release.
- Beyond Identity and other sign-in apps on your Mac work. Their sign-in page talks to the app on your Mac
  (127.0.0.1), and Chrome asks "wants to access other apps and services on this device" for that. NotArc didn't know
  this question and quietly said no, so the sign-in never reached the app. It now asks with a card like any other
  site request (Allow + "Remember for this site").
- Sites that ask for a client certificate from your Keychain get a picker to choose one, like Chrome's (Cancel
  continues without one). With no matching certificate NotArc continues without asking, as Chrome does.
- Not available: passkeys saved in iCloud Keychain / Passwords. macOS only lets browsers that Apple has approved use
  them. Beyond Identity doesn't need them.

## 0.30.8
- Videos play on X, Instagram Reels, Facebook and any site that serves MP4 (H.264 video with AAC sound). X showed
  "The media could not be played" on every video, and Reels and many MP4 links didn't play, because the Chromium
  engine NotArc used left those formats out. NotArc now ships an engine built with them, like Chrome, and decodes
  them in hardware. YouTube already played and still does.
- Not yet: videos that need DRM (Netflix and some paid or protected videos) still don't play.

## 0.30.7
- Favorites can be dragged, as in Arc. Press a Favorite and move it: it lifts off the grid, a dashed empty slot shows
  where it will land, and the other icons slide out of the way as you move. Let go and it stays there; the order is
  saved and comes back after a restart. A short click still just opens the site.
- Drag a tab from the sidebar onto the Favorites to make it a Favorite at that spot (it used to go to the end of the
  grid, and the grid didn't redraw until something else changed). Drag a Favorite out into the tab list to unpin it:
  dropped in Today it's an ordinary tab again, dropped in Pinned it stays pinned. Esc or letting go outside the window
  puts it back.
- A pinned tab dragged into Today is unpinned too (its saved home address is dropped), like Unpin in the menu.

## 0.30.6
- Google Meet's microphone and camera work after one Allow, like Chrome. After you allow the camera and microphone,
  Meet asks again for the microphone alone, then the camera alone; NotArc showed a new card for each, and until you
  answered every one Meet waited ("microphone not found", or the camera never started). Now one Allow covers that
  site in that tab for the visit, including reloads and requests that arrive while the card is open; leaving the site
  ends it. "Remember for this site" still keeps the answer for good.
- Before a site gets the camera or microphone, NotArc asks macOS when macOS hasn't been asked yet (as Chrome does).
  When macOS has it turned off for NotArc, the site is refused and a card says where to turn it on, with a button
  that opens that page of System Settings.
- Settings shows its panes again. Each tab switch left the pane further above the window's visible area, so the window
  looked empty on every tab (and was as tall as the longest pane). Every pane now has the same size and General
  scrolls.

## 0.30.5
- Google Meet's "Use camera and microphone" no longer closes NotArc. Meet's button is Chromium's new camera button
  (`<usermedia>`); after you allow it, Chromium asks again for the same camera when it thinks macOS hasn't been asked
  yet, and saying yes to that second question crashed Chromium. NotArc now never allows the same request twice, and it
  turns Chromium's camera and location buttons off, so Meet and other sites ask through the usual route: NotArc's own
  card, then macOS's camera prompt the first time.
- Screen sharing (Meet's "Present now") is its own question, "share your screen", asked every time. It used to be
  asked as "use your camera", and a site whose camera you had remembered could share your whole screen without asking.
- Release check: the app and each of its five helpers must carry the camera and microphone descriptions and, when
  signed, the hardened runtime with the camera and microphone entitlements (`scripts/check-signing.sh`).

## 0.30.4
- The mini player's two buttons at the top right work again: the one that floats the video brings it back where it
  was, still playing, and the X stops the sound and removes the player. Under the pointer the player grows into two
  rows, and the tab list sat over the top row and took its clicks.
- The sidebar can be resized by dragging its right edge, like Arc (200 to 400 pt; it snaps to Arc's 273 pt near it).
  Each window keeps its own width, and the main window's comes back at the next launch.
- The floating video can be resized by its edges and corners. It keeps the video's shape, stays on screen, keeps its
  size for the next video (200 to 640 pt wide), and its controls fit at every size. Dragging it no longer makes it
  jump down a little each time.
- A hidden sidebar comes back again. Moving the pointer to the window's left edge slides it out over the page (also
  with Chrome-style pages, where it used to stay hidden behind the page), it hides again when you move away, and its
  toggle or Cmd-S pins it back. With the sidebar hidden the page keeps an even margin all round, the window buttons
  hide with the sidebar as in Arc, and each window remembers whether its sidebar is hidden.
- NotArc keeps a small log of site requests (camera, notifications and so on) and its answers, in
  SiteRequests.log next to your tabs, on this Mac only. It closed twice on Nov 13 when Allow was clicked on a request
  from Google Meet; the cause isn't found yet, and the log will show which request it was if it happens again.

## 0.30.3
- A playing video you leave now floats like Arc's: a small window (222 pt wide, rounded corners) over the bottom-left of
  the sidebar that moves with the window and can be dragged, instead of Chromium's big window at the screen's corner.
  Under the pointer it shows Arc's controls: back to the tab, the site, minimize, close, a big play/pause and a
  progress bar you can click to seek.
- Closing or minimizing the floating video keeps the sound playing; the mini player takes over. The mini player shows
  the site's icon (not the video's artwork), and under the pointer it shows what's playing, a button that floats the
  video again and an X that stops the sound. Its speaker sets the tab's volume.
- The mini player and the sound stay when you switch to another Space or profile.

## 0.30.2
- The window's close, minimize and zoom buttons stay in macOS's red, yellow and green with their shading and rims,
  in every window, like Arc's. They turned into flat grey circles whenever a page had focus (with Chrome-style pages)
  or another app was in front. They also no longer jump up out of line with the sidebar after macOS switches between
  light and dark.
- The address bar no longer shows a blue paintbrush after the domain on sites with a Boost on. As in Arc, Boosts are
  in the site controls (and the View menu, the page's right-click menu and the Library).

## 0.30.1
- The page always fills its card. After resizing the window, the white backing under the card kept its old size and
  showed as a white bar above the page (or a white border around it, as on Google's account chooser); it now follows
  the card, and it's see-through in dark mode, so no white can show around a page.
- A page made for a tab that isn't shown (tabs whose Space was still starting at launch, crash restore) starts hidden.
  With Chrome-style pages on, such a page's own window stayed on top of the page you were looking at.
- With the sidebar hidden, Chrome-style pages are square like the card instead of keeping rounded corners.

## 0.30.0
- Clicking the address bar opens Arc's small dropdown right over it (five rows, the site's icon, 13 pt text) instead
  of the big command bar; Cmd+T still opens the big one. A click outside, Esc or switching apps closes it.
- Hovering the address bar shows your extensions first (their own icons, two pinned, the rest under the puzzle),
  then Copy URL and the site controls, as in Arc. Pin and unpin from the puzzle menu or the site controls; clicking a
  pinned icon opens it right under it.
- Import Everything from Arc now turns on Chrome-style pages when it copies extensions, so they actually load (after a
  relaunch), and brings Arc's pinned extensions along.
- The command bar card is see-through like Arc's, with Arc's smaller corners.
- Site controls open from the address bar's controls button and list your extensions with a pin button each; the
  footer has Clear Cookies, Clear Cache and a menu with the rest.
- Self-tests no longer pick up your own Chrome-style pages setting (with it on, every test run crashed at the Web
  Store check).

## 0.29.0
- Dialogs are Arc-style cards over the dimmed window, with Arc's blue, red and neutral buttons.
- Settings has Arc's panes (General, Profiles, Max, Links, Shortcuts, Icon, Advanced) with grouped cards and switches;
  keyboard shortcuts moved into Settings > Shortcuts, and the Icon pane is a list with a preview of each icon.
- Edit Theme opens Arc's theme picker: light, dark or automatic, a colour pad with up to three colour dots for a
  gradient, intensity and grain, and pages of preset colours. Changes show at once.
- Theme colours are shaded for dark and light mode so the sidebar text stays readable.
- New Space is one card: icon, name, profile and theme.
- Switching Spaces pages the sidebar with a little spring and cross-fades the window colour; Cmd+S slides the sidebar
  out and in while the page grows and shrinks. Nothing moves with Reduce Motion.
- New tabs grow into the sidebar, closed tabs shrink away, and Clear sends tabs flying to the Library button.
- Dragging a tab lifts it with a shadow, the list opens a gap where it will land, and folders light up under it.
- A brand-new install starts with a welcome and a short tour, then offers to bring everything over from Arc or
  another browser.
- Self-tests can no longer change your real NotArc settings or files: they refuse to run without a throwaway home and
  check at the end that nothing of yours changed.

## 0.28.0
- Command bar: the empty bar shows your recent tabs and a few actions before top sites; Tab completes the selected
  row; a site's name then Tab starts Site Search ("Search Wikipedia" capsule); Shift+Return opens a Little Window
  and Cmd+Return a background tab.
- Site requests (camera, microphone, notifications, opening apps) drop down from the address pill as a small card
  instead of a window sheet.
- Easels: the floating tool bar gains Add Image and Capture buttons; the canvas shows no scrollbar track.
- Notes: the format bar floats over the top of the note, and an empty note shows a large grey "Untitled".
- Capture: a hint capsule at the top while you pick an area, a rounded outline with the size, and a result card with
  the picture and Copy, Show and Easel instead of a toast.
- The Library button opens Arc's Library in the sidebar: your Spaces, then Archive, Downloads, Media, Easels, Notes
  and Boosts, each opened in place with its own search. File > Show Archive still goes straight to Archive.
- Downloads are cards with a progress bar; a new download flies into the Library button and a small tray of recent
  downloads opens beside it.
- Sidebar right-click menus show an icon on every row; pinned-URL actions are under "Edit Pinned Page", and split
  rows can flip their layout or separate all their tabs.
- The site button opens Arc's site control center: round actions (copy, share, capture, full-page capture, new
  Boost), the site's Boost, and permission rows with icons and their current answer. It follows the Space's light or
  dark look.
- The sidebar's + menu has an icon on every row and Arc's items in Arc's order, including New Split View, New Boost
  and New Profile.
- The Ctrl+Tab switcher is a dark panel of page pictures with soft shadows, each with its site's icon and title; the
  chosen one sits on a light plate.
- Hover cards show the page's picture edge to edge on top, then the title and the site.

## 0.27.0
- Updates found by the daily check download quietly; a card at the bottom of the sidebar then offers Restart (as in
  Arc) instead of a dialog. Check for Updates in the menu still asks first.
- The next-meeting bar uses the same Arc-style card with a Join capsule.
- A crashed page shows one centred drawing and a single line with Reload as a link, in light and dark.
- A tab playing sound keeps its site icon and shows a speaker button at the right of its row; click it to mute.
- Folders use Arc's open and closed folder icons (open ones in the Space's colour) with bold names and no chevron.
- Little Windows are framed in the Space's colour with the page as a rounded card, the site's name and an "Open in"
  capsule on top.
- Cmd+L (or a click on the address) opens the command bar in place over the address pill, as in Arc; Cmd+T keeps the
  big centred bar.
- Peek is Arc's floating card over the dimmed page, with no title bar and round Open as Tab and close buttons.
- The find bar is a rounded floating bar at the page's top-right with up / down arrows and a close button.
- Toasts are dark capsules with an icon and a blue text action.
- With the sidebar hidden, moving the pointer to the window's left edge slides it in as a floating panel over the
  page, as in Arc; moving away hides it again.
- Loading tabs show a spinner in place of their icon, and a soft glow in the Space's colour runs along the top of
  the page while it loads.
- Split views show in the sidebar as Arc draws them: each pane's icon and title side by side with a thin slash, the
  pane on screen brighter.
- Hovering the Today divider shows "Clear", which archives Today's tabs.
- The sidebar dims its text and icons while the window isn't the active one.
- Measured against Omar's own Arc screenshot to the pixel: the mini player is Arc's 32 pt bar (site icon, back,
  play/pause, forward, speaker, no text; hover the icon for what's playing), long tab titles end in "..." as in Arc
  1.169, the address pill shows its site buttons only while the pointer is over it, back / forward dim when there's
  nowhere to go, the Space dots are filled (the current one brighter), and the sidebar icons use Arc's brightness.
- The sidebar never shows a scrollbar track, even with a mouse plugged in or "Show scroll bars: Always" set in macOS;
  a thin scroller appears only while you scroll a long list, as in Arc. Tab rows now reach their full width, so the
  selected row's right corners are rounded.
- Tab rows show a close button on the row under the pointer. Closing a row that isn't shown leaves the shown tab
  alone.
- Archive opens inside the sidebar, as in Arc, instead of a separate table window: a search field and your
  archived tabs grouped by day (Today, Yesterday, weekdays, Last Week, then months), each a normal tab row with the
  time it was archived. Click one to bring it back; Back, Esc or picking a Space closes it.
- The command bar is Arc's big centred bar: an opaque card about two thirds of the window wide, a quarter of the way
  down, over the whole window dimmed in the Space's colour. A 20 pt input with a search icon, 50 pt rows with each
  site's own icon, the selected row filled with the Space's colour (Arc blue on the default theme), "Switch to Tab"
  with an arrow on open tabs, and what Return will do on the selected row. Clicking outside closes it.

## 0.26.1
- The Dock shows NotArc's own icon (the gold "¬" on indigo, the same one Finder shows) instead of a colourway from
  the icon picker. It's now the first choice in Settings > Appearance and the default; a colourway saved by an older
  version is cleared once, and anything you pick after that is kept.
- Import Everything from Arc now brings your logins over every time you run it: it copies each Space profile's Arc
  cookies again (Arc's newest sessions win), with their expiry, domain, path, Secure, HttpOnly and SameSite kept,
  and tells you how many came over. Before, logins were copied only once, the first time each Space opened, so
  sessions Arc renewed later never reached NotArc. It also reads Arc's key once for passwords and cookies, and when
  something can't come over (macOS said no to Arc's key, NotArc's own vault is locked, a profile has no Arc files)
  it says so in plain words instead of showing 0.
- The "Bring everything over from Arc?" offer shows at launch whenever Arc's data is there and you haven't imported
  or chosen Not Now yet. Older test and development launches could mark it as offered without it ever showing.
  The button is also in Settings > Profiles.

## 0.26.0
- NotArc is now signed with an Apple Developer ID and notarized by Apple, so macOS opens the download without asking
  you to allow it in System Settings. The first launch after updating, macOS may ask once more for the Keychain item
  NotArc keeps your cookies and passwords locked with, and for permissions you gave before (Calendar,
  notifications): click **Always Allow** / **Allow**.
- Chrome extensions: an extension's popup opens in a bubble under the puzzle-piece button in the address pill,
  sized to the popup, instead of in a tab; Esc or a click outside closes it. After installing, updating, removing or
  turning an extension on or off, a toast offers Relaunch Now (extensions load when NotArc starts, and your tabs come
  back). Installing or importing extensions turns on Chrome-style pages, which extensions need.
- NotArc has its own app icon: a marigold ¬ on indigo night (source files in assets/brand).

## 0.25.0
- Tab thumbnails: sidebar hover cards show a small picture of the page as it last looked, and holding Ctrl+Tab
  opens a switcher of your recent tabs with their pictures (Tab or Shift+Tab to move, let go of Ctrl to switch, Esc
  to cancel). Pictures stay in memory only and need macOS 14.4 or later.
- Notes look like Arc's: the first line is a large title, text sits in a centred reading column, and a format bar
  offers paragraph styles (Body, Heading 1-3), bold, italic, underline, strikethrough, bulleted and numbered lists,
  checklists and links (also in the Format menu). It follows the Space's light or dark look.
- Notes in split view: Split View > New Note in Split View opens a note beside the page, and Add Split from a note
  opens a page beside it. Open in Split View on a note moves that note into the split.
- File > Export Note as Markdown... saves the note as a .md file; Copy Note as Markdown copies it.
- Live Folders: + menu > New Live Folder > GitHub: My Pull Requests shows your open pull requests and the ones waiting
  for your review, using the Space's own github.com sign-in (no token). YouTube Channel... follows a channel by its
  address or @handle. New entries come in unread (a dot on the tab, a count on the folder) until you open them.
- Boost editor redesigned after Arc's: a compact card with a colour wheel (drag for hue and how colourful, with an
  Intensity slider), font tiles, text size, text case (now also Title Case), Zap and Code. Dragging the wheel
  previews on the page as you go and saves when you let go.
- Settings has panes like Arc's: General, Profiles (every profile with its Spaces; new and rename), Appearance (Light,
  Dark or Automatic for Spaces, and the app icon), Links and Advanced (Chrome-style pages, Developer Mode, Clear
  Browsing Data, Reset All Settings).
- App icon: pick one of six NotArc icons in Settings > Appearance. It shows in the Dock while NotArc is open.
- Developer Mode, per site as in Arc: on by itself for localhost, 127.0.0.1 and .local sites, and for any site from
  View > Turn On Developer Mode for This Site or Site Settings. The sidebar shows the full address with its port, the
  tab is never auto-archived, and Developer Tools is one click away in the address pill. View > Reset Developer Mode
  Sites forgets the sites you turned on.
- Max, NotArc's take on Arc Max, runs on your Mac with Apple's built-in model (macOS 26 with Apple Intelligence on):
  View > Ask on Page... (Cmd+Shift+A) answers questions from the page, View > Summarize Page, Shift + point at a link
  for a short preview of it, Tabs > Tidy Today Tabs sorts Today's tabs into topic folders (Undo puts them back), and
  tidy tab titles come from the model. Without Apple Intelligence each falls back to a non-AI version (best-matching
  sentences, key sentences, folders by site, the built-in title rules). The command bar offers "Ask ChatGPT" for questions (opens chatgpt.com
  with your own sign-in), and Edit > Copy Page as Markdown copies any page as Markdown. Settings > Max has the
  switches. Nothing goes to a NotArc server.
- Passwords and autofill: NotArc offers to save a password when you sign in (Save, Never for This Site, or Update
  when it changed), and clicking into a login, address or card field shows your saved entries to fill in. Edit >
  AutoFill > Fill Password (Cmd+\\) fills the page's login. NotArc > Passwords... lists them, with Add, and Show and
  Copy behind Touch ID or your Mac's password. Everything is stored encrypted on your Mac.
- File > Import Everything from Arc now brings your saved passwords, addresses and cards too, and File > Import
  Passwords... brings them from Chrome, Brave, Edge, Vivaldi, Chromium or a passwords CSV file (Safari: export from
  Apple's Passwords app first).
- Chrome extensions (with Chrome-style pages on): a puzzle-piece button in the sidebar's address pill lists your
  extensions, with Open (its popup page, in a tab), Options, Turn Off/On, Update and Remove, plus Install
  Extension..., Chrome Web Store and Manage Extensions (chrome://extensions). File > Install Extension... takes a
  Chrome Web Store link or extension ID, downloads it from the Web Store and checks its signature before installing.
  Changes take effect when NotArc relaunches (one click; your tabs come back). Settings has a new "Use Chrome-style
  pages" switch, still off by default. Installing asks the Chrome Web Store (Google) for the extension's package.
- Ad blocking: Manage Ad Blockers... (Settings and Site Settings) lets you subscribe to filter lists such as
  EasyList and EasyPrivacy (downloaded only when you turn them on, refreshed daily or with Update Now) or any list by
  address. Lists block ad and tracker requests and hide ad elements on pages. The built-in list can be turned off, and
  the sites where blocking is off are listed with a Remove button.
- Easels: draw arrows, rectangles, ellipses and freehand pen strokes in eight colours (tool bar over the canvas, or
  V/T/A/R/O/P; Esc goes back to Select); drag the corner handles to resize anything (captures keep their shape).
  File > Capture Area to Easel and Capture Full Page to Easel. File > Add Live Clip to Easel: drag over part of a page
  and the clip keeps the address and that area; it refreshes when you open the easel (if older than a minute) and from
  File > Refresh Live Clips.

## 0.24.0
- Favorites: Move to > Favorites for any tab, and Remove from Favorites / Move to Pinned on a Favorite (also from the
  File menu and the command bar).
- Tidy tab titles: pinning a tab gives it a short, clean name ("Pull requests" instead of "Pull requests · GitHub"),
  on your Mac, with Undo. Tab menu: Tidy Title / Use Page Title. Settings checkbox to turn it off.
- Fixed: a renamed tab went back to the page's title when the page changed it or after a restart.
- Light mode: the page card has a hairline edge and a soft shadow, as in Arc.
- Space themes: a Grain slider in Edit Theme Color.
- Two-finger swipe over the sidebar switches Spaces.
- Next meeting: turn on View > Show Next Meeting from Calendar (or the Settings checkbox) and the sidebar shows your
  next meeting from the Mac's Calendar 10 minutes before it starts, with Join for Zoom, Meet, Teams and Webex links.
- Favorite previews: hover a Gmail Favorite for your newest unread email, or a calendar Favorite for today's events.
- Web notifications from sites you allowed now show in Notification Center; clicking one opens its tab.
- Split view: drag a tab from the sidebar onto the page to split on that side; Maximize Pane (Cmd+Shift+Return).
- Little Windows: Cmd+Option+N opens one from any app; Cmd+Option+click a link or a sidebar tab opens it in one;
  File > Show / Close Little Windows. Both keys can be turned off in Settings.
- A page in another language offers a one-tap Translate (Settings to turn it off).
- Right-click menus: images (open, save, copy, copy address), selected text (search) and the page itself (copy URL,
  Markdown, Capture, Translate, Boost).
- File > Peek Email from This Site: finds the newest email the site just sent you in Gmail (in this Space's Gmail
  sign-in), copies the sign-in code or opens the email in a Peek.
- The parity checklist is up to date with 0.23.0, with an Out of scope section and docs/decisions.md for every
  scope call.

## 0.23.0
- File > Import History...: brings your browsing history from Chrome, Brave, Edge, Vivaldi, Chromium, Firefox or Safari
  (Safari needs Full Disk Access for NotArc) into History
  and the command bar. The other browser isn't changed; importing twice adds nothing twice.

## 0.22.0
- Sound effects: Capture plays a shutter sound (Settings > Play sound effects). Reordering tabs in the sidebar gives a
  trackpad tick (Settings > Haptic feedback when reordering tabs). Both on by default.
- Block ads & trackers (Settings, off by default): stops pages loading ads and trackers from well-known ad and tracking
  services. Site Settings has a per-site switch to turn it off for one site.

## 0.21.0
- Translate Page (View menu): opens the page through Google's web translator into your macOS language; Show Original
  goes back. Nothing is sent to Google unless you choose it.
- Split view: Focus Previous Pane (Ctrl+Shift+[) next to Focus Next Pane, both wrapping around. Share Split View copies
  every pane's address; pasting two to four addresses into the command bar opens them as one split.
- Multiple windows: Chrome-style pages (Settings, off by default) also move between windows without reloading.

## 0.20.0
- Multiple windows: File > New Window (Cmd+N) opens a window on your current Space. Every window shares the same sidebar
  (Spaces, pinned, Today) and stays signed in; each has its own Space and tab. Move to New Window and Move to Main Window
  (tab menu, and a button in other windows' Today header) move the page without reloading it. Windows open when you
  quit come back next launch; a window you close keeps its tabs in the sidebar.

## 0.19.0
- Default browser: Settings shows which app opens your links and has a Make NotArc Default Browser button (macOS confirms). On first launch NotArc asks once, after the Arc import question.
- Search suggestions: the command bar lists up to three suggestions from your search engine under Go (Google, DuckDuckGo, Bing, Ecosia or Kagi). Not sent for typed addresses or from Incognito, no cookies sent; Settings checkbox, on by default.

## 0.18.0
- Automatic picture-in-picture: a video playing in the tab you leave pops out into a floating window and goes back when you return (Settings > Links checkbox, on by default). The sidebar media bar stays the mini player.
- Self-tests: the end-of-run snapshot waits for the last page checks to finish.
- Capture (File > Capture): Capture Area (Shift+Cmd+3, drag a box), Capture Visible Page, Capture Full Page and Capture in Portrait Mode (on a padded background in the Space's colour). Each capture is copied and saved to Downloads, with Add to Easel offered.
- Call controls: when a page uses your camera or microphone, the sidebar bar shows mute and camera-off buttons (red when off) that work from any Space; the bar returns to normal when the call ends.

## 0.17.0
- AppleScript: scripts can list windows, Spaces and tabs, read a tab's title, URL and loading state, open, select, close, reload and navigate tabs, run JavaScript in a tab, and switch Spaces. The terms match Arc's, so most Arc scripts work after changing the app name.
- Fixed: the app's Info.plist had an empty executable name and bundle name.
- Keyboard Shortcuts (NotArc menu > Keyboard Shortcuts...): change, remove or reset the shortcut of any menu command. A combination already in use moves to the new command. Saved and applied at launch.

## 0.16.0
- File > Import Bookmarks...: bookmarks from Chrome, Brave, Edge, Vivaldi or Chromium (each profile listed), or a bookmarks HTML file exported from Safari or Firefox, land as a folder in the current Space's Pinned tabs.
- Incognito windows (File > New Incognito Window, Cmd+Shift+N): dark, with their own in-memory profile shared by open Incognito windows and wiped when the last one closes. Nothing goes to History, the Archive or disk, and you stay signed out of your Spaces' accounts.
- Air Traffic Control editor (Settings > Links > Air Traffic Control...): add, change and remove link rules, pick the Space or Little Window, and set where everything else goes. It replaces the "Links from other apps open in a Little Window" checkbox.
- Air Traffic Control: links opened from other apps follow your Arc link rules (by URL or by the app they came from) into the right Space or a Little Window. Your rules come over from Arc on first launch.
- Two-finger swipe on the trackpad goes back or forward, with an arrow at the page edge, following the macOS "Swipe between pages" setting.
- Unread badges on Favorites: a red count on the tile when the site puts one in its title (Gmail, Slack, LinkedIn, X, Outlook). Right-click a Favorite > Show Unread Badge turns it off for that tab.

## 0.15.0
- One button for Arc: the first time NotArc opens it offers "Bring everything over from Arc?" (also File > Import Everything from Arc...), adding history and extensions on top of the Spaces, tabs and logins that already come over.
- File > Import Extensions from Arc copies your Spaces' Arc extensions into NotArc (newest version, same IDs); they load with Chrome-style pages. Old Manifest V2 extensions such as uBlock Origin are skipped, with uBlock Origin Lite suggested.
- Groundwork for Chrome extensions, password filling and autofill: pages can run in Chromium's full Chrome mode (off by default; `defaults write io.github.donnadieu.notarc chromePages -bool YES` to try it).
- File > Import History from Arc brings each Space's Arc history (newest 20,000 visits) into History (Cmd+Y), tagged with its Space. Running it again adds nothing twice.
- The sidebar now looks like Arc's: the default indigo background, Favorites as icon tiles, real site icons on every tab, the Space name above a "+ New Tab" row, Arc's row spacing and text colours, and window buttons lined up with the sidebar icons.
- Profiles: the Space menu (right-click the Space name, or "...") > Profile moves a Space to another profile, with its own logins and Favorites, or makes and renames profiles. Your Arc profile names come over on first launch.
- Logins now survive quitting and reopening NotArc, including sites that sign you in only for the session.
- Live Folders: the + menu > New Live Folder... makes a folder that fills itself from an RSS or Atom feed, or from a
  GitHub repository's open pull requests (or issues, with /issues). It refreshes every 15 minutes (or Refresh Live
  Folder); tabs you've opened stay put, and Remove from Live Folder keeps an entry from coming back.
- Easels: File > New Easel or the + menu adds a canvas to Today. File > Capture to Easel (Cmd+Shift+2) drops a
  picture of the page you're on into your latest easel, linked back to the page (double-click it to open). Double-click
  the canvas to add text; drag things around; Delete removes them. Easels are saved on your Mac and archive like tabs.

## 0.14.0
- Notes: File > New Note (Cmd+Ctrl+N) or the + menu adds a rich-text note to the top of Today. It is named from
  its first line, saved on your Mac as you type, and archived when closed like a tab. Format menu: bold, italic,
  underline, size, fonts and lists.
- Boosts: a Boost button in the address pill (filled and tinted when the site has a Boost on); Option-click while
  zapping hides every element like it; Shuffle picks a random colour and font.

## 0.13.0
- Boosts: customise any site (View > Boost This Site..., Cmd+Opt+B): tint its colours, change the font, text size
  and case, zap elements you don't want (View > Zap Element), and add your own CSS and JavaScript. Boosts are saved
  on your Mac and apply to the site and its subdomains every time a page loads; turn one off from the View menu.
- Light and dark: each Space can follow macOS or be set to Light or Dark (Space menu > Appearance), and the
  sidebar, rows, pills and command bar switch to Arc's light or dark colours with it.
- Arc motion: the sidebar slides sideways when you switch Spaces (from the right for the next Space, from the left
  for the previous one), and the page card pops in when you change tabs. Both turn off with Reduce Motion.
- Arc-style command bar: a rounded translucent card, Arc's text colours, the selected suggestion as an Arc-blue
  pill, an icon for each kind of suggestion, and a hairline under the field.

## 0.12.0
- Arc's window look: no title bar, the page sits in a rounded card inset on the Space colour, and the Space theme
  colours the whole window frame. The sidebar is 273 pt wide, as in Arc. Hiding the sidebar or Focus Mode shows
  the page edge to edge.
- Arc's sidebar top: sidebar toggle, back, forward and reload beside the window buttons, and a 36 pt address pill
  showing the site, with Copy URL and Site Settings buttons. Click the pill to open the command bar.
- Arc-style sidebar rows: 36 pt rounded pills with Arc's selected, hover and multi-select colours (and a soft
  shadow on the selected tab in light mode); Pinned and Today headers are plain labels and tabs under them aren't
  indented.
- Arc's bottom bar: Archive at the left, one icon per Space (its emoji, or a dot) to switch Spaces, and a "+"
  menu for New Tab, New Folder and New Space. Hidden with only one Space, as in Arc.
- Arc's Space title row replaces the Space drop-down: the Space's icon and name (double-click to rename) and a
  "..." menu with Rename, Edit Theme Color, Change Space Icon, New Space and Delete Space.
- Folders open and close with a single click and show a chevron instead of the macOS triangle; rows darken while
  pressed; a hairline separates Pinned from Today, as in Arc.
- New "Look and feel" section on the parity checklist.
- The self-test runs hidden and never takes focus.

## 0.11.0
- Site prompts: NotArc asks before a site uses your camera, microphone, location, notifications, clipboard and more,
  with "Remember for this site". Links that open other apps (email, Zoom, ...) ask "Open <App>?" first.
- Site Settings (View > Site Settings..., Cmd+Shift+I): connection security, Ask/Allow/Block per permission, Clear
  Cookies and Refresh, Reset Permissions.
- PDFs open in the built-in viewer, now covered by the self-test.

## 0.10.0
- Command bar suggestions: open and pinned tabs in any Space, Spaces, history, menu commands and top sites; picks rank
  higher next time.
- Toolbar mode (View > Show Toolbar, Cmd+Shift+S) with the full editable address; View > Hide Space Header.
- Undo after closing a Peek (toast, Cmd+Z, File > Reopen Closed Peek).
- Little Window: Move to Space menu.

## 0.9.0
- Crashed tabs show a Reload view; frozen pages get a Page Unresponsive sheet (Wait or Exit Page).
- Session restore: each Space reopens on its last tab; after a crash or force-quit, open tabs are reloaded.
- Sidebar multi-select with bulk actions; New Nested Folder.

## 0.8.0
- Space themes (colour or gradient, presets, intensity) and Space emoji icons.
- Hover cards on sidebar tabs.
- Media controls: speaker icon, sidebar media bar, Mute Tab (Cmd+Shift+M).

## 0.7.0
- Clear Browsing Data (Cmd+Shift+Delete) and Clear Cookies and Refresh.
- Copy Clean Link; duplicate folders; Undo Close Tab (Cmd+Z).

## 0.6.0
- Downloads window (Cmd+Shift+J) and download folder setting.
- Pinned tabs remember their address (reset, replace, Close and Keep Pinned).
- Paste and Go, Print, Ctrl+Tab, Cmd+9; full screen and Focus Mode.

## 0.5.0
- Automatic updates from GitHub Releases, SHA-256 verified, with Install and Relaunch.

## 0.4.0
- Settings window (auto-archive, search engine, Peek and Little Window options).
- Right-click menus for sidebar items and links; History (Cmd+Y).

## 0.3.0
- Split view as one sidebar item, panes on any side, draggable dividers, saved across restarts.
- Arc's keyboard shortcuts; Shift-click Peek; create, rename, delete and reorder Spaces.

## 0.2.0
- Split view (up to 4 panes), Little Window, Peek.
- Back/forward, reload, zoom, find in page, DevTools, Copy URL.

## 0.1.0
- First preview: sidebar with Spaces, Favorites, Pinned and Today; separate logins per Space; folders, drag and drop,
  pin/unpin; command bar; auto-archive and Archive; import from Arc.
