# Illustrated Mac guide

Build 218 is installed locally and available in internal TestFlight. See the [readability, design and usability review](../qa/release-218/REVIEW.md) for completed checks and the known large-archive zoom limit. Updated final-version exported media remains pending.

The [guide](index.html) documents build 197’s three-step approved-file job and shared Handoff & export review. Its native views use fictional data, including a 400-point compact introduction. The archived [native-capture provenance](../app-store/distribution-0.4.108-197/Native-Screenshots/native-render-provenance.json) and [retained-media provenance](../app-store/distribution-0.4.108-197/Verification/reused-media.json) record how the fictional captures and older feature images were produced. These screenshots and exported materials are reference assets, not fresh build 218 captures.

The guide works offline, supports keyboard navigation and still content with Reduce Motion, and retains existing chapter fragments. The original feature-overview movie and one-page reMarkable guide remain historical references. The build 197 walkthrough and handoff images illustrate that edition’s first-run flow; they do not verify the build 218 interface.

After the guide text and fresh native assets are verified against the final candidate, run `python3 docs/guide/export_guide.py` from the source root to refresh the portable edition. This local draft does not publish the public website or change App Store Connect.
