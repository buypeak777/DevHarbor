import json
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

try:
    import releases
except ModuleNotFoundError:
    from engine import releases


MAC = "mac-arm64"
WIN = "windows-x64"
SHA = "a" * 64


def temurin(major=17, security=21, patch_version=1):
    prefix = f"https://github.com/adoptium/temurin{major}-binaries/releases/download/"
    tag = "jdk8u514-b01" if major == 8 else "jdk-17.0.21.1%2B2"
    suffix = "8u514b01" if major == 8 else "17.0.21.1_2"
    url = f"{prefix}{tag}/OpenJDK{major}U-jdk_x64_windows_hotspot_{suffix}.zip"
    return {
        "version_data": dict(major=major, minor=0, security=security, patch=patch_version),
        "binaries": [{"package": dict(link=url, checksum=SHA)}],
    }


@patch.object(releases, "_read")
class Releases(unittest.TestCase):
    def test_oracle_cn_page_and_architecture(self, read):
        mac = "https://download.oracle.com/java/25/latest/jdk-25_macos-aarch64_bin.tar.gz"
        win = "https://download.oracle.com/java/25/latest/jdk-25_windows-x64_bin.zip"
        latest = '<h3 id="java25">Java SE Development Kit 25.0.5.1 downloads</h3>'
        html = (latest + "".join(f'<a href="{url}"></a><a href="{url}.sha256"></a>'
                                for url in (mac, win))).encode()
        for platform, url in ((MAC, mac), (WIN, win)):
            read.side_effect = [html, SHA.encode()]
            result = releases.resolve("java", "25", "", platform)
            self.assertEqual(result, dict(url=url, digest=SHA, version="25.0.5.1"))
            self.assertEqual(read.call_args_list[-2].args[0], releases.ORACLE_DOWNLOADS)
            read.assert_called_with(url + ".sha256")

    def test_oracle_never_downgrades_gated_latest(self, read):
        html = b'<a class="license-link" data-file="https://download.oracle.com/otn/java/21/jdk.zip"></a>'
        read.return_value = html
        with self.assertRaisesRegex(ValueError, "确认许可"):
            releases.resolve("java", "21", "oracle", MAC)
        read.assert_called_once_with(releases.ORACLE_DOWNLOADS)

    def test_oracle_archive_must_have_exact_platform_and_digest(self, read):
        url = "https://download.oracle.com/java/21/archive/jdk-21.0.12_windows-x64_bin.zip"
        archive = f'<a href="{url}"></a><a href="{url}.sha256"></a>'.encode()
        read.side_effect = [b"", archive, SHA.encode()]
        entry = releases.resolve("java", "21.0.12", "oracle", WIN)
        self.assertEqual(entry["url"], url)
        for html in (archive.replace(b".sha256", b".md5"), archive.replace(b"oracle.com", b"evil.test")):
            read.side_effect = [b"", html]
            with self.assertRaises(ValueError):
                releases.resolve("java", "21.0.12", "oracle", WIN)
        read.side_effect = [b"", archive]
        with self.assertRaises(ValueError):
            releases.resolve("java", "21.0.12", "oracle", MAC)

    def test_temurin_exact_patch(self, read):
        read.return_value = json.dumps([temurin()])
        self.assertEqual(releases.list_versions("java", "temurin", WIN), ["17.0.21.1"])
        self.assertEqual(releases.resolve("java", "17", "temurin", WIN)["version"], "17.0.21.1")
        with self.assertRaises(ValueError):
            releases.resolve("java", "17.0.21", "temurin", WIN)
        self.assertEqual(releases.list_versions("java", "temurin", MAC), [])

    def test_temurin_8_and_pagination(self, read):
        read.side_effect = [json.dumps([temurin()] * 20), json.dumps([temurin(8, 514, 0)])]
        self.assertEqual(releases.list_versions("java", "temurin", WIN), ["17.0.21.1", "8.0.514"])
        self.assertIn("page=1", read.call_args.args[0])
        read.side_effect = None
        read.return_value = json.dumps([temurin(8, 514, 0)])
        self.assertEqual(releases.resolve("java", "1.8.0_514", "temurin", WIN)["version"], "8.0.514")

    def test_bad_source(self, read):
        read.return_value = json.dumps([temurin()]).replace("github.com/", "github.com.example.net/")
        with self.assertRaises(ValueError):
            releases.resolve("java", "17", "temurin", WIN)

    def test_zulu_detail(self, read):
        row = dict(java_version=[17, 0, 21, 1], package_uuid="a" * 36,
                   download_url="https://cdn.azul.com/zulu/bin/zulu17.70.201-ca-jdk17.0.21.1-macosx_aarch64.tar.gz")
        read.side_effect = [json.dumps([row]), json.dumps(dict(row, sha256_hash=SHA))]
        entry = releases.resolve("java", "17.0.21.1", "zulu", MAC)
        self.assertEqual(entry["digest"], SHA)
        read.side_effect = [json.dumps([row]), json.dumps(dict(row, sha256_hash=SHA, package_uuid="0"*36))]
        with self.assertRaises(ValueError):
            releases.resolve("java", "17", "zulu", MAC)

    def test_node_with_major_and_platform(self, read):
        read.return_value = f"{SHA}  node-v22.24.0-win-x64.zip\n".encode()
        entry = releases.resolve("node", "22", "", WIN)
        self.assertEqual(entry["version"], "22.24.0")
        self.assertTrue(entry["url"].endswith("/v22.24.0/node-v22.24.0-win-x64.zip"))
        for version, platform in [("22.23.0", WIN), ("22", MAC)]:
            with self.assertRaises(ValueError):
                releases.resolve("node", version, "", platform)

    def test_node_stable_releases_only(self, read):
        read.return_value = json.dumps([
            dict(version="v22.9.1", files=["win-x64-zip"]),
            dict(version="v22.14.1", files=["win-x64-zip", "osx-arm64-tar"]),
            dict(version="v22.24.0-rc1", files=["win-x64-zip"]),
            dict(version="v21.2.0", files=["win-x64-zip"]),
        ])
        self.assertEqual(releases.list_versions("node", "", WIN, "22"), ["22.14.1", "22.9.1"])
        self.assertEqual(releases.list_versions("node", "", MAC), ["22.14.1"])

    def test_maven_archive(self, read):
        read.side_effect = [HTTPError("url", 404, "", {}, None), (SHA*2).encode()]
        entry = releases.resolve("maven", "3.6.3", "", WIN)
        self.assertTrue(entry["url"].startswith("https://archive.apache.org/dist/maven/maven-3/"))
        self.assertEqual(entry["digest"], SHA * 2)

    def test_no_download_on_invalid_input(self, read):
        for tool, version in [("java", "../17"), ("gradle", "8"), ("node", "22.x"), ("java", "")]:
            with self.assertRaises(ValueError):
                releases.resolve(tool, version, "", WIN)
        read.assert_not_called()

    def test_gradle(self, read):
        read.return_value = json.dumps([
            dict(version="8.14", checksum=SHA, released=True),
            dict(version="8.14.3", checksum=SHA, released=True),
            dict(version="8.14.2", checksum=SHA, broken=True),
            dict(version="8.15-rc-1", checksum=SHA),
        ])
        self.assertEqual(releases.list_versions("gradle", "", MAC), ["8.14.3", "8.14"])
        read.return_value = b"bad hash"
        with self.assertRaises(ValueError):
            releases.resolve("gradle", "8.14", "", WIN)
