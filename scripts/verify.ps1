[CmdletBinding()]
param(
    [string]$Package = "",
    [string]$ZynxHome = "",
    [string]$BinDir = "",
    [string]$OutDir = "",
    [switch]$KeepWork,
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
$pyCmd = ""
foreach ($cand in @("python3", "python")) {
    if (Get-Command $cand -ErrorAction SilentlyContinue) {
        & $cand -c "import sys" 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $pyCmd = $cand
            break
        }
    }
}
if ([string]::IsNullOrWhiteSpace($pyCmd)) {
    throw "Python 3 is required to validate [engines].zynx version ranges (tried python3, python)."
}

function Parse-Manifest {
    param([string]$ManifestPath)

    $meta = @{
        Name = ""
        Version = ""
        Kind = ""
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
        $v = $line.Substring($eq + 1).Trim().Trim('"')
        if ($section -eq "dependencies") {
            $meta.Dependencies += $k
            continue
        }
        if ($section.Length -gt 0) {
            continue
        }
        switch ($k) {
            "name" { $meta.Name = $v }
            "version" { $meta.Version = $v }
            "kind" { $meta.Kind = $v }
        }
    }
    return $meta
}

function Get-TransitiveDeps {
    param(
        [string]$RootName,
        [hashtable]$AllMeta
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
        foreach ($dep in $AllMeta[$Name].Dependencies) {
            if (-not $AllMeta.ContainsKey($dep)) {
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

function Test-CrossPlatformZp {
    param(
        [string]$ZpPath,
        [string]$ExpectedName
    )

    $bytes = [System.IO.File]::ReadAllBytes($ZpPath)
    if ($bytes.Length -lt 12) {
        throw "${ZpPath}: truncated .zp header"
    }
    $magic = [System.Text.Encoding]::ASCII.GetString($bytes, 0, 4)
    if ($magic -ne "ZPX1") {
        throw "${ZpPath}: invalid magic '$magic' (expected ZPX1)"
    }
    $abi = [System.BitConverter]::ToUInt32($bytes, 4)
    if ($abi -ne 1) {
        throw "${ZpPath}: unsupported ABI version $abi (expected 1)"
    }
    $targetId = [System.BitConverter]::ToUInt32($bytes, 8)
    if ($targetId -ne 0) {
        throw "${ZpPath}: target_id is $targetId (expected 0 for platform-independent package)"
    }

    $pos = 12
    $nameLen = [int][System.BitConverter]::ToUInt32($bytes, $pos); $pos += 4
    $pkgName = [System.Text.Encoding]::UTF8.GetString($bytes, $pos, $nameLen); $pos += $nameLen
    if ($pkgName -ne $ExpectedName) {
        throw "${ZpPath}: ZPX1 package name '$pkgName' != expected '$ExpectedName'"
    }
    $verLen = [int][System.BitConverter]::ToUInt32($bytes, $pos); $pos += 4 + $verLen
    if ($pos + 32 + 4 -gt $bytes.Length) {
        throw "${ZpPath}: truncated interface SHA-256"
    }
    $ifaceHashOff = $pos; $pos += 32
    $srcLen = [int][System.BitConverter]::ToUInt32($bytes, $pos); $pos += 4
    $srcOff = $pos; $pos += $srcLen
    $objLen = [int][System.BitConverter]::ToUInt32($bytes, $pos); $pos += 4
    $objOff = $pos; $pos += $objLen
    if ($pos + 32 -ne $bytes.Length) {
        throw "${ZpPath}: expected exact 32-byte trailing payload SHA-256 (rem=$($bytes.Length - $pos))"
    }

    # Verify ZPX1 interface_sha256 = SHA256(abi_version || target_id || source)
    # and payload_sha256 = SHA256(source || obj/ZXA1)
    $ifaceBuf = New-Object byte[] (8 + $srcLen)
    [System.Array]::Copy($bytes, 4, $ifaceBuf, 0, 8)
    [System.Array]::Copy($bytes, $srcOff, $ifaceBuf, 8, $srcLen)
    $payLen = $srcLen + $objLen
    $payBuf = New-Object byte[] $payLen
    [System.Array]::Copy($bytes, $srcOff, $payBuf, 0, $srcLen)
    [System.Array]::Copy($bytes, $objOff, $payBuf, $srcLen, $objLen)
    $shaAlg = [System.Security.Cryptography.SHA256]::Create()
    try {
        $actualIface = $shaAlg.ComputeHash($ifaceBuf)
        for ($k = 0; $k -lt 32; $k++) {
            if ($actualIface[$k] -ne $bytes[$ifaceHashOff + $k]) {
                throw "${ZpPath}: interface SHA-256 mismatch"
            }
        }
        $actualPay = $shaAlg.ComputeHash($payBuf)
        for ($k = 0; $k -lt 32; $k++) {
            if ($actualPay[$k] -ne $bytes[$pos + $k]) {
                throw "${ZpPath}: payload SHA-256 mismatch"
            }
        }

        # Verify source uses LF only
        $srcText = [System.Text.Encoding]::UTF8.GetString($bytes, $srcOff, $srcLen)
        if ($srcText.Contains("`r`n")) {
            throw "${ZpPath}: primary source contains CRLF line endings"
        }

        # Verify ZXA1 archive header and entries
        if ($objLen -lt 12) {
            throw "${ZpPath}: missing ZXA1 archive payload"
        }
        $amagic = [System.Text.Encoding]::ASCII.GetString($bytes, $objOff, 4)
        if ($amagic -ne "ZXA1") {
            throw "${ZpPath}: expected ZXA1 archive inside .zp, got '$amagic'"
        }
        $apos = $objOff + 4
        $aver = [System.BitConverter]::ToUInt32($bytes, $apos); $apos += 4
        if ($aver -ne 1) {
            throw "${ZpPath}: unsupported ZXA1 version $aver"
        }
        $count = [int][System.BitConverter]::ToUInt32($bytes, $apos); $apos += 4

        $forbiddenExts = @(".obj", ".o", ".lib", ".a", ".dll", ".so", ".dylib", ".exe")
        $prevRel = $null
        $entries = @{}
        for ($i = 0; $i -lt $count; $i++) {
            $rlen = [int][System.BitConverter]::ToUInt32($bytes, $apos); $apos += 4
            $rel = [System.Text.Encoding]::UTF8.GetString($bytes, $apos, $rlen); $apos += $rlen
            $mode = [int][System.BitConverter]::ToUInt32($bytes, $apos); $apos += 4
            $mtime = [int][System.BitConverter]::ToUInt32($bytes, $apos); $apos += 4
            $clen = [int][System.BitConverter]::ToUInt32($bytes, $apos); $apos += 4
            $cbuf = New-Object byte[] $clen
            [System.Array]::Copy($bytes, $apos, $cbuf, 0, $clen); $apos += $clen

            if ($rel.Contains("\") -or $rel.StartsWith("/") -or $rel.Contains(":") -or ($rel -split "/") -contains "..") {
                throw "${ZpPath}: non-portable or unsafe entry path '$rel'"
            }
            if ($mode -ne 420) {
                throw "${ZpPath}: entry '$rel' has mode $mode (expected 420 / 0o644)"
            }
            if ($mtime -ne 0) {
                throw "${ZpPath}: entry '$rel' has mtime $mtime (expected 0)"
            }
            if ($null -ne $prevRel -and [string]::CompareOrdinal($prevRel, $rel) -ge 0) {
                throw "${ZpPath}: entries not strictly sorted ('$prevRel' before '$rel')"
            }
            $prevRel = $rel
            foreach ($fext in $forbiddenExts) {
                if ($rel.ToLowerInvariant().EndsWith($fext)) {
                    throw "${ZpPath}: forbidden platform-specific binary entry '$rel'"
                }
            }
            $ctext = [System.Text.Encoding]::UTF8.GetString($cbuf)
            if ($ctext.Contains("`r`n")) {
                throw "${ZpPath}: entry '$rel' contains CRLF line endings"
            }
            $entries[$rel] = @{ Bytes = $cbuf; Text = $ctext }
        }

        if (-not $entries.ContainsKey("manifest.zm")) {
            throw "${ZpPath}: archive missing manifest.zm"
        }
        if ($entries["manifest.zm"].Text -notmatch '(?m)^kind\s*=\s*"lib"\s*$') {
            throw "${ZpPath}: manifest.zm must declare kind = `"lib`""
        }
        if (-not $entries.ContainsKey("CHECKSUMS")) {
            throw "${ZpPath}: archive missing CHECKSUMS"
        }
        foreach ($line in ($entries["CHECKSUMS"].Text -split "`n")) {
            $t = $line.Trim()
            if ($t.Length -eq 0) { continue }
            $parts = $t -split '\s+', 2
            if ($parts.Count -ne 2 -or -not $entries.ContainsKey($parts[1])) {
                throw "${ZpPath}: invalid CHECKSUMS entry '$t'"
            }
            $eh = ([System.BitConverter]::ToString($shaAlg.ComputeHash($entries[$parts[1]].Bytes)) -replace "-", "").ToLowerInvariant()
            if ($eh -ne $parts[0].ToLowerInvariant()) {
                throw "${ZpPath}: CHECKSUMS mismatch for '$($parts[1])'"
            }
        }
    } finally {
        $shaAlg.Dispose()
    }
}

$sumsPath = Join-Path $OutDir "SHA256SUMS"
if (-not (Test-Path $sumsPath -PathType Leaf)) {
    throw "Missing $sumsPath. Run scripts/build.ps1 first."
}

$recordedSums = @{}
foreach ($rawLine in [System.IO.File]::ReadAllLines($sumsPath)) {
    $line = $rawLine.Trim()
    if ($line.Length -eq 0) { continue }
    $parts = $line -split '\s+', 2
    if ($parts.Count -ne 2) {
        throw "Malformed line in SHA256SUMS: $line"
    }
    $recordedSums[$parts[1]] = $parts[0].ToLowerInvariant()
}

$pkgDirs = @()
if (-not [string]::IsNullOrWhiteSpace($Package)) {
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

$allMeta = @{}
foreach ($candDir in (Get-ChildItem -Path $PackagesRoot -Directory | Where-Object { $_.Name.StartsWith("zx-") } | Sort-Object Name)) {
    $cmf = Join-Path $candDir.FullName "manifest.zm"
    if (Test-Path $cmf -PathType Leaf) {
        $cm = Parse-Manifest -ManifestPath $cmf
        $allMeta[$cm.Name] = $cm
    }
}

$WorkDir = Join-Path $RepoRoot ".work/verify-$PID"
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

try {
    $checkedZpEngines = @{}
    function Test-ZpEngineManifest {
        param(
            [string]$PkgName,
            [string]$ManifestPath,
            [string]$ZpFile
        )
        $cacheKey = "$PkgName|$ZpFile"
        if ($checkedZpEngines.ContainsKey($cacheKey)) {
            return
        }
        $svArgs = @($SemverPy, "verify-zp-manifest", "--manifest", $ManifestPath, "--zp", $ZpFile, "--zynx-bin", $ZynxC, "--zxpkg-bin", $ZxPkg, "--label", $PkgName)
        if ($AllowZynxMismatch) {
            $svArgs += "--allow-mismatch"
        }
        & $pyCmd @svArgs
        if ($LASTEXITCODE -ne 0) {
            throw "Embedded manifest / engine compatibility check failed for '$PkgName' ($ZpFile)."
        }
        $checkedZpEngines[$cacheKey] = $true
    }

    foreach ($dir in $pkgDirs) {
        $meta = Parse-Manifest -ManifestPath (Join-Path $dir.FullName "manifest.zm")
        $zpName = "$($meta.Name)-$($meta.Version).zp"
        $zpPath = Join-Path $OutDir $zpName
        if (-not (Test-Path $zpPath -PathType Leaf)) {
            throw "Built package not found: $zpPath. Run scripts/build.ps1 first."
        }
        if (-not $recordedSums.ContainsKey($zpName)) {
            throw "Package $zpName is missing from SHA256SUMS."
        }

        $actualSha = (Get-FileHash -Path $zpPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualSha -ne $recordedSums[$zpName]) {
            throw "SHA256SUMS mismatch for ${zpName}: expected $($recordedSums[$zpName]), got $actualSha"
        }
        Write-Host "[ok] SHA256SUMS matches $zpName ($actualSha)"

        # 1. Cross-platform ZPX1 + ZXA1 contract check (target_id=0, LF, /, mode=0644, mtime=0, no binaries).
        Test-CrossPlatformZp -ZpPath $zpPath -ExpectedName $meta.Name
        Write-Host "[ok] Cross-platform ZPX1/ZXA1 layout verified for $($meta.Name)"

        # 1b. Verify embedded ZXA1 manifest.zm [engines].zynx matches source and satisfies active toolchain.
        $srcMfPath = Join-Path $dir.FullName "manifest.zm"
        Test-ZpEngineManifest -PkgName $meta.Name -ManifestPath $srcMfPath -ZpFile $zpPath

        # 2. Determinism check: pack twice and compare with dist artifact.
        $p1 = Join-Path $WorkDir "$($meta.Name)-repro-1.zp"
        $p2 = Join-Path $WorkDir "$($meta.Name)-repro-2.zp"
        & $ZxPkg pack --dir $dir.FullName -o $p1 --zynxc $ZynxC --std-dir $StdDir | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Repro pack #1 failed for $($meta.Name)" }
        & $ZxPkg pack --dir $dir.FullName -o $p2 --zynxc $ZynxC --std-dir $StdDir | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Repro pack #2 failed for $($meta.Name)" }

        $sha1 = (Get-FileHash -Path $p1 -Algorithm SHA256).Hash.ToLowerInvariant()
        $sha2 = (Get-FileHash -Path $p2 -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($sha1 -ne $sha2 -or $sha1 -ne $actualSha) {
            throw "Non-deterministic .zp build for $($meta.Name): dist=$actualSha pack1=$sha1 pack2=$sha2"
        }
        Write-Host "[ok] Deterministic rebuild verified for $($meta.Name)"

        # 2. Offline zxpkg import / verify / list in isolated consumer workspace (import transitive deps first).
        $consumer = Join-Path $WorkDir "consumer-$($meta.Name)"
        New-Item -ItemType Directory -Force -Path $consumer | Out-Null

        foreach ($depName in (Get-TransitiveDeps -RootName $meta.Name -AllMeta $allMeta)) {
            $depMeta = $allMeta[$depName]
            $depZpName = "$($depMeta.Name)-$($depMeta.Version).zp"
            $depZpPath = Join-Path $OutDir $depZpName
            if (-not (Test-Path $depZpPath -PathType Leaf)) {
                throw "Built dependency not found: $depZpPath (required by $($meta.Name))"
            }
            $depMfPath = Join-Path (Join-Path $PackagesRoot $depName) "manifest.zm"
            Test-ZpEngineManifest -PkgName $depName -ManifestPath $depMfPath -ZpFile $depZpPath
            $depSha = (Get-FileHash -Path $depZpPath -Algorithm SHA256).Hash.ToLowerInvariant()
            & $ZxPkg import $depZpPath --dir $consumer --sha256 $depSha
            if ($LASTEXITCODE -ne 0) { throw "zxpkg import failed for dependency $depName of $($meta.Name)" }
        }

        & $ZxPkg import $zpPath --dir $consumer --sha256 $actualSha
        if ($LASTEXITCODE -ne 0) { throw "zxpkg import failed for $($meta.Name)" }

        & $ZxPkg verify --dir $consumer
        if ($LASTEXITCODE -ne 0) { throw "zxpkg verify failed for $($meta.Name)" }

        $listOut = (& $ZxPkg list --dir $consumer) -join "`n"
        if ($LASTEXITCODE -ne 0) { throw "zxpkg list failed for $($meta.Name)" }
        Write-Host $listOut
        if ($listOut -notmatch [regex]::Escape($meta.Name) -or $listOut -notmatch [regex]::Escape($meta.Version) -or $listOut -notmatch '\bok\b') {
            throw "zxpkg list output missing expected ok entry for $($meta.Name) $($meta.Version): $listOut"
        }
        Write-Host "[ok] zxpkg import/verify/list verified for $($meta.Name)"

        # 3. Consumer compile across all Zynx targets & host run test via `-L` (`<spec>.zp`).
        $libDir = Join-Path $WorkDir "libs-$($meta.Name)"
        New-Item -ItemType Directory -Force -Path $libDir | Out-Null
        foreach ($candDir in (Get-ChildItem -Path $PackagesRoot -Directory | Where-Object { $_.Name.StartsWith("zx-") })) {
            $cmf = Join-Path $candDir.FullName "manifest.zm"
            if (-not (Test-Path $cmf -PathType Leaf)) { continue }
            $cm = Parse-Manifest -ManifestPath $cmf
            $candZp = Join-Path $OutDir "$($cm.Name)-$($cm.Version).zp"
            if (Test-Path $candZp -PathType Leaf) {
                Copy-Item -Force $candZp (Join-Path $libDir "$($cm.Name).zp")
            }
        }
        Copy-Item -Force $zpPath (Join-Path $libDir "$($meta.Name).zp")

        $alias = $meta.Name -replace '[^A-Za-z0-9_]', '_'
        $mainZx = Join-Path $consumer "main.zx"
        $pkgTestDir = Join-Path $RepoRoot "tests/$($meta.Name)"
        $pkgTestMain = Join-Path $pkgTestDir "main.zx"
        $pkgTestExpected = Join-Path $pkgTestDir "expected.out"
        if (Test-Path $pkgTestMain -PathType Leaf) {
            Copy-Item -Force $pkgTestMain $mainZx
        } else {
            $mainCode = @"
import "$($meta.Name)" as $alias;

fn main() => int {
    return 0;
}
"@
            [System.IO.File]::WriteAllText($mainZx, $mainCode, (New-Object System.Text.UTF8Encoding($false)))
        }

        $hostTarget = if ($IsWindows) {
            "windows-x64"
        } elseif ($IsMacOS) {
            "macos-arm64"
        } else {
            "linux-x64"
        }
        $zynxcVerLine = (& $ZynxC --version) -join " "
        $isLegacyBinfmt = $zynxcVerLine -match '0\.6\.0-alpha\.1\b'
        $verifyBinfmtPy = Join-Path $ZynxHome "scripts/verify_binfmt.py"

        $hostBin = ""
        $builtBins = @()
        foreach ($target in @("windows-x64", "linux-x64", "macos-arm64")) {
            $binExt = if ($target -eq "windows-x64") { ".exe" } else { "" }
            $outBin = Join-Path $consumer "main-$target$binExt"
            & $ZynxC build --std-dir $StdDir --target $target -L $libDir $mainZx -o $outBin
            if ($LASTEXITCODE -ne 0) {
                throw "zynxc cross-target build ($target) failed for consumer of $($meta.Name)"
            }
            $builtBins += $outBin
            if ($target -eq $hostTarget) {
                $hostBin = $outBin
            }
        }
        Write-Host "[ok] Cross-target consumer build (windows-x64, linux-x64, macos-arm64) verified for $($meta.Name)"

        if ($pyCmd.Length -gt 0 -and (Test-Path $verifyBinfmtPy -PathType Leaf)) {
            $bfArgs = @($verifyBinfmtPy)
            if ($isLegacyBinfmt) {
                $bfArgs += @("--allow-no-aslr", "--allow-no-gnu-stack")
            } else {
                # Zynx >= 93816f0 validates embedded ZXA1 archives inside ZPX1 `.zp` packages.
                $bfArgs += $zpPath
            }
            $bfArgs += $builtBins
            & $pyCmd @bfArgs
            if ($LASTEXITCODE -ne 0) {
                throw "verify_binfmt.py failed for $($meta.Name) artifacts"
            }
            Write-Host "[ok] verify_binfmt.py passed for $($meta.Name) artifacts"
        }

        $runOut = (& $hostBin) -join "`n"
        if ($LASTEXITCODE -ne 0) {
            $rc = $LASTEXITCODE
            if ($runOut.Length -gt 0) {
                Write-Host "--- stdout ---"
                Write-Host $runOut
            }
            throw "Consumer binary exited with $rc for $($meta.Name)"
        }
        if ((Test-Path $pkgTestMain -PathType Leaf) -and (Test-Path $pkgTestExpected -PathType Leaf)) {
            $normActual = $runOut.Replace("`r`n", "`n").TrimEnd("`n")
            $normExpected = [System.IO.File]::ReadAllText($pkgTestExpected).Replace("`r`n", "`n").TrimEnd("`n")
            if ($normActual -ne $normExpected) {
                throw "Unexpected output for $($meta.Name):`nExpected:`n$normExpected`nActual:`n$normActual"
            }
            Write-Host "[ok] Consumer (-L) test output verified for $($meta.Name)"
        } else {
            Write-Host "[ok] Consumer (-L) run verified for $($meta.Name)"
        }
    }

    Write-Host ""
    Write-Host "Verification passed for $($pkgDirs.Count) package(s)."
} finally {
    if (-not $KeepWork -and (Test-Path $WorkDir)) {
        Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue
    }
}
