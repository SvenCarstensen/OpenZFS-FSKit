#!/usr/bin/env python3
# SPDX-License-Identifier: CDDL-1.0
"""Exercise the disk operator with four disposable macOS disk images."""

from __future__ import annotations

from contextlib import contextmanager, suppress
from dataclasses import dataclass
import errno
import hashlib
import os
from pathlib import Path
import plistlib
import re
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from uuid import uuid4

from block_fixture import fixture


ROOT = Path(__file__).resolve().parents[2]
HDIUTIL = "/usr/bin/hdiutil"
DISKUTIL = "/usr/sbin/diskutil"
GPT = "GUID_partition_scheme"
ZFS = "6A898CC3-1DD2-11B2-99A6-080020736631"
WHOLE = re.compile(r"/dev/disk(?:0|[1-9][0-9]*)")
DEVICE = re.compile(r"\b(?:r?disk)[0-9]+(?:s[0-9]+)*\b")
UUID = re.compile(r"\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b", re.I)
READY_TIMEOUT = 90
COMMAND_TIMEOUT = 120


def diagnostics(output):
    return DEVICE.sub("<device>", UUID.sub("<uuid>", output))


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as image:
        for block in iter(lambda: image.read(1024 * 1024), b""):
            checksum.update(block)
    return checksum.digest()


@dataclass
class Image:
    path: Path
    partition_uuid: str
    identity: tuple[int, int]
    devices: tuple[str, str] | None = None
    attach_pending: bool = False


class VirtualDiskTests(unittest.TestCase):
    def setUp(self):
        self.assertEqual(sys.platform, "darwin", "This test requires macOS")
        self.assertTrue(os.getuid() and os.getuid() == os.geteuid(),
                        "Run as an ordinary user")
        for binary in ("zfs-fskit-disks", "zfs-fskit-pool", "fskit-remote-test"):
            self.assertTrue(os.access(ROOT / binary, os.X_OK), f"Build {binary} first")
        temporary_root = ROOT / ".local-build"
        self.assertFalse(temporary_root.is_symlink())
        temporary_root.mkdir(mode=0o700, exist_ok=True)
        self.work = Path(tempfile.mkdtemp(prefix="virtual-disks-", dir=temporary_root))
        self.images = []
        self.addCleanup(self.clean_images)
        temporary = tempfile.TemporaryDirectory(prefix="fskit-disks-", dir="/private/tmp")
        self.addCleanup(temporary.cleanup)
        self.endpoint = Path(temporary.name) / "s"
        self.assertLessEqual(len(os.fsencode(self.endpoint)), 103)
        self.pool = "fskit_disks_" + uuid4().hex
        self.suffix = uuid4().hex
        self.env = os.environ.copy()
        self.env["ZFS_FSKIT_SOCKET"] = str(self.endpoint)
        for slot in range(1, 5):
            path = self.work / f"{slot}.img"
            partition_uuid = fixture(path)
            info = path.lstat()
            self.images.append(Image(path, partition_uuid, (info.st_dev, info.st_ino)))

    def hdi(self, *args):
        return self.system(HDIUTIL, *args)

    def system(self, tool, *args):
        result = subprocess.run([tool, *args], stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=60)
        self.assertEqual(result.returncode, 0, diagnostics(result.stderr.decode(errors="replace")))
        return result.stdout

    def image_identity(self, image):
        self.assertTrue(image.path.resolve(strict=True) == image.path, "Image path changed")
        info = image.path.lstat()
        self.assertTrue(stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and
                        info.st_uid == os.getuid() and (info.st_dev, info.st_ino) == image.identity,
                        "Image file identity changed")

    def devices(self, attachment):
        entities = attachment["system-entities"]
        self.assertEqual(len(entities), 2, "Expected one whole disk and one partition")
        whole = [entity["dev-entry"] for entity in entities
                 if entity.get("content-hint") == GPT and WHOLE.fullmatch(entity["dev-entry"])]
        self.assertTrue(len(whole) == 1, "Expected one whole GPT image device")
        # attach may map the GPT type to "ZFS". info reports the GUID.
        slices = [entity["dev-entry"] for entity in entities
                  if str(entity.get("unmapped-content-hint") or
                         entity.get("content-hint")).upper() == ZFS and
                  re.fullmatch(re.escape(whole[0]) + r"s[1-9][0-9]*", entity["dev-entry"])]
        self.assertTrue(len(slices) == 1, "Expected one ZFS image partition")
        self.assertTrue(all(not entity.get("mount-point") for entity in entities),
                        "Expected unmounted image devices")
        return whole[0], slices[0]

    def attached(self, image):
        inventory = plistlib.loads(self.hdi("info", "-plist"))
        matches = [attachment for attachment in inventory["images"]
                   if attachment.get("image-path") == str(image.path)]
        self.assertLessEqual(len(matches), 1, "Ambiguous hdiutil image path")
        if not matches:
            return None
        self.image_identity(image)
        whole, partition = self.devices(matches[0])
        details = plistlib.loads(self.system(DISKUTIL, "info", "-plist", partition))
        self.assertTrue(details.get("DeviceNode") == partition and
                        details.get("ParentWholeDisk") == Path(whole).name and
                        details.get("WholeDisk") is False and
                        str(details.get("DiskUUID")).upper() == image.partition_uuid,
                        "Image partition identity changed")
        return whole, partition

    def attach(self, image):
        self.image_identity(image)
        self.assertIsNone(self.attached(image), "Image is already attached")
        image.attach_pending = True
        attachment = self.hdi("attach", "-nomount", "-plist", "-imagekey",
                              "diskimage-class=CRawDiskImage", str(image.path))
        image.devices = self.devices(plistlib.loads(attachment))
        self.assertTrue(self.attached(image) == image.devices,
                        "hdiutil attach and info disagree on the image device")
        image.attach_pending = False

    def detach(self, image, *, optional=False):
        current = self.attached(image)
        if current is None and optional:
            self.assertTrue(image.devices is None and not image.attach_pending,
                            "Cannot verify that the image is detached")
            return
        self.assertIsNotNone(current, "Expected an attached test image")
        self.assertTrue(image.devices is None or current == image.devices,
                        "Image attachment changed before detach")
        self.hdi("detach", current[0])
        self.assertIsNone(self.attached(image), "Image still attached after detach")
        image.devices = None
        image.attach_pending = False

    def clean_images(self):
        errors = []
        for image in reversed(self.images):
            try:
                self.detach(image, optional=True)
            except Exception as error:
                errors.append(diagnostics(str(error)))
        self.assertFalse(errors, f"Image cleanup failed. Preserved fixtures in {self.work}\n" +
                         "\n".join(errors))
        for image in self.images:
            self.image_identity(image)
            image.path.unlink()
        self.work.rmdir()

    def operator_args(self, operation, *args, missing_slot=None):
        refs = [image.partition_uuid for image in self.images]
        if missing_slot is not None:
            refs[missing_slot] = "-"
        return [sys.executable, "-B", ROOT / "scripts" / "fskit-disks.py", "--virtual",
                operation, self.pool, *refs, *args]

    @staticmethod
    def stop(process):
        if process.poll() is None:
            with suppress(ProcessLookupError):
                os.killpg(process.pid, signal.SIGINT)
            try:
                process.wait(timeout=30)
            except subprocess.TimeoutExpired:
                with suppress(ProcessLookupError):
                    os.killpg(process.pid, signal.SIGKILL)
                process.wait(timeout=10)
                raise TimeoutError("Test process did not stop after SIGINT") from None

    def run_tool(self, args, expected):
        with tempfile.TemporaryFile() as output:
            process = subprocess.Popen(args, env=self.env, stdout=output, stderr=output,
                                       stdin=subprocess.DEVNULL, start_new_session=True)
            try:
                result = process.wait(timeout=COMMAND_TIMEOUT)
            finally:
                self.stop(process)
            output.seek(0)
            text = output.read().decode(errors="replace")
        self.assertEqual(result, expected, diagnostics(text))
        return text

    def operator(self, operation, *args, expected=0, missing_slot=None):
        return self.run_tool(self.operator_args(operation, *args, missing_slot=missing_slot),
                             expected)

    @contextmanager
    def serving(self, operation, *, missing_slot=None):
        with tempfile.TemporaryFile() as log:
            args = self.operator_args(operation, "--socket", self.endpoint,
                                      missing_slot=missing_slot)
            process = subprocess.Popen(args, env=self.env, stdout=log, stderr=log,
                                       stdin=subprocess.DEVNULL, start_new_session=True)

            def output():
                size = os.fstat(log.fileno()).st_size
                return os.pread(log.fileno(), size, 0).decode(errors="replace")

            try:
                ready = f"Serving zfs://localhost/{self.pool}"
                deadline = time.monotonic() + READY_TIMEOUT
                while ready not in output().splitlines():
                    self.assertIsNone(process.poll(), diagnostics(output()))
                    self.assertLess(time.monotonic(), deadline,
                                    f"Timed out waiting for {operation}\n{diagnostics(output())}")
                    time.sleep(0.1)
                self.assertTrue(stat.S_ISSOCK(self.endpoint.lstat().st_mode))
                yield
            finally:
                self.stop(process)
            self.assertEqual(process.returncode, 0, diagnostics(output()))
            self.assertFalse(os.path.lexists(self.endpoint), "Service left a socket behind")

    def remote(self, mode, *, suffix=None, expected=0):
        return self.run_tool([ROOT / "fskit-remote-test", f"--smoke-{mode}", self.pool,
                              self.suffix if suffix is None else suffix], expected)

    def hashes(self):
        return [digest(image.path) for image in self.images]

    def assert_status(self, *, scrubbed=False, missing_slot=None):
        status = self.operator("status", missing_slot=missing_slot)
        lines = [line.strip() for line in status.splitlines()]
        self.assertRegex(status, rf"(?m)^{self.pool} guid=[1-9][0-9]* RAIDZ1$")
        leaves = [line for line in lines if line.startswith("disk ")]
        healthy = [f"disk /dev/r{Path(image.devices[1]).name} ONLINE read=0 write=0 checksum=0"
                   for slot, image in enumerate(self.images) if slot != missing_slot]
        if missing_slot is not None:
            self.assertRegex(status, r"(?m)^root +DEGRADED\b")
            missing = [line for line in leaves if re.match(r"^disk - UNAVAIL\b", line)]
            self.assertEqual(len(missing), 1, diagnostics(status))
            leaves.remove(missing[0])
        self.assertTrue(sorted(leaves) == sorted(healthy), diagnostics(status))
        if scrubbed:
            self.assertIn("scan scrub finished errors=0 processed=0", lines, diagnostics(status))

    def assert_readonly_rpc(self, *, missing_slot=None):
        with self.serving("serve-ro", missing_slot=missing_slot):
            self.remote("verify")
            denied = self.remote("write", suffix=uuid4().hex, expected=1)
            self.assertIn(f"returned {errno.EROFS} (", denied)
            denied = self.remote("remove", expected=1)
            self.assertIn(f"returned {errno.EROFS} (", denied)

    def test_virtual_disk_lifecycle(self):
        for image in self.images:
            self.attach(image)
        plan = self.operator("plan")
        for slot, image in enumerate(self.images, 1):
            self.assertTrue(f"  {slot}  {image.partition_uuid}  {image.devices[1]}  " in plan,
                            diagnostics(plan))
        blank = self.hashes()
        self.assertIn("requires explicit --confirm-destroy", self.operator("create", expected=1))
        self.assertEqual(self.hashes(), blank, "Unconfirmed create changed a fixture")
        self.operator("create", "--confirm-destroy")
        self.assert_status()
        created = self.hashes()
        self.assertNotEqual(created, blank, "Pool creation did not change disk images")
        refusal = self.operator("create", "--confirm-destroy", expected=1)
        self.assertRegex(refusal, rf"(?m)^disk pool: .* \({errno.EEXIST}\)$")
        self.assertEqual(self.hashes(), created, "Refused overwrite changed a fixture")

        with self.serving("serve"):
            self.remote("write")
            self.remote("verify")
        self.operator("snapshot", "virtual-test")
        self.operator("scrub")
        self.assert_status(scrubbed=True)

        for image in reversed(self.images):
            self.detach(image)
        before = self.hashes()
        for image in reversed(self.images):
            self.attach(image)
        self.assert_status(scrubbed=True)
        self.assert_readonly_rpc()
        for image in reversed(self.images):
            self.detach(image)
        self.assertEqual(self.hashes(), before, "Read-only imports changed a fixture")

        missing_slot = 1
        survivors = [image for slot, image in enumerate(self.images) if slot != missing_slot]
        for image in survivors:
            self.attach(image)
        missing_uuid = self.images[missing_slot].partition_uuid
        self.assertIn(f"Expected exactly one GPT partition with UUID {missing_uuid}",
                      self.operator("status", expected=1))
        for operation, args in (("serve", ("--socket", self.endpoint)),
                                ("create", ("--confirm-destroy",)),
                                ("snapshot", ("degraded-test",)), ("scrub", ()), ("plan", ())):
            with self.subTest(operation=operation):
                output = self.operator(operation, *args, expected=1, missing_slot=missing_slot)
                self.assertIn("A missing member is supported only by status and serve-ro", output)
        self.assert_status(missing_slot=missing_slot)
        self.assert_readonly_rpc(missing_slot=missing_slot)
        for image in reversed(survivors):
            self.detach(image)
        self.assertEqual(self.hashes(), before, "Degraded read-only imports changed a fixture")

        for image in self.images:
            self.attach(image)
        with self.serving("serve"):
            self.remote("remove")
            missing = self.remote("verify", expected=1)
            self.assertIn(f"returned {errno.ENOENT} (", missing)


if __name__ == "__main__":
    unittest.main()
