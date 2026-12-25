# Zynx-Packages

维护 [Zynx](https://git.0d000721.com/creationwong/Zynx) 的官方独立包（monorepo），统一使用 Zynx 自带的 `zxpkg` 将 `zx-*` 库包编译为确定性的 `.zp` 原生包（`ZPX1` + `ZXA1`，`mode=0o644`、`mtime=0`、LF 规范化，附 SHA-256）。

## 目录结构

```text
Zynx-Packages/
├── packages/
│   ├── zx-example/          # 示例包（Hello 问候助手）
│   │   ├── manifest.zm      # 包清单（name / version / kind = "lib" / exports）
│   │   └── src/
│   │       └── lib.zx       # 单文件自包含源码入口
│   ├── zx-crypto/           # 密码学库（0.1.0，迁自 std/crypto.zx）
│   │   ├── manifest.zm
│   │   └── src/lib.zx
│   └── zx-matrix/           # 复数与稠密矩阵库（0.1.0，迁自 std/math.zx 并含基础线性代数）
│       ├── manifest.zm
│       └── src/lib.zx
├── tests/                   # 包外回归测试（不会被 zxpkg pack 打入 .zp）
│   ├── zx-example/          # main.zx + expected.out
│   ├── zx-crypto/           # main.zx + expected.out
│   └── zx-matrix/           # main.zx + expected.out
├── scripts/
│   ├── build.ps1 / build.sh # 校验清单与编译，生成 dist/<name>-<version>.zp 与 SHA256SUMS
│   └── verify.ps1 / verify.sh # 校验跨平台 ZPX1/ZXA1 结构、确定性重打包、import/verify/list 与三平台消费者测试
├── .gitattributes           # 统一 LF 行尾，避免跨平台检出差异
└── dist/                    # 构建产物（已忽略）
```

## 跨平台 `.zp` 约定

1. 包目录位于 `packages/zx-<name>/`，`manifest.zm` 中的 `name` 必须与目录名一致且以 `zx-` 开头。
2. 当前 `zxpkg`（Zynx `v0.6.0-alpha.3`）仅支持 `kind = "lib"`。
3. 使用 `zxpkg pack --dir` 生成**平台无关**的 `.zp` 包：`ZPX1` 头中 `target_id = 0`（`interface_sha256` 与 `payload_sha256` 双重校验），内嵌 `ZXA1` v1 归档仅包含纯源码、`manifest.zm` 与 `CHECKSUMS`（`/` 路径、`mode = 0o644`、`mtime = 0`、LF 行尾、字典序排序，不包含 `.obj`/`.o`/`.lib`/`.a`/`.dll`/`.so`/`.dylib`/`.exe`）。注意：`ZPX1` 头包含 `comp_ver`，不同 `zxpkg` 小版本打包出的外层 SHA-256 会不同。
4. 保持单文件自包含 `manifest.zm` + `src/lib.zx` 结构，不要在包目录内放置字典序排在 `src/` 之前的 `.zm` 或测试用 `.zx` 文件，确保 `zynxc -L`（仅读取 `ZPX1` `primary_src`）与 `zxpkg import` 均可用。
5. 包测试统一放在仓库根目录 `tests/<pkg>/main.zx`（及可选固定输出的 `expected.out`），`verify.*` 会自动对三目标编译、在宿主运行，并将 `\r\n` 规范化为 `\n` 后比对。
6. 官方包源码应优先使用跨平台 `std/` 原语，并在 `verify.ps1` / `verify.sh` 中通过 `zynxc` 同时验证 `windows-x64`、`linux-x64`、`macos-arm64` 三个目标的消费者编译。
7. 后续可按 Zynx `docs/roadmap-v07-migration.md` 继续迁入 `zx-http` 等官方包。

## 官方包一览

| 包 | 版本 | 说明 | 隐式 `std/` 依赖 |
| --- | --- | --- | --- |
| `zx-example` | `0.1.0` | 示例 Hello 问候库 | `std/console` |
| `zx-crypto` | `0.1.0` | 密码学套件（SHA-256/512、HMAC、HKDF、PBKDF2、ChaCha20-Poly1305、Hex/Base64/Base64URL、CSPRNG、常量时间比较/清零；未经独立第三方安全审计） | `std/entropy`, `std/mem`, `std/result`, `std/sync` |
| `zx-matrix` | `0.1.0` | `Complex` 与 IEEE-754 `f64` 稠密 RAII `Matrix`（含 `isSquare`、`copyFrom`、`subInPlace`、`trace`、`approxEqual`、`det`、`solveInto`、`inverseInto`） | `std/mem`（v0.6 过渡期内联 3 个标量辅助函数，避免经传递可见性引入 `std/math` 中已弃用的同名 `Complex`/`Matrix`） |

## 构建与校验

默认使用同级目录 `../Zynx` 下 `target/bootstrap-native/` 中的 `zxpkg` 与 `zynxc`，可通过 `-ZynxHome` / `--zynx-home` 或环境变量 `ZYNX_HOME` 覆盖。

```powershell
# PowerShell (Windows / 跨平台 pwsh)
pwsh -NoProfile -File scripts/build.ps1
pwsh -NoProfile -File scripts/build.ps1 -Package zx-example
pwsh -NoProfile -File scripts/verify.ps1
```

```bash
# Bash (Linux / macOS)
bash scripts/build.sh
bash scripts/build.sh --package zx-example
bash scripts/verify.sh
```

## 消费者导入说明

在消费者项目中通过 `zxpkg import` 校验并导入：

```powershell
zxpkg import dist/zx-example-0.1.0.zp --dir <project> --sha256 <sha256>
zxpkg verify --dir <project>
zxpkg list --dir <project>
```

通过 `zynxc -L <dir>` 直接加载 `.zp` 包时，当前编译器按 `<spec>.zp` 查找，需将文件命名为 `zx-example.zp`；包名含 `-` 时使用 `import "zx-example" as zx_example;`。
