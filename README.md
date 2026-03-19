# pyclone — Clean Python Project Copier

A PowerShell CLI tool that copies Python projects while stripping out all generated artifacts, build outputs, virtual environments, caches, and IDE junk. Think of it as `cp -r` but Python-aware.

## Quick Start

```powershell
# Basic copy
.\pyclone.ps1 -Source .\my-project -Destination D:\backup\my-project

# Preview what would happen (dry run + verbose)
.\pyclone.ps1 -Source .\my-project -Destination .\clean-copy -DryRun -Verbose

# Skip confirmation, add extra exclusions
.\pyclone.ps1 -Source . -Destination .\export -ExtraExclude "*.log","secrets.*" -Force

# See everything that's excluded
.\pyclone.ps1 -Source . -Destination . -ShowExclusions
```

## What Gets Excluded by Default

| Category              | Patterns / Names                                             |
|-----------------------|--------------------------------------------------------------|
| Virtual envs          | `.venv`, `venv`, `env`, `.env`, `.virtualenv`, `conda-env`   |
| Python caches         | `__pycache__`, `*.pyc`, `*.pyo`, `.mypy_cache`, `.ruff_cache`|
| Build artifacts       | `dist`, `build`, `*.egg-info`, `*.whl`, `*.egg`             |
| Test / coverage       | `.pytest_cache`, `.tox`, `.nox`, `htmlcov`, `.coverage*`     |
| IDE / editor          | `.idea`, `.vscode`, `.vs`, `*.swp`, `*~`                    |
| Version control       | `.git`, `.svn`, `.hg`                                        |
| Node (mixed projects) | `node_modules`, `.next`, `.nuxt`                             |
| OS junk               | `.DS_Store`, `Thumbs.db`, `desktop.ini`                      |
| Compiled extensions   | `*.so`, `*.dll`, `*.dylib`, `*.pyd`                          |

## Parameters

| Parameter        | Type     | Default | Description                                  |
|------------------|----------|---------|----------------------------------------------|
| `-Source`        | string   | —       | Source project directory (required)           |
| `-Destination`   | string   | —       | Where to put the clean copy (required)       |
| `-DryRun`        | switch   | off     | Preview mode, copies nothing                 |
| `-Verbose`       | switch   | off     | Log every file operation                     |
| `-Force`         | switch   | off     | Skip confirmation prompt                     |
| `-IncludeGit`    | switch   | off     | Keep `.git` in the copy                      |
| `-IncludeVenv`   | switch   | off     | Keep virtual environment dirs                |
| `-ExtraExclude`  | string[] | —       | Additional glob patterns to exclude          |
| `-ConfigFile`    | string   | —       | Path to `.pyclone.json` config               |
| `-MaxDepth`      | int      | 50      | Max directory depth (safety)                 |
| `-NoSymlinks`    | bool     | true    | Skip symbolic links                          |
| `-ShowExclusions`| switch   | off     | Print exclusion list and exit                |
| `-LogFile`       | string   | —       | Write detailed operation log                 |

## Project Config File

Drop a `.pyclone.json` in your project root for per-project exclusion rules. It's auto-discovered:

```jsonc
{
    // Additional directory names to exclude
    "excludeDirs": ["data", "logs", ".secrets"],

    // Additional file glob patterns
    "excludeFiles": ["*.sqlite3", "*.db", ".env.local"],

    // Additional directory name patterns
    "excludeDirPatterns": ["*.cache"]
}
```

## Security Features

- **Path traversal prevention** — resolved paths are checked against the source root
- **Symlink protection** — symbolic links are skipped by default (`-NoSymlinks`)
- **Self-copy guard** — prevents copying into the source tree (infinite recursion)
- **Depth limit** — configurable max traversal depth (default 50)
- **Confirmation prompt** — interactive confirmation unless `-Force` is used

## Typical Use Cases

```powershell
# Ship code to a colleague (no junk)
.\pyclone.ps1 -Source .\my-app -Destination "$env:TEMP\my-app-clean" -Force

# Prepare for archiving
.\pyclone.ps1 -Source . -Destination D:\archives\project-v2 -LogFile copy.log

# CI: export clean source tree
.\pyclone.ps1 -Source $env:WORKSPACE -Destination $env:ARTIFACT_DIR -Force

# Audit what's being excluded
.\pyclone.ps1 -Source . -Destination . -ShowExclusions
```

## PS1 vs Other Languages — When to Level Up

| Scenario                           | Recommendation     |
|------------------------------------|--------------------|
| Windows team, simple needs         | **PS1 (this tool)**|
| Cross-platform, Python devs        | Rewrite in Python  |
| Need max speed, single binary      | Rewrite in Go/Rust |
| Want to publish on PyPI/npm        | Python or Node.js  |

PowerShell 7+ (`pwsh`) runs on Linux/macOS too, so this script already has some cross-platform potential.

## Requirements

- PowerShell 5.1+ (Windows) or PowerShell 7+ (cross-platform)

## License

MIT
