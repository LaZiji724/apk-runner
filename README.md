# APK Runner

把 APK 拖进窗口（或双击 `.apk`），自动启动 Android、安装并打开。不是完整的手机模拟器，只负责把一个应用跑起来。

## 用法

- 拖 `.apk` / `.xapk` / `.apks` / `.apkm` 到窗口或 Dock 图标，或点窗口选文件，或在 Finder 里用它打开
- 退出（⌘Q）会保存 Android 状态，下次启动约 6 秒；关掉模拟器窗口后可以再拖新的 APK
- 菜单 **Android**：切换性能档位、停止、重置数据、查看日志

## 它是怎么做到轻量的

- App 本身只有约 360 KB，空闲占用约 10 MB 内存、0% CPU
- Android 部分直接复用本机已有的 Android SDK（`~/Library/Android/sdk`，需要 emulator、platform-tools 和一个 arm64 系统镜像），不额外下载
- 使用独立的精简 AVD：720p、2 核、2 GB、宿主机 GPU 渲染，无 SD 卡、无机身边框
- 首次启动后自动停掉不需要的 Google 应用（Gmail、YouTube、照片、搜索等），保留 Play 服务、Chrome、输入法和 WebView，空闲 CPU 约 3~6%
- 用自己的 adb 端口（5038）和模拟器端口（5584），不会和 Android Studio 冲突

## 构建

```bash
./build.sh
```

只需要 Xcode / Command Line Tools 自带的 Swift，产物是 `APKRunner.app`。

## 数据与卸载

所有数据在 `~/Library/Application Support/APKRunner`（约 2 GB，含快照）。删掉这个文件夹和 `APKRunner.app` 即可完全卸载。

## 已知限制

- 目前只在 Apple 芯片上测过。Apple 芯片只能跑 arm64-v8a，只带 32 位 ARM 库（armeabi-v7a）的旧 APK 装不上
- 应用要求的 API 高于系统镜像（当前 API 33）时会装不上，需要在 SDK Manager 里装更新的 arm64 镜像
- 没检测到 Android SDK 时不会自动下载，会提示缺什么
- 模拟器里没法直接用 Mac 的中文输入法打字，可以在 Mac 上复制后粘贴（剪贴板是共享的）
