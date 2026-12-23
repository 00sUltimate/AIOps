import base64
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import sync_bundle


class BundleTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.current = self.root / "current"
        self.aws = self.enterContext(patch.object(subprocess, "check_output"))

    def install(self, revision="a", *, extra=None, missing=None, corrupt=False):
        def get_object(command):
            self.assertIn("--expected-bucket-owner", command)
            self.assertIn("k6/current.tar.gz", command)
            path = Path(command[-1])
            with tarfile.open(path, "w:gz") as archive:
                for name in sorted(sync_bundle.REQUIRED - {missing}):
                    entry = tarfile.TarInfo(name)
                    entry.size = 1
                    archive.addfile(entry, io.BytesIO(revision.encode()))
                if extra:
                    archive.addfile(extra, io.BytesIO(b"x"))
            checksum = base64.b64encode(hashlib.sha256(path.read_bytes()).digest()).decode()
            return json.dumps({"Metadata": {"revision": revision * 40},
                               "ChecksumSHA256": "bad" if corrupt else checksum})

        self.aws.side_effect = get_object
        sync_bundle.sync("test", "123456789012", "ap-northeast-2", self.root)

    def test_replacement_and_rollback(self):
        self.install()
        first = self.current.resolve()
        self.install("b")
        self.assertEqual((self.current / "REVISION").read_text().strip(), "b" * 40)
        self.assertEqual((first / "scripts/run.sh").read_text(), "a")
        self.install()
        self.assertEqual((self.current / "scripts/run.sh").read_text(), "a")
        self.assertFalse((self.current / "data/users.json").exists())

    def test_failure_preserves_active_version(self):
        self.install()
        first = self.current.resolve()
        for kwargs in ({"corrupt": True}, {"missing": "scripts/run.sh"}):
            with self.assertRaises(ValueError):
                self.install("b", **kwargs)
            self.assertEqual(self.current.resolve(), first)
        self.aws.side_effect = subprocess.CalledProcessError(1, "aws")
        with self.assertRaises(subprocess.CalledProcessError):
            sync_bundle.sync("test", "123456789012", "ap-northeast-2", self.root)
        self.assertEqual(self.current.resolve(), first)

    def test_reject_unexpected_paths_duplicates_and_links(self):
        for name in ("../outside", "data/users.json", ".env", "scripts/run.sh"):
            entry = tarfile.TarInfo(name)
            entry.size = 1
            with self.assertRaises(ValueError):
                self.install(extra=entry)
        link = tarfile.TarInfo("scripts/run.sh")
        link.type = tarfile.SYMTYPE
        link.linkname = "/etc/passwd"
        with self.assertRaises(ValueError):
            self.install(extra=link, missing=link.name)
        self.assertFalse(self.current.exists())
