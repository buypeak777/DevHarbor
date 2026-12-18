"""Extract vendor archives in a private, disposable staging directory."""
import os
from pathlib import Path, PureWindowsPath
import re
import shutil
import stat
import tarfile
import zipfile

MAX_EXPANDED = 4 << 30
MAX_ENTRIES = 100_000


def _entry(name, size, count, total):
    if (not name or name.startswith("/") or "\\" in name or ":" in name
            or ".." in name.split("/") or "\0" in name):
        raise ValueError("压缩包路径异常")
    if os.name == "nt" and any(
        os.path.isreserved(part) if hasattr(os.path, "isreserved")
        else PureWindowsPath(part).is_reserved()
        for part in name.split("/") if part not in ("", ".")
    ):
        raise ValueError("压缩包含 Windows 保留名称")
    if size < 0 or count > MAX_ENTRIES or total + size > MAX_EXPANDED:
        raise ValueError("压缩包超过解压限制")
    return total + size


def _zip(package, dest, check):
    total = 0
    with zipfile.ZipFile(package) as archive:
        for n, item in enumerate(archive.infolist(), 1):
            check()
            total = _entry(item.filename, item.file_size, n, total)
            mode = item.external_attr >> 16
            if stat.S_ISLNK(mode):
                raise ValueError("ZIP 不允许符号链接")
            path = dest / item.filename
            if item.is_dir():
                path.mkdir(parents=True, exist_ok=True)
                continue
            path.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(item) as source, path.open("xb") as output:
                shutil.copyfileobj(source, output, 256 * 1024)
            if mode & 0o111:
                path.chmod(0o755)


def _tar(package, dest, check):
    total = 0
    with tarfile.open(package, "r:gz") as archive:
        for n, item in enumerate(archive, 1):
            check()
            total = _entry(item.name, item.size, n, total)
            if not (item.isfile() or item.isdir() or item.issym() or item.islnk()):
                raise ValueError("不支持特殊文件")
            archive.extract(item, dest, filter="data")


def check_home(home: Path, tool: str, platform: str):
    if platform == "windows-x64":
        commands = {"java": ["bin/java.exe", "bin/javac.exe"], "node": ["node.exe"],
                    "maven": ["bin/mvn.cmd"], "gradle": ["bin/gradle.bat"]}
    else:
        commands = {"java": ["bin/java", "bin/javac"], "node": ["bin/node"],
                    "maven": ["bin/mvn"], "gradle": ["bin/gradle"]}
    for entry in commands[tool]:
        exe = home / entry
        if (not exe.is_file() or exe.is_symlink() or not exe.resolve().is_relative_to(home.resolve())
                or (platform == "mac-arm64" and not os.access(exe, os.X_OK))):
            raise ValueError(f"安装包缺少有效入口 {entry}")


def check_oracle(home, version, platform):
    release = home / "release"
    if release.is_symlink() or not release.is_file() or release.stat().st_size > 65536:
        raise ValueError("无法核实 Oracle JDK 发行信息")
    fields = dict(re.findall(r'^([A-Z_]+)="([^"]*)"$', release.read_text(encoding="utf-8"), re.M))
    if fields.get("IMPLEMENTOR") != "Oracle Corporation":
        raise ValueError("发行商不符，已取消 Oracle JDK 安装")
    if fields.get("JAVA_VERSION") != version:
        raise ValueError("Oracle JDK 版本已变化，请刷新版本列表")
    architectures = ("aarch64", "arm64") if platform == "mac-arm64" else ("amd64", "x86_64")
    if fields.get("OS_ARCH") not in architectures:
        raise ValueError("Oracle JDK 架构与所选平台不符")


def unpack(package: Path, dest: Path, tool: str, platform: str, check) -> Path:
    dest.mkdir(mode=0o700)
    if zipfile.is_zipfile(package):
        _zip(package, dest, check)
    else:
        _tar(package, dest, check)
    roots = [p for p in dest.iterdir() if p.name != "__MACOSX"]
    if len(roots) != 1 or not roots[0].is_dir() or roots[0].is_symlink():
        raise ValueError("发行包根目录异常")
    root = roots[0]
    if tool == "java" and platform == "mac-arm64":
        candidates = [root / "Contents/Home", *root.glob("*.jdk/Contents/Home"), root]
        root = next((p for p in candidates if (p / "bin/javac").is_file()), root)
    if root.is_symlink() or not root.resolve().is_relative_to(dest.resolve()):
        raise ValueError("安装包路径超出解压目录")
    check_home(root, tool, platform)
    for subdir, dirs, files in os.walk(root):
        check()
        for filename in dirs + files:
            path = Path(subdir, filename)
            if path.is_symlink() and not path.resolve().is_relative_to(root.resolve()):
                raise ValueError("压缩包链接超出工具目录")
    return root
