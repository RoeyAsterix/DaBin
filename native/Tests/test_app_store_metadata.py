"""Offline metadata gates. All mutations are disposable JSON fixtures."""
import copy
import importlib.util
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("store_metadata", ROOT / "scripts/validate_app_store_metadata.py")
validator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(validator)


class StoreMetadataTests(unittest.TestCase):
    def setUp(self):
        self.fixture = json.loads(validator.DEFAULT.read_text())
        self.retained_draft = copy.deepcopy(self.fixture)
        # Most unit tests exercise field validation against a coherent Direct
        # candidate. Store-specific tests also keep the retained public draft,
        # whose build may either match the source or intentionally be older.
        source = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
        self.fixture["candidate"].update(
            bundleIdentifier=source["CFBundleIdentifier"],
            version=source["CFBundleShortVersionString"],
            build=source["CFBundleVersion"],
        )
        self.fixture.pop("storeBuildInfo", None)
        self.fixture["productPage"]["privacyPolicyURL"] = source["DaBinPrivacyPolicyURL"]
        self.temp = tempfile.TemporaryDirectory(prefix="DaBinMetadataQA-")
        self.path = Path(self.temp.name) / "metadata.json"

    def tearDown(self):
        self.temp.cleanup()

    def validate(self, strict=False):
        self.path.write_text(json.dumps(self.fixture), encoding="utf-8")
        return validator.validate(self.path, strict)

    def test_current_copy_constraints(self):
        result = self.validate()
        self.assertEqual(result["errors"], [])
        self.assertFalse(result["submissionReady"])

    def test_retained_draft_is_flagged_when_source_build_moves_on(self):
        # Simulate advancing the source after retaining a coherent Store draft.
        # A real, up-to-date release draft must not make this regression fail.
        root = Path(self.temp.name) / 'source/native'
        source = plistlib.loads((ROOT / 'Resources/Info.plist').read_bytes())
        self.fixture['storeBuildInfo'] = 'retained/Store-Info.plist'
        retained = root.parent / 'docs/qa' / self.fixture['storeBuildInfo']
        retained.parent.mkdir(parents=True)
        retained.write_bytes(plistlib.dumps(source))
        current = root / 'Resources/Info.plist'
        current.parent.mkdir(parents=True)
        current.write_bytes(plistlib.dumps(source))
        with mock.patch.object(validator, 'ROOT', root):
            self.assertEqual(self.validate()['errors'], [])
            source['CFBundleVersion'] = str(int(source['CFBundleVersion']) + 1)
            current.write_bytes(plistlib.dumps(source))
            result = self.validate()
        self.assertIn("candidate build matches source Info.plist", result["errors"])
        self.assertNotIn("retained Store build configuration is readable and matches the draft candidate", result["errors"])

    def test_direct_draft_uses_base_plist_when_no_store_archive_is_specified(self):
        self.fixture.pop("storeBuildInfo", None)
        source = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
        self.fixture["productPage"]["privacyPolicyURL"] = source["DaBinPrivacyPolicyURL"]
        self.assertEqual(self.validate()["errors"], [])

    def test_store_draft_rejects_direct_privacy_url_when_the_archive_overrides_it(self):
        root = Path(self.temp.name) / "source/native"
        direct = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
        source = root / "Resources/Info.plist"
        source.parent.mkdir(parents=True)
        source.write_bytes(plistlib.dumps(direct))
        self.fixture["storeBuildInfo"] = "retained/Store-Info.plist"
        retained = root.parent / "docs/qa" / self.fixture["storeBuildInfo"]
        retained.parent.mkdir(parents=True)
        store = dict(direct, DaBinPrivacyPolicyURL="https://example.invalid/store-privacy")
        retained.write_bytes(plistlib.dumps(store))
        with mock.patch.object(validator, "ROOT", root):
            self.fixture["productPage"]["privacyPolicyURL"] = store["DaBinPrivacyPolicyURL"]
            self.assertEqual(self.validate()["errors"], [])
            self.fixture["productPage"]["privacyPolicyURL"] = direct["DaBinPrivacyPolicyURL"]
            self.assertEqual(self.validate()["errors"], ["draft privacy URL matches source bundle configuration"])

    def test_missing_store_archive_reports_failure(self):
        self.fixture["storeBuildInfo"] = "missing/Store-Info.plist"
        self.assertIn("retained Store build configuration is readable and matches the draft candidate", self.validate()["errors"])

    def test_store_archive_rejects_different_draft_candidate(self):
        self.fixture = self.retained_draft
        self.fixture["candidate"]["build"] = "999"
        self.assertIn("retained Store build configuration is readable and matches the draft candidate", self.validate()["errors"])

    def test_current_draft_is_not_submission_complete(self):
        result = self.validate(strict=True)
        self.assertTrue(result["errors"])
        self.assertIn("all externally verified submission gates are resolved", result["errors"])

    def test_name_limit(self):
        self.fixture["productPage"]["name"] = "x" * 31
        self.assertIn("name contains 1-30 characters", self.validate()["errors"])

    def test_subtitle_limit(self):
        self.fixture["productPage"]["subtitle"] = "x" * 31
        self.assertIn("subtitle contains 1-30 characters", self.validate()["errors"])

    def test_promo_limit(self):
        self.fixture["productPage"]["promotionalText"] = "x" * 171
        self.assertIn("promotionalText contains 1-170 characters", self.validate()["errors"])

    def test_description_limit(self):
        self.fixture["productPage"]["description"] = "x" * 4001
        self.assertIn("description contains 1-4000 characters", self.validate()["errors"])

    def test_description_boundary(self):
        self.fixture["productPage"]["description"] = "x" * 4000
        self.assertEqual(self.validate()["errors"], [])

    def test_empty_description(self):
        self.fixture["productPage"]["description"] = ""
        self.assertIn("description contains 1-4000 characters", self.validate()["errors"])

    def test_keywords_are_measured_in_utf8_bytes(self):
        self.fixture["productPage"]["keywords"] = "日本語" * 12
        self.assertIn("keywords fit Apple's 100-byte limit", self.validate()["errors"])

    def test_short_keywords_rejected(self):
        self.fixture["productPage"]["keywords"] = "file,AI"
        self.assertIn("each keyword is longer than two characters", self.validate()["errors"])

    def test_review_notes_are_measured_in_utf8_bytes(self):
        self.fixture["review"]["notes"] = "日" * 1334
        self.assertIn("review notes fit Apple's 4000-byte limit", self.validate()["errors"])

    def test_source_version_mismatch(self):
        self.fixture["candidate"]["version"] = "999.0"
        self.assertIn("candidate version matches source Info.plist", self.validate()["errors"])

    def test_source_bundle_mismatch(self):
        self.fixture["candidate"]["bundleIdentifier"] = "com.invalid.fixture"
        self.assertIn("candidate bundleIdentifier matches source Info.plist", self.validate()["errors"])

    def test_plain_text_description(self):
        self.fixture["productPage"]["description"] = "<b>Not supported</b>"
        self.assertIn("description is plain text, without HTML", self.validate()["errors"])

    def test_non_string_keywords_return_a_structured_failure(self):
        for value in [None, 42, [], {}]:
            with self.subTest(value=value):
                self.fixture["productPage"]["keywords"] = value
                result = self.validate()
                self.assertIn("keywords fit Apple's 100-byte limit", result["errors"])
                self.assertEqual(result["limits"]["keywordBytes"], 0)
                self.assertEqual(result["status"], "FAIL")
                self.assertFalse(result["submissionReady"])

    def test_non_string_description_returns_a_structured_failure(self):
        for value in [None, 42, [], {}]:
            with self.subTest(value=value):
                self.fixture["productPage"]["description"] = value
                result = self.validate()
                self.assertIn("description contains 1-4000 characters", result["errors"])
                self.assertEqual(result["limits"]["descriptionCharacters"], 0)
                self.assertEqual(result["status"], "FAIL")
                self.assertFalse(result["submissionReady"])

    def test_non_string_review_notes_return_a_structured_failure(self):
        for value in [None, 42, [], {}]:
            with self.subTest(value=value):
                self.fixture["review"]["notes"] = value
                result = self.validate()
                self.assertIn("review notes fit Apple's 4000-byte limit", result["errors"])
                self.assertEqual(result["limits"]["reviewNoteBytes"], 0)
                self.assertEqual(result["status"], "FAIL")
                self.assertFalse(result["submissionReady"])

    def test_owner_fields_never_imply_apple_approval(self):
        self.fixture["productPage"]["supportURL"] = "https://support.test.invalid"
        self.fixture["productPage"]["copyright"] = "2026 Fictional rights holder"
        self.fixture["review"].update(contactName="Fixture", contactEmail="fixture@test.invalid", contactPhone="+10000000000")
        self.fixture["ownerDecisions"] = {key: "fixture" for key in self.fixture["ownerDecisions"]}
        self.fixture["ownerDecisions"]["price"] = 0
        self.fixture["pendingGates"] = []
        result = self.validate(strict=True)
        self.assertEqual(result["errors"], [])
        self.assertFalse(result["submissionReady"])


if __name__ == "__main__":
    unittest.main()
