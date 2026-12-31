[CmdletBinding()]
param(
    [string]$Package = "",
    [string]$ZynxHome = "",
    [string]$BinDir = "",
    [string]$OutDir = "",
    [switch]$AllowZynxMismatch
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

$SemverPy = Join-Path $PSScriptRoot "semver.py"
if (-not (Test-Path $SemverPy -PathType Leaf)) {
    throw "Required version checker not found: $SemverPy"
}
$PyCmd = ""
foreach ($cand in @("python3", "python")) {
    if (Get-Command $cand -ErrorAction SilentlyContinue) {
        & $cand -c "import sys" 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $PyCmd = $cand
            break
        }
    }
}
if ([string]::IsNullOrWhiteSpace($PyCmd)) {
    throw "Python 3 is required to validate [engines].zynx version ranges (tried python3, python)."
}

function Parse-Manifest {
    param([string]$ManifestPath)

    $meta = @{
        Name = ""
        Version = ""
        Kind = ""
        Exports = @()
        Dependencies = @()
    }
    $section = ""
    foreach ($rawLine in [System.IO.File]::ReadAllLines($ManifestPath)) {
        $line = $rawLine.Trim()
        if ($line.Length -eq 0 -or $line.StartsWith("#") -or $line.StartsWith("//")) {
            continue
        }
        if ($line.StartsWith("[") -and $line.EndsWith("]")) {
            $section = $line.Substring(1, $line.Length - 2).Trim()
            continue
        }
        $eq = $line.IndexOf("=")
        if ($eq -le 0) {
            continue
        }
        $k = $line.Substring(0, $eq).Trim()
        $v = $line.Substring($eq + 1).Trim()
        if ($section -eq "dependencies") {
            $meta.Dependencies += $k
            continue
        }
        if ($section.Length -gt 0) {
            continue
        }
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

function Resolve-TopoOrder {
    param([hashtable]$AllPkgs)

    $inDeg = @{}
    $adj = @{}
    foreach ($name in ($AllPkgs.Keys | Sort-Object)) {
        $inDeg[$name] = 0
        $adj[$name] = @()
    }
    foreach ($name in ($AllPkgs.Keys | Sort-Object)) {
        foreach ($dep in $AllPkgs[$name].Meta.Dependencies) {
            if (-not $AllPkgs.ContainsKey($dep)) {
                throw "Package '$name' declares unknown dependency '$dep' (not found under $PackagesRoot)."
            }
            $adj[$dep] += $name
            $inDeg[$name] += 1
        }
    }

    $ready = New-Object System.Collections.Generic.List[string]
    foreach ($name in ($AllPkgs.Keys | Sort-Object)) {
        if ($inDeg[$name] -eq 0) {
            $ready.Add($name)
        }
    }

    $ordered = New-Object System.Collections.Generic.List[string]
    while ($ready.Count -gt 0) {
        $ready.Sort([System.StringComparer]::Ordinal)
        $cur = $ready[0]
        $ready.RemoveAt(0)
        $ordered.Add($cur)
        foreach ($nxt in $adj[$cur]) {
            $inDeg[$nxt] -= 1
            if ($inDeg[$nxt] -eq 0) {
                $ready.Add($nxt)
            }
        }
    }

    if ($ordered.Count -ne $AllPkgs.Count) {
        $stuck = @($AllPkgs.Keys | Where-Object { $inDeg[$_] -gt 0 } | Sort-Object) -join ", "
        throw "Dependency cycle detected among packages: $stuck"
    }
    return $ordered
}

function Get-TransitiveDeps {
    param(
        [string]$RootName,
        [hashtable]$AllPkgs
    )
    $visited = @{}
    $order = New-Object System.Collections.Generic.List[string]
    function Visit-Dep([string]$Name) {
        if ($visited.ContainsKey($Name)) {
            if ($visited[$Name] -eq 1) {
                throw "Dependency cycle detected involving '$Name'"
            }
            return
        }
        $visited[$Name] = 1
        foreach ($dep in $AllPkgs[$Name].Meta.Dependencies) {
            if (-not $AllPkgs.ContainsKey($dep)) {
                throw "Unknown dependency '$dep' referenced by '$Name'"
            }
            Visit-Dep $dep
        }
        $visited[$Name] = 2
        if ($Name -ne $RootName) {
            $order.Add($Name)
        }
    }
    Visit-Dep $RootName
    return $order
}

function Test-EngineCompatibility {
    param(
        [string]$PkgName,
        [string]$ManifestPath,
        [hashtable]$Checked
    )
    if ($Checked.ContainsKey($PkgName)) {
        return
    }
    $svArgs = @($SemverPy, "check", "--manifest", $ManifestPath, "--zynx-bin", $ZynxC, "--zxpkg-bin", $ZxPkg, "--label", $PkgName)
    if ($AllowZynxMismatch) {
        $svArgs += "--allow-mismatch"
    }
    & $PyCmd @svArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Engine compatibility check failed for '$PkgName' (pass -AllowZynxMismatch to override for debugging)."
    }
    $Checked[$PkgName] = $true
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

$allPkgs = @{}
foreach ($candDir in (Get-ChildItem -Path $PackagesRoot -Directory | Where-Object { $_.Name.StartsWith("zx-") } | Sort-Object Name)) {
    $mfPath = Join-Path $candDir.FullName "manifest.zm"
    if (-not (Test-Path $mfPath -PathType Leaf)) {
        throw "Missing manifest.zm in $($candDir.FullName)"
    }
    $cm = Parse-Manifest -ManifestPath $mfPath
    if ($cm.Name -ne $candDir.Name) {
        throw "Manifest name '$($cm.Name)' does not match directory '$($candDir.Name)'."
    }
    $allPkgs[$cm.Name] = @{ Dir = $candDir; Meta = $cm; ManifestPath = $mfPath }
}

if ($allPkgs.Count -eq 0) {
    throw "No zx-* package directories found under $PackagesRoot."
}

$topoNames = Resolve-TopoOrder -AllPkgs $allPkgs
$pkgDirs = @()
if (-not [string]::IsNullOrWhiteSpace($Package)) {
    if ($Package -notmatch '^zx-[A-Za-z0-9._-]+$') {
        throw "Invalid package name '$Package': official packages must start with 'zx-'."
    }
    if (-not $allPkgs.ContainsKey($Package)) {
        throw "Package directory not found: $(Join-Path $PackagesRoot $Package)"
    }
    $pkgDirs = @($allPkgs[$Package].Dir)
} else {
    foreach ($pname in $topoNames) {
        $pkgDirs += $allPkgs[$pname].Dir
    }
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$WorkDir = Join-Path $RepoRoot ".work/build-$PID"
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

try {
    $results = @()
    $checkedEngines = @{}
    $zxpkgHelp = ((& $ZxPkg --help 2>&1) -join "`n")
    $zxpkgHasWithSource = $zxpkgHelp.Contains("--with-source")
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

        foreach ($depName in (Get-TransitiveDeps -RootName $meta.Name -AllPkgs $allPkgs)) {
            Test-EngineCompatibility -PkgName $depName -ManifestPath $allPkgs[$depName].ManifestPath -Checked $checkedEngines
        }
        Test-EngineCompatibility -PkgName $meta.Name -ManifestPath $manifestPath -Checked $checkedEngines

        $depLibDir = Join-Path $WorkDir "deps"
        if (Test-Path $depLibDir) {
            Remove-Item -Recurse -Force $depLibDir
        }
        New-Item -ItemType Directory -Force -Path $depLibDir | Out-Null
        foreach ($depName in $meta.Dependencies) {
            $depMeta = $allPkgs[$depName].Meta
            $depZp = Join-Path $OutDir "$($depMeta.Name)-$($depMeta.Version).zp"
            if (-not (Test-Path $depZp -PathType Leaf)) {
                throw "Missing built dependency '$depName' ($depZp) required by '$($meta.Name)'. Build dependencies first or run without -Package."
            }
            Copy-Item -Force $depZp (Join-Path $depLibDir "$($depMeta.Name).zp")
        }
        foreach ($candName in $allPkgs.Keys) {
            $cm = $allPkgs[$candName].Meta
            $candZp = Join-Path $OutDir "$($cm.Name)-$($cm.Version).zp"
            if ($cm.Name -ne $meta.Name -and (Test-Path $candZp -PathType Leaf) -and -not (Test-Path (Join-Path $depLibDir "$($cm.Name).zp"))) {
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
        $packArgs = @("pack", "--dir", $dir.FullName, "-o", $outFile, "--zynxc", $ZynxC, "--std-dir", $StdDir)
        if ($zxpkgHasWithSource) {
            $packArgs += @("--with-source", "-L", $depLibDir)
        }
        & $ZxPkg @packArgs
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
