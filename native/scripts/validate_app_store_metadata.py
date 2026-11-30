#!/usr/bin/env python3
"""Validate local listing-copy constraints, not Apple approval or live URL content."""
import argparse
import json
from pathlib import Path
import plistlib
import sys

ROOT = Path(__file__).resolve().parents[1]
DEFAULT = ROOT.parent / "docs/app-store/metadata-en-US.json"


def validate(path, require_complete=False):
    metadata = json.loads(path.read_text(encoding="utf-8"))
    info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    page = metadata["productPage"]
    review = metadata["review"]
    errors = []
    checks = []

    def check(condition, message):
        checks.append({"result": "PASS" if condition else "FAIL", "check": message})
        if not condition:
            errors.append(message)

    for field, maximum in [("name", 30), ("subtitle", 30), ("promotionalText", 170), ("description", 4000)]:
        value = page.get(field)
        check(isinstance(value, str) and 0 < len(value) <= maximum,
              f"{field} contains 1-{maximum} characters")
    # Preserve type failures, while later length/syntax checks use safe text.
    # Invalid JSON field types must produce a report rather than an exception.
    def text(value):
        return value if isinstance(value, str) else ""

    keywords = text(page.get("keywords"))
    check(0 < len(keywords.encode("utf-8")) <= 100,
          "keywords fit Apple's 100-byte limit")
    check(all(len(word.strip()) > 2 for word in keywords.split(",")),
          "each keyword is longer than two characters")
    review_notes = text(review.get("notes"))
    check(0 < len(review_notes.encode("utf-8")) <= 4000,
          "review notes fit Apple's 4000-byte limit")
    check(review.get("signInRequired") is False,
          "draft matches the no-account implementation")
    for field, info_key in [("bundleIdentifier", "CFBundleIdentifier"), ("version", "CFBundleShortVersionString"), ("build", "CFBundleVersion")]:
        check(metadata["candidate"].get(field) == info.get(info_key),
              f"candidate {field} matches source Info.plist")
    # A Store archive can override the Direct build's support and policy links.
    # Verify the Store link against the retained candidate's Info.plist. A
    # historical draft can be internally coherent even when the source has
    # moved on; the source identity checks above still flag it as stale.
    privacy_info = info
    if "storeBuildInfo" in metadata:
        privacy_info = {}
        qa_root = (ROOT.parent / "docs/qa").resolve()
        archived = metadata["storeBuildInfo"]
        try:
            store_path = (qa_root / archived).resolve()
            if store_path.name != "Store-Info.plist" or not store_path.is_relative_to(qa_root):
                raise ValueError("Expected a retained Store plist under docs/qa")
            candidate_info = plistlib.loads(store_path.read_bytes())
            identity_keys = ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion")
            candidate = metadata["candidate"]
            expected = (candidate.get("bundleIdentifier"), candidate.get("version"), candidate.get("build"))
            if not isinstance(candidate_info, dict) or tuple(candidate_info.get(key) for key in identity_keys) != expected:
                raise ValueError("The Store plist and draft identify different builds")
            privacy_info = candidate_info
        except (OSError, TypeError, ValueError, plistlib.InvalidFileException):
            check(False, "retained Store build configuration is readable and matches the draft candidate")
    check(bool(privacy_info.get("DaBinPrivacyPolicyURL")) and page.get("privacyPolicyURL") == privacy_info.get("DaBinPrivacyPolicyURL"),
          "draft privacy URL matches source bundle configuration")
    description = text(page.get("description"))
    check("<" not in description and ">" not in description,
          "description is plain text, without HTML")
    pending = list(metadata.get("pendingGates", []))
    if require_complete:
        for field in ["supportURL", "copyright"]:
            check(bool(page.get(field)), f"owner confirmed {field}")
        for field in ["contactName", "contactEmail", "contactPhone"]:
            check(bool(review.get(field)), f"owner confirmed review {field}")
        for field, value in metadata.get("ownerDecisions", {}).items():
            check(value is not None, f"owner confirmed {field}")
        check(not pending, "all externally verified submission gates are resolved")
    return {"status": "FAIL" if errors else "LOCAL_DRAFT_CHECKS_PASS",
            "submissionReady": False,
            "checks": checks, "errors": errors, "pendingGates": pending,
            "limits": {"descriptionCharacters": len(description),
                       "promotionalTextCharacters": len(text(page.get("promotionalText"))),
                       "keywordBytes": len(keywords.encode("utf-8")),
                       "reviewNoteBytes": len(review_notes.encode("utf-8"))},
            "boundary": "This offline check does not verify Apple approval, declarations, signing, screenshots, public URLs or owner identity."}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--metadata", type=Path, default=DEFAULT)
    parser.add_argument("--require-complete", action="store_true",
                        help="Also reject unresolved owner fields and external submission gates")
    args = parser.parse_args()
    result = validate(args.metadata, args.require_complete)
    print(json.dumps(result, indent=2))
    return 1 if result["errors"] else 0


if __name__ == "__main__":
    sys.exit(main())
