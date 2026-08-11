# git-to-svn

Small PowerShell and Bash wrappers around `git svn commit-diff`. Each selected
Git commit becomes one SVN revision, using the original Git commit message.
The scripts read Git objects directly and do not run `git reset` or modify the
Git working tree.

## Requirements

- Git with `git-svn`
- Subversion CLI 1.9 or later
- Linear Git history for the commits being synchronized

On some Linux distributions, `git-svn` is a separate package. Git for Windows
currently includes it but prints a warning that the component is no longer
supported by the Git for Windows project.

## Configure the SVN target

Run this once in the Git repository:

```bash
git config git-to-svn.svnUrl https://svn.example.com/project/trunk
```

You can instead pass `--svn-url`/`-SvnUrl`, set `SVN_URL`, or run from a
directory that is also an SVN working copy.

## PowerShell

```powershell
# One commit
D:\path\to\git-to-svn\git-to-svn.ps1 HEAD~2

# Latest three commits, oldest first
D:\path\to\git-to-svn\git-to-svn.ps1 -Last 3

# Inclusive range
D:\path\to\git-to-svn\git-to-svn.ps1 -Start HEAD~5 -End HEAD~2

# Preview or skip confirmation
D:\path\to\git-to-svn\git-to-svn.ps1 -Last 3 -DryRun
D:\path\to\git-to-svn\git-to-svn.ps1 -Last 3 -Yes
```

Use `-GitDir <path>` to run against a repository other than the current
directory, and `-SvnUrl <url>` to override the configured target.

## Bash

On first use, make the script executable:

```bash
chmod +x /path/to/git-to-svn/git-to-svn.sh
```

```bash
# One commit
/path/to/git-to-svn/git-to-svn.sh HEAD~2

# Latest three commits, oldest first
/path/to/git-to-svn/git-to-svn.sh --last 3

# Inclusive range
/path/to/git-to-svn/git-to-svn.sh --range HEAD~5 HEAD~2

# Preview or skip confirmation
/path/to/git-to-svn/git-to-svn.sh --last 3 --dry-run
/path/to/git-to-svn/git-to-svn.sh --last 3 --yes
```

Use `--git-dir <path>` and `--svn-url <url>` to override the defaults.

## Safety rules

- The target SVN tree must represent the parent of the first selected Git
  commit. The wrapper cannot infer this mapping when SVN messages contain no
  Git SHA.
- Root commits and merge commits are rejected.
- `--last N` always means the latest `N` first-parent commits, whether or not
  they were previously synchronized.
- The scripts show the resolved commits and ask for confirmation before the
  first SVN commit. Use dry-run first when uncertain.
- A failed SVN commit stops the sequence immediately. Commits completed before
  the failure remain in SVN.
