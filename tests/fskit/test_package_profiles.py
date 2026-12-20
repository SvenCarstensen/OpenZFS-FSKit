#!/usr/bin/env python3
# SPDX-License-Identifier: CDDL-1.0
"""Verify signing preflight checks with in-memory placeholders."""

import datetime
from contextlib import redirect_stderr
import hashlib
import io
from pathlib import Path
import runpy
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch


PACKAGE = runpy.run_path(str(Path(__file__).resolve().parents[2] /
                             "scripts/fskit-package.py"))
APP_ID = PACKAGE["APP_ID"]
TEAM_ID = PACKAGE["TEAM_ID"]
APP_GROUPS = PACKAGE["APP_GROUPS"]
FSKIT_MODULE = PACKAGE["FSKIT_MODULE"]
FSKIT_MOUNT = PACKAGE["FSKIT_MOUNT"]
validate_profile = PACKAGE["validate_profile"]
PackageError = PACKAGE["PackageError"]
parse_args = PACKAGE["parse_args"]
signing_entitlements = PACKAGE["entitlements"]


class ProfileTests(unittest.TestCase):
    def setUp(self):
        self.bundle_id = "org.example.openzfs"
        certificate = b"synthetic certificate bytes"
        self.options = SimpleNamespace(
            team_id="TESTTEAM01", app_group="group.org.example.fskit",
            identity=hashlib.sha1(certificate).hexdigest().upper(),
        )
        self.entitlements = {
            APP_ID: f"{self.options.team_id}.{self.bundle_id}",
            TEAM_ID: self.options.team_id,
            APP_GROUPS: [self.options.app_group],
            FSKIT_MOUNT: True,
        }
        self.profile = {
            "TeamIdentifier": [self.options.team_id],
            "Entitlements": self.entitlements,
            "Platform": ["OSX"],
            "ExpirationDate": datetime.datetime.now(datetime.timezone.utc)
            + datetime.timedelta(days=1),
            "DeveloperCertificates": [certificate],
            "ProvisionsAllDevices": True,
        }

    def validate(self, role="host"):
        return validate_profile(self.profile, role, self.bundle_id, self.options)

    def test_allowed_host_and_signing_channels(self):
        self.assertEqual(self.validate(), "developer-id")
        del self.profile["ProvisionsAllDevices"]
        self.profile["ProvisionedDevices"] = ["synthetic-device"]
        self.assertEqual(self.validate(), "development")
        del self.profile["ProvisionedDevices"]
        with self.assertRaisesRegex(PackageError, "must be Developer ID or Mac Development"):
            self.validate()

    def test_distinct_role_capabilities(self):
        self.assertEqual(self.validate("service"), "developer-id")
        with self.assertRaisesRegex(PackageError, FSKIT_MODULE):
            self.validate("extension")
        self.entitlements[FSKIT_MODULE] = True
        self.assertEqual(self.validate("extension"), "developer-id")
        self.entitlements[FSKIT_MOUNT] = 1
        with self.assertRaisesRegex(PackageError, FSKIT_MOUNT):
            self.validate()

    def test_requires_exact_app_and_group(self):
        original_app_id = self.entitlements[APP_ID]
        self.entitlements[APP_ID] = f"{self.options.team_id}.*"
        with self.assertRaisesRegex(PackageError, "explicit bundle ID"):
            self.validate()
        self.entitlements[APP_ID] = original_app_id
        self.entitlements[APP_GROUPS] = ["group.org.example.other"]
        with self.assertRaisesRegex(PackageError, "requested App Group"):
            self.validate()

    def test_registered_app_group_requires_exact_allowlist_entry(self):
        for value in ("group.*", "group.org.example.*", "TESTTEAM01.*",
                      "group.org.example.FSKIT", "group.org.example.fskit.extra"):
            with self.subTest(value=value):
                self.entitlements[APP_GROUPS] = [value]
                with self.assertRaisesRegex(PackageError, "requested App Group"):
                    self.validate()

    def test_team_app_group_accepts_exact_name_and_literal_team_wildcard(self):
        self.options.app_group = "TESTTEAM01.org.example.fskit"
        self.options.mode = "signed"
        del self.profile["ProvisionsAllDevices"]
        self.profile["ProvisionedDevices"] = ["synthetic-device"]
        for value in (self.options.app_group, "TESTTEAM01.*"):
            with self.subTest(value=value):
                self.entitlements[APP_GROUPS] = [value]
                self.assertEqual(self.validate(), "development")
                output = signing_entitlements("host", self.bundle_id, self.options)
                self.assertEqual(output[APP_GROUPS], [self.options.app_group])

    def test_team_app_group_rejects_other_allowlist_patterns(self):
        self.options.app_group = "TESTTEAM01.org.example.fskit"
        for groups in (None, [], "TESTTEAM01.*", ["*"], ["TESTTEAM01.org.example.*"],
                       ["TESTTEAM01.*.fskit"], ["TESTTEAM01.**"], ["OTHERTEAM1.*"],
                       ["testteam01.*"], ["TESTTEAM01.org.example.FSKIT"],
                       ["TESTTEAM01.org.example.fskit.extra"]):
            with self.subTest(groups=groups):
                self.entitlements[APP_GROUPS] = groups
                with self.assertRaisesRegex(PackageError, "requested App Group"):
                    self.validate()

    def test_team_app_group_rejects_invalid_requested_identifiers(self):
        for requested in ("TESTTEAM01.*", "TESTTEAM01.org.example.*",
                          "OTHERTEAM1.org.example.fskit", "testteam01.org.example.fskit",
                          "TESTTEAM011.org.example.fskit", "TESTTEAM01.fskit", "group.*"):
            with self.subTest(requested=requested):
                self.options.app_group = requested
                self.entitlements[APP_GROUPS] = [requested, "TESTTEAM01.*"]
                with self.assertRaisesRegex(PackageError, "requested App Group"):
                    self.validate()

    def test_app_group_cli_accepts_only_concrete_names(self):
        argv = ["fskit-package.py", "--mode", "signed", "--check-profiles",
                "--team-id", self.options.team_id, "--identity", self.options.identity,
                "--host-profile", "synthetic-host", "--extension-profile", "synthetic-extension",
                "--service-profile", "synthetic-service"]
        for group in ("group.org.example.fskit", "TESTTEAM01.org.example.fskit"):
            with self.subTest(group=group), patch.object(sys, "argv", [*argv, "--app-group", group]):
                self.assertEqual(parse_args().app_group, group)
        for group in ("TESTTEAM01.*", "TESTTEAM01.org.example.*", "group.*",
                      "OTHERTEAM1.org.example.fskit", "testteam01.org.example.fskit",
                      "TESTTEAM011.org.example.fskit", "TESTTEAM01.fskit"):
            with self.subTest(group=group), patch.object(sys, "argv", [*argv, "--app-group", group]):
                with redirect_stderr(io.StringIO()) as stderr, self.assertRaises(SystemExit) as error:
                    parse_args()
                self.assertEqual(error.exception.code, 2)
                self.assertIn("--app-group must be a concrete", stderr.getvalue())

    def test_rejects_mismatched_certificate_and_team(self):
        self.options.identity = "0" * 40
        with self.assertRaisesRegex(PackageError, "selected certificate"):
            self.validate()
        self.profile["TeamIdentifier"] = ["OTHERTEAM1"]
        with self.assertRaisesRegex(PackageError, "Team ID does not match"):
            self.validate()

    def test_rejects_platform_and_expired_profile(self):
        self.profile["Platform"] = ["iOS"]
        with self.assertRaisesRegex(PackageError, "not for macOS"):
            self.validate()
        self.profile["Platform"] = ["OSX"]
        self.profile["ExpirationDate"] = datetime.datetime(2000, 1, 1)
        with self.assertRaisesRegex(PackageError, "has expired"):
            self.validate()


if __name__ == "__main__":
    unittest.main()
