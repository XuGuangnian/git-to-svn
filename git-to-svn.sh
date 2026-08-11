#!/usr/bin/env bash

set -euo pipefail

usage() {
  cat <<'EOF'
用法：
  git-to-svn.sh [options] <commit>
  git-to-svn.sh [options] --last <count>
  git-to-svn.sh [options] --range <start> <end>

选项：
  --svn-url <url>   SVN 目标 URL。依次回退到 SVN_URL、Git 配置
                    git-to-svn.svnUrl，以及当前 SVN 工作副本的 URL。
  --git-dir <path>  Git 仓库目录（默认：当前目录）。
  --last <count>    按时间正序同步最近 count 个提交。
  --range <a> <b>   同步闭区间 [a, b] 的 first-parent 提交。
  --append-git-sha  在 SVN message 末尾追加 Git commit 前 8 位。
  --dry-run         解析并显示提交列表，不修改 SVN。
  -y, --yes         跳过提交前确认。
  -h, --help        显示帮助。

示例：
  git-to-svn.sh HEAD~2
  git-to-svn.sh --last 3
  git-to-svn.sh --range HEAD~5 HEAD~2
EOF
}

die() {
  printf '错误：%s\n' "$*" >&2
  exit 1
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || die "$1 缺少参数值"
}

git_dir="."
svn_url="${SVN_URL:-}"
mode=""
single_ref=""
range_start=""
range_end=""
last_count=""
dry_run=false
assume_yes=false
append_git_sha=false
message_file=""

# 发生错误或收到中断信号时，也要删除包含提交信息的临时文件。
cleanup() {
  if [[ -n "$message_file" && -f "$message_file" ]]; then
    rm -f -- "$message_file"
  fi
}
trap cleanup EXIT HUP INT TERM

while [[ $# -gt 0 ]]; do
  case "$1" in
    --svn-url)
      require_value "$@"
      svn_url="$2"
      shift 2
      ;;
    --git-dir)
      require_value "$@"
      git_dir="$2"
      shift 2
      ;;
    --last)
      require_value "$@"
      [[ -z "$mode" ]] || die "<commit>、--last、--range 只能选择一种"
      mode="last"
      last_count="$2"
      shift 2
      ;;
    --range)
      [[ $# -ge 3 ]] || die "--range requires <start> and <end>"
      [[ -z "$mode" ]] || die "<commit>、--last、--range 只能选择一种"
      mode="range"
      range_start="$2"
      range_end="$3"
      shift 3
      ;;
    --dry-run)
      dry_run=true
      shift
      ;;
    --append-git-sha)
      append_git_sha=true
      shift
      ;;
    -y|--yes)
      assume_yes=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      [[ $# -eq 1 ]] || die "-- 后必须跟一个 commit"
      [[ -z "$mode" ]] || die "<commit>、--last、--range 只能选择一种"
      mode="single"
      single_ref="$1"
      shift
      ;;
    -*)
      die "未知选项：$1"
      ;;
    *)
      [[ -z "$mode" ]] || die "<commit>、--last、--range 只能选择一种"
      mode="single"
      single_ref="$1"
      shift
      ;;
  esac
done

[[ -n "$mode" ]] || {
  usage >&2
  exit 1
}

command -v git >/dev/null 2>&1 || die "未找到 git"
command -v svn >/dev/null 2>&1 || die "未找到 svn"
git svn --version >/dev/null || die "未找到 git-svn"

git_root=$(git -C "$git_dir" rev-parse --show-toplevel 2>/dev/null) ||
  die "不是 Git 仓库：$git_dir"

resolve_commit() {
  git -C "$git_root" rev-parse --verify "$1^{commit}" 2>/dev/null ||
    die "无法解析 Git commit：$1"
}

if [[ -z "$svn_url" ]]; then
  svn_url=$(git -C "$git_root" config --get git-to-svn.svnUrl || true)
fi
if [[ -z "$svn_url" ]]; then
  svn_url=$(svn info --show-item url "$git_root" 2>/dev/null || true)
fi
[[ -n "$svn_url" ]] || die \
  "必须指定 SVN URL。可使用 --svn-url、SVN_URL，或执行：git config git-to-svn.svnUrl <url>"

declare -a commits=()

case "$mode" in
  single)
    commits+=("$(resolve_commit "$single_ref")")
    ;;
  last)
    [[ "$last_count" =~ ^[1-9][0-9]*$ ]] || die "--last 必须是正整数"
    mapfile -t commits < <(
      git -C "$git_root" rev-list --reverse --first-parent \
        --max-count="$last_count" HEAD
    )
    [[ ${#commits[@]} -eq "$last_count" ]] || die \
      "请求同步 $last_count 个提交，但 first-parent 历史不足"
    ;;
  range)
    start_commit=$(resolve_commit "$range_start")
    end_commit=$(resolve_commit "$range_end")
    start_parent=$(git -C "$git_root" rev-parse --verify "$start_commit^" 2>/dev/null) ||
      die "范围不能从 root commit 开始"
    mapfile -t commits < <(
      git -C "$git_root" rev-list --reverse --first-parent \
        "$start_parent..$end_commit"
    )
    [[ ${#commits[@]} -gt 0 ]] || die "提交范围为空"
    [[ "${commits[0]}" == "$start_commit" && \
       "${commits[${#commits[@]}-1]}" == "$end_commit" ]] || die \
      "start 必须位于 end 的 first-parent 路径上"
    ;;
esac

declare -a parents=()
for commit in "${commits[@]}"; do
  read -r -a commit_line <<< "$(
    git -C "$git_root" rev-list --parents --max-count=1 "$commit"
  )"
  case ${#commit_line[@]} in
    1) die "不支持 root commit：$commit" ;;
    2) parents+=("${commit_line[1]}") ;;
    *) die "不支持 merge commit：$commit" ;;
  esac
done

# 先展示完整同步计划，避免误把已经同步过的提交再次提交。
printf 'Git 仓库：%s\n' "$git_root"
printf 'SVN 目标：%s\n' "$svn_url"
printf '提交数量：%d\n' "${#commits[@]}"
if $append_git_sha; then
  printf 'SHA 追加：已启用（Git-Commit: 前 8 位）\n'
else
  printf 'SHA 追加：未启用\n'
fi
for commit in "${commits[@]}"; do
  git -C "$git_root" show --no-patch --format='  %h %s' "$commit"
done

if $dry_run; then
  printf '仅预览，SVN 未修改。\n'
  exit 0
fi

if ! $assume_yes; then
  [[ -t 0 ]] || die "确认操作需要终端；非交互执行请传入 --yes"
  read -r -p "确认将这些提交同步到 SVN？[y/N] " answer
  [[ "$answer" == "y" || "$answer" == "Y" ]] || {
    printf '已取消。\n'
    exit 0
  }
fi

for index in "${!commits[@]}"; do
  commit="${commits[$index]}"
  parent="${parents[$index]}"
  message_arguments=()

  if $append_git_sha; then
    message_file=$(mktemp "${TMPDIR:-/tmp}/git-to-svn-message.XXXXXX")
    original_message=$(git -C "$git_root" log -1 --format=%B "$commit")
    printf '%s\n\nGit-Commit: %.8s\n' \
      "$original_message" "$commit" > "$message_file"
    message_arguments=(-F "$message_file")
  fi

  svn_revision=$(svn info -r HEAD --show-item revision "$svn_url") ||
    die "无法读取 SVN HEAD revision"

  printf '[%d/%d] 正在基于 SVN r%s 提交 %s...\n' \
    "$((index + 1))" "${#commits[@]}" "$svn_revision" "${commit:0:12}"

  git -C "$git_root" svn commit-diff \
    "$parent" "$commit" "$svn_url" \
    -r "$svn_revision" --rmdir "${message_arguments[@]}" ||
    die "SVN 提交失败：$commit"

  cleanup
  message_file=""
done

printf '完成：已将 %d 个 Git commit 同步到 SVN。\n' "${#commits[@]}"
