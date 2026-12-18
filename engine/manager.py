"""Per-user installations shared by both desktop clients."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import time
from urllib.parse import urlsplit
import urllib.request
import uuid

if __package__:
    from . import archives, releases
else:
    import archives
    import releases

MARKER = ".devharbor.json"
MAX_BYTES = 1 << 30
TOOLS = ("java", "maven", "gradle", "node")
PLATFORMS = ("mac-arm64", "windows-x64")


def _plain_dir(path, create=False):
    if path.is_symlink() or (hasattr(path, "is_junction") and path.is_junction()):
        raise ValueError(f"拒绝操作链接目录 {path}")
    if create:
        path.mkdir(parents=True, mode=0o700, exist_ok=True)
    if not path.is_dir():
        raise ValueError(f"无效的工具目录 {path}")
    return path


def _root(value):
    path = Path(value)
    if not path.is_absolute() or path == path.parent or ".." in path.parts:
        raise ValueError("需要本机工具目录的绝对路径")
    return _plain_dir(path, True)


def _metadata(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 4096:
        raise ValueError("缺少受管安装记录")
    meta = json.loads(path.read_bytes())
    if not isinstance(meta, dict):
        raise ValueError("安装记录无效")
    return meta


def _name(tool, version, vendor):
    if tool not in TOOLS or not isinstance(version, str) or not re.fullmatch(
        r"[1-9][0-9]{0,3}(?:\.[0-9]{1,6}){0,3}", version
    ):
        raise ValueError("工具或版本格式无效")
    if tool == "java":
        if vendor not in ("oracle", "temurin", "zulu"):
            raise ValueError("不支持此 JDK 发行商")
        return version + "-" + vendor
    if vendor:
        raise ValueError("发行商仅适用于 Java")
    return version


def _destination(base, meta):
    tool = meta.get("tool")
    name = _name(tool, meta.get("version"), meta.get("vendor", ""))
    return _plain_dir(base / tool, True) / name


def _unused(path):
    if os.path.lexists(path):
        raise FileExistsError(f"目标已存在，未覆盖 {path.name}")


def remove(base, home, tool):
    base = _root(base)
    source = Path(home)
    if tool not in TOOLS or source.parent != base / tool or source.name in ("", ".."):
        raise ValueError("仅能移除 DevHarbor 管理的工具")
    _plain_dir(source.parent)
    _plain_dir(source)
    record = _metadata(source / MARKER)
    if record.get("tool") != tool or _destination(base, record) != source:
        raise ValueError("工具与安装记录不一致")
    token = uuid.uuid4().hex
    target = _plain_dir(base / ".recycle", True) / token
    _unused(target)
    source.rename(target)
    return {"token": token, **_summary(record)}


def restore(base, token):
    if not re.fullmatch(r"[a-f0-9]{32}", token):
        raise ValueError("无效的恢复标识")
    base = _root(base)
    source = _plain_dir(_plain_dir(base / ".recycle") / token)
    record = _metadata(source / MARKER)
    target = _destination(base, record)
    _unused(target)
    source.rename(target)
    return {"home": str(target), **_summary(record)}


def _summary(record):
    return {k: record[k] for k in ("tool", "version", "vendor")}


class HTTPSRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urlsplit(newurl).scheme != "https":
            raise ValueError("拒绝非 HTTPS 重定向")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _download(url, output, check, progress):
    parts = urlsplit(url)
    if parts.scheme != "https" or not parts.hostname or parts.username:
        raise ValueError("无效的官方发行包地址")
    client = urllib.request.build_opener(HTTPSRedirect(), urllib.request.HTTPSHandler(context=releases.tls_context()))
    request = urllib.request.Request(url, headers={"User-Agent": "DevHarbor/1.1"})
    with client.open(request, timeout=35) as response, output.open("xb") as dest:
        total = int(response.headers.get("Content-Length", 0))
        if total > MAX_BYTES:
            raise ValueError("发行包超过 1 GiB")
        start = time.monotonic()
        last = received = 0
        while True:
            check()
            block = response.read(128 * 1024)
            if not block:
                break
            received += len(block)
            if received > MAX_BYTES:
                raise ValueError("发行包超过 1 GiB")
            dest.write(block)
            now = time.monotonic()
            if now - last > .5 or received == total:
                size = received / (1 << 20)
                speed = size / max(.05, now - start)
                percent = f"{received * 100 / total:.0f}%" if total else ""
                progress(f"下载 {percent}  {size:.1f} MiB · {speed:.1f} MiB/s")
                last = now
        if not received or total and received != total:
            raise ValueError("下载不完整，请重试")


def _verified(path, digest, check):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_BYTES:
        return False
    h = hashlib.sha512() if len(digest) == 128 else hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            check()
            h.update(block)
    return h.hexdigest() == digest


def install(base, tool, version, vendor, platform, cancel, progress):
    def check():
        if cancel and os.path.lexists(cancel):
            raise InterruptedError("安装已取消")

    check()
    base = _root(base)
    requested = _name(tool, version, vendor)
    if platform not in PLATFORMS:
        raise ValueError("不支持的平台")
    cache = _plain_dir(_plain_dir(base / ".packages", True) / platform, True)
    index = cache / f"{tool}-{requested}.json"
    progress(f"查询 {vendor or tool} {version}")
    try:
        release = releases.resolve(tool, version, vendor, platform)
    except (OSError, TimeoutError) as error:
        if not index.is_file():
            raise
        progress("网络不可用，核验已缓存的发行包")
        previous = _metadata(index)
        release = {"version": previous["version"], "digest": previous["digest"]}
        if not re.fullmatch("[a-f0-9]{64}|[a-f0-9]{128}", release["digest"]):
            raise ValueError("离线记录无效") from error
    check()
    resolved = release["version"]
    if resolved != version and not (tool in ("node", "java") and version.isdigit()
                                    and resolved.startswith(version + ".")):
        raise ValueError("发行源返回的版本与请求不一致")
    digest = release["digest"].lower()
    if not re.fullmatch("[a-f0-9]{64}|[a-f0-9]{128}", digest):
        raise ValueError("官方校验值无效")
    record = dict(tool=tool, version=resolved, vendor=vendor, platform=platform, digest=digest)
    target = _destination(base, record)
    _unused(target)
    cached = cache / digest
    with tempfile.TemporaryDirectory(prefix=".pending-", dir=base, ignore_cleanup_errors=True) as temp:
        work = Path(temp)
        archive = work / "archive"
        if cached.is_file() and not cached.is_symlink() and cached.stat().st_size <= MAX_BYTES:
            shutil.copyfile(cached, archive)
        downloaded = not _verified(archive, digest, check)
        if downloaded:
            if "url" not in release:
                raise ValueError("缓存缺失或损坏，请联网重试")
            archive.unlink(missing_ok=True)
            progress(f"正在下载 {vendor or tool} {resolved}")
            _download(release["url"], archive, check, progress)
            if not _verified(archive, digest, check):
                raise ValueError("发行包校验失败，未安装")
        progress(f"{resolved} 校验通过，正在解压")
        home = archives.unpack(archive, work / "extracted", tool, platform, check)
        if vendor == "oracle":
            archives.check_oracle(home, resolved, platform)
        with (home / MARKER).open("x", encoding="utf-8") as marker:
            json.dump(record, marker)
        check()
        _plain_dir(target.parent)
        _unused(target)
        home.rename(target)
        try:
            if downloaded:
                archive.replace(cached)
            tmp = work / "index"
            tmp.write_text(json.dumps(record), encoding="utf-8")
            tmp.replace(index)
        except OSError:
            progress("已安装，未能更新离线缓存")
    return {"home": str(target), **_summary(record)}
