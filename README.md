# 灵动岛网速监控（自写、无广告）

这是一个完整的 iOS App + Widget Extension 源码工程，用 ActivityKit 在灵动岛显示实时上下行网速。

## 先说清楚

**我不能在这个 Windows 环境里直接产出可安装的 IPA。** iOS 安装包必须由 macOS + Xcode 编译，并用你自己的 Apple ID 签名。我能做的是把完整工程写好，你在 Mac 上按下面步骤操作即可得到安装包。

**没有 Mac 的用户请直接看 [NO_MAC_GUIDE.md](NO_MAC_GUIDE.md)**：用 GitHub Actions 的云端 macOS 编译，再用 Windows 上的 Sideloadly 签名安装，全程不需要自己的 Mac。

## 目录结构

```
NetSpeedIsland/
├── project.yml                      # XcodeGen 工程描述
├── build.sh                         # 一键生成 .xcodeproj
├── archive_and_export.sh            # 归档并导出 IPA
├── Shared/
│   └── NetSpeedAttributes.swift     # App 与 Widget 共用的数据模型
├── NetSpeedIsland/
│   ├── NetSpeedIslandApp.swift      # App 入口
│   ├── ContentView.swift            # 界面
│   ├── NetSpeedService.swift        # 采样、实时活动、后台保活
│   ├── NetSpeedIsland-Bridging-Header.h
│   └── Info.plist
└── NetSpeedIslandWidget/
    ├── NetSpeedIslandWidget.swift   # 灵动岛 / 锁屏视图
    └── Info.plist
```

## 在 Mac 上生成并安装

1. 安装 Xcode（App Store），再安装 XcodeGen：

   ```bash
   brew install xcodegen
   ```

2. 进入本目录并生成工程：

   ```bash
   cd /path/to/NetSpeedIsland
   bash build.sh
   ```

3. 用 Xcode 打开生成的 `NetSpeedIsland.xcodeproj`。

4. 选中 **NetSpeedIsland** target → **Signing & Capabilities**：
   - Team 选你的 Apple ID（免费的 Personal Team 即可）。
   - 如果 `com.example.NetSpeedIsland` 已被占用，改成一个唯一 Bundle ID。

5. iPhone 打开「设置 → 隐私与安全性 → 开发者模式」并开启，USB 连上 Mac。

6. Xcode 左上角选择你的 iPhone，点 Run。首次安装后到：
   「设置 → 通用 → VPN与设备管理 → 开发者 App」信任证书。

## 导出 IPA

方法 A（图形界面）：Xcode → Product → Archive → Distribute App → Development → 导出。

方法 B（命令行）：

```bash
bash archive_and_export.sh 你的TEAM_ID
```

TEAM_ID 在 developer.apple.com/account → Membership 查看。输出在 `build/ipa/NetSpeedIsland.ipa`。

## 功能说明

- 用 `getifaddrs` 读取网络接口计数器，每秒差分得到实时上下行速率。
- 用 `NWPathMonitor` 自动识别 Wi-Fi（`en0`）或蜂窝（`pdp_ip0`）。
- 灵动岛 compact 视图显示下载速度，长按展开可看上下行、接口和累计流量。
- **后台保活开关**：开启后会申请「始终允许」定位权限，让 App 在后台继续更新灵动岛；会很耗电。关闭后切到后台更新会暂停。
- Live Activity 最长 8 小时自动结束，需要重新点「开始监控」。

## 限制

- 免费 Apple ID：签名 7 天有效，每台设备最多 3 个侧载 App。
- 灵动岛需要 iPhone 14 Pro 及更新机型。
- Windows 无法编译或签名 iOS App；我也无法代替你用你的 Apple ID 签名。
- 若打算上架 App Store，后台定位保活和 `getifaddrs` 用法有审核风险；个人自用没问题。
- 需要修改 Bundle ID 时，编辑 `project.yml` 里的 `PRODUCT_BUNDLE_IDENTIFIER`，或在 Xcode 里改。
