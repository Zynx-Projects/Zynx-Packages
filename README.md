# Zynx-Packages

维护 [Zynx](https://git.0d000721.com/creationwong/Zynx)（GitHub 镜像与便携包发布：[`Zynx-Projects/Zynx`](https://github.com/Zynx-Projects/Zynx)）的官方独立包 monorepo，面向 **`Zynx v0.7.0`** 及以上基线（原有核心包继续兼容 `>= 0.6.0-rc.1`），统一使用 `zxpkg` 将 `zx-*` 库包编译为确定性的跨平台 `.zp` 原生包（`ZPX1` + `ZXA1`，`mode=0o644`、`mtime=0`、LF 规范化，附 SHA-256）。快速示例见 [docs/quickstart.md](docs/quickstart.md)。

## 目录结构

```text
Zynx-Packages/
├── .github/workflows/
│   ├── ci.yml                 # PR / push main / 手动触发的三平台 CI
│   ├── release.yml            # 全局 tag V* 正式版发布工作流
│   └── verify-and-package.yml # 可复用构建、三平台验证、字节一致比对与索引生成
├── docs/
│   ├── quickstart.md              # 各官方库 5 行上手指南
│   ├── tier2-crypto-interfaces.md # Tier-2（RSA/ECC/X.509/TLS 1.3）原语接口契约
│   └── zynx-version-spec.md       # .zp 包 [engines] zynx（node-semver）版本范围规范与原生实现蓝图
├── packages/
│   ├── zx-core/               # 零依赖基础包（0.1.0，无符号位运算/端序/CT/ASCII/整数格式化/ByteBuf）
│   ├── zx-bigint/             # 零包依赖密码学大整数库（0.1.0，基数 2^30、CIOS、Joye-Yen、Knuth D、BPSW）
│   ├── zx-example/            # 示例包（0.1.0，Hello 问候助手）
│   ├── zx-zlib/               # 纯 Zynx DEFLATE/zlib/gzip 库（0.1.0）
│   ├── zx-xml/                # 安全 XML 1.0 DOM/解析/构建库（0.1.0，禁 XXE/DTD）
│   ├── zx-serial/             # 跨平台串口通信库（0.1.0，Win32/Linux termios2/macOS termios）
│   ├── zx-crypto/             # 密码学库（0.2.0，SHA-256/384/512、BLAKE2b、AES-GCM、ChaCha20-Poly1305、X25519/Ed25519/P-256/P-384）
│   ├── zx-x509/               # ASN.1 DER/PEM、RSA-PSS/PKCS#1 v1.5、X.509 v3 证书链与系统根证书库（0.1.0）
│   ├── zx-matrix/             # 复数与稠密矩阵库（0.2.1）
│   ├── zx-dns/                # 纯 Zynx RFC 1035/5452 DNS 解析库（0.2.0，支持 IPv4/IPv6/双栈）
│   ├── zx-net/                # 易用双栈 TCP/UDP 与 MemPipe 库（0.1.0）
│   ├── zx-tls/                # 纯 Zynx 严格 TLS 1.3 客户端与最小服务端库（0.1.0）
│   ├── zx-http/               # HTTP/1.1 & HTTPS (TLS 1.3) 客户端与服务端库（0.3.0，gzip/Cookie/Pool/Router/Builder）
│   └── zx-ui/                 # 跨平台通用 UI 库（0.1.1，多模块 ZXA1，src/lib.zx 为入口）
├── examples/                  # 交互式桌面示例（不打入 .zp，不阻塞无头测试）
│   ├── zx-ui-demo/            # 保留模式 + 即时模式可切换演示窗口
│   └── zx-ui-cli-switch/      # `@bind("zx-ui")` CLI/UI 双模切换验证示例
├── tests/                     # 包外回归测试（不会被 zxpkg pack 打入 .zp）
│   ├── zx-core/               # main.zx + expected.out
│   ├── zx-bigint/             # main.zx + expected.out
│   ├── zx-example/            # main.zx + expected.out
│   ├── zx-crypto/             # main.zx + expected.out（RFC 4231/5869/7693/7914/8439/9106/4648 全量向量）
│   ├── zx-matrix/             # main.zx + expected.out
│   ├── zx-dns/                # main.zx + expected.out（RFC 1035/5452 + UDP/TCP 回退 + GetNetworkParams）
│   ├── zx-http/               # main.zx + expected.out（RFC 9110/9112 防走私 + 空/大 chunked + DNS 回环）
│   └── zx-ui/                 # main.zx + expected.out（无头布局/事件/软件光栅/双模测试）
├── scripts/
│   ├── build.ps1 / build.sh   # 自动解析 [dependencies] 并做 Kahn 拓扑排序构建与 [engines].zynx 校验
│   ├── verify.ps1 / verify.sh # 按拓扑序导入依赖，校验 ZPX1/ZXA1、内嵌清单、确定性重打包与三目标测试
│   ├── semver.py              # 零依赖 Node.js (node-semver) 版本范围解析与校验 CLI/库
│   ├── validate_version.py    # 校验全局 V<MAJOR>.<MINOR>.<PATCH> 版本与递增规则
│   └── generate_index.py      # 生成确定性 index.json、VERSION_INFO.txt 与 Actions 摘要
├── VERSION                    # 全局版本 SSOT（格式 V<MAJOR>.<MINOR>.<PATCH>）
├── .gitattributes             # 统一文本 LF 行尾、.zp 二进制标识
├── .toolchain/                # 可选本地工具链覆盖目录（已忽略）
└── dist/                      # 构建产物（已忽略）
```

## 跨平台 `.zp` 约定

1. 包目录位于 `packages/zx-<name>/`，`manifest.zm` 中的 `name` 必须与目录名一致且以 `zx-` 开头。
2. 基线要求 **`Zynx >= 0.6.0-rc.1 <1.0.0`**。所有官方包在 `manifest.zm` 的 `[engines]` 段显式声明 `zynx = ">=0.6.0-rc.1 <1.0.0"`（遵循严格 `node-semver` 语法与预发布规则，详见 [docs/zynx-version-spec.md](docs/zynx-version-spec.md)）。当前 `zxpkg` 仅支持 `kind = "lib"`；`Zynx v0.6.0` 已原生内置 `ZXA1` 多文件内存包加载器、`alias::Type` 限定类型注解、`ffi_call_abi` / `ffi_call_abi_f64` 以及 `@export("c")` 回调指针修复。
3. 使用 `zxpkg pack --dir` 生成**平台无关**的 `.zp` 包：`ZPX1` 头中 `target_id = 0`（含 `interface_sha256` 与 `payload_sha256` 双重校验），内嵌 `ZXA1` v1 归档仅包含纯源码、`manifest.zm` 与 `CHECKSUMS`（`/` 路径、`mode = 0o644`、`mtime = 0`、LF 行尾、字典序排序，不含 `.obj`/`.o`/`.lib`/`.a`/`.dll`/`.so`/`.dylib`/`.exe`）。注意：`ZPX1` 头包含 `comp_ver`，不同 `zxpkg` 小版本打包出的外层 SHA-256 会不同。
4. 单文件包与多模块包均受支持：简单包保持 `manifest.zm` + `src/lib.zx`（当前 `zx-core`、`zx-bigint`、`zx-example`、`zx-crypto`、`zx-matrix`、`zx-dns`、`zx-http` 均为单文件 `src/lib.zx`）；复杂包（如 `zx-ui`）可在 `src/` 下分模块编写并以 `manifest.zm` `exports = ["src/lib.zx"]` 作为默认入口。多模块 `.zp` 在 `zynxc -L` 下直接内存解析 `ZXA1` 相对导入，在 `zxpkg import` 下完整解包至 `deps/<name>/`。不要在包目录内放置字典序排在 `src/` 之前的测试用 `.zx` 文件。
5. 包测试统一放在仓库根目录 `tests/<pkg>/main.zx`（及可选固定输出的 `expected.out`），`verify.*` 会自动按依赖拓扑导入传递依赖、对三目标编译、在宿主运行，并将 `\r\n` 规范化为 `\n` 后比对。
6. 官方包源码优先使用跨平台 `std/` 原语，并在 `verify.ps1` / `verify.sh` 中通过 `zynxc` 同时验证 `windows-x64`、`linux-x64`、`macos-arm64` 三个目标的消费者编译。当 `$ZYNX_HOME/scripts/verify_binfmt.py` 存在时，还会对 `.zp`（含内嵌 `ZXA1` 与 `CHECKSUMS`）和三平台二进制执行完整格式校验。

## 官方包一览

| 包 | 版本 | 说明 | 依赖 |
| --- | --- | --- | --- |
| `zx-core` | `0.1.0` | 零依赖基础原语：32/64 位无符号位运算与进位/借位/乘法、U16/U32/U64 BE/LE 端序、常量时间比较/清零/重叠检测、ASCII/Hex、无堆分配 `INT64_MIN` 安全 `formatIntInto`、防 `free("")` 的 `ByteBuf` | `std/mem`, `std/result` |
| `zx-bigint` | `0.1.0` | 零包依赖密码学大整数库：基数 $2^{30}$ 有符号 `BigInt`（析构擦除）、CT 掩码/交换原语、Karatsuba、Knuth Algorithm D（含 Step D6 add-back）、`OS2IP`/`I2OSP`、`BarrettCtx`、`MontCtx`（CIOS + Dussé-Kaliski `n0Prime`）、Joye-Yen 模幂阶梯、Binary GCD/XGCD、Miller-Rabin + FIPS 186-5 B.3.3 Strong Lucas / Baillie-PSW、素数生成（源码级 CT，待后端屏障加固） | `std/entropy`, `std/mem`, `std/result` |
| `zx-example` | `0.1.0` | 示例 Hello 问候库 | `std/console` |
| `zx-zlib` | `0.1.0` | 纯 Zynx RFC 1950/1951/1952 DEFLATE、zlib、gzip（含多成员拼接、CRC32/Adler32 与防炸弹 `maxOutputBytes`） | `zx-core` |
| `zx-xml` | `0.1.0` | 安全 XML 1.0：扁平 Arena DOM、路径查询、`XmlBuilder`、默认禁用 DTD 与外部实体（防 XXE/Billion Laughs） | `zx-core` |
| `zx-serial` | `0.1.0` | 跨平台串口通信：`Win32 kernel32`（`\\.\COMn`）、`Linux termios2`（`linux_syscall6`）、`macOS termios/IOSSIOSPEED`、端口枚举、`readLine`/`readUntil` | `zx-core` |
| `zx-crypto` | `0.2.0` | 密码学套件：SHA-256/384/512、BLAKE2b、HMAC/HKDF（SHA-256/384）、PBKDF2-HMAC-SHA256、Argon2d/2i/2id v`0x13`、ChaCha20-Poly1305、无查表 AES-128/256-GCM、X25519、Ed25519、NIST P-256/P-384、Hex/Base64/Base64URL、CSPRNG（源码级 CT，未经独立第三方安全审计） | `zx-core`, `std/math/entropy`, `std/core/mem`, `std/core/result`, `std/sync/sync` |
| `zx-x509` | `0.1.0` | 严格 ASN.1 DER/PEM、RSA PKCS#1 v1.5 & PSS、X.509 v3 证书解析、RFC 6125 SAN 主机名校验、跨平台系统根证书 `TrustStore`（未经独立第三方安全审计） | `zx-core`, `zx-bigint`, `zx-crypto` |
| `zx-matrix` | `0.2.1` | `Complex` 与 IEEE-754 `f64` 稠密 RAII `Matrix`：Clinger (1990) 浮点解析、LAPACK `lassq` 缩放范数、Smith 复数除法、共享行缩放部分主元 LU（`det`/`logAbsDet`/`detSign`/`luInto`/`luSolveInto`/`solveInto`/`inverseInto`）、`qrThinInto`、`32×32` 分块乘法与 `16×16` 转置、溢出/OOM 安全构造与别名保护（推荐使用 `zx_matrix::Matrix` / `zx_matrix::Complex`） | `std/math`, `std/mem`, `std/result` |
| `zx-dns` | `0.2.0` | 纯 Zynx RFC 1035 / RFC 5452 DNS 解析器：A（IPv4）+ AAAA（IPv6）+ `resolveHost` 双栈、`dnsListNameservers`、严格主机名校验、`0xC0` 仅向后压缩指针与 CNAME 环检测、CSPRNG TXID、UDP/TCP 回退 | `zx-core`, `std/entropy`, `std/ffi`, `std/mem`, `std/net`, `std/os`, `std/result`, `std/time` |
| `zx-net` | `0.1.0` | 高层易用双栈 TCP/UDP 封装（直接基于 `Zynx >= 0.7.1` `std/net/net` 原语，无重复 syscall/FFI）：统一 `"host:port"`/`"[::1]:port"`、`NetStream`（`sendAll`/`recvExact`/`readLine`/`readAll`）、`NetListener`/`NetUdp`、`ByteTransport` 与 `MemPipe`（更方便省心，底层灵活性低于 `std/net/net`） | `zx-core`, `zx-dns` |
| `zx-tls` | `0.1.0` | 纯 Zynx 严格 TLS 1.3（RFC 8446）客户端与最小服务端：三大密码套件（AES-128/256-GCM、ChaCha20-Poly1305）、`x25519`/`secp256r1`/`secp384r1` + HRR、`ed25519`/ECDSA P-256/P-384/RSA-PSS、`KeyUpdate`、`close_notify`（源码级 CT，未经独立第三方安全审计） | `zx-core`, `zx-crypto`, `zx-x509`, `zx-net` |
| `zx-http` | `0.3.0` | HTTP/1.1 & HTTPS (TLS 1.3) 客户端与服务端（兼容 `0.2.1`）：自动 `gzip`/`deflate`（防炸弹）、安全重定向（跨源剥离凭据、拒 HTTPS→HTTP 降级）、IPv6 字面量 URL、RFC 6265 `CookieJar`、Keep-Alive `HttpConnPool`、`HttpRequestBuilder`、`HttpRouter`（`404`/`405`）、`httpGetText`/`httpPostJson`/`httpGetBytes` | `zx-core`, `zx-dns`, `zx-net`, `zx-tls`, `zx-zlib` |
| `zx-ui` | `0.1.1` | 跨平台通用 UI 库（多模块 `ZXA1`，`src/lib.zx` 为入口）：`0px` 直角 + `1px` 凹凸/蚀刻边线、双模 API（保留模式 `UiContext` + 即时模式 `ImContext`，共享 `draw*Primitive`、ID 栈 + `##`、`preedit` 渲染、`TextInput` 选区与 `Ctrl`/`Cmd` + `A/C/X/V` 剪贴板钩子）、665B O(1) 5×7 字模表、严格 UTF-8、环形队列、原子 `surfaceResize`、预乘混合修复、Win32 多窗口 `GWLP_USERDATA` / 脏矩形 / `TrackMouseEvent` / `WM_DPICHANGED`、macOS ARM64 AppKit/CoreGraphics（多窗口关联对象、`NSInvocation`、`NSWindowDelegate`、`NSMenu`、`NSTextInputClient` IME、`NSPasteboard`、`backingBuf` + sRGB `CGImage`）已实机验证；Linux（x64/ARM64 Wayland/X11，`arch_id()` 系统调用分发与 `ppoll`）已完成 ARM64 无头与 mock 协议验证，待真实桌面合成器验证 | `zx-core`, `std/ffi`, `std/math`, `std/mem`, `std/os`, `std/result` |

## 从 `Zynx v0.5.0` 升级至 `v0.6.0`

`Zynx v0.6.0` 精简标准库后，以下原标准库能力已迁入本仓库对应官方包：

| 原 `Zynx v0.5.0` 标准库位置 | `Zynx v0.6.0` 官方替代包 | 备注 |
| --- | --- | --- |
| `std/crypto.zx` | `zx-crypto` | 熵源仍由工具链 `std/entropy` 提供 |
| `std/math.zx` 中的 `Complex` / `complex*` / `Matrix` | `zx-matrix` | 标量数学函数保留在 `std/math` |
| `std/net.zx` 中的 `HttpRequestLine` / `parseHttpRequestLine` | `zx-http` | 改用 `HttpRequest` / `HttpResponse` / `parseRequestLine` |

- 消费者需使用 `Zynx >= 0.6.0` 才能加载多模块 `ZXA1` 包（如 `zx-ui`）及完整的 `alias::Type` / `ffi_call_abi` / `ffi_call_abi_f64` 特性。
- `zx-http`、`zx-crypto` 等官方包使用各自独立 SemVer；仓库整体兼容性与发版使用下方全局版本标识。

## 全局版本规则（`V<MAJOR>.<MINOR>.<PATCH>`）

仓库根目录 [VERSION](VERSION) 为全局版本唯一事实来源（SSOT），发布 Git tag 使用相同的大写 `V` 前缀（无预发布后缀）：

- **第一位（`MAJOR`）**：兼容的 Zynx 主版本号（`Zynx v0.x.y` → `0`，`Zynx v1.x.y` → `1`）。
- **第二位（`MINOR`）**：工具包发生**破坏性更新**时 `+1`，**不随第一位更新而重置**。
- **第三位（`PATCH`）**：工具包发生常规更新时 `+1`，**第二位更新时重置为 `0`**（不随第一位单独更新而重置）。

## 构建与校验

`scripts/build.{ps1,sh}` 与 `scripts/verify.{ps1,sh}` 会自动解析各包 `manifest.zm` 中的 `[dependencies]` 并按 Kahn 拓扑序构建与导入依赖；工具链定位优先级为：

1. 显式参数 `-BinDir` / `--bin-dir`
2. 环境变量 `ZYNX_BIN_DIR`
3. 仓库本地 `.toolchain/`（仅当同时存在 `zxpkg` 与 `zynxc`）
4. `<ZynxHome>/target/bootstrap-native`（`<ZynxHome>` 由 `-ZynxHome` / `--zynx-home` / `ZYNX_HOME` 指定，默认为同级 `../Zynx`）

```powershell
# PowerShell (Windows / 跨平台 pwsh)
pwsh -NoProfile -File scripts/build.ps1
pwsh -NoProfile -File scripts/build.ps1 -Package zx-crypto
pwsh -NoProfile -File scripts/verify.ps1

# 使用解压后的 Zynx 便携 Release 目录（可执行文件位于根目录）
pwsh -NoProfile -File scripts/build.ps1 -ZynxHome <zynx-dir> -BinDir <zynx-dir>
pwsh -NoProfile -File scripts/verify.ps1 -ZynxHome <zynx-dir> -BinDir <zynx-dir>

# 调试旧工具链时可显式绕过 [engines].zynx 不匹配（不影响内嵌清单一致性检查）
pwsh -NoProfile -File scripts/build.ps1 -AllowZynxMismatch
```

```bash
# Bash (Linux / macOS)
bash scripts/build.sh
bash scripts/build.sh --package zx-crypto
bash scripts/verify.sh
bash scripts/build.sh --allow-zynx-mismatch
```

辅助校验脚本：

```bash
python3 -m unittest tests/scripts/test_semver.py -v
python3 scripts/semver.py check-all --packages-dir packages --version 0.6.0
python3 scripts/validate_version.py --version-file VERSION --zynx-version 0.6.0
python3 scripts/validate_version.py --version-file VERSION --tag V0.1.1 --zynx-version 0.6.0 --check-git-tags
```

`generate_index.py` 在保持 `index.json` `schema_version: 1` 的前提下，为每个 `packages[]` 条目增量写入 `"zynx_range"`（未声明 `[engines].zynx` 时为 `null`），并在 `VERSION_INFO.txt` 与构建摘要中展示。

## CI/CD 与发布

仓库采用 GitHub Actions（对齐 `Zynx` 仓库的 Node 24 主版本 Actions）：

- **`.github/workflows/ci.yml`**：在 `push main`、`push tags: ["V*"]`、`pull_request`、`workflow_dispatch` 触发，调用可复用工作流并自动上传 `zynx-packages-bundle` Artifact。
- **`.github/workflows/release.yml`**：监听 `V*` tag 的 `CI` 工作流全部通过后，复用该次构建产物发布正式 GitHub Release（`prerelease: false`）。
- **`.github/workflows/verify-and-package.yml`**：解析 Zynx 最新正式版、校验 `VERSION`、三平台构建验证、逐字节比对 `SHA256SUMS` 与 `.zp` 产物，并生成确定性 `index.json` 与 `VERSION_INFO.txt`。

## 消费者导入说明

从本地构建目录或 GitHub Release 下载 `.zp` 与 `SHA256SUMS`（或参考 `index.json`）后，使用 `zxpkg import` 按依赖拓扑序校验并导入。例如导入 `zx-http` 时需同时提供 `zx-core` 与 `zx-dns`：

```powershell
zxpkg import dist/zx-core-0.1.0.zp --dir <project> --sha256 <core-sha256>
zxpkg import dist/zx-dns-0.1.1.zp  --dir <project> --sha256 <dns-sha256>
zxpkg import dist/zx-http-0.2.1.zp --dir <project> --sha256 <http-sha256>
zxpkg verify --dir <project>
zxpkg list --dir <project>
```

通过 `zynxc -L <dir>` 直接加载 `.zp` 包时，编译器按 `<spec>.zp` 查找，需将**包本身及其全部传递依赖**以 `<name>.zp` 命名放在同一 `-L` 目录下（例如 `zx-core.zp`、`zx-dns.zp`、`zx-http.zp`）；包名含 `-` 时使用 `import "zx-http" as zx_http;`。
