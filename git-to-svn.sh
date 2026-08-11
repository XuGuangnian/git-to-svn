#!/usr/bin/env bash

set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  git-to-svn.sh [options] <commit>
  git-to-svn.sh [options] --last <count>
  git-to-svn.sh [options] --range <start> <end>

Options:
  --svn-url <url>   Target SVN URL. Falls back to SVN_URL, Git config
                    git-to-svn.svnUrl, then the current SVN working copy.
  --git-dir <path>  Git repository path (default: current directory).
  --last <count>    Sync the latest count commits, oldest first.
  --range <a> <b>   Sync the inclusive first-parent range [a, b].
  --dry-run         Resolve and display commits without writing to SVN.
  -y, --yes         Skip the confirmation prompt.
  -h, --help        Show this help.

Examples:
  git-to-svn.sh HEAD~2
  git-to-svn.sh --last 3
  git-to-svn.sh --range HEAD~5 HEAD~2
EOF
}

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || die "Missing value for $1"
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
      [[ -z "$mode" ]] || die "Choose only one of <commit>, --last, or --range"
      mode="last"
      last_count="$2"
      shift 2
      ;;
    --range)
      [[ $# -ge 3 ]] || die "--range requires <start> and <end>"
      [[ -z "$mode" ]] || die "Choose only one of <commit>, --last, or --range"
      mode="range"
      range_start="$2"
      range_end="$3"
      shift 3
      ;;
    --dry-run)
      dry_run=true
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
      [[ $# -eq 1 ]] || die "Expected one commit after --"
      [[ -z "$mode" ]] || die "Choose only one of <commit>, --last, or --range"
      mode="single"
      single_ref="$1"
      shift
      ;;
    -*)
      die "Unknown option: $1"
      ;;
    *)
      [[ -z "$mode" ]] || die "Choose only one of <commit>, --last, or --range"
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

command -v git >/dev/null 2>&1 || die "git was not found"
command -v svn >/dev/null 2>&1 || die "svn was not found"
git svn --version >/dev/null || die "git-svn was not found"

git_root=$(git -C "$git_dir" rev-parse --show-toplevel 2>/dev/null) ||
  die "Not a Git repository: $git_dir"

resolve_commit() {
  git -C "$git_root" rev-parse --verify "$1^{commit}" 2>/dev/null ||
    die "Cannot resolve Git commit: $1"
}

if [[ -z "$svn_url" ]]; then
  svn_url=$(git -C "$git_root" config --get git-to-svn.svnUrl || true)
fi
if [[ -z "$svn_url" ]]; then
  svn_url=$(svn info --show-item url "$git_root" 2>/dev/null || true)
fi
[[ -n "$svn_url" ]] || die \
  "SVN URL is required. Use --svn-url, SVN_URL, or: git config git-to-svn.svnUrl <url>"

declare -a commits=()

case "$mode" in
  single)
    commits+=("$(resolve_commit "$single_ref")")
    ;;
  last)
    [[ "$last_count" =~ ^[1-9][0-9]*$ ]] || die "--last must be a positive integer"
    mapfile -t commits < <(
      git -C "$git_root" rev-list --reverse --first-parent \
        --max-count="$last_count" HEAD
    )
    [[ ${#commits[@]} -eq "$last_count" ]] || die \
      "Requested $last_count commits, but the first-parent history is shorter"
    ;;
  range)
    start_commit=$(resolve_commit "$range_start")
    end_commit=$(resolve_commit "$range_end")
    start_parent=$(git -C "$git_root" rev-parse --verify "$start_commit^" 2>/dev/null) ||
      die "The range cannot start at a root commit"
    mapfile -t commits < <(
      git -C "$git_root" rev-list --reverse --first-parent \
        "$start_parent..$end_commit"
    )
    [[ ${#commits[@]} -gt 0 ]] || die "The commit range is empty"
    [[ "${commits[0]}" == "$start_commit" && \
       "${commits[${#commits[@]}-1]}" == "$end_commit" ]] || die \
      "Start must be on the first-parent path to end"
    ;;
esac

declare -a parents=()
for commit in "${commits[@]}"; do
  read -r -a commit_line <<< "$(
    git -C "$git_root" rev-list --parents --max-count=1 "$commit"
  )"
  case ${#commit_line[@]} in
    1) die "Root commits are not supported: $commit" ;;
    2) parents+=("${commit_line[1]}") ;;
    *) die "Merge commits are not supported: $commit" ;;
  esac
done

printf 'Git repository: %s\n' "$git_root"
printf 'SVN target:     %s\n' "$svn_url"
printf 'Commits:       %d\n' "${#commits[@]}"
for commit in "${commits[@]}"; do
  git -C "$git_root" show --no-patch --format='  %h %s' "$commit"
done

if $dry_run; then
  printf 'Dry run only; SVN was not changed.\n'
  exit 0
fi

if ! $assume_yes; then
  [[ -t 0 ]] || die "Confirmation requires a terminal; pass --yes for non-interactive use"
  read -r -p "Commit these changes to SVN? [y/N] " answer
  [[ "$answer" == "y" || "$answer" == "Y" ]] || {
    printf 'Cancelled.\n'
    exit 0
  }
fi

for index in "${!commits[@]}"; do
  commit="${commits[$index]}"
  parent="${parents[$index]}"
  svn_revision=$(svn info -r HEAD --show-item revision "$svn_url") ||
    die "Cannot read the SVN HEAD revision"

  printf '[%d/%d] Committing %s against SVN r%s...\n' \
    "$((index + 1))" "${#commits[@]}" "${commit:0:12}" "$svn_revision"

  git -C "$git_root" svn commit-diff \
    "$parent" "$commit" "$svn_url" \
    -r "$svn_revision" --rmdir || die "SVN commit failed for $commit"
done

printf 'Done. Synced %d Git commit(s) to SVN.\n' "${#commits[@]}"
