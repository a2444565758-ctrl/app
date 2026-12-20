# 没有 Mac 怎么装到 iPhone

思路：**用 GitHub Actions 的 macOS 云机器编译出未签名 IPA → 下载到 Windows → 用 Sideloadly 在你的电脑上用自己的 Apple ID 签名并安装**。全程不需要你有 Mac，也不需要付费开发者账号。

## 方案 B：完全不用 GitHub（找任意一台 Mac）

我已经把工程打成 `NetSpeedIsland.zip`，并放了一个 `一键编译.command` 脚本。你只要把 zip 发给任何有 Mac 的朋友，或者自己租一台云 Mac（MacinCloud 等），解压后：

```bash
cd NetSpeedIsland
chmod +x 一键编译.command
./一键编译.command
```

脚本会自动装 XcodeGen、生成工程、编译出未签名的 `NetSpeedIsland-unsigned.ipa`，并打开所在文件夹。把那个 IPA 发回给你，再按下面「三、在 Windows 上签名并安装」操作即可。这和 GitHub 方案产出的 IPA 完全一样。

## 方案 A：用 GitHub Actions（下面步骤）

## 一、准备 GitHub 仓库

1. 注册/登录 GitHub：https://github.com
2. 新建一个仓库，建议选 **Public**（公开仓库的 Actions 免费额度更宽裕；私有仓库每月也有约 300 分钟 macOS 额度，够用）。
3. 把本目录 `NetSpeedIsland/` 里的**所有文件**上传到这个仓库，包括隐藏目录 `.github/workflows/build-unsigned-ipa.yml`。
   - 网页上传时可以直接把整个文件夹拖进去。
   - 或者本地装 Git 后执行：
     ```bash
     git init
     git add .
     git commit -m "init"
     git remote add origin https://github.com/你的用户名/你的仓库.git
     git push -u origin main
     ```

## 二、在云端编译出 IPA

1. 打开仓库页面 → 顶部 **Actions** 标签。
2. 左侧选 **Build unsigned IPA** → 右侧点 **Run workflow** → 再点绿色 **Run workflow**。
3. 等几分钟，任务变成绿色对勾后，点进这次运行。
4. 页面底部 **Artifacts** 里找到 `NetSpeedIsland-unsigned-IPA`，下载并解压。
   - 得到 `NetSpeedIsland-unsigned.ipa`。
   - 注意：Artifact 默认保存 90 天，尽快下载。

## 三、在 Windows 上签名并安装

1. 下载并安装 Sideloadly（Windows 版）：https://sideloadly.io/
2. 用数据线把 iPhone 连到电脑，手机上弹窗点「信任此电脑」。
3. 打开 Sideloadly：
   - 在 **Apple ID** 一栏填你的 Apple ID。
   - 如果开了两步验证，建议去 https://appleid.apple.com 生成一个 **App 专用密码**，这里填专用密码而不是登录密码。
   - 在 IPA 选择框里选刚才下载的 `NetSpeedIsland-unsigned.ipa`。
4. 点 **Start**，等它完成签名和安装。
5. 手机上到：
   - 「设置 → 通用 → VPN与设备管理」→ 点你的开发者证书 → 信任。
   - iOS 16+ 还需要「设置 → 隐私与安全性 → 开发者模式」→ 开启并重启。
6. 打开 App，点「开始监控」。灵动岛需要 iPhone 14 Pro 及更新机型。

## 四、过期了怎么办

免费 Apple ID 签名 **7 天有效**，每台设备最多 3 个侧载 App。过期后 App 打不开，不用重新编译：

- 重新打开 Sideloadly，选同一个 IPA，再点一次 **Start** 即可续签。

## 五、不想用 GitHub 的替代方案

- 找有 Mac 的朋友，把工程拷过去，按 `README.md` 里的 `bash build.sh` 生成工程并编译出 IPA，再发给你用 Sideloadly 签名。
- 租用云端 Mac（MacinCloud、MacStadium 等），装 Xcode 后运行 `build.sh` 和 `archive_and_export.sh`。
- 加入 Apple Developer Program（年费）后用 Xcode Cloud 构建，但这需要付费账号，且流程更重。

## 六、常见坑

- Actions 报错：先看网页上的日志，把最后几十行贴给我，我直接改。
- Sideloadly 提示 Apple ID 错误：大概率是两步验证，改用 App 专用密码。
- 安装后打不开：确认已经「信任开发者」并开启了「开发者模式」。
- 灵动岛没显示：确认机型是 iPhone 14 Pro 或更新，且 App 里点了「开始监控」。
