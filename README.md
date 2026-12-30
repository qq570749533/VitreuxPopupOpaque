# 锁屏弹窗恢复实心

锁屏弹窗恢复实心：锁屏电源选项窗口背景恢复不透明深灰（thin arm64e / RootHide）

## 基本信息

- 包名：`com.sini.vitreuxpopupopaque`
- 当前版本：`0.0.10`
- 架构：`iphoneos-arm64e`
- 依赖：`firmware (>= 15.0)`
- 构建：GitHub Actions，Intel 免 brew（macos-15-intel）

## 详细说明

让锁屏弹出的电源选项窗口背景变回不透明的深灰色。只处理电源弹窗，不碰手电 / 相机按钮与底部电池长条；兜底扫描有限次后自动停止，不常驻轮询、不额外占用资源。

- Bundle ID：`com.sini.vitreuxpopupopaque`
- 目标进程：`SpringBoard`（`com.apple.springboard`）
- 架构：thin arm64e（iOS 15+）
- 语言：纯 Objective-C runtime，非 ARC，不链接 Substrate

## 工程结构

```
VitreuxPopupOpaque-git/
├── Makefile                       # Theos 构建配置（ARCHS=arm64e；FINALPACKAGE 由 CI 命令行传入）
├── VitreuxPopupOpaque.m           # 全部挂钩与恢复逻辑
├── VitreuxPopupOpaque.plist       # Filter：仅注入 SpringBoard
├── control                        # 包元数据（名称 / 版本 / 依赖 / 描述）
├── README.md
└── .github/workflows/build.yml     # macOS runner 自动编译打包 CI
```

## 工作原理

1. `constructor` 在主线程异步初始化，挂钩 `UIView -didMoveToWindow`，并跑一次兜底扫描。
2. `IsPopupRoot:` 沿继承链判断窗口 `rootViewController` 是否为 `CSQuickWindowRootVC`，只对该弹窗 window 介入。
3. `FixPopupTree:` 遍历弹窗视图树，遇到裸 `UIVisualEffectView`（`effect == nil`）且 `alpha` / `layer.opacity` 低于 1 时拉回 1.0；命中即返回，不递归其子层，不填纯色、不改背景色 / 圆角 / 材质。
4. `ScanPopups` 先读 `quickActionEffects` 偏好（`com.mtac.vitreux`），关闭态直接跳过；除挂载瞬间的即时纠正外，仅在 0.6s、1.6s 各补一次有限兜底扫描，无常驻定时器、无轮询。

## 编译

推送至 `main` 或在 Actions 页手动触发 `Build VitreuxPopupOpaque`；macOS runner 自动准备 Theos 与 iOS 16.5 SDK、编译、ad-hoc SHA256 签名、xz -9 重打包并上传 `.deb`。

本地编译（需已装好 Theos 与 16.5 SDK）：

```sh
export THEOS=/path/to/theos
make package FINALPACKAGE=1
```

## 验收口径

- deb 内路径仅 `Library/MobileSubstrate/DynamicLibraries/`，不写死 `/var/jb` 前缀。
- 单切片 arm64e，一个 `LC_CODE_SIGNATURE`（ad-hoc，cryptid=0），不二次 strip。
- 手电 / 相机按钮、底部电池长条不在挂钩与扫描范围内。
