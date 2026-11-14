# DaBin 0.4.106 (162) — clearer task completion

Task completion now uses a consistent switch across Today, task-status controls, project cards and Explorer. Open tasks show a grey track with an X on the left; completed tasks show a green track with a check on the right. A short, smooth transition makes the change easier to see while keeping the existing completion action, keyboard access and saved task state.

The switch keeps a stable 50×32-point target. Its animation is limited to the artwork, so parent list layouts remain steady. The source honors Reduce Motion; testing with that system preference enabled remains pending.

Final-source project/Today regressions pass 2,210 checks, and the fresh native Search gate passes 1,585. An earlier six-suite targeted run passed 6,574 checks before the final border-only artwork correction. Visual review confirms the exact promoted artwork and intermediate animation frames. [Detailed evidence](qa/task-completion-switch-2026-11-10/REPORT.md).

**Installed locally as 0.4.106 (162)** with verified ad-hoc signatures, matching installed app/helper/updater hashes and successful reopening. The previous app is backed up, and the installer did not change archive files. This is a local UI update. App Store candidate 161 and its approved draft are unchanged; no Apple upload or submission is performed. Earlier performance, live hardware/input and distribution gates remain separate.
