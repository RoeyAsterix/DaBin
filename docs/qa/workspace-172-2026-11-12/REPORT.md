# DaBin 0.4.107 (172) · Workspace changes

Tested on November 12, 2026 on an Apple Silicon Mac with two attached displays. The native fixtures used fictional archives. The first runs took place while the desktop was locked. The follow-up used the unlocked Mac for foreground keyboard and pointer tests.

## Verified behavior

| Area | Release behavior | Verification |
| --- | --- | --- |
| Calendar | Captions, Projects, Search, task planning and reminders share the same month navigation and date styling. Task dates remain keyboard editable. Picking a different deadline day preserves the local time. | The six-suite [integrated Release run](integrated-release.json) passed 930 checks across calendar selection, date search, project state, planning, reminder editing and draft recovery. See the native captures in [light](calendar/calendar-daily-light.png) and [dark](calendar/calendar-selected-dark.png) appearance. |
| Task focus | The duration and start/pause control sits between Copy and More. Show original remains beside Copy when available. | Unlocking the desktop exposed a lost timer draft on resize. The header now reflows one timer control. A pointer-opened editor retained the same field and unsaved hours and minutes through 380 → 760 → 260 → 380 points. Save, Cancel and action order passed in the [final redesign and task suites](unlocked/redesign-final.json). [Before](unlocked/duration-before-fix.log) · [After](unlocked/duration-after-fix.log) |
| Task comments | Choosing Add comment from a task card gives the editor the caret as soon as it appears. Return adds a line. Command-Return and Post save the reply below the description. | Reproduced the lost caret on 171. Four Release suites passed 313 checks, including one suite shared with the integrated run. Forty sequential replies at widths of 400 and 1,000 points survived double submissions and individual disk reloads, in order. [Before-and-after evidence](comments/README.md) |
| Window dimensions | Settings → Appearance → Workspace size accepts width and height in points. Use current size as default saves a manually resized window. Reset restores the previous last-used sizing behavior. | Passed 124 native resize and move checks across two displays and 10 focused settings checks, including invalid inputs, reopening, relaunch and screen bounds. [Receipts and screenshot](dimensions/verification.json) |
| Project cards | A single click in extended Projects previews the card on the right. A double-click opens its full view. Compact mode retains one-click opening. | Tested named projects (including images and notes), All Projects, Clipboard and Shelf with [native pointer events](projects/native-split-clicks.log). Five project, navigation and drag suites passed 2,567 checks, including bounded rendering of 1,002 items. [Native inspector screenshot](projects/native-project-inspector.png) [Project Release suites](projects/project-release.json) · [Workspace navigation](projects/workspace-navigation.json) |

## Local installation and package

DaBin 0.4.107 (172) was installed in the user’s Applications folder and reopened. The installed executable, updater and voice helper matched the final Direct build receipt. The signature passed strict verification. The installer preserved build 171 under Applications/.DaBinBackups. [Installation receipt](unlocked/installed.json) · [Direct build receipt](unlocked/direct-build.json)

The Apple Silicon Xcode Release build targets macOS 14 or later. The local test ZIP is ad hoc signed. After extracting it, all 24 packaged files matched the build product, both the application and its embedded helper passed strict signature verification, and the debug symbols matched the executable. [Package checksum and build details](local-build.json)

## Unlocked follow-up

The redesigned task screen passed 245 native interaction checks, and task planning passed 432. The QA runner now requires an explicit completion marker from the redesign suite so an early process exit cannot mask unexecuted tests. The fixture host also keeps the same window dimensions through in-place conversion. [Redesign log](unlocked/redesign-final.log) · [Task planning log](unlocked/task-plan-final.log)

The final source passed 3,069 automated Release checks across eleven suites. The Direct build passed 1,585 Search checks, including foreground typing, private paste, reopening and cross-display navigation. Four further native suites passed 353 checks across Explorer, task comments, calendar and window dimensions on two displays. Four Store-configuration model suites passed 454 checks across planning, date search, draft recovery and project state. [Search](unlocked/search-final.json) · [Native controls](unlocked/final-controls.json) · [Model tests](unlocked/models-final.json)

The original locked run could not acquire foreground keyboard focus. Subsequent tests used generated input on the unlocked desktop and verified a real active key window. [Original locked Search log](locked-search-focus.log)

AppKit continues to log a table reentrancy warning during Search. It also appeared in build 171 and in a standalone SwiftUI list. It is tracked for compatibility with future macOS releases. [Independent reproduction](../qa-findings-fixes-2026-10-05/table-warning/framework-reproduction.json)
