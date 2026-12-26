# QSLMM

Flutter Android 移动端控制台，用于连接 [BH2VSQ/QSLCard-Manager](https://github.com/BH2VSQ/QSLCard-Manager)。

## 基本信息

- Android 应用显示名称：**QSLMM**
- Android Android Application ID / 包名：**`cn.bh2vsq.qslmanager`**
- UI：专业移动控制台风格
- 主色：`#5BCFFA` / `#F5ABB9` / `#FFFFFF`
- 支持：白天 / 夜间模式

## 主要功能

- 概览：QSO、QSL 状态、最近活动
- 日志：搜索、ADIF 导入、完整详情、编辑、QSL 编号颁发
- QSL：QSL 编号搜索、扫码搜索、详情、关联日志、补打
- 扫码：QSL 收发状态处理
- 地址簿：联系人维护、FROM / TO 地址标签推送
- 设置：服务器地址、连接诊断、显示模式

移动端不显示打印队列，但 QSL/地址标签任务仍按服务器 API 推送到 QSLCard-Manager 的打印系统。

## 开发环境

建议使用已安装 Flutter SDK 的 Windows/macOS/Linux 开发环境。

安装依赖：

```bash
flutter pub get
```

## Android 配置

本源码包包含 Flutter/Dart 源码和图标资源。若仓库中尚未生成 Android 主机目录：

```powershell
flutter create . --platforms=android
```

然后应用 Android 包名与应用名称配置：

```powershell
.\tool\configure_android_branding.ps1
```

脚本会将：

```text
Application ID / Namespace
cn.bh2vsq.qslmanager

应用显示名称
QSLMM
```

并调整 `MainActivity` 的 Kotlin/Java 包路径。

## 应用图标

项目中的官方应用图标位于：

```text
assets/icon/qslmm_icon.png
```

Android Launcher Icon 资源已经随源码提供，不依赖额外图标生成命令。执行 Android 品牌配置脚本时会自动把图标复制到 `android/app/src/main/res/mipmap-*`。

## 运行

```bash
flutter run
```

## 构建 Release APK

```bash
flutter clean
flutter pub get
flutter build apk --release
```

生成文件通常位于：

```text
build/app/outputs/flutter-apk/app-release.apk
```

## 服务器地址

默认 API：

```text
http://10.0.2.2:7055/api
```

Android 模拟器访问宿主机时可使用 `10.0.2.2`；真机请填写 QSLCard-Manager 所在设备的局域网地址，例如：

```text
http://192.168.2.209:7055/api
```

APP 会自动规范服务器地址并请求：

```text
http://192.168.2.209:7055/api/health
```

## 发布到 GitHub

不要将以下文件提交到公开仓库：

```text
android/key.properties
*.jks
*.keystore
*.p12
```

如果使用个人签名 keystore，请将其保存在仓库之外。

## 服务端职责

QSLMM 不复制服务端业务规则。打印队列、地址标签模板、QSL 编号、库存状态等业务逻辑由 QSLCard-Manager 服务端负责。


## 应用内检查更新

控制页提供“检查更新”。APP 会访问公开的 GitHub Releases API，检查 `BH2VSQ/QSL_manager_mobile` 的最新正式 Release；GitHub 的 latest release 接口只返回已发布且非草稿、非预发布版本。

Release 中上传 `.apk` 资产后，APP 会显示版本号与 Release Notes，用户可选择下载 APK；下载完成后可选择立即安装。Android 8.0 及以上系统会要求用户允许 QSLMM 安装来自其他来源的应用，这是 Android Package Installer 的系统安全机制。

GitHub Release 标签建议使用 `v0.2.11` 这样的语义化版本，并在 Release Assets 中上传可直接安装的通用 APK。



## 自动构建与发布

GitHub Actions 工作流位于 `.github/workflows/release.yml`。向 `main` 分支 push 后会自动执行依赖安装、静态检查、测试、正式签名 APK 构建，并创建 GitHub Release，同时上传 APK 和 SHA-256 校验文件。

首次启用前需要在 GitHub `Settings -> Secrets and variables -> Actions` 中配置：

```text
ANDROID_KEYSTORE_BASE64
ANDROID_KEYSTORE_PASSWORD
ANDROID_KEY_ALIAS
ANDROID_KEY_PASSWORD
```

具体配置方法见 `docs/GITHUB_ACTIONS_RELEASE.md`。


### 依赖兼容说明

`file_picker 13.x` 使用 `win32 6.x`，因此项目使用 `package_info_plus 10.2.2` 以避免与 Windows 平台依赖产生版本冲突。`package_info_plus 10.2.2` 要求 Flutter >=3.38.1、Java 17、AGP >=8.12.1；本项目已同步 Android 构建工具链。

## 离线数据库与同步

手机端使用 SQLite 保存 QSO 日志、QSL 卡片、卡片关联、地址簿和发件人地址缓存。首次连接服务端时会执行数据初始化同步；后续每 25 秒检查连接并交换增量变更。离线编辑会在 SQLite 事务中同时写入本机记录和待同步变更，并携带修改前的数据快照。服务端按字段合并修改，手机未编辑的字段会保留服务器上的并发更新；同一字段发生冲突时，按更新时间决定保留值。离线扫码会在单个 SQLite 事务中同时更新本机卡片库存状态、关联日志日期并排入同步队列。

地址标签与 QSL 标签都先写入本机持久化打印任务队列。连接服务端后，客户端会使用稳定的 `client_job_id` 自动推送，服务端通过唯一键去重。同步接口为 `POST /api/sync`，服务端会在主数据库和地址数据库中记录变更日志，网页端原有的数据库写入也会进入同步日志。

离线出入库和离线标签任务依赖手机此前成功同步到本地的卡片及关联 QSO 数据。新卡号的分配仍要求服务端可用，以避免多台设备离线分配时发生编号冲突。首次同步会用服务器完整快照校准本地缓存，并保留仍在待同步队列中的本地修改。


## 跨平台数据库备份与局域网服务端发现

手机端和网页端共用 `qsl-manager-pack` v2 / `qsl-manager-portable-database` 格式，双方导出的 `.pack` 文件可以交叉导入。统一数据包含 QSO 日志、QSL 卡片、卡片关联、呼号、地址簿、默认发件人、QSL 序号水印和打印队列；数据段经过 SHA-256、长度和记录数校验。

网页端备份是完整业务快照。导入手机端时会完整重建本地缓存，并重置同步游标，连接服务端后重新校准数据。手机端联网并完成待同步队列后，会优先直接导出服务端完整快照；处于离线状态或仍有未确认操作时，则导出本地缓存快照，并附带待同步修改、同步状态和打印任务。手机缓存包导入网页端时按更新时间和离线修改基线进行增量合并，不会删除手机没有缓存的服务端数据。导入手机端时会恢复待同步队列，重连后自动上传并继续拉取服务端增量更新。旧版 v1 `.pack` 仍可在原平台恢复，新版统一使用 v2 格式。

手机端启动时会检测已保存的服务端地址。若服务端不可达，应用继续使用本地 SQLite 缓存；网络恢复后会自动同步。出入库操作依赖此前已缓存的卡片及关联 QSO；新 QSL 卡号仍必须由服务端颁发，以避免离线编号冲突。

可在“设置 → 服务器连接”扫描局域网内的 QSLCard-Manager 实例并选择连接。发现协议使用 UDP 7056，API 默认使用 TCP 7055。部署网页端时需允许手机访问对应端口。
