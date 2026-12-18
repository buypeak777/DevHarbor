"""One line of JSON in, progress and one terminal event out."""
import json
import os
import re
import sys
import urllib.error

if __package__:
    from . import manager, releases
else:
    import manager
    import releases


def emit(event, **payload):
    data = dict(event=event, **payload)
    sys.stdout.buffer.write((json.dumps(data, ensure_ascii=False) + "\n").encode())
    sys.stdout.buffer.flush()


def run(req, progress):
    if not isinstance(req, dict) or any(not isinstance(v, str) for v in req.values() if v is not None):
        raise ValueError("请求格式无效")
    action = req["action"]
    if action == "ping":
        return {"version": "1.1.0"}
    if action == "restore":
        return manager.restore(req["base"], req["token"])
    tool = req["tool"]
    if action == "remove":
        return manager.remove(req["base"], req["home"], tool)
    target = req.get("platform") or ("windows-x64" if os.name == "nt" else "mac-arm64")
    vendor = req.get("vendor") or ("oracle" if tool == "java" else "")
    if action == "list":
        versions = releases.list_versions(tool, vendor, target, req.get("major") or "")
        return {"versions": versions, "vendor": vendor}
    if action == "install":
        version = req["version"]
        if tool == "java":
            version = re.sub(r"^(?:1\.8\.0_|8u)([0-9]+)$", r"8.0.\1", version)
        return manager.install(req["base"], tool, version, vendor, target, req.get("cancel"), progress)
    raise ValueError("未知操作")


def main():
    try:
        line = sys.stdin.buffer.readline(65537)
        if len(line) > 65536:
            raise ValueError("请求过大")
        result = run(json.loads(line), lambda message: emit("progress", message=message))
        emit("result", **result)
        return 0
    except urllib.error.HTTPError as exc:
        reason = f"官方发行源返回 HTTP {exc.code}"
    except (urllib.error.URLError, TimeoutError):
        reason = "无法连接官方发行源，请检查网络后重试"
    except (TypeError, KeyError, json.JSONDecodeError):
        reason = "请求或发行清单格式无效"
    except Exception as exc:
        reason = str(exc) or type(exc).__name__
    emit("error", message=reason[:500])
    return 1


if __name__ == "__main__":
    sys.exit(main())
