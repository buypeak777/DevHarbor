# DevHarbor

[English](README.md) · 简体中文 · [版本发布](https://github.com/buypeak777/DevHarbor/releases) · [MIT 许可证](LICENSE)

**按项目管理 JDK、Maven、Gradle 和 Node.js 版本。** 老服务用 JDK 8，新接口用 JDK 21，两个终端可以同时工作。DevHarbor 按项目目录保存工具选择，只为新开的终端设置 `JAVA_HOME` 和 `PATH`，不改系统环境变量，也不影响已经打开的终端。

[下载 Windows x64 版 ZIP](https://github.com/buypeak777/DevHarbor/releases/latest/download/DevHarbor-windows-x64.zip) · [下载 macOS 14+ Apple Silicon 版 DMG](https://github.com/buypeak777/DevHarbor/releases/latest/download/DevHarbor-macos-arm64.dmg) · [SHA-256 校验值](https://github.com/buypeak777/DevHarbor/releases/latest/download/SHA256SUMS.txt)

两个平台均使用**简体中文界面**。Windows 可执行文件未签名。macOS 应用仅使用 ad hoc 签名，未经 Apple Developer ID 签名或公证。运行前请对照同一版本的 `SHA256SUMS.txt` 核对下载文件。

![DevHarbor 在 macOS 上的项目工作台](docs/images/macOS.png)

## 软件中心

macOS 和 Windows 内置同一个 Python 安装引擎，无需预装 Python。Windows 请完整解压，保留同目录下的 `DevHarbor.exe` 和 `harbor-core.exe`。

默认通过 [Oracle 中国区](https://www.oracle.com/cn/java/technologies/downloads/) 查询 Oracle JDK。可选主版本或最多四段的完整版本。实际归档来自 Oracle 官方服务器，安装前请确认对应版本的许可。需要登录或单独确认许可的版本请使用官网，不会自动切换厂商或降级。其他可选发行商包括 Temurin 和 Zulu。

![Windows 软件中心使用 Oracle 在线版本列表](docs/images/oracle.png)

升级时先并行安装新版本，再切换项目绑定。卸载会把新版引擎管理的工具移至本机回收区，保留恢复能力和磁盘占用。旧版和外部安装不由此入口删除。

Windows 版会分别展示项目要求和本机完整版本。比如项目要求 Node.js 22，本机候选显示 22.24.0。

![Windows 工具检测和 Node.js 完整版本](docs/images/windows.png)

## 快速开始

1. Windows 用户解压 ZIP，运行 `DevHarbor.exe`，默认浏览器会打开本机界面。macOS 用户打开 DMG，将 DevHarbor 拖入「应用程序」后启动。
2. 点击「选择项目」，选中项目根目录。DevHarbor 会读取版本文件、Maven 和 Gradle 构建声明、Wrapper 配置及 `package.json`。扫描期间不会运行构建脚本。
3. 点击「管理版本」。macOS 在配置缺失或冲突时会显示「查看修复方案」。选择已安装的工具或安装缺失版本，然后点击「保存方案」。项目自带的 Maven 或 Gradle Wrapper 优先于本机安装的版本。
4. 打开「独立终端」，运行 `java -version` 和 `javac -version`。再为另一个项目打开独立终端，核对两个终端各自使用的 JDK。

## 平台能力

| 功能 | Windows x64 | macOS 14+ Apple Silicon |
| --- | --- | --- |
| 界面 | 默认浏览器访问本机回环地址 | 原生 SwiftUI 和 AppKit 应用 |
| 项目方案、工具发现与安装 | 支持 | 支持 |
| 独立终端 | 命令提示符（cmd） | zsh |
| Gradle 运行时与 JDK 兼容性提示 | 支持 | 支持 |
| 同步 IntelliJ IDEA 项目 SDK 和 Gradle JVM | 暂不支持 | 支持 |
| 应用内运行 Maven 或 Gradle 自动化测试 | 暂不支持 | 支持 |
| 复用校验通过的工具安装包缓存 | 支持 | 支持 |

静态扫描可能无法解析继承或动态计算的版本。项目的 Java 编译目标与运行 Gradle 所需的 JDK 也可能不同。独立终端中的命令和应用内测试拥有当前用户的权限，请只运行可信代码。

## 从源码构建

两个平台都需要 Python 3.14。激活虚拟环境后，在仓库根目录运行 `python -m pip install -r engine/requirements-build.txt` 和 `python -m unittest discover -s engine/tests -v`。打包脚本会构建引擎并检查启动结果。

- **Windows** 安装 Go 1.24 或更新版本，在 [windows](windows) 目录运行 `go test ./...`，再回到仓库根目录，用 PowerShell 运行 `./Scripts/PackageWindows.ps1`。
- **macOS** 安装支持 Swift Testing 的 Swift 工具链，在仓库根目录运行 `bash Scripts/Test.sh` 和 `bash Scripts/Package.sh`。安装来源、IDEA 同步和数据存储详见 [macOS 使用指南](docs/macOS.md)。

[发布工作流](.github/workflows/release.yml) 负责两个平台的测试和打包。推送以 `v` 开头的版本标签时，工作流会发布安装包和对应的 SHA-256 校验值。
