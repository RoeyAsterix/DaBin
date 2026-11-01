# DaBin 0.4.85 (141)

Robot placement and interaction corrections. Local candidate; no Store upload or submission is implied.

- Settings offers **Corners**, **Camera island**, and **Both**. Both makes the island and built-in screen corners available on approach.
- A separate **External display corner** menu chooses top left, top right, bottom left, or bottom right. External displays use this corner; Island also uses it as the fallback on a Mac without a camera island.
- Hover access, keyboard access, recording, capture receipts, and reminders share the placement preference. Changing placement relocates active feedback without replaying it.
- Opening the workspace suspends reminder and capture robots until it closes. Reminder visibility is reported after its window is visible, so companion ownership can be coordinated correctly.
- Escape releases manual robot ownership so queued reminders and capture feedback can resume.
- Pointer movement no longer restarts completed-save reactions. New drag and save actions cancel stale animation tracks and feedback badges; repeated idle pointer samples avoid rescheduling the same pose.
- Happy and puzzled eye expressions retain their shape while the robot follows the pointer. Reduce Motion retains the expressions without animated movement.
- Left-side island motion keeps its mirrored artwork through native layout, so retreat moves toward the camera housing instead of the outer edge.

Validation and delivery status: [current QA report](qa/robot-placement-2026-10-27/REPORT.txt). Hardware acceptance on the separate test Mac is distinct from local automated results.
