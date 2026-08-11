[CmdletBinding(DefaultParameterSetName = "Single")]
param(
    [Parameter(Mandatory = $true, Position = 0, ParameterSetName = "Single")]
    [string]$Commit,

    [Parameter(Mandatory = $true, ParameterSetName = "Range")]
    [string]$Start,

    [Parameter(Mandatory = $true, ParameterSetName = "Range")]
    [string]$End,

    [Parameter(Mandatory = $true, ParameterSetName = "Last")]
    [ValidateRange(1, [int]::MaxValue)]
    [int]$Last,

    [string]$SvnUrl = $env:SVN_URL,
    [string]$GitDir = ".",
    [switch]$DryRun,
    [switch]$Yes
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Invoke-External {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Command,

        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [string]$FailureMessage = "Command failed"
    )

    $output = & $Command @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$FailureMessage (exit code $LASTEXITCODE)"
    }
    return @($output)
}

function Join-Output {
    param([object[]]$Lines)
    return ([string]::Join("`n", @($Lines))).Trim()
}

try {
    foreach ($requiredCommand in @("git", "svn")) {
        if (-not (Get-Command $requiredCommand -ErrorAction SilentlyContinue)) {
            throw "$requiredCommand was not found"
        }
    }

    Invoke-External -Command "git" -Arguments @("svn", "--version") `
        -FailureMessage "git-svn was not found" | Out-Null

    $gitRoot = Join-Output (Invoke-External -Command "git" `
        -Arguments @("-C", $GitDir, "rev-parse", "--show-toplevel") `
        -FailureMessage "Not a Git repository: $GitDir")

    function Invoke-RepoGit {
        param(
            [Parameter(Mandatory = $true)]
            [string[]]$Arguments,
            [string]$FailureMessage = "Git command failed"
        )

        return Invoke-External -Command "git" `
            -Arguments (@("-C", $gitRoot) + $Arguments) `
            -FailureMessage $FailureMessage
    }

    function Resolve-Commit {
        param([Parameter(Mandatory = $true)][string]$Revision)

        return Join-Output (Invoke-RepoGit `
            -Arguments @("rev-parse", "--verify", "$Revision^{commit}") `
            -FailureMessage "Cannot resolve Git commit: $Revision")
    }

    if ([string]::IsNullOrWhiteSpace($SvnUrl)) {
        $configuredUrl = & git -C $gitRoot config --get git-to-svn.svnUrl 2>$null
        if ($LASTEXITCODE -eq 0) {
            $SvnUrl = Join-Output @($configuredUrl)
        }
    }

    if ([string]::IsNullOrWhiteSpace($SvnUrl)) {
        $workingCopyUrl = & svn info --show-item url $gitRoot 2>$null
        if ($LASTEXITCODE -eq 0) {
            $SvnUrl = Join-Output @($workingCopyUrl)
        }
    }

    if ([string]::IsNullOrWhiteSpace($SvnUrl)) {
        throw "SVN URL is required. Use -SvnUrl, SVN_URL, or: git config git-to-svn.svnUrl <url>"
    }

    $commits = @()
    switch ($PSCmdlet.ParameterSetName) {
        "Single" {
            $commits = @(Resolve-Commit -Revision $Commit)
        }
        "Last" {
            $commits = @(Invoke-RepoGit -Arguments @(
                "rev-list",
                "--reverse",
                "--first-parent",
                "--max-count=$Last",
                "HEAD"
            ))
            if ($commits.Count -ne $Last) {
                throw "Requested $Last commits, but the first-parent history is shorter"
            }
        }
        "Range" {
            $startCommit = Resolve-Commit -Revision $Start
            $endCommit = Resolve-Commit -Revision $End
            $startParent = Join-Output (Invoke-RepoGit `
                -Arguments @("rev-parse", "--verify", "$startCommit^") `
                -FailureMessage "The range cannot start at a root commit")
            $commits = @(Invoke-RepoGit -Arguments @(
                "rev-list",
                "--reverse",
                "--first-parent",
                "$startParent..$endCommit"
            ))

            if ($commits.Count -eq 0) {
                throw "The commit range is empty"
            }
            if ($commits[0] -ne $startCommit -or $commits[-1] -ne $endCommit) {
                throw "Start must be on the first-parent path to end"
            }
        }
    }

    $items = @()
    foreach ($resolvedCommit in $commits) {
        $commitLine = Join-Output (Invoke-RepoGit -Arguments @(
            "rev-list", "--parents", "--max-count=1", $resolvedCommit
        ))
        $parts = @($commitLine -split "\s+")
        if ($parts.Count -eq 1) {
            throw "Root commits are not supported: $resolvedCommit"
        }
        if ($parts.Count -gt 2) {
            throw "Merge commits are not supported: $resolvedCommit"
        }
        $items += [pscustomobject]@{
            Commit = $resolvedCommit
            Parent = $parts[1]
        }
    }

    Write-Host "Git repository: $gitRoot"
    Write-Host "SVN target:     $SvnUrl"
    Write-Host "Commits:       $($items.Count)"
    foreach ($item in $items) {
        $summary = Join-Output (Invoke-RepoGit -Arguments @(
            "show", "--no-patch", "--format=  %h %s", $item.Commit
        ))
        Write-Host $summary
    }

    if ($DryRun) {
        Write-Host "Dry run only; SVN was not changed."
        exit 0
    }

    if (-not $Yes) {
        $answer = Read-Host "Commit these changes to SVN? [y/N]"
        if ($answer -notin @("y", "Y")) {
            Write-Host "Cancelled."
            exit 0
        }
    }

    for ($index = 0; $index -lt $items.Count; $index++) {
        $item = $items[$index]
        $svnRevision = Join-Output (Invoke-External -Command "svn" `
            -Arguments @("info", "-r", "HEAD", "--show-item", "revision", $SvnUrl) `
            -FailureMessage "Cannot read the SVN HEAD revision")

        $shortCommit = $item.Commit.Substring(0, 12)
        Write-Host "[$($index + 1)/$($items.Count)] Committing $shortCommit against SVN r$svnRevision..."

        Invoke-RepoGit -Arguments @(
            "svn",
            "commit-diff",
            $item.Parent,
            $item.Commit,
            $SvnUrl,
            "-r",
            $svnRevision,
            "--rmdir"
        ) -FailureMessage "SVN commit failed for $($item.Commit)" | Out-Host
    }

    Write-Host "Done. Synced $($items.Count) Git commit(s) to SVN."
}
catch {
    Write-Error $_.Exception.Message
    exit 1
}
