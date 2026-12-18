"""Build the same engine and verify its pipe protocol on each target OS."""
import json
from importlib.metadata import distribution
from pathlib import Path
import subprocess
import sys
import sysconfig

root = Path(__file__).resolve().parents[1]
build = root / ".build" / "python"
build.mkdir(parents=True, exist_ok=True)
python_license = next(p for p in (
    Path(sys.base_prefix) / "LICENSE.txt",
    Path(sysconfig.get_path("stdlib")) / "LICENSE.txt",
) if p.is_file())
pyinstaller = distribution("pyinstaller")
bootloader_license = next(p.locate() for p in pyinstaller.files if p.name == "COPYING.txt")
(build / "RUNTIME-LICENSES.txt").write_text(
    "Python\n\n" + python_license.read_text(encoding="utf-8")
    + "\n\nPyInstaller\n\n" + bootloader_license.read_text(encoding="utf-8"),
    encoding="utf-8",
)
subprocess.run([
    sys.executable, "-m", "PyInstaller", "--onefile", "--noconfirm",
    "--log-level", "WARN", "--name", "harbor-core",
    "--workpath", str(build / "work"), "--specpath", str(build),
    "--distpath", str(build), str(root / "engine" / "main.py"),
], cwd=root, check=True)
exe = build / ("harbor-core.exe" if sys.platform == "win32" else "harbor-core")
result = subprocess.run([str(exe)], input=b'{"action":"ping"}\n',
                        capture_output=True, timeout=60, check=True)
if json.loads(result.stdout) != {"event": "result", "version": "1.1.0"}:
    raise RuntimeError("unexpected engine response")
print(f"Engine ready: {exe}")
