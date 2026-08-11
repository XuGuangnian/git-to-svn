# git-to-svn

`git-to-svn` 是对 `git svn commit-diff` 的轻量封装。每个选中的 Git
commit 会对应一个 SVN revision，并使用原始 Git commit message。

脚本直接读取 Git 对象，不执行 `git reset`，也不会修改 Git 工作树。

## 环境要求

- 安装包含 `git-svn` 的 Git
- Subversion CLI 1.9 或更高版本
- 要同步的提交必须是线性历史，脚本会拒绝 merge commit 和 root commit

部分 Linux 发行版会将 `git-svn` 作为独立软件包提供。Git for Windows
目前仍包含该组件，但会提示它不再由 Git for Windows 项目长期维护。

## 配置 SVN 地址

可以在目标 Git 仓库中保存 SVN 地址：

```bash
git config git-to-svn.svnUrl https://svn.example.com/project/trunk
```

也可以通过 `--svn-url`、`-SvnUrl` 或环境变量 `SVN_URL` 指定。如果当前
Git 目录同时是 SVN 工作副本，脚本还会尝试从 `svn info` 自动读取 URL。

## PowerShell

```powershell
# 同步单个提交
D:\path\to\git-to-svn\git-to-svn.ps1 HEAD~2

# 按时间正序同步最新 3 个提交
D:\path\to\git-to-svn\git-to-svn.ps1 -Last 3

# 同步闭区间 [start, end]
D:\path\to\git-to-svn\git-to-svn.ps1 -Start HEAD~5 -End HEAD~2

# 仅预览，不修改 SVN
D:\path\to\git-to-svn\git-to-svn.ps1 -Last 3 -DryRun

# 跳过提交前确认
D:\path\to\git-to-svn\git-to-svn.ps1 -Last 3 -Yes

# 在 SVN message 末尾追加 Git commit 前 8 位
D:\path\to\git-to-svn\git-to-svn.ps1 -Last 3 -AppendGitSha
```

使用 `-GitDir <path>` 可以指定 Git 仓库目录，使用 `-SvnUrl <url>` 可以
覆盖已配置的 SVN 地址。

## Bash

首次使用时增加执行权限：

```bash
chmod +x /path/to/git-to-svn/git-to-svn.sh
```

```bash
# 同步单个提交
/path/to/git-to-svn/git-to-svn.sh HEAD~2

# 按时间正序同步最新 3 个提交
/path/to/git-to-svn/git-to-svn.sh --last 3

# 同步闭区间 [start, end]
/path/to/git-to-svn/git-to-svn.sh --range HEAD~5 HEAD~2

# 仅预览，不修改 SVN
/path/to/git-to-svn/git-to-svn.sh --last 3 --dry-run

# 跳过提交前确认
/path/to/git-to-svn/git-to-svn.sh --last 3 --yes

# 在 SVN message 末尾追加 Git commit 前 8 位
/path/to/git-to-svn/git-to-svn.sh --last 3 --append-git-sha
```

使用 `--git-dir <path>` 可以指定 Git 仓库目录，使用 `--svn-url <url>` 可以
覆盖已配置的 SVN 地址。

## 追加 Git SHA

默认情况下，SVN message 与原始 Git commit message 完全一致。如需增加人工
追踪信息，可显式启用 SHA 追加功能：

```text
原始 Git commit message

Git-Commit: 3fa85f21
```

PowerShell 使用 `-AppendGitSha`，Bash 使用 `--append-git-sha`。该功能只追加
当前 Git commit 的前 8 位，不检查 Git 历史、当前提交区间或 SVN 历史中的
前缀重复，也不使用该标记执行自动映射或幂等判断。

## 安全规则

- 首条 Git commit 的父版本必须与 SVN 目标目录当前内容一致。默认模式不在
  SVN message 中追加 Git SHA，脚本也不会自动建立两套历史的映射关系。
- root commit 和 merge commit 会被拒绝。
- `--last N` 表示当前 `HEAD` 的最近 N 个 first-parent commit，不会判断
  这些提交是否已经同步过。
- 正式提交前脚本会显示解析出的提交列表并要求确认；不确定时先使用
  `--dry-run`。
- 某条 SVN 提交失败后脚本会立即停止，之前已经成功提交的 revision 不会
  回滚。
