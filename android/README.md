# Android 工程说明

本目录包含 QSLMM 的 Flutter Android 构建配置。

- 应用显示名称：QSLMM
- Android Application ID：`cn.bh2vsq.qslmanager`
- Launcher Icon：`app/src/main/res/mipmap-*/ic_launcher.png`
- 图标源：项目根目录 `assets/icon/qslmm_icon.png`

## 当前 Android 工具链

- Flutter：3.50.0 或更高版本（CI 固定使用 3.50.4）
- Dart：3.14.0 或更高版本
- Android Gradle Plugin：9.3.1
- Gradle Wrapper：9.5.0
- Java/JDK：17
- Kotlin：使用 AGP 9 Built-in Kotlin，不再显式应用 Kotlin Gradle Plugin

如需更换图标，替换 `assets/icon/qslmm_icon.png` 后同步更新 `app/src/main/res/mipmap-*` 下的 `ic_launcher.png` 与 `ic_launcher_round.png`。

## 依赖兼容说明

`file_picker 13.x` 使用独立的平台实现包；`package_info_plus 10.2.2`、`mobile_scanner 7.4.2` 和当前锁定的 `shared_preferences_android` 版本支持 AGP 9 Built-in Kotlin。升级 Android 插件依赖后，仍需在 GitHub Actions 中验证 `flutter build apk --release`。
