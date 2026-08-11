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
    [switch]$AppendGitSha,
    [switch]$DryRun,
    [switch]$Yes
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$messageFile = $null
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

function Invoke-External {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Command,

        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [string]$FailureMessage = "命令执行失败"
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
            throw "未找到 $requiredCommand"
        }
    }

    Invoke-External -Command "git" -Arguments @("svn", "--version") `
        -FailureMessage "未找到 git-svn" | Out-Null

    $gitRoot = Join-Output (Invoke-External -Command "git" `
        -Arguments @("-C", $GitDir, "rev-parse", "--show-toplevel") `
        -FailureMessage "不是 Git 仓库：$GitDir")

    function Invoke-RepoGit {
        param(
            [Parameter(Mandatory = $true)]
            [string[]]$Arguments,
            [string]$FailureMessage = "Git 命令执行失败"
        )

        return Invoke-External -Command "git" `
            -Arguments (@("-C", $gitRoot) + $Arguments) `
            -FailureMessage $FailureMessage
    }

    function Resolve-Commit {
        param([Parameter(Mandatory = $true)][string]$Revision)

        return Join-Output (Invoke-RepoGit `
            -Arguments @("rev-parse", "--verify", "$Revision^{commit}") `
            -FailureMessage "无法解析 Git commit：$Revision")
    }

    function Write-SvnMessageFile {
        param(
            [Parameter(Mandatory = $true)]
            [string]$Revision,

            [Parameter(Mandatory = $true)]
            [string]$Path
        )

        # 原始 message 由 Git 直接写入文件，避免 PowerShell 5.1 重新解码中文。
        $gitProcess = Start-Process -FilePath "git" `
            -ArgumentList @("log", "-1", "--format=%B", $Revision) `
            -WorkingDirectory $gitRoot `
            -RedirectStandardOutput $Path `
            -NoNewWindow `
            -Wait `
            -PassThru
        if ($gitProcess.ExitCode -ne 0) {
            throw "读取 Git commit message 失败：$Revision"
        }

        # 去掉 Git pretty-format 产生的结尾换行，再固定追加一个空行。
        $messageBytes = [IO.File]::ReadAllBytes($Path)
        $messageLength = $messageBytes.Length
        while ($messageLength -gt 0 -and
            $messageBytes[$messageLength - 1] -in @(0x0A, 0x0D)) {
            $messageLength--
        }
        $messageStream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Write)
        try {
            $messageStream.SetLength($messageLength)
        }
        finally {
            $messageStream.Dispose()
        }

        $shortSha = $Revision.Substring(0, 8)
        [IO.File]::AppendAllText($Path, "`n`nGit-Commit: $shortSha`n", $utf8NoBom)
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
        throw "必须指定 SVN URL。可使用 -SvnUrl、SVN_URL，或执行：git config git-to-svn.svnUrl <url>"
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
                throw "请求同步 $Last 个提交，但 first-parent 历史不足"
            }
        }
        "Range" {
            $startCommit = Resolve-Commit -Revision $Start
            $endCommit = Resolve-Commit -Revision $End
            $startParent = Join-Output (Invoke-RepoGit `
                -Arguments @("rev-parse", "--verify", "$startCommit^") `
                -FailureMessage "范围不能从 root commit 开始")
            $commits = @(Invoke-RepoGit -Arguments @(
                "rev-list",
                "--reverse",
                "--first-parent",
                "$startParent..$endCommit"
            ))

            if ($commits.Count -eq 0) {
                throw "提交范围为空"
            }
            if ($commits[0] -ne $startCommit -or $commits[-1] -ne $endCommit) {
                throw "Start 必须位于 End 的 first-parent 路径上"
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
            throw "不支持 root commit：$resolvedCommit"
        }
        if ($parts.Count -gt 2) {
            throw "不支持 merge commit：$resolvedCommit"
        }
        $items += [pscustomobject]@{
            Commit = $resolvedCommit
            Parent = $parts[1]
        }
    }

    # 先展示完整同步计划，避免误把已经同步过的提交再次提交。
    Write-Host "Git 仓库：$gitRoot"
    Write-Host "SVN 目标：$SvnUrl"
    Write-Host "提交数量：$($items.Count)"
    if ($AppendGitSha) {
        Write-Host "SHA 追加：已启用（Git-Commit: 前 8 位）"
    }
    else {
        Write-Host "SHA 追加：未启用"
    }
    foreach ($item in $items) {
        $summary = Join-Output (Invoke-RepoGit -Arguments @(
            "show", "--no-patch", "--format=  %h %s", $item.Commit
        ))
        Write-Host $summary
    }

    if ($DryRun) {
        Write-Host "仅预览，SVN 未修改。"
        exit 0
    }

    if (-not $Yes) {
        $answer = Read-Host "确认将这些提交同步到 SVN？[y/N]"
        if ($answer -notin @("y", "Y")) {
            Write-Host "已取消。"
            exit 0
        }
    }

    for ($index = 0; $index -lt $items.Count; $index++) {
        $item = $items[$index]
        $messageArguments = @()

        if ($AppendGitSha) {
            $messageFile = [IO.Path]::GetTempFileName()
            Write-SvnMessageFile -Revision $item.Commit -Path $messageFile
            $messageArguments = @("-F", $messageFile)
        }

        $svnRevision = Join-Output (Invoke-External -Command "svn" `
            -Arguments @("info", "-r", "HEAD", "--show-item", "revision", $SvnUrl) `
            -FailureMessage "无法读取 SVN HEAD revision")

        $shortCommit = $item.Commit.Substring(0, 12)
        Write-Host "[$($index + 1)/$($items.Count)] 正在基于 SVN r$svnRevision 提交 $shortCommit..."

        try {
            Invoke-RepoGit -Arguments (@(
                "svn",
                "commit-diff",
                $item.Parent,
                $item.Commit,
                $SvnUrl,
                "-r",
                $svnRevision,
                "--rmdir"
            ) + $messageArguments) `
                -FailureMessage "SVN 提交失败：$($item.Commit)" | Out-Host
        }
        finally {
            if ($null -ne $messageFile -and (Test-Path -LiteralPath $messageFile)) {
                Remove-Item -LiteralPath $messageFile -Force
            }
            $messageFile = $null
        }
    }

    Write-Host "完成：已将 $($items.Count) 个 Git commit 同步到 SVN。"
}
catch {
    if ($null -ne $messageFile -and (Test-Path -LiteralPath $messageFile)) {
        Remove-Item -LiteralPath $messageFile -Force -ErrorAction SilentlyContinue
    }
    Write-Error $_.Exception.Message
    exit 1
}
