# Android 工具链说明

本项目已迁移到 Android Gradle Plugin 9 的 Built-in Kotlin，不再由应用模块显式应用 Kotlin Gradle Plugin（KGP）。

当前构建工具链：

- Flutter：3.50.0 或更高版本（CI 固定使用 3.50.4）
- Dart：3.14.0 或更高版本
- Android Gradle Plugin：9.3.1
- Gradle Wrapper：9.5.0
- Kotlin：由 AGP 9 Built-in Kotlin 提供，不再在 `settings.gradle.kts` 中声明独立 KGP 版本
- Java/JDK：17

## Kotlin 配置

- `android/app/build.gradle.kts` 不再应用 `org.jetbrains.kotlin.android`。
- Kotlin JVM 目标在 `android {}` 外部通过 `kotlin.compilerOptions` 设置为 JVM 17。
- `android/gradle.properties` 设置 `android.builtInKotlin=true`。
- `android.newDsl=false` 暂时保留，Built-in Kotlin 与新的 AGP DSL 是两项独立迁移；本次只迁移 Kotlin，不同时更改 Android DSL。

## CI

`.github/workflows/release.yml` 使用 Flutter 3.50.4、Java 17，并执行 `flutter pub get`、`flutter analyze`、`flutter test` 和 Release APK 构建。

本地环境应使用 Flutter 3.50.0 或更新的 stable 版本。若构建失败并明确指出某个第三方 Flutter 插件仍应用 KGP，应检查该插件的版本和 Android Gradle 脚本，再升级到已迁移的版本；不要通过重新给主工程添加 KGP 来绕过问题。

## Flutter 3.50 工具链兼容修复

Flutter 3.47 与 AGP 9.1.1 的 Built-in Kotlin 组合会检测到 AGP 内置 KGP 2.2.10，并因低于 Flutter 3.47 所要求的 2.2.20 而失败。项目现统一升级到 Flutter 3.50.4、AGP 9.3.1 和 Gradle 9.5.0。Flutter 3.50 在 `android.builtInKotlin=true` 时跳过独立 KGP 版本校验，因此继续使用 AGP 提供的 Built-in Kotlin，不重新应用 `org.jetbrains.kotlin.android`。
