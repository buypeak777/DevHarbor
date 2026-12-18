"""Stable, platform-specific vendor releases. Never execute downloaded tools."""

import json
import re
import ssl
import sys
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, HTTPSHandler, Request, build_opener
from xml.etree import ElementTree

_MAVEN = "https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven"
_ZULU = "https://api.azul.com/metadata/v1/zulu/packages/"
_NODE = "https://nodejs.org/dist"
_GRADLE = "https://downloads.gradle.org/distributions"
ORACLE_DOWNLOADS = "https://www.oracle.com/cn/java/technologies/downloads/"
_ARCHIVE = "https://www.oracle.com/java/technologies/javase/jdk{}-archive-downloads.html"
_NUMBER = r"(?:0|[1-9][0-9]{0,4})"
_THREE = rf"[1-9][0-9]{{0,2}}\.{_NUMBER}\.{_NUMBER}"
_MAJOR = r"[1-9][0-9]{0,2}"
_FORMAT = {
    "java": rf"{_MAJOR}(?:\.{_NUMBER}){{2,3}}",
    "maven": _THREE,
    "gradle": rf"{_MAJOR}\.{_NUMBER}(?:\.{_NUMBER})?",
    "node": _THREE,
}


def tls_context() -> ssl.SSLContext:
    context = ssl.create_default_context()
    if sys.platform == "darwin":
        context.load_verify_locations(cafile="/etc/ssl/cert.pem")
    return context


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def _read(url: str) -> bytes:
    limit = 4 << 20
    request = Request(url, headers={"User-Agent": "DevHarbor/1.1 (+https://github.com/buypeak777/DevHarbor)"})
    opener = build_opener(_NoRedirect(), HTTPSHandler(context=tls_context()))
    with opener.open(request, timeout=20) as response:
        data = response.read(limit + 1)
        if response.status != 200 or len(data) > limit:
            raise ValueError("官方发行清单异常")
        return data


def _check(tool, vendor, platform, major):
    if tool not in _FORMAT or platform not in ("mac-arm64", "windows-x64"):
        raise ValueError("不支持的工具或系统架构")
    if (tool == "java" and vendor not in ("oracle", "temurin", "zulu", "")) or (tool != "java" and vendor):
        raise ValueError("不支持的发行商")
    if major and not re.fullmatch(_MAJOR, major):
        raise ValueError("主版本应为正整数")


def _digest(value: str, size=64) -> str:
    value = value.strip().lower()
    if not re.fullmatch(rf"[0-9a-f]{{{size}}}", value):
        raise ValueError("官方校验值无效")
    return value


def _sort_key(version):
    return tuple(map(int, version.split(".")))


def _temurin(mac, major):
    arch, os, ext = ("aarch64", "mac", ".tar.gz") if mac else ("x64", "windows", ".zip")
    low, high = (int(major), int(major) + 1) if major else (8, 100)
    # Adoptium caps this API at 20 even when a larger page size is supplied.
    url = f"https://api.adoptium.net/v3/assets/version/%5B{low}%2C{high}%29?"
    query = urlencode(dict(architecture=arch, image_type="jdk", os=os, vendor="eclipse",
                           jvm_impl="hotspot", release_type="ga", page_size=20))
    for page in range(64):
        try:
            rows = json.loads(_read(f"{url}{query}&page={page}"))
        except HTTPError as exc:
            if exc.code == 404:
                exc.close()
                return
            raise
        for row in rows:
            v = row["version_data"]
            numbers = [v["major"], v["minor"], v["security"]]
            if v.get("patch"):
                numbers.append(v["patch"])
            version = ".".join(map(str, numbers))
            if not re.fullmatch(_FORMAT["java"], version) or not low <= v["major"] < high:
                continue
            prefix = rf"https://github\.com/adoptium/temurin{v['major']}-binaries/releases/download/"
            name = rf"OpenJDK{v['major']}U-jdk_{arch}_{os}_hotspot_[0-9a-z_.-]+"
            for binary in row["binaries"]:
                package = binary["package"]
                link = package["link"]
                if re.fullmatch(prefix + r"jdk(?:[0-9a-z_+.-]|%2[Bb])+/" + name + re.escape(ext), link):
                    yield version, link, package["checksum"]
        if len(rows) < 20:
            return
    raise ValueError("发行清单分页异常")


def _zulu(mac):
    suffix = "macosx_aarch64.tar.gz" if mac else "win_x64.zip"
    query = urlencode(dict(os="macos" if mac else "windows", arch="aarch64" if mac else "x64",
                           archive_type="tar.gz" if mac else "zip", java_package_type="jdk",
                           release_status="ga", availability_types="CA", page_size=1000,
                           javafx_bundled="false", crac_supported="false"))
    for row in json.loads(_read(_ZULU + "?" + query)):
        version = ".".join(map(str, row["java_version"]))
        link = row["download_url"]
        if not re.fullmatch(_FORMAT["java"], version):
            continue
        if not re.fullmatch(r"https://cdn\.azul\.com/zulu/bin/zulu[0-9.]+-ca-jdk"
                            + re.escape(version + "-" + suffix), link):
            continue
        if re.fullmatch(r"[0-9a-f-]{36}", row["package_uuid"]):
            yield version, link, row["package_uuid"]


def _oracle_error(version):
    return ValueError(
        f"Oracle JDK {version} 未提供可直接下载并校验的安装包。"
        f"若需登录或确认许可，请在 {ORACLE_DOWNLOADS} 手工下载后选择本机目录。"
    )


def _oracle_page(url):
    try:
        return _read(url).decode()
    except HTTPError:
        raise
    except (URLError, TimeoutError):
        return _read(url).decode()


def _oracle_packages(html, mac, major):
    # Never extract license-gated data-file attributes or reconstruct /otn/ URLs.
    links = set(re.findall(r'''\shref=["'](https://download\.oracle\.com/java/[A-Za-z0-9_./-]+)["']''', html))
    titles = dict(re.findall(r'''<h[1-6]\s+id=["']java(\d+)["']>\s*Java SE Development Kit ([0-9.]+)''', html))
    platform = "macos-aarch64_bin.tar.gz" if mac else "windows-x64_bin.zip"
    pattern = re.compile(r"https://download\.oracle\.com/java/([0-9]+)/(latest|archive)/jdk-([0-9.]+)_"
                         + re.escape(platform))
    for url in links:
        match = pattern.fullmatch(url)
        if not match or url + ".sha256" not in links:
            continue
        feature, source, version = match.groups()
        if major and feature != major:
            continue
        if source == "latest" and version == feature:
            version = titles.get(feature, "")
        if re.fullmatch(_FORMAT["java"], version) and version.startswith(feature + "."):
            yield version, url, ""


def _oracle(mac, major, requested=""):
    html = _oracle_page(ORACLE_DOWNLOADS)
    latest = list(_oracle_packages(html, mac, major))
    yield from latest
    # An unspecified patch must never silently select an outdated archive
    # when the current release requires a license or an account.
    if requested and requested == major:
        raise _oracle_error(requested)
    found = bool(latest)
    for feature in ([major] if major else ["25", "21", "17"]):
        if int(feature) < 17:
            continue
        try:
            page = _oracle_page(_ARCHIVE.format(feature))
        except HTTPError as exc:
            if exc.code not in (404, 403, 401, 301, 302) and not found:
                raise
            exc.close()
            continue
        except (URLError, TimeoutError):
            if not found:
                raise
            continue
        for record in _oracle_packages(page, mac, feature):
            found = True
            yield record
    if not found:
        raise _oracle_error(major)


def _java(vendor, mac, major, requested=""):
    if vendor in ("oracle", ""):
        return _oracle(mac, major, requested)
    return _zulu(mac) if vendor == "zulu" else _temurin(mac, major)


def list_versions(tool: str, vendor: str, platform: str, major: str = "") -> list[str]:
    _check(tool, vendor, platform, major)
    mac = platform == "mac-arm64"
    if tool == "java":
        versions = (v for v, _, _ in _java(vendor, mac, major))
    elif tool == "node":
        token = "osx-arm64-tar" if mac else "win-x64-zip"
        versions = (row["version"].removeprefix("v") for row in json.loads(_read(f"{_NODE}/index.json"))
                    if token in row["files"])
    elif tool == "maven":
        root = ElementTree.fromstring(_read(f"{_MAVEN}/maven-metadata.xml"))
        versions = (e.text for e in root.findall("./versioning/versions/version"))
    else:
        rows = json.loads(_read("https://services.gradle.org/versions/all"))
        versions = (row["version"] for row in rows if not row.get("broken") and row.get("checksum")
                    and not row.get("snapshot") and row.get("released", True))
    visible = {v for v in versions if v and re.fullmatch(_FORMAT[tool], v)
               and (not major or v.split(".")[0] == major)}
    if tool == "maven":
        # Older archives only supplied weak digests.
        visible = {v for v in visible if _sort_key(v) >= (3, 5, 4)}
    return sorted(visible, key=_sort_key, reverse=True)


def _node(version, mac):
    directory = f"v{version}" if "." in version else f"latest-v{version}.x"
    sums = _read(f"{_NODE}/{directory}/SHASUMS256.txt").decode()
    suffix = "-darwin-arm64.tar.gz" if mac else "-win-x64.zip"
    for line in sums.splitlines():
        fields = line.split()
        if len(fields) != 2 or not fields[1].startswith("node-v") or not fields[1].endswith(suffix):
            continue
        full = fields[1][6:-len(suffix)]
        if re.fullmatch(_THREE, full) and version in (full, full.split(".")[0]):
            return full, f"{_NODE}/v{full}/{fields[1]}", _digest(fields[0])
    raise ValueError("该平台没有匹配的 Node.js 发行包")


def _maven(version, mac):
    name = f"apache-maven-{version}-bin." + ("tar.gz" if mac else "zip")
    link = f"{_MAVEN}/{version}/{name}"
    try:
        checksum = _read(link + ".sha512")
    except HTTPError as exc:
        if exc.code != 404:
            raise
        exc.close()
        link = f"https://archive.apache.org/dist/maven/maven-{version.split('.')[0]}/{version}/binaries/{name}"
        checksum = _read(link + ".sha512")
    return version, link, _digest(checksum.decode(), 128)


def resolve(tool: str, version: str, vendor: str, platform: str) -> dict:
    if tool == "java":
        version = re.sub(r"^(?:1\.8\.0_|8u)([0-9]+)$", r"8.0.\1", version)
    major = version.split(".")[0]
    _check(tool, vendor, platform, major)
    if not re.fullmatch(_FORMAT[tool], version) and not (
        tool in ("java", "node") and re.fullmatch(_MAJOR, version)
    ):
        raise ValueError(f"{tool} 版本格式无效")
    mac = platform == "mac-arm64"
    if tool == "java":
        for full, url, proof in _java(vendor, mac, major, version):
            if version not in (full, full.split(".")[0]):
                continue
            if vendor in ("oracle", ""):
                proof = _read(url + ".sha256").decode()
            elif vendor == "zulu":
                detail = json.loads(_read(_ZULU + proof))
                if detail["download_url"] != url or detail["package_uuid"] != proof:
                    raise ValueError("Zulu 发行清单与校验信息不一致")
                proof = detail["sha256_hash"]
            return dict(version=full, url=url, digest=_digest(proof))
        if vendor in ("oracle", ""):
            raise _oracle_error(version)
        raise ValueError(f"该平台没有匹配的 {vendor} JDK {version}")
    if tool == "node":
        full, url, digest = _node(version, mac)
    elif tool == "maven":
        full, url, digest = _maven(version, mac)
    else:
        full = version
        url = f"{_GRADLE}/gradle-{full}-bin.zip"
        digest = _digest(_read(url + ".sha256").decode())
    return dict(version=full, url=url, digest=digest)
