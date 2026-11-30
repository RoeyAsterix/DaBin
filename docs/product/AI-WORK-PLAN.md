# AI work in DaBin

## User outcome

Find a file by the words used to request it or the day it was created. See which version DaBin saved, open its conversation history, and assign the chosen item to a project or turn it into a task. AI tools supply activity records. DaBin owns every change to its archive.

## Implementation and acceptance

| Stage | Work | Check |
| --- | --- | --- |
| Source qualification | Read the local Codex sessions folder selected in macOS. Filter sessions by the selected workspace and capture completed turns with user prompts, source times, explicit file changes, and available historical bytes. | Exercise the native history reader with a controlled source. Verify that another workspace, a failed tool call, and an unreported shell output cannot create a file association. |
| Storage | Import each turn and its outputs into native captures. Persist source identity with each record and use the existing original-file archive for version bytes. | Import the same turn twice, restart, and retry an interrupted multi-file turn. Verify file contents, original dates, and existing project assignments. |
| Capture settings | Connect a Codex workspace and its sessions folder with a read-only history bookmark. Let the user choose the workspace, destination project, and new work or past history. | Test startup with capture off, filtering by workspace and time, automatic updates, pause, resume, and disconnect. |
| Retrieval | Group daily activity by source thread. Keep individual search hits, show the matching prompt, and navigate to its thread and saved version. | Exercise a two-day thread with separate deliverables, a prompt-only turn, a fork, and a version with missing bytes. Assign or promote a single item. |
| Verification | Build the native target, test the history reader and capture store, run related archive, search, calendar, and task suites, and review the implementation. | Record the exact tests and limitations. Before release, observe a user retrieving an older proposal and filing it without moving an unrelated budget. |

## First source and boundaries

DaBin reads uncompressed local Codex session logs through a macOS folder grant. It uses the recorded workspace to select conversations and imports completed turns. Saved prompts are searchable text. Codex keeps custom conversation titles outside the sessions folder, so DaBin groups turns by their conversation IDs and displays the filenames and prompts. Older activity-export connections continue to use their existing grants until the user chooses to connect native history. Explicit completed file changes provide attribution. A shell command can generate a document with no structured file-change event. An exact historical file can be opened when its bytes were available. Related conversations retain independent histories.

The original estimate was 2–3 working days for a prototype and 8–12 for a one-source beta, subject to source qualification. Product validation with users and distribution are separate milestones.

## Using AI work in the local app

1. Open Settings → Capture → AI work. Choose the destination project or leave new captures unfiled. The default starts with new activity. Enable **Include past work from this workspace** if you want earlier prompts imported.
2. Choose **Connect Codex…**, select the workspace you use in Codex, then click **Allow Access** in the folder picker for Codex sessions. The usual sessions folder is offered for you. If you keep sessions in a custom location, select that folder. DaBin starts capturing as soon as the connection is established.
3. Open a grouped card in Captions, or search for a phrase from a prompt and choose **View thread**. The conversation opens at the exchange that produced the selected version. The DaBin icon marks your prompt and the agent icon marks its recorded reply or file activity. Expand an earlier exchange to compare versions, or open a preview to inspect the saved contents. Older captures may contain only the prompt and file activity.
4. Use the project picker or **Turn into task** beneath an individual item to act on that version. To share checked cards, choose **Export** in the selection toolbar. For the entire active project, open **Project actions → Export project as ZIP…**. The ZIP includes the available originals and each included capture’s conversation details in `Project.md` and `manifest.json`.
5. Capture runs while DaBin is open and catches up when it reopens. Use **Pause capture** to defer imports until you resume or **Disconnect** to remove the grant.

An existing activity-export connection offers **Switch to automatic capture…**. It retains the selected workspace, starting point, destination project and saved items, and asks for the sessions-folder grant.

## Repeatable QA

The native source and connection suites run against synthetic session folders. Use this command from the repository root.

```sh
python3 native/scripts/run_qa.py --configuration Debug \
  --only CodexAutomaticCaptureTests --only CodexRolloutReaderTests --only CodexSessionFolderTests
```

From the repository root, run `python3 -B -m unittest discover -s native/Tests -p test_codex_ai_work_export.py -v` to test backward compatibility with exported activity. The real protocol test creates a disposable Codex history and requires the Codex CLI on PATH.

For the legacy export-to-import compatibility check, run the following from the same directory. The fixture command requires a new or empty folder. The native suites create their own temporary archives.

```sh
fixture=$(mktemp -d)
python3 -B native/Tests/test_codex_ai_work_export.py --emit-fixture "$fixture"
DABIN_AI_WORK_TEST_EXPORT="$fixture" python3 native/scripts/run_qa.py --configuration Debug \
  --only AIWorkStoreTests --only AIWorkSyncTests --only AIWorkPresentationTests \
  --only CodexRolloutReaderTests --only CodexAutomaticCaptureTests
```

The release usability check uses a proposal and an unrelated budget in the same chat. Ask someone to find the first proposal by remembering its prompt, open that version, and make a follow-up task in the correct project. Observe which file opens and whether they understand the scope of the project action.

## Native automatic capture verified on 19 November 2026

All 32 selected native suites passed. The native reader produced the same three file-version identities, prompts, times and available contents as the two-turn Codex CLI fixture. All six exporter compatibility tests also passed. [Native regression results](../../native/build/ai-work-automatic/verified-regression.json) · [Exporter results](../../native/build/ai-work-automatic/export-compatibility.log)

A signed sandbox test with an empty executable search path detected a session in a new dated directory and an append to that session. Two further launches verified catch-up from an existing bookmark, pause persistence and resume. [Sandbox results](../../native/build/ai-work-automatic/sandbox-smoke.json)

The compact Settings test pressed Connect Codex, supplied synthetic folder selections, exercised cancellation and checked that migration retained the project, starting point and pause setting. A separate sandbox test presented a real macOS folder picker and verified its suggested location using a hidden fixture folder. Apple Silicon preview signatures were verified on the installed app and on a copy extracted from the ZIP. Real-user usability testing and public distribution are still pending. [Settings results](../../native/build/ai-work-automatic/ui/sandbox.log) · [Settings screenshot](../../native/build/ai-work-automatic/ui/new.png) · [Package verification](../../native/build/ai-work-automatic/package-check.json)

## Earlier activity-export build verified on 19 November 2026

The macOS arm64 Debug target built successfully. A local development signature passed strict verification on the built app and again after ZIP extraction. Running the bundled exporter against the isolated Codex CLI 0.153.4 history reproduced both expected activity records byte for byte. [Local package verification](../../native/build/ai-work-qa/package-check.json)

All 29 selected native suites passed, including a real CLI export imported by the native controller and 57 store checks. The exporter passed six tests on Python 3.9.6 and 3.14.5. Fixtures exercised replay after restart, pause during a file write, project changes, missing and corrupted versions, editing a delivered copy, calendar grouping, search, task promotion and backup restoration. [Native regression results](../../native/build/ai-work-qa/regression-report.json)

A native 400-point window check opened a grouped calendar entry, verified the selected turn and revision, and inspected the filename-first search result. Real-user usability testing and release distribution are pending. [Calendar](../../native/build/ai-work-qa/ui/week.png) · [Thread](../../native/build/ai-work-qa/ui/thread.png) · [Search](../../native/build/ai-work-qa/ui/result.png)
