[CmdletBinding()]
param(
    [string]$Package = "",
    [string]$ZynxHome = "",
    [string]$BinDir = "",
    [string]$OutDir = ""
)

$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
$PackagesRoot = Join-Path $RepoRoot "packages"

if ([string]::IsNullOrWhiteSpace($ZynxHome)) {
    if (-not [string]::IsNullOrWhiteSpace($env:ZYNX_HOME)) {
        $ZynxHome = $env:ZYNX_HOME
    } else {
        $ZynxHome = Join-Path (Split-Path -Parent $RepoRoot) "Zynx"
    }
}
$ZynxHome = [System.IO.Path]::GetFullPath($ZynxHome)

if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $RepoRoot "dist"
}
$OutDir = [System.IO.Path]::GetFullPath($OutDir)

$ExeSuffix = if ($IsWindows) { ".exe" } else { "" }
$LocalToolchain = Join-Path $RepoRoot ".toolchain"
if (-not [string]::IsNullOrWhiteSpace($BinDir)) {
    $BinRoot = [System.IO.Path]::GetFullPath($BinDir)
} elseif (-not [string]::IsNullOrWhiteSpace($env:ZYNX_BIN_DIR)) {
    $BinRoot = [System.IO.Path]::GetFullPath($env:ZYNX_BIN_DIR)
} elseif ((Test-Path (Join-Path $LocalToolchain "zxpkg$ExeSuffix")) -and (Test-Path (Join-Path $LocalToolchain "zynxc$ExeSuffix"))) {
    $BinRoot = $LocalToolchain
    Write-Host "[info] Using local toolchain override: $BinRoot"
} else {
    $BinRoot = Join-Path $ZynxHome "target/bootstrap-native"
}
$ZxPkg = Join-Path $BinRoot "zxpkg$ExeSuffix"
$ZynxC = Join-Path $BinRoot "zynxc$ExeSuffix"
if (-not (Test-Path $ZynxC)) {
    $ZynxC = Join-Path $BinRoot "stage3/zynxc_3$ExeSuffix"
}
$StdDir = Join-Path $ZynxHome "std"

foreach ($req in @(
    @{ Name = "zxpkg"; Path = $ZxPkg },
    @{ Name = "zynxc"; Path = $ZynxC },
    @{ Name = "std"; Path = $StdDir }
)) {
    if (-not (Test-Path $req.Path)) {
        throw "Required Zynx toolchain path not found ($($req.Name)): $($req.Path). Set -ZynxHome or ZYNX_HOME."
    }
}

function Parse-Manifest {
    param([string]$ManifestPath)

    $meta = @{
        Name = ""
        Version = ""
        Kind = ""
        Exports = @()
    }
    $inSection = $false
    foreach ($rawLine in [System.IO.File]::ReadAllLines($ManifestPath)) {
        $line = $rawLine.Trim()
        if ($line.Length -eq 0 -or $line.StartsWith("#") -or $line.StartsWith("//")) {
            continue
        }
        if ($line.StartsWith("[")) {
            $inSection = $true
            continue
        }
        if ($inSection) {
            continue
        }
        $eq = $line.IndexOf("=")
        if ($eq -le 0) {
            continue
        }
        $k = $line.Substring(0, $eq).Trim()
        $v = $line.Substring($eq + 1).Trim()
        switch ($k) {
            "name" { $meta.Name = $v.Trim('"') }
            "version" { $meta.Version = $v.Trim('"') }
            "kind" { $meta.Kind = $v.Trim('"') }
            "exports" {
                $matches = [regex]::Matches($v, '"([^"]+)"')
                $exports = @()
                foreach ($m in $matches) {
                    $exports += $m.Groups[1].Value
                }
                $meta.Exports = $exports
            }
        }
    }
    return $meta
}

function Write-Sha256Sums {
    param([string]$Dir)

    $sumsPath = Join-Path $Dir "SHA256SUMS"
    $zpFiles = Get-ChildItem -Path $Dir -Filter "*.zp" -File | Sort-Object Name
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($f in $zpFiles) {
        $hash = (Get-FileHash -Path $f.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        $lines.Add("$hash  $($f.Name)")
    }
    $content = if ($lines.Count -gt 0) { ($lines -join "`n") + "`n" } else { "" }
    [System.IO.File]::WriteAllText($sumsPath, $content, (New-Object System.Text.UTF8Encoding($false)))
    return $sumsPath
}

if (-not (Test-Path $PackagesRoot)) {
    throw "Packages directory not found: $PackagesRoot"
}

$pkgDirs = @()
if (-not [string]::IsNullOrWhiteSpace($Package)) {
    if ($Package -notmatch '^zx-[A-Za-z0-9._-]+$') {
        throw "Invalid package name '$Package': official packages must start with 'zx-'."
    }
    $targetDir = Join-Path $PackagesRoot $Package
    if (-not (Test-Path $targetDir -PathType Container)) {
        throw "Package directory not found: $targetDir"
    }
    $pkgDirs = @(Get-Item $targetDir)
} else {
    $pkgDirs = @(Get-ChildItem -Path $PackagesRoot -Directory | Where-Object { $_.Name.StartsWith("zx-") } | Sort-Object Name)
}

if ($pkgDirs.Count -eq 0) {
    throw "No zx-* package directories found under $PackagesRoot."
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$WorkDir = Join-Path $RepoRoot ".work/build-$PID"
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

try {
    $results = @()
    foreach ($dir in $pkgDirs) {
        $manifestPath = Join-Path $dir.FullName "manifest.zm"
        if (-not (Test-Path $manifestPath -PathType Leaf)) {
            throw "Missing manifest.zm in $($dir.FullName)"
        }
        $meta = Parse-Manifest -ManifestPath $manifestPath

        if ($meta.Name -ne $dir.Name) {
            throw "Manifest name '$($meta.Name)' does not match directory '$($dir.Name)'."
        }
        if ($meta.Name -notmatch '^zx-[A-Za-z0-9._-]+$') {
            throw "Invalid package name '$($meta.Name)': must start with 'zx-' and contain only [A-Za-z0-9._-]."
        }
        if ([string]::IsNullOrWhiteSpace($meta.Version) -or $meta.Version -notmatch '^[A-Za-z0-9._-]+$') {
            throw "Invalid or missing version '$($meta.Version)' in $manifestPath."
        }
        if ($meta.Kind -ne "lib") {
            throw "Unsupported kind '$($meta.Kind)' in $manifestPath (zxpkg currently supports kind = 'lib' only)."
        }
        if ($meta.Exports.Count -eq 0) {
            throw "Missing exports in $manifestPath."
        }

        $depLibDir = Join-Path $WorkDir "deps"
        New-Item -ItemType Directory -Force -Path $depLibDir | Out-Null
        foreach ($candDir in (Get-ChildItem -Path $PackagesRoot -Directory | Where-Object { $_.Name.StartsWith("zx-") })) {
            $cmf = Join-Path $candDir.FullName "manifest.zm"
            if (-not (Test-Path $cmf -PathType Leaf)) { continue }
            $cm = Parse-Manifest -ManifestPath $cmf
            $candZp = Join-Path $OutDir "$($cm.Name)-$($cm.Version).zp"
            if ($cm.Name -ne $meta.Name -and (Test-Path $candZp -PathType Leaf)) {
                Copy-Item -Force $candZp (Join-Path $depLibDir "$($cm.Name).zp")
            }
        }
        foreach ($exp in $meta.Exports) {
            $expPath = Join-Path $dir.FullName $exp
            if (-not (Test-Path $expPath -PathType Leaf)) {
                throw "Exported file not found: $expPath"
            }
            # Validate compilation with zynxc because `zxpkg pack --dir` does not invoke zynxc.
            $checkZp = Join-Path $WorkDir "$($meta.Name)-check.zp"
            if (Test-Path $checkZp) {
                Remove-Item -Force $checkZp
            }
            Write-Host "[check] $($meta.Name): $exp"
            & $ZynxC build --lib=zp --std-dir $StdDir -L $depLibDir $expPath -o $checkZp
            if ($LASTEXITCODE -ne 0) {
                throw "zynxc validation failed for $($meta.Name) ($exp)"
            }
            if (Test-Path $checkZp) {
                Remove-Item -Force $checkZp
            }
        }

        $outFile = Join-Path $OutDir "$($meta.Name)-$($meta.Version).zp"
        Write-Host "[pack]  $($meta.Name) $($meta.Version) -> $outFile"
        & $ZxPkg pack --dir $dir.FullName -o $outFile --zynxc $ZynxC --std-dir $StdDir
        if ($LASTEXITCODE -ne 0) {
            throw "zxpkg pack failed for $($meta.Name)"
        }
        $hash = (Get-FileHash -Path $outFile -Algorithm SHA256).Hash.ToLowerInvariant()
        $results += [PSCustomObject]@{
            Package = $meta.Name
            Version = $meta.Version
            Output  = $outFile
            Sha256  = $hash
        }
    }

    $sumsPath = Write-Sha256Sums -Dir $OutDir
    Write-Host ""
    Write-Host "Built $($results.Count) package(s):"
    foreach ($r in $results) {
        Write-Host "  $($r.Package) $($r.Version)  $($r.Sha256)  $($r.Output)"
    }
    Write-Host "Checksums written to: $sumsPath"
} finally {
    if (Test-Path $WorkDir) {
        Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue
    }
}
