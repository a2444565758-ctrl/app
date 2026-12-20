# GitHub 注册 + 上传工程 + 云端编译 逐屏点击清单

目标：用 **QQ 邮箱**注册 GitHub，把 `NetSpeedIsland` 工程传上去，用 GitHub Actions 编译出未签名 IPA，最后在 Windows 上用 Sideloadly 签名装到 iPhone。

> 说明：GitHub 界面偶尔会调整措辞。下面按钮名以 2026 年常见界面为准；如果发现文字略有不同，找意思相同的按钮即可。

---

## 第 0 屏：准备

- 用电脑浏览器（Chrome 或 Edge）打开 GitHub。
- 另外开一个标签页登录你的 **QQ 邮箱**，等会儿要收验证信。
- 把 `NetSpeedIsland.zip` 解压到一个好找的文件夹，比如桌面 `NetSpeedIsland`。
- **重要**：解压后确认文件夹里能看到隐藏目录 `.github/workflows/build-unsigned-ipa.yml`。
  - Windows 文件资源管理器：点顶部「查看 → 显示 → 隐藏的项目」。
  - 如果这个隐藏文件夹没传上去，Actions 就不会出现编译工作流。

---

## 第 1 屏：GitHub 注册页

1. 打开 https://github.com
2. 右上角点 **Sign up**（注册）。
3. 依次填写：
   - **Email**：你的 QQ 邮箱，例如 `123456@qq.com`
   - **Password**：设一个 GitHub 专用密码（别和其他网站重复）
   - **Username**：例如 `netspeed-island-你的名字`，只能用小写字母、数字、连字符
4. 可选：取消勾选「Email me updates about GitHub...」减少邮件。
5. 点 **Continue**（或 **Create account**）。

---

## 第 2 屏：人机验证

1. 页面会让你做图片验证，例如「选出所有包含漩涡星系的图片」。
2. 按提示点完图片，点 **Submit** / **Verify**。
3. 如果报错 **Unable to verify your captcha response**：
   - 先换网络（手机热点）、换浏览器、关掉广告拦截插件再试。
   - 还不行就跳到本文最后的「备选：验证过不去怎么办」。

---

## 第 3 屏：验证邮箱

1. 页面显示「Please verify your email address」。
2. 切到 QQ 邮箱标签页：
   - 先找收件箱里来自 GitHub 的邮件，主题一般是 **Verify your email address**。
   - 没有就点 **垃圾邮件 / 广告邮件** 文件夹找。
   - 还没有就回 GitHub 页面点 **Resend verification email**。
3. 打开邮件，点里面的验证链接；如果页面要求输入 6 位验证码，复制邮件里的验证码填进去。
4. 验证通过后 GitHub 会跳转到欢迎页。

---

## 第 4 屏：欢迎 / 新手引导

1. 如果出现选择套餐页面，选 **Free**，点 **Continue**。
2. 后面几屏问你「你是什么角色」「关注什么技术」等，直接点 **Skip** / **Maybe later** 跳过。

---

## 第 5 屏：新建仓库

1. 右上角点 **+** → **New repository**。
2. 填写：
   - **Repository name**：`NetSpeedIsland`（如果重名，改成 ` NetSpeedIsland-你的名字`，去掉前面空格）
   - **Description**：可留空
   - 选中 **Public**（公开仓库 Actions 免费额度更宽裕）
   - **不要**勾选「Add a README file」「Add .gitignore」「Choose a license」
3. 点 **Create repository**。

---

## 第 6 屏：上传工程文件

1. 在「Quick setup」页面点 **uploading an existing file**。
   - 如果没看到，点上方 **Add file** → **Upload files**。
2. 打开文件资源管理器，进入解压后的 `NetSpeedIsland` 文件夹。
3. **选中文件夹里面的所有内容**，拖到网页上传区域。
   - 注意：是拖 `project.yml`、`README.md`、`NetSpeedIsland/`、`NetSpeedIslandWidget/`、`Shared/`、`.github/` 这些**里面的东西**，不要把最外层的 `NetSpeedIsland` 文件夹整个拖进去。
   - 否则网页上会变成 `NetSpeedIsland/NetSpeedIsland/project.yml`，路径就错了。
4. 等所有文件上传完成，页面底部会出现提交框。
5. Commit message 保持默认「Add files via upload」，点 **Commit changes**。

---

## 第 7 屏：确认文件结构

上传完成后，仓库首页应该能看到这些文件/目录：

```
.github/
NetSpeedIsland/
NetSpeedIslandWidget/
Shared/
project.yml
README.md
NO_MAC_GUIDE.md
```

如果没有 `.github/`，说明隐藏文件夹没传上去，需要重新上传：
- 进入 `.github/workflows/`，确认里面有 `build-unsigned-ipa.yml`。
- 可以在仓库页面点 **Add file → Create new file**，路径填 `.github/workflows/build-unsigned-ipa.yml`，把文件内容复制进去再提交。

---

## 第 8 屏：运行云端编译

1. 点仓库顶部的 **Actions** 标签。
2. 左侧 Workflows 列表里应该出现 **Build unsigned IPA**。点它。
3. 右侧点 **Run workflow** 按钮。
4. 下拉框里选分支 `main`（或 `master`），点绿色的 **Run workflow**。
5. 页面会列出这次运行，状态先是黄色圆点，几分钟后变绿色对勾。

---

## 第 9 屏：下载 IPA

1. 点进这次绿色的运行记录。
2. 页面底部 **Artifacts** 区域找到 **NetSpeedIsland-unsigned-IPA**，点它下载一个 zip。
3. 解压这个 zip，得到 `NetSpeedIsland-unsigned.ipa`。
4. 注意：Artifact 默认保存 90 天，尽快下载。

如果状态是红色叉号：
- 点进红色那一步，把日志最后几十行复制给我，我直接改工作流。

---

## 第 10 屏：Windows 上签名安装

1. 打开 https://sideloadly.io/ ，下载 Windows 版并安装。
2. 用数据线连 iPhone，手机弹窗点 **信任此电脑**。
3. 打开 Sideloadly：
   - **Apple ID**：填你 iPhone 上登录的 Apple ID（不是 GitHub 的 QQ 邮箱）
   - 如果开了两步验证，去 https://appleid.apple.com 生成 **App 专用密码**，这里填专用密码
   - **IPA**：点选择框，选刚才下载的 `NetSpeedIsland-unsigned.ipa`
4. 点 **Start**，等它完成签名和安装。
5. 在 iPhone 上：
   - **设置 → 通用 → VPN与设备管理** → 点你的开发者证书 → **信任**
   - iOS 16+：**设置 → 隐私与安全性 → 开发者模式** → 开启并重启
6. 打开 App，点 **开始监控**。

---

## 第 11 屏：7 天后过期了

免费 Apple ID 签名 **7 天有效**。过期后 App 打不开，不用重新编译、不用再碰 GitHub：

- 重新打开 Sideloadly → 选同一个 IPA → 再点一次 **Start** 即可续签。

---

## 备选：验证过不去怎么办

### 情况 A：QQ 邮箱一直收不到验证信
- 检查垃圾邮件、广告邮件。
- QQ 邮箱「设置 → 反垃圾 / 域名白名单」，把 `github.com` 加进去。
- 回 GitHub 点 **Resend verification email**。

### 情况 B：captcha 报 `Unable to verify your captcha response`
1. 在 GitHub 注册页不要填表单，点 **Continue with Google**。
2. 用 Google 账号完成注册。
3. 进入 **Settings → Emails**，添加你的 QQ 邮箱并验证，然后点 **Set as primary email**。
4. 进入 **Settings → Password and authentication**，设置 GitHub 登录密码。
5. 在同一页面解除 Google 账号关联。
6. 之后就可以用 QQ 邮箱 + 密码登录 GitHub。

### 情况 C：Actions 页面找不到 Build unsigned IPA
- 90% 是 `.github/workflows/build-unsigned-ipa.yml` 没传上去，或者被传成了嵌套目录。
- 按第 7 屏检查并补齐。

### 情况 D：GitHub 打开很慢
- 换手机热点。
- 或换浏览器 / 关掉代理插件再试。

### 情况 E：页面提示「请启用 JS 并禁用任何广告拦截器」
意思是 GitHub 的反机器人验证脚本没跑起来。注册页必须用 JavaScript 加载人机验证（Arkose/OctoCAPTCHA），广告拦截、脚本拦截、隐私保护插件会把它挡掉。这不是你邮箱或密码填错了。

按顺序处理：
1. **确认 JavaScript 已开启**
   - Chrome：地址栏输入 `chrome://settings/content/javascript` → 选「网站可以使用 JavaScript」。
   - Edge：地址栏输入 `edge://settings/content/javascript` → 打开「允许（推荐）」。
   - 也可以点地址栏左边的锁图标 → 网站设置 → JavaScript → 允许。
2. **临时关掉扩展**：广告拦截（AdBlock、uBlock Origin 等）、反追踪、网页翻译、脚本管理、隐私保护类插件，全部先暂停，然后刷新注册页。
3. **换干净环境**：用无痕窗口，或新建一个浏览器配置文件再试。不要用微信/QQ/WorkBuddy 的内置浏览器，改用系统 Chrome 或 Edge。
4. **放行验证域名**：如果公司/网络有过滤，确保能访问 `octocaptcha.com` 和 `arkoselabs.com`。可打开 `https://octocaptcha.com/test` 看是否显示「Connection successfully made!」。
5. 再刷新 GitHub 注册页，重新填表并做验证。
