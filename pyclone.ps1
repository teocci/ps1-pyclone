#!/usr/bin/env pwsh
<#
.SYNOPSIS
    pyclone - Clean Python Project Copier

.DESCRIPTION
    Copies Python projects excluding generated artifacts, build outputs,
    virtual environments, caches, and other non-source files.
    Designed as a shareable CLI tool for the Python community.

.PARAMETER Source
    Path to the source Python project directory.

.PARAMETER Destination
    Path where the clean copy will be created.

.PARAMETER DryRun
    Show what would be copied without actually copying.

.PARAMETER Verbose
    Enable verbose logging of every file operation.

.PARAMETER Force
    Skip confirmation prompt before copying.

.PARAMETER IncludeGit
    Include .git directory in the copy (excluded by default).

.PARAMETER IncludeVenv
    Include virtual environment directories (excluded by default).

.PARAMETER ExtraExclude
    Additional glob patterns to exclude (comma-separated).

.PARAMETER ConfigFile
    Path to a JSON config file with custom exclusion rules.

.PARAMETER MaxDepth
    Maximum directory depth to traverse (default: 50, safety limit).

.PARAMETER NoSymlinks
    Do not follow symbolic links (default: true, security measure).

.PARAMETER ShowExclusions
    Print the full exclusion list and exit.

.PARAMETER LogFile
    Path to write a detailed log of all operations.

.EXAMPLE
    .\pyclone.ps1 -Source .\my-project -Destination D:\backup\my-project

.EXAMPLE
    .\pyclone.ps1 -Source .\my-project -Destination .\clean-copy -DryRun -Verbose

.EXAMPLE
    .\pyclone.ps1 -Source . -Destination .\export -ExtraExclude "*.log,secrets.*" -Force

.LINK
    https://github.com/community/pyclone
#>

#Requires -Version 5.1

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true, Position = 0, HelpMessage = "Source project directory")]
    [string]$Source,

    [Parameter(Mandatory = $true, Position = 1, HelpMessage = "Destination directory")]
    [string]$Destination,

    [switch]$DryRun,
    [switch]$Force,
    [switch]$IncludeGit,
    [switch]$IncludeVenv,

    [string[]]$ExtraExclude = @(),

    [string]$ConfigFile,

    [ValidateRange(1, 200)]
    [int]$MaxDepth = 50,

    [bool]$NoSymlinks = $true,

    [switch]$ShowExclusions,

    [string]$LogFile
)

# ─────────────────────────────────────────────
# Constants & Branding
# ─────────────────────────────────────────────
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SCRIPT_VERSION = '1.2.0'
$SCRIPT_NAME    = 'pyclone'

# ─────────────────────────────────────────────
# Default Exclusion Definitions
# ─────────────────────────────────────────────

# Directory names to exclude (exact match)
$ExcludedDirs = [System.Collections.Generic.HashSet[string]]::new(
    [StringComparer]::OrdinalIgnoreCase
)
@(
    # Virtual environments
    '.venv', 'venv', 'env', '.env', 'ENV', '.virtualenv', 'virtualenv',
    'conda-env', '.conda',

    # Python caches & build
    '__pycache__', '.mypy_cache', '.pytest_cache', '.ruff_cache',
    '.pytype', '.pyre', '.pylint.d',
    'dist', 'build', 'sdist', 'wheels', 'eggs', '.eggs',

    # Tox & Nox
    '.tox', '.nox',

    # Coverage & profiling
    'htmlcov', '.coverage_html', 'prof',

    # IDE & editor
    '.idea', '.vscode', '.vs', '.eclipse', '.settings',
    '.spyderproject', '.spyproject',

    # Version control (conditional)
    '.svn', '.hg',

    # Node / frontend (mixed projects)
    'node_modules', '.next', '.nuxt', 'bower_components',

    # OS junk
    '.DS_Store', 'Thumbs.db', '__MACOSX',

    # Docker
    '.docker',

    # Terraform / IaC (if present)
    '.terraform'
) | ForEach-Object { [void]$ExcludedDirs.Add($_) }

# File patterns to exclude (wildcard match)
$ExcludedFilePatterns = @(
    '*.pyc',  '*.pyo',  '*.pyd',
    '*.so',   '*.dll',  '*.dylib',
    '*.egg',  '*.egg-info',
    '*.whl',
    '.coverage', '.coverage.*',
    'coverage.xml', 'coverage.json',
    '*.prof', '*.lprof',
    '.python-version',
    '*.swp', '*.swo', '*~', '*.bak', '*.tmp', '*.temp',
    'Thumbs.db', '.DS_Store', 'desktop.ini',
    '*.log'
)

# Directory name patterns (wildcard) to exclude
$ExcludedDirPatterns = @(
    '*.egg-info'
)

# ─────────────────────────────────────────────
# Logging
# ─────────────────────────────────────────────
$script:LogEntries = [System.Collections.Generic.List[string]]::new()

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'SKIP', 'COPY', 'DRY')]
        [string]$Level = 'INFO'
    )

    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $entry     = "[$timestamp] [$Level] $Message"
    $script:LogEntries.Add($entry)

    $color = switch ($Level) {
        'INFO'  { 'Cyan' }
        'WARN'  { 'Yellow' }
        'ERROR' { 'Red' }
        'SKIP'  { 'DarkGray' }
        'COPY'  { 'Green' }
        'DRY'   { 'Magenta' }
    }

    if ($VerbosePreference -eq 'Continue' -or $Level -in @('WARN', 'ERROR')) {
        Write-Host $entry -ForegroundColor $color
    }
}

# ─────────────────────────────────────────────
# Security Helpers
# ─────────────────────────────────────────────
function Test-PathTraversal {
    <#
    .SYNOPSIS
        Validates that a resolved path stays within the expected root.
        Prevents directory traversal attacks via symlinks or '..'.
    #>
    param(
        [string]$Path,
        [string]$Root
    )

    $resolvedPath = [System.IO.Path]::GetFullPath($Path)
    $resolvedRoot = [System.IO.Path]::GetFullPath($Root)

    if (-not $resolvedPath.StartsWith($resolvedRoot, [StringComparison]::OrdinalIgnoreCase)) {
        Write-Log "Path traversal blocked: '$resolvedPath' escapes root '$resolvedRoot'" -Level ERROR
        return $false
    }
    return $true
}

function Test-IsSymlink {
    param([System.IO.FileSystemInfo]$Item)

    return ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
}

function Resolve-SafePath {
    <#
    .SYNOPSIS
        Resolves a path and ensures it exists and is a directory.
    #>
    param(
        [string]$Path,
        [string]$Label
    )

    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)

    if (-not (Test-Path -LiteralPath $resolved)) {
        throw "$Label path does not exist: $resolved"
    }

    $item = Get-Item -LiteralPath $resolved -Force
    if (-not $item.PSIsContainer) {
        throw "$Label path is not a directory: $resolved"
    }

    return $resolved
}

# ─────────────────────────────────────────────
# Config File Loader
# ─────────────────────────────────────────────
function Import-ExclusionConfig {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Config file not found: $Path"
    }

    $ext = [System.IO.Path]::GetExtension($Path).ToLower()
    if ($ext -notin @('.json', '.jsonc')) {
        throw "Config file must be .json or .jsonc"
    }

    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        # Strip single-line comments for .jsonc support
        $raw = $raw -replace '//.*$', '' -replace '/\*[\s\S]*?\*/', ''
        $config = $raw | ConvertFrom-Json
    }
    catch {
        throw "Failed to parse config file: $_"
    }

    return $config
}

# ─────────────────────────────────────────────
# Exclusion Engine
# ─────────────────────────────────────────────
function Test-ShouldExcludeDir {
    param([string]$DirName)

    # Exact match
    if ($ExcludedDirs.Contains($DirName)) { return $true }

    # Wildcard pattern match
    foreach ($pattern in $script:AllDirPatterns) {
        if ($DirName -like $pattern) { return $true }
    }

    return $false
}

function Test-ShouldExcludeFile {
    param([string]$FileName)

    foreach ($pattern in $script:AllFilePatterns) {
        if ($FileName -like $pattern) { return $true }
    }

    return $false
}

# ─────────────────────────────────────────────
# Core Copy Engine
# ─────────────────────────────────────────────
function Copy-ProjectTree {
    param(
        [string]$SourceDir,
        [string]$DestDir,
        [string]$RootSource,
        [int]$CurrentDepth = 0
    )

    if ($CurrentDepth -gt $MaxDepth) {
        Write-Log "Max depth ($MaxDepth) reached at: $SourceDir" -Level WARN
        return
    }

    # Ensure destination exists
    if (-not $DryRun) {
        if (-not (Test-Path -LiteralPath $DestDir)) {
            New-Item -ItemType Directory -Path $DestDir -Force | Out-Null
        }
    }

    $children = Get-ChildItem -LiteralPath $SourceDir -Force -ErrorAction SilentlyContinue
    if (-not $children) { return }

    foreach ($item in $children) {
        $relativePath = $item.FullName.Substring($RootSource.Length).TrimStart('\', '/')

        # ── Symlink guard ──
        if ($NoSymlinks -and (Test-IsSymlink $item)) {
            Write-Log "Symlink skipped (security): $relativePath" -Level SKIP
            $script:Stats.SymlinksSkipped++
            continue
        }

        # ── Path traversal guard ──
        if (-not (Test-PathTraversal -Path $item.FullName -Root $RootSource)) {
            $script:Stats.SecurityBlocked++
            continue
        }

        if ($item.PSIsContainer) {
            # ── Directory ──
            if (Test-ShouldExcludeDir -DirName $item.Name) {
                Write-Log "Dir excluded: $relativePath" -Level SKIP
                $script:Stats.DirsExcluded++
                continue
            }

            $destSubDir = Join-Path $DestDir $item.Name
            Copy-ProjectTree `
                -SourceDir $item.FullName `
                -DestDir $destSubDir `
                -RootSource $RootSource `
                -CurrentDepth ($CurrentDepth + 1)
        }
        else {
            # ── File ──
            if (Test-ShouldExcludeFile -FileName $item.Name) {
                Write-Log "File excluded: $relativePath" -Level SKIP
                $script:Stats.FilesExcluded++
                $script:Stats.BytesSaved += $item.Length
                continue
            }

            $destFile = Join-Path $DestDir $item.Name

            if ($DryRun) {
                Write-Log "Would copy: $relativePath ($([math]::Round($item.Length / 1KB, 1)) KB)" -Level DRY
            }
            else {
                Copy-Item -LiteralPath $item.FullName -Destination $destFile -Force
                Write-Log "Copied: $relativePath" -Level COPY
            }

            $script:Stats.FilesCopied++
            $script:Stats.BytesCopied += $item.Length
        }
    }
}

# ─────────────────────────────────────────────
# Stats Tracker
# ─────────────────────────────────────────────
function New-Stats {
    return [PSCustomObject]@{
        FilesCopied     = 0
        FilesExcluded   = 0
        DirsExcluded    = 0
        BytesCopied     = [long]0
        BytesSaved      = [long]0
        SymlinksSkipped = 0
        SecurityBlocked = 0
    }
}

function Format-Size {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return '{0:N2} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N2} MB' -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return '{0:N2} KB' -f ($Bytes / 1KB) }
    return "$Bytes B"
}

function Show-Report {
    param([PSCustomObject]$Stats, [TimeSpan]$Elapsed)

    $border = '─' * 48
    Write-Host ""
    Write-Host "  $border" -ForegroundColor DarkCyan
    Write-Host "  $SCRIPT_NAME v$SCRIPT_VERSION — Copy Report" -ForegroundColor Cyan
    Write-Host "  $border" -ForegroundColor DarkCyan

    $mode = if ($DryRun) { 'DRY RUN (nothing was copied)' } else { 'LIVE' }
    Write-Host "  Mode:             $mode" -ForegroundColor $(if ($DryRun) { 'Magenta' } else { 'Green' })

    Write-Host "  Files copied:     $($Stats.FilesCopied)"
    Write-Host "  Files excluded:   $($Stats.FilesExcluded)" -ForegroundColor DarkGray
    Write-Host "  Dirs excluded:    $($Stats.DirsExcluded)"  -ForegroundColor DarkGray
    Write-Host "  Data copied:      $(Format-Size $Stats.BytesCopied)" -ForegroundColor Green
    Write-Host "  Data saved:       $(Format-Size $Stats.BytesSaved)" -ForegroundColor Yellow

    if ($Stats.SymlinksSkipped -gt 0) {
        Write-Host "  Symlinks skipped: $($Stats.SymlinksSkipped)" -ForegroundColor Yellow
    }
    if ($Stats.SecurityBlocked -gt 0) {
        Write-Host "  Security blocks:  $($Stats.SecurityBlocked)" -ForegroundColor Red
    }

    $totalBytes = $Stats.BytesCopied + $Stats.BytesSaved
    if ($totalBytes -gt 0) {
        $savedPct = [math]::Round(($Stats.BytesSaved / $totalBytes) * 100, 1)
        Write-Host "  Size reduction:   ${savedPct}%" -ForegroundColor Cyan
    }

    Write-Host "  Elapsed:          $($Elapsed.ToString('hh\:mm\:ss\.fff'))"
    Write-Host "  $border" -ForegroundColor DarkCyan
    Write-Host ""
}

# ─────────────────────────────────────────────
# .pyclone.json Auto-Discovery
# ─────────────────────────────────────────────
function Find-ProjectConfig {
    param([string]$ProjectRoot)

    $candidates = @('.pyclone.json', '.pyclone.jsonc', 'pyclone.json')
    foreach ($name in $candidates) {
        $path = Join-Path $ProjectRoot $name
        if (Test-Path -LiteralPath $path) {
            return $path
        }
    }
    return $null
}

# ─────────────────────────────────────────────
# Banner
# ─────────────────────────────────────────────
function Show-Banner {
    Write-Host ""
    Write-Host "  ╔═══════════════════════════════════════════╗" -ForegroundColor DarkCyan
    Write-Host "  ║   pyclone v$SCRIPT_VERSION                        ║" -ForegroundColor DarkCyan
    Write-Host "  ║   Clean Python Project Copier             ║" -ForegroundColor DarkCyan
    Write-Host "  ╚═══════════════════════════════════════════╝" -ForegroundColor DarkCyan
    Write-Host ""
}

# ═════════════════════════════════════════════
# MAIN EXECUTION
# ═════════════════════════════════════════════

Show-Banner

# ── Merge exclusion patterns ──
$script:AllFilePatterns = [System.Collections.Generic.List[string]]::new($ExcludedFilePatterns)
$script:AllDirPatterns  = [System.Collections.Generic.List[string]]::new($ExcludedDirPatterns)

# Conditional: include/exclude .git
if (-not $IncludeGit) {
    [void]$ExcludedDirs.Add('.git')
    [void]$ExcludedDirs.Add('.gitmodules')
}

# Conditional: re-include venv dirs
if ($IncludeVenv) {
    foreach ($v in @('.venv', 'venv', 'env', '.env', 'ENV', '.virtualenv', 'virtualenv')) {
        [void]$ExcludedDirs.Remove($v)
    }
}

# ── Load config file (explicit or auto-discovered) ──
$resolvedSource = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Source)

if ($ConfigFile) {
    $config = Import-ExclusionConfig -Path $ConfigFile
    Write-Log "Loaded config: $ConfigFile" -Level INFO
}
else {
    $autoConfig = Find-ProjectConfig -ProjectRoot $resolvedSource
    if ($autoConfig) {
        $config = Import-ExclusionConfig -Path $autoConfig
        Write-Log "Auto-discovered config: $autoConfig" -Level INFO
    }
}

if ($config) {
    if ($config.PSObject.Properties['excludeDirs']) {
        foreach ($d in $config.excludeDirs) {
            [void]$ExcludedDirs.Add($d)
        }
    }
    if ($config.PSObject.Properties['excludeFiles']) {
        foreach ($f in $config.excludeFiles) {
            $script:AllFilePatterns.Add($f)
        }
    }
    if ($config.PSObject.Properties['excludeDirPatterns']) {
        foreach ($p in $config.excludeDirPatterns) {
            $script:AllDirPatterns.Add($p)
        }
    }
}

# ── Extra excludes from CLI ──
foreach ($pattern in $ExtraExclude) {
    $trimmed = $pattern.Trim()
    if ($trimmed) {
        $script:AllFilePatterns.Add($trimmed)
        Write-Log "Extra exclusion added: $trimmed" -Level INFO
    }
}

# ── Show exclusions mode ──
if ($ShowExclusions) {
    Write-Host "  Excluded directories (exact):" -ForegroundColor Cyan
    $ExcludedDirs | Sort-Object | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }
    Write-Host ""
    Write-Host "  Excluded directory patterns:" -ForegroundColor Cyan
    $script:AllDirPatterns | Sort-Object | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }
    Write-Host ""
    Write-Host "  Excluded file patterns:" -ForegroundColor Cyan
    $script:AllFilePatterns | Sort-Object | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }
    exit 0
}

# ── Validate source ──
$resolvedSource = Resolve-SafePath -Path $Source -Label 'Source'
Write-Log "Source: $resolvedSource" -Level INFO

# ── Validate destination ──
$resolvedDest = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)

# Prevent copying into self
$normalizedSource = $resolvedSource.TrimEnd('\', '/') + '\'
$normalizedDest   = $resolvedDest.TrimEnd('\', '/') + '\'
if ($normalizedDest.StartsWith($normalizedSource, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Destination cannot be inside the source directory. This would cause infinite recursion."
}
if ($normalizedSource.StartsWith($normalizedDest, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Source cannot be inside the destination directory."
}

Write-Log "Destination: $resolvedDest" -Level INFO

# ── Confirmation ──
if (-not $Force -and -not $DryRun) {
    Write-Host "  Source:      $resolvedSource" -ForegroundColor White
    Write-Host "  Destination: $resolvedDest" -ForegroundColor White
    Write-Host ""

    if (Test-Path -LiteralPath $resolvedDest) {
        Write-Host "  WARNING: Destination exists. Files may be overwritten." -ForegroundColor Yellow
    }

    $answer = Read-Host "  Proceed with copy? [y/N]"
    if ($answer -notin @('y', 'Y', 'yes', 'Yes', 'YES')) {
        Write-Host "  Cancelled." -ForegroundColor Yellow
        exit 0
    }
}

# ── Execute ──
$script:Stats = New-Stats
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

try {
    Copy-ProjectTree `
        -SourceDir $resolvedSource `
        -DestDir $resolvedDest `
        -RootSource ($resolvedSource.TrimEnd('\', '/') + '\')
}
catch {
    Write-Log "Fatal error: $_" -Level ERROR
    Write-Host ""
    Write-Host "  ERROR: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "  Run with -Verbose for detailed output." -ForegroundColor Yellow
    exit 1
}

$stopwatch.Stop()

# ── Report ──
Show-Report -Stats $script:Stats -Elapsed $stopwatch.Elapsed

# ── Write log file ──
if ($LogFile) {
    $script:LogEntries | Out-File -FilePath $LogFile -Encoding UTF8 -Force
    Write-Host "  Log written to: $LogFile" -ForegroundColor DarkGray
}

exit 0
