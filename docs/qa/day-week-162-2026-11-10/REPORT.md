# DaBin Day and Week QA

The starting point was the source matching the locally installed DaBin 0.4.106 (162). Native macOS tests used fictional captures in isolated archives. They exercised the board, its windows, keyboard input, live search, navigation history, calendar picker and card layouts.

| User flow on build 162 | Observation |
| --- | --- |
| Switch between Day and Week, choose a date and return | Selected dates, filters and project survived navigation. A custom selection kept empty dates in the picker and showed columns for populated dates. |
| Search from either view | Native keyboard input found the expected record at 400 and 760 points. Back restored the view. A separate cross-project jump from search to a capture’s day failed and is covered below. |
| Browse a large week | A 5,000-record fixture grouped in 3.754 ms on this Mac. Every record appeared once on its saved day. This measures grouping only. |
| Resize or zoom | Daily and Weekly card bounds, scrolling and reading-position checks passed. The native UI baseline covered 6,057 assertions across seven suites. |
| Use dates in Projects and Tasks | Project Day and Week filters passed, including locale-specific week starts, month and year boundaries. Tasks passed its Today, Upcoming and Completed planning checks. Build 162 has no separate weekly deadline calendar in Tasks. |

[Native UI report and screenshots](native-ui/REPORT.md) · [Project calendar and hourly grouping results](cross-view.json) · [Native search scope, inbox and history results](cross-view-native.json) · [Task view policy](task-planning-01.json) · [Task planning and workflow](task-planning-native-02.json).

The first command-sandbox run could not complete private pasteboard and coordinated archive-write checks. Those suites passed using the native macOS services with fictional data. The global Search suite emitted AppKit table reentrancy warnings while its keyboard assertions passed. The dedicated calendar and board layout suites emitted none of those warnings. [Test logs and warning attribution](native-ui/REPORT.md).

## Verified corrections

- **Show capture day from search.** Opening a result from a different project could hide the requested card. An automatic capture could also target a collapsed hourly group that existed only when several projects were combined. The jump now resolves the capture’s effective project (including its parent task), uses the cards actually displayed on that day, and expands the group only when the visible card belongs to one. [Original failing case](search-day-before/runtime.log)
- **Historical dates after travel.** Switching the test process from Auckland to Los Angeles moved a July 2 selection to July 1. The fix translates the selected calendar dates and board history to the new local zone. Stored receipt timestamps keep their original values. [Original travel case](travel-before/runtime.log)
- **Picker selection around midnight clock changes.** Some month cells and rolling-week entries represented a different instant from the corresponding selected day, so the same date could look unselected or disabled. The picker, keyboard navigation and Last 7 days action now use the first valid instant of each local day. The baseline sweep recorded 30 mismatched month cells and 68 mismatched rolling weeks. [Baseline counts](calendar-before.log) · [Calendar sweep](CalendarSweep.swift)

## Final result, 11 November 2026

All nine selected suites passed on the corrected Direct Release source, with 6,349 assertions. The native run included 1,585 keyboard and search checks, 37 calendar-picker checks, and both board layouts. Returning to a capture from another project now reaches the correct card. The travel case kept July 2 selected and July 3 and 7 in the custom Week, including navigation history. The 5,000-record week grouped in 3.603 ms. [Final native run](final-native-01.json) · [Search and project checks](final-logs/SearchScopeStateTests.log) · [Weekly grouping and travel checks](final-logs/WeeklyStateTests.log)

The final module passed the sweep of 756 month grids and 23,013 dates across nine time zones from 2020 through 2026, with zero mismatches. The native global search test still logged 15 AppKit table warnings and passed every assertion. Testing used the local checkout and isolated native windows. The installed application is still the original build 162. [Final calendar sweep](calendar-after.log) · [Native keyboard log](final-logs/SearchInputTests.log)
