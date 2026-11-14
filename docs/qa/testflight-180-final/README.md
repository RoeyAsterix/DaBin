# DaBin 0.4.108 (180) internal release

Apple accepted the macOS build on 14 November 2026 at 06:40 UTC. App Store Connect showed **Testing** in the Personal Testing group after processing. The English tester notes were saved and verified after reload. [What to Test](What-to-Test.txt)

The release suite passed all 167 registered native suites, both hosted XCTest cases and 188 Python tests. The local speech helper passed five unit tests. With network access denied, it matched all 171 reference words in three spoken clips and returned an empty transcript for the silence fixture. The installed edition passed 1,575 native search input checks.

The walkthrough completed 80 sessions. The notebook test preserved all 128 fictional imports across an interruption and relaunch. A 5,000-record zoom test met its timing gates. AppKit still logged a table reentrancy warning during rapid search edits. [Issues fixed](Findings.md) · [Search diagnostic](search-table-warning.json)

The build manifest records the SHA-256 digest of each of the 269 source, resource and configuration inputs. The package received by Apple was validated against the final archive. [Build manifest](build-inputs.json) · [Release notes](Whats-New.txt) · [Illustrated guide](../../guide/index.html)
