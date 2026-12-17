# DevHarbor

English · [简体中文](README.zh-CN.md) · [Releases](https://github.com/buypeak777/DevHarbor/releases) · [MIT](LICENSE)

**Give each project its own JDK, Maven, Gradle and Node.js versions.** Keep a legacy service on JDK 8 and a new API on JDK 21, with both terminals open at once. DevHarbor remembers the tools for each project folder and sets `JAVA_HOME` and `PATH` for the new session. Your system settings and existing shells stay unchanged.

[Windows x64 · ZIP](https://github.com/buypeak777/DevHarbor/releases/latest/download/DevHarbor-windows-x64.zip) · [macOS 14+ Apple Silicon · DMG](https://github.com/buypeak777/DevHarbor/releases/latest/download/DevHarbor-macos-arm64.dmg) · [SHA-256 checksums](https://github.com/buypeak777/DevHarbor/releases/latest/download/SHA256SUMS.txt)

Both interfaces use **Simplified Chinese**. The Windows executable is unsigned. The macOS app uses an ad hoc signature and has no Developer ID signature or Apple notarization. Check your download against `SHA256SUMS.txt` from the same release.

![DevHarbor project workspace on macOS](docs/images/macOS.png)

On Windows, the project can request Node.js 22 while the installed version column shows the full release, such as 22.24.0.

![Windows tool detection with the Node.js patch version](docs/images/windows.png)

## Quick start

1. On Windows, extract the ZIP and run `DevHarbor.exe`. The local interface opens in your default browser. On macOS, open the DMG and drag DevHarbor to Applications.
2. Click **选择项目** (Choose project) and select the root folder. DevHarbor reads version files, Maven and Gradle declarations, wrappers and `package.json` without running build scripts.
3. Open **管理版本** (Manage versions). On macOS, this button may read **查看修复方案** (Review fixes). Pick installed tools or install missing versions, then click **保存方案** (Save profile). A project wrapper takes precedence over a local Maven or Gradle installation.
4. Open **独立终端** (Project terminal) and run `java -version` and `javac -version`. Repeat for another project to verify each terminal uses its own JDK.

## Platform support

| Feature | Windows x64 | macOS 14+ Apple Silicon |
| --- | --- | --- |
| Interface | Local browser UI served on loopback | Native SwiftUI and AppKit app |
| Project profiles, tool discovery and installation | Yes | Yes |
| Project terminal | Command Prompt | zsh |
| Gradle runtime and JDK compatibility hints | Yes | Yes |
| IntelliJ IDEA project SDK and Gradle JVM sync | Unavailable | Yes |
| Run Maven or Gradle tests from the app | Unavailable | Yes |
| Reuse cached tool downloads | Unavailable | Yes |

Static checks can miss inherited or dynamic versions. A project's Java compilation target may differ from the JDK needed to run Gradle. Commands in a project terminal and in-app tests run with your user permissions. Only run code you trust.

## Build from source

- **Windows** · With Go 1.24+ installed, run `go test ./...` in [windows](windows), then run `./Scripts/PackageWindows.ps1` from the repository root in PowerShell.
- **macOS** · With a Swift toolchain that includes Swift Testing, run `bash Scripts/Test.sh` and `bash Scripts/Package.sh` from the repository root. See the [macOS guide in Chinese](docs/macOS.md) for setup, IDE sync and storage details.

The [release workflow](.github/workflows/release.yml) tests and packages both platforms. Version tags trigger publication of the packages and their SHA-256 checksums.
