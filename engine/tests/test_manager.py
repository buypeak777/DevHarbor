import hashlib
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from engine import main, manager


class ManagerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name) / "Tools"
        self.events = []
        self.request = dict(action="install", tool="java", version="25",
                            platform="windows-x64", base=str(self.base))
        self.release = 'IMPLEMENTOR="Oracle Corporation"\nJAVA_VERSION="25.0.5.1"\nOS_ARCH="amd64"\n'
        self.payload()
        self.resolver = patch.object(manager.releases, "resolve", side_effect=self.resolve).start()
        self.download = patch.object(manager, "_download", side_effect=self.fetch).start()
        self.addCleanup(patch.stopall)

    def payload(self, extra=None):
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as archive:
            for filename in ("bin/java.exe", "bin/javac.exe"):
                archive.writestr("jdk-25/" + filename, b"stub")
            archive.writestr("jdk-25/release", self.release)
            if extra:
                archive.writestr(extra, b"injected")
        self.archive = data.getvalue()

    def resolve(self, *args):
        return dict(version="25.0.5.1", url="https://download.oracle.com/example",
                    digest=hashlib.sha256(self.archive).hexdigest())

    def fetch(self, url, output, check, progress):
        output.write_bytes(self.archive)

    def run_request(self, **kwargs):
        return main.run({**self.request, **kwargs}, self.events.append)

    def test_default_oracle_and_exact_version(self):
        result = self.run_request(version="25.0.5.1")
        self.resolver.assert_called_once_with("java", "25.0.5.1", "oracle", "windows-x64")
        self.assertEqual(result["vendor"], "oracle")
        self.assertTrue((Path(result["home"]) / "bin/javac.exe").is_file())
        with self.assertRaises(FileExistsError):
            self.run_request()
        self.assertEqual(self.download.call_count, 1)

    def test_reversible_uninstall_and_collision(self):
        home = Path(self.run_request()["home"])
        removed = self.run_request(action="remove", home=str(home))
        self.assertFalse(home.exists())
        home.mkdir()
        with self.assertRaises(FileExistsError):
            self.run_request(action="restore", token=removed["token"])
        home.rmdir()
        restored = self.run_request(action="restore", token=removed["token"])
        self.assertEqual(Path(restored["home"]), home)

    def test_never_move_external_or_unmarked_tools(self):
        for path in (self.base / "java/25", self.base.parent / "other"):
            path.mkdir(parents=True)
            with self.assertRaises(ValueError):
                self.run_request(action="remove", home=str(path))
            self.assertTrue(path.exists())
        with self.assertRaises(ValueError):
            self.run_request(action="restore", token="../java")

    def test_corrupt_package_never_published(self):
        self.download.side_effect = lambda url, dest, *_: dest.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "校验失败"):
            self.run_request()
        self.assertFalse(any((self.base / "java").iterdir()))
        self.assertFalse(list(self.base.glob(".pending-*")))

    def test_linked_cache_rejected(self):
        self.base.mkdir()
        try:
            (self.base / ".packages").symlink_to(self.base.parent, target_is_directory=True)
        except OSError:
            self.skipTest("symlink unavailable")
        with self.assertRaises(ValueError):
            self.run_request()

    def test_cancel_before_publish(self):
        cancel = self.base.parent / "stop"
        def fetch(*args):
            self.fetch(*args)
            cancel.touch()
        self.download.side_effect = fetch
        with self.assertRaises(InterruptedError):
            self.run_request(cancel=str(cancel))
        self.assertFalse(list(self.base.glob(".pending-*")))
        self.assertFalse(any((self.base / "java").iterdir()))

    def test_reuse_checked_cache_offline(self):
        home = self.run_request()["home"]
        self.run_request(action="remove", home=home)
        self.resolver.side_effect = TimeoutError()
        self.assertEqual(self.run_request()["home"], home)
        self.assertEqual(self.download.call_count, 1)

    def test_vendor_version_architecture_are_checked(self):
        original = self.release
        for value in ("Oracle Corporation", "25.0.5.1", "amd64"):
            self.release = original.replace(value, "wrong")
            self.payload()
            with self.assertRaisesRegex(ValueError, "发行商|版本|架构"):
                self.run_request()

    def test_reject_wrong_patch_before_download(self):
        with self.assertRaisesRegex(ValueError, "版本"):
            self.run_request(version="25.0.1")
        self.download.assert_not_called()

    def test_reject_unsafe_archive(self):
        for name in ("jdk-25/../escaped", "C:/escaped", "/escaped", "jdk-25/..\\x"):
            self.payload(name)
            with self.assertRaisesRegex(ValueError, "路径"):
                self.run_request()

    def test_list_default(self):
        with patch.object(main.releases, "list_versions", return_value=["25.0.5.1"]) as lookup:
            self.assertEqual(self.run_request(action="list")["versions"], ["25.0.5.1"])
            lookup.assert_called_once_with("java", "oracle", "windows-x64", "")
