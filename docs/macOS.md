# DevHarbor 1.0 使用指南（macOS）

个人开发环境管理器，适用于 **macOS 14 或更新版本的 Apple Silicon Mac**。使用 Swift、SwiftUI、AppKit 和 Swift Package Manager，应用无需第三方 Swift 包或常驻后台服务。应用标识为 `local.devharbor.personal`。

## 首次使用

1. 打开发布包 `DevHarbor-macos-arm64.dmg`，将 DevHarbor 拖入「应用程序」，然后打开。应用仅使用 ad hoc 签名，未经 Apple Developer ID 签名或公证。如果系统阻止启动，请先确认下载来源并核对同一版本的 `SHA256SUMS.txt`，再到「系统设置 → 隐私与安全性」查看提示。
2. 「本机软件」会列出已发现的工具。可用文件夹按钮添加安装根目录，或填写下表支持的版本并选择「安装」。已有目录会保留。
3. 点右上角「选择项目」，也可按 Command + O，选择包含 `pom.xml`、`build.gradle(.kts)` 或 `package.json` 的根目录。扫描只读文件，不运行构建脚本。
4. 在「开发工具」选择本机版本或填写目标版本。点击「保存方案」保存手工选择。「安装缺失项」逐项绑定成功的安装，失败项保留错误。单独在「本机软件」下载不会改变当前项目绑定。
5. 在「独立终端」检查 `java -version`、`javac -version` 和 `echo "$JAVA_HOME"`。终端使用独立的 zsh 和工具搜索路径，不改系统环境或登录脚本。没有选择 JDK 时此入口不可用。
6. 仅对可信项目使用「构建验证」。有 Wrapper 时优先使用 `gradlew` 或 `mvnw`，否则需要选择相应的本机工具。运行 `test` 会执行项目代码，可能访问网络、写入依赖缓存和构建目录。返回码为零仅说明命令成功，须同时检查是否有实际测试用例。

## 安装来源

| 工具 | 可输入版本示例 | 官方下载来源 | 摘要校验 |
| --- | --- | --- | --- |
| Oracle JDK（默认） | `25`、`25.0.5.1` | [Oracle 中国](https://www.oracle.com/cn/java/technologies/downloads/) | SHA-256 |
| Temurin、Zulu | `17`、`21` | Eclipse Adoptium、Azul | SHA-256 |
| Maven | `3.9.11` | Maven Central | SHA-512 |
| Gradle | `7.6.4`、`8.8` | Gradle 官方发行站 | SHA-256 |
| Node.js | `22`、`22.11.0` | nodejs.org 的 darwin-arm64 发行包 | SHA-256 |

可选择完整 JDK 小版本。需要登录或确认许可的包请通过 Oracle 官网获取。版本范围或动态表达式需要手工指定数字版本。项目导出仅含版本，其他机器需要自行核对发行商。

## 本机数据

- 工具保存在用户应用支持目录下的 `DevHarbor/Tools/<工具>/<版本>`，JDK 目录名另含发行商。临时解压完成后再发布到目标目录，已有目标不会被覆盖。
- `Tools/.packages` 保存归档和摘要，`Tools/.recycle` 保存已卸载的受管工具。复装时重新验证摘要。仅使用可信缓存，摘要无法证明被一同替换过的归档和校验文件的来源。
- 最近项目、手工添加目录和项目版本路径由应用偏好设置保存，按项目根路径区分。移动项目后需重新选择。删除最近项目记录不会删除项目文件。
- 「导出环境方案」生成仅含工具和版本的 JSON，不含本地路径、镜像、凭据或软件包。导入合并至当前选择，保留项目 Wrapper，确认后再「保存方案」。支持的示例如下。

```json
{
  "schema": 1,
  "tools": {
    "java": "17",
    "maven": "3.9.11",
    "node": "22"
  }
}
```

## IDE 和网络

「IDEA 配置」读取已有的 Project SDK 与 Gradle JVM。请使用 IDEA 中已注册的 SDK 名称，关闭相关项目再确认同步。应用更新 `.idea/misc.xml` 和已有的 `.idea/gradle.xml`，事先创建同目录的 `*.devharbor-*.bak`。出现多目标、异常链接或损坏配置时会拒绝写入。需要手工恢复时先退出 IDEA，核对备份后还原对应 XML。

「镜像与代理」仅用于当前项目在应用内发起的构建，不改变全局设置或软件安装源。切换项目或退出后清空。填写镜像或 HTTP 代理会让 Maven 使用临时 `settings.xml`，不读取默认用户配置中的私服凭据。Gradle 镜像重定向针对 Maven Central。地址不能包含账号密码，代理格式为 `http://主机:端口`。

## 现有限制

- Spring 配置识别涵盖 MySQL、Redis、Nacos、RabbitMQ。结果仅代表存在配置线索，不检测实际连接、启停或安装中间件。最多查看 32 个一级子模块、32 份 Spring 配置，每个文件上限 1 MiB。
- 兼容性提示参考 Gradle 的 Java 运行时范围，无法完整解析父 POM、动态 Gradle 逻辑或所有工具链。项目编译目标和运行构建工具所需的 JDK 可能不同。
- 独立终端和构建进程可访问当前用户文件。镜像、代理和测试输出仅用于本次运行。构建最多等待 10 分钟，保留末尾的诊断输出。分享构建日志前自行检查敏感信息。

## 从源码构建

需要 Apple Silicon Mac 和支持 Swift Testing 的 Xcode 或 Command Line Tools。开发时使用 Swift 6.3.3，包采用 Swift 5 语言模式。

```sh
python3 -m pip install -r engine/requirements-build.txt
python3 -m unittest discover -s engine/tests
swift run DevHarbor
bash Scripts/Test.sh
bash Scripts/Package.sh
```

测试脚本会为纯 Command Line Tools 环境设置 Swift Testing 框架、宏插件和动态库路径。打包结果位于 `dist/DevHarbor-macos-arm64.dmg`，脚本检查签名与磁盘映像校验和。

`Sources/DevHarbor` 包含界面和工作台状态，`Sources/HarborKit` 负责工具发现、项目扫描、引擎桥接与构建。Python 3.14 引擎在 `engine` 下，发布包无需预装 Python。
