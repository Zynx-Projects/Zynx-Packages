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
│   ├── zx-matrix/           # 复数与稠密矩阵库（0.2.0，参考 Zynx matrix-design.md 矩阵计算能力）
│   │   ├── manifest.zm
│   │   └── src/lib.zx
│   └── zx-http/             # 明文 HTTP/1.1 客户端与单线程服务端库（0.1.0，IPv4 直连）
│       ├── manifest.zm
│       └── src/lib.zx
│   └── zx-ui/               # 跨平台通用 UI 库（0.1.0，多模块 ZXA1，src/lib.zx 为入口）
│       ├── manifest.zm
│       └── src/             # core/font/display_list/raster/layout/widgets/immediate/platform/backend_*
├── examples/                # 交互式桌面示例（不打入 .zp，不阻塞无头测试）
│   └── zx-ui-demo/          # 保留模式 + 即时模式可切换演示窗口
├── tests/                   # 包外回归测试（不会被 zxpkg pack 打入 .zp）
│   ├── zx-example/          # main.zx + expected.out
│   ├── zx-crypto/           # main.zx + expected.out
│   ├── zx-matrix/           # main.zx + expected.out
│   ├── zx-http/             # main.zx + expected.out（编解码单测 + 127.0.0.1 回环）
│   └── zx-ui/               # main.zx + expected.out（无头布局/事件/软件光栅/双模测试）
├── scripts/
│   ├── build.ps1 / build.sh # 校验清单与编译，生成 dist/<name>-<version>.zp 与 SHA256SUMS
│   └── verify.ps1 / verify.sh # 校验跨平台 ZPX1/ZXA1 结构、确定性重打包、import/verify/list 与三平台消费者测试
├── .gitattributes           # 统一 LF 行尾，避免跨平台检出差异
└── dist/                    # 构建产物（已忽略）
```

## 跨平台 `.zp` 约定

1. 包目录位于 `packages/zx-<name>/`，`manifest.zm` 中的 `name` 必须与目录名一致且以 `zx-` 开头。
2. 当前 `zxpkg`（Zynx `v0.6.0-alpha.3`）仅支持 `kind = "lib"`；使用 `zx-matrix` 消费者侧限定类型 `zx_matrix::Matrix` / `zx_matrix::Complex` 需 `Zynx >= 5ea95de`。
3. 使用 `zxpkg pack --dir` 生成**平台无关**的 `.zp` 包：`ZPX1` 头中 `target_id = 0`（`interface_sha256` 与 `payload_sha256` 双重校验），内嵌 `ZXA1` v1 归档仅包含纯源码、`manifest.zm` 与 `CHECKSUMS`（`/` 路径、`mode = 0o644`、`mtime = 0`、LF 行尾、字典序排序，不包含 `.obj`/`.o`/`.lib`/`.a`/`.dll`/`.so`/`.dylib`/`.exe`）。注意：`ZPX1` 头包含 `comp_ver`，不同 `zxpkg` 小版本打包出的外层 SHA-256 会不同。
4. 单文件包与多模块包均受支持：简单包保持 `manifest.zm` + `src/lib.zx`；复杂包（如 `zx-ui`）可在 `src/` 下分模块编写并以 `manifest.zm` `exports = ["src/lib.zx"]` 作为默认入口。多模块 `.zp` 在 `zynxc -L` 下直接内存解析 `ZXA1` 相对导入（需包含 `ZXA1` 内存包加载器的 `Zynx` 构建），在 `zxpkg import` 下完整解包至 `deps/<name>/`。不要在包目录内放置字典序排在 `src/` 之前的测试用 `.zx` 文件。
5. 包测试统一放在仓库根目录 `tests/<pkg>/main.zx`（及可选固定输出的 `expected.out`），`verify.*` 会自动对三目标编译、在宿主运行，并将 `\r\n` 规范化为 `\n` 后比对。
6. 官方包源码应优先使用跨平台 `std/` 原语，并在 `verify.ps1` / `verify.sh` 中通过 `zynxc` 同时验证 `windows-x64`、`linux-x64`、`macos-arm64` 三个目标的消费者编译（并对 `.zp` 与三平台二进制执行 `Zynx/scripts/verify_binfmt.py`）。

## 官方包一览

| 包 | 版本 | 说明 | 隐式 `std/` 依赖 |
| --- | --- | --- | --- |
| `zx-example` | `0.1.0` | 示例 Hello 问候库 | `std/console` |
| `zx-crypto` | `0.1.0` | 密码学套件（SHA-256/512、HMAC、HKDF、PBKDF2、ChaCha20-Poly1305、Hex/Base64/Base64URL、CSPRNG、常量时间比较/清零；未经独立第三方安全审计） | `std/entropy`, `std/mem`, `std/result`, `std/sync` |
| `zx-matrix` | `0.2.0` | `Complex` 与 IEEE-754 `f64` 稠密 RAII `Matrix`（含 `zeros`/`ones`/`eye`/`diag`/`linspace`/`arange`/`tryFromRows`/`fromRows`、`reshapeInto`/`sliceInto`/`hcatInto`/`vcatInto`/`swapRows`、逐元素/广播/向量/归约/范数、`det`/`solveInto`/`invInto`/`luInto`/`qrInto`/`cholInto`；不含绘图） | `std/math`, `std/mem`, `std/result`（消费者侧使用 `zx_matrix::Matrix` / `zx_matrix::Complex`，需 `Zynx >= 5ea95de`） |
| `zx-http` | `0.1.0` | 明文 HTTP/1.1 编解码（含 `chunked`）、`HttpHeaders`（防 CRLF 注入）、阻塞式 IPv4 客户端与单线程 `HttpServer`（不含 TLS/DNS） | `std/mem`, `std/net`, `std/result` |
| `zx-ui` | `0.1.0` | 跨平台通用 UI 库（多模块，`src/lib.zx` 为入口，朴素拟态 / Windows 原生工具风）：`0px` 直角 + `1px` 凹凸/蚀刻边线 + 按下 `+1px` 键程、双模 API（保留模式 `UiContext` + 即时模式 `ImContext`）、平坦 Arena Flex 布局、`DisplayList`、纯 Zynx `ARGB8888` 软件光栅器、内置 5×7 ASCII 字体图集、Win32 / Wayland `wl_shm`+X11 / AppKit 后端（Windows 已完成弹窗实测，Linux/macOS 待实机验证） | `std/ffi`, `std/math`, `std/mem`, `std/os`, `std/result`（需包含 `ffi_call_abi` / `@export("c")` 指针修复 / `ZXA1` 内存加载器的 `Zynx` 构建） |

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
