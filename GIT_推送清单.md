# 用 Git 命令行上传（绕过网页上传报错）

网页上传文件夹报 `Something went really wrong, and we can't process that file` 时，用命令行最省事。我已经在**你这台电脑**上把工程初始化成 Git 仓库并提交好了，你只需要生成令牌并推送。

## 1. 生成 GitHub 访问令牌（PAT）

1. 登录 GitHub → 右上角头像 → **Settings（设置）**
2. 左侧最底部 **Developer settings（开发者设置）**
3. **Personal access tokens → Tokens (classic)**
4. 点 **Generate new token (classic)**
5. 填写：
   - Note：`ios-build`
   - Expiration：90 days
   - 勾选 **repo**（整个大项，下面全勾）
6. 点 **Generate token**，**立刻复制**那串 `ghp_...` 令牌（只显示一次）。

## 2. 推送工程

打开 **Git Bash**（开始菜单搜 Git Bash），逐行执行：

```bash
cd "D:/workbyddy/2026-12-18-20-47-52/NetSpeedIsland"
git remote add origin https://github.com/a2444565758-ctrl/app.git
git push -u origin main --force
```

执行 `git push` 时会弹登录框：
- Username：你的 GitHub 用户名 `a2444565758-ctrl`
- Password：粘贴刚才复制的 `ghp_...` 令牌（不是 GitHub 登录密码）

> `--force` 会用本地完整工程覆盖远程仓库（就是你刚才网页传的那 4 个文件），这是预期行为。

## 3. 确认推送成功

刷新仓库首页，应该能看到这些文件夹：
```
.github/
NetSpeedIsland/
NetSpeedIslandWidget/
Shared/
```

然后点顶部 **Actions / 操作** → **Build unsigned IPA** → **Run workflow** → 选 `main` → 绿色按钮。等变成绿色对勾，下载 Artifacts 里的 IPA。

## 4. 如果 push 报网络错误

在 Git Bash 里先执行（如果你用了代理工具，端口按实际改）：

```bash
git config --global http.proxy http://127.0.0.1:7897
git config --global https.proxy http://127.0.0.1:7897
```

再重新执行 `git push`。没用代理就跳过这步。

或者换手机热点再试。
