# Zynx-Packages

维护 [Zynx](https://git.0d000721.com/creationwong/Zynx)（GitHub 镜像与便携包发布：[`Zynx-Projects/Zynx`](https://github.com/Zynx-Projects/Zynx)）的官方独立包 monorepo，面向 **`Zynx v0.6.0`（正式版）** 及以上基线，统一使用 `zxpkg` 将 `zx-*` 库包编译为确定性的跨平台 `.zp` 原生包（`ZPX1` + `ZXA1`，`mode=0o644`、`mtime=0`、LF 规范化，附 SHA-256）。

## 目录结构

```text
Zynx-Packages/
├── .github/workflows/
│   ├── ci.yml                 # PR / push main / 手动触发的三平台 CI
│   ├── release.yml            # 全局 tag V* 正式版发布工作流
│   └── verify-and-package.yml # 可复用构建、三平台验证、字节一致比对与索引生成
├── packages/
│   ├── zx-example/            # 示例包（0.1.0，Hello 问候助手）
│   │   ├── manifest.zm        # 包清单（name / version / kind = "lib" / exports）
│   │   └── src/lib.zx         # 单文件自包含源码入口
│   ├── zx-crypto/             # 密码学库（0.1.0，承接自原 std/crypto.zx）
│   │   ├── manifest.zm
│   │   └── src/lib.zx
│   ├── zx-matrix/             # 复数与稠密矩阵库（0.2.0，承接自原 std/math.zx）
│   │   ├── manifest.zm
│   │   └── src/lib.zx
│   ├── zx-dns/                # 纯 Zynx RFC 1035 DNS 解析库（0.1.0，UDP/TCP 回退、hosts/resolv.conf）
│   │   ├── manifest.zm
│   │   └── src/lib.zx
│   ├── zx-http/               # 明文 HTTP/1.1 客户端与单线程服务端库（0.2.0，IPv4 + zx-dns 域名解析）
│   │   ├── manifest.zm
│   │   └── src/lib.zx
│   └── zx-ui/                 # 跨平台通用 UI 库（0.1.0，多模块 ZXA1，src/lib.zx 为入口）
│       ├── manifest.zm
│       └── src/               # core/font/display_list/raster/layout/widgets/immediate/platform/backend_*
├── examples/                  # 交互式桌面示例（不打入 .zp，不阻塞无头测试）
│   ├── zx-ui-demo/            # 保留模式 + 即时模式可切换演示窗口
│   └── zx-ui-cli-switch/      # `@bind("zx-ui")` CLI/UI 双模切换验证示例
├── tests/                     # 包外回归测试（不会被 zxpkg pack 打入 .zp）
│   ├── zx-example/            # main.zx + expected.out
│   ├── zx-crypto/             # main.zx + expected.out
│   ├── zx-matrix/             # main.zx + expected.out
│   ├── zx-dns/                # main.zx + expected.out（RFC 1035 编解码 + 127.0.0.1 UDP 回环）
│   ├── zx-http/               # main.zx + expected.out（编解码单测 + DNS URL + 127.0.0.1 回环）
│   └── zx-ui/                 # main.zx + expected.out（无头布局/事件/软件光栅/双模测试）
├── scripts/
│   ├── build.ps1 / build.sh   # 校验清单与编译，生成 dist/<name>-<version>.zp 与 SHA256SUMS
│   ├── verify.ps1 / verify.sh # 校验 ZPX1/ZXA1、确定性重打包、import/verify/list、verify_binfmt 与三目标测试
│   ├── validate_version.py    # 校验全局 V<MAJOR>.<MINOR>.<PATCH> 版本与递增规则
│   └── generate_index.py      # 生成确定性 index.json、VERSION_INFO.txt 与 Actions 摘要
├── VERSION                    # 全局版本 SSOT（格式 V<MAJOR>.<MINOR>.<PATCH>）
├── .gitattributes             # 统一文本 LF 行尾、.zp 二进制标识
├── .toolchain/                # 可选本地工具链覆盖目录（已忽略）
└── dist/                      # 构建产物（已忽略）
```

## 跨平台 `.zp` 约定

1. 包目录位于 `packages/zx-<name>/`，`manifest.zm` 中的 `name` 必须与目录名一致且以 `zx-` 开头。
2. 基线要求 **`Zynx >= 0.6.0`（正式版）**。当前 `zxpkg` 仅支持 `kind = "lib"`；`Zynx v0.6.0` 已原生内置 `ZXA1` 多文件内存包加载器、`alias::Type` 限定类型注解、`ffi_call_abi` / `ffi_call_abi_f64` 以及 `@export("c")` 回调指针修复。
3. 使用 `zxpkg pack --dir` 生成**平台无关**的 `.zp` 包：`ZPX1` 头中 `target_id = 0`（含 `interface_sha256` 与 `payload_sha256` 双重校验），内嵌 `ZXA1` v1 归档仅包含纯源码、`manifest.zm` 与 `CHECKSUMS`（`/` 路径、`mode = 0o644`、`mtime = 0`、LF 行尾、字典序排序，不含 `.obj`/`.o`/`.lib`/`.a`/`.dll`/`.so`/`.dylib`/`.exe`）。注意：`ZPX1` 头包含 `comp_ver`，不同 `zxpkg` 小版本打包出的外层 SHA-256 会不同。
4. 单文件包与多模块包均受支持：简单包保持 `manifest.zm` + `src/lib.zx`；复杂包（如 `zx-ui`）可在 `src/` 下分模块编写并以 `manifest.zm` `exports = ["src/lib.zx"]` 作为默认入口。多模块 `.zp` 在 `zynxc -L` 下直接内存解析 `ZXA1` 相对导入，在 `zxpkg import` 下完整解包至 `deps/<name>/`。不要在包目录内放置字典序排在 `src/` 之前的测试用 `.zx` 文件。
5. 包测试统一放在仓库根目录 `tests/<pkg>/main.zx`（及可选固定输出的 `expected.out`），`verify.*` 会自动对三目标编译、在宿主运行，并将 `\r\n` 规范化为 `\n` 后比对。
6. 官方包源码优先使用跨平台 `std/` 原语，并在 `verify.ps1` / `verify.sh` 中通过 `zynxc` 同时验证 `windows-x64`、`linux-x64`、`macos-arm64` 三个目标的消费者编译。当 `$ZYNX_HOME/scripts/verify_binfmt.py` 存在时（便携 Release 归档不包含该脚本，CI 会自动从同版本 tag 拉取），还会对 `.zp`（含内嵌 `ZXA1` 与 `CHECKSUMS`）和三平台二进制执行完整格式校验。

## 官方包一览

| 包 | 版本 | 说明 | 隐式 `std/` 依赖 |
| --- | --- | --- | --- |
| `zx-example` | `0.1.0` | 示例 Hello 问候库 | `std/console` |
| `zx-crypto` | `0.1.0` | 密码学套件（SHA-256/512、HMAC、HKDF、PBKDF2、ChaCha20-Poly1305、Hex/Base64/Base64URL、CSPRNG、常量时间比较/清零；未经独立第三方安全审计） | `std/entropy`, `std/mem`, `std/result`, `std/sync` |
| `zx-matrix` | `0.2.0` | `Complex` 与 IEEE-754 `f64` 稠密 RAII `Matrix`（含 `zeros`/`ones`/`eye`/`diag`/`linspace`/`arange`/`tryFromRows`/`fromRows`、`reshapeInto`/`sliceInto`/`hcatInto`/`vcatInto`/`swapRows`、逐元素/广播/向量/归约/范数、`det`/`solveInto`/`invInto`/`luInto`/`qrInto`/`cholInto`；不含绘图，推荐使用 `zx_matrix::Matrix` / `zx_matrix::Complex`） | `std/math`, `std/mem`, `std/result` |
| `zx-dns` | `0.1.0` | 纯 Zynx RFC 1035 DNS 解析器（`A` / `CNAME` 链、`0xC0` 压缩指针防环、UDP 超时重试 + `TC=1` TCP 回退、`hosts` / `ZYNX_DNS_SERVERS` / POSIX `/etc/resolv.conf`；不硬编码公共 DNS） | `std/entropy`, `std/mem`, `std/net`, `std/os`, `std/result`, `std/string` |
| `zx-http` | `0.2.0` | 明文 HTTP/1.1 编解码（含 `chunked`）、`HttpHeaders`（防 CRLF 注入）、IPv4 + `zx-dns` 域名解析客户端（`httpRequestWithDns`）与单线程 `HttpServer`（暂不含 TLS；`https://` 待 `zx-crypto` Tier-2 / `X.509` / `zx-tls` 落地） | `std/mem`, `std/net`, `std/result`, `zx-dns` |
| `zx-ui` | `0.1.0` | 跨平台通用 UI 库（多模块，`src/lib.zx` 为入口，朴素拟态 / Windows 原生工具风）：`0px` 直角 + `1px` 凹凸/蚀刻边线 + 按下 `+1px` 键程、双模 API（保留模式 `UiContext` + 即时模式 `ImContext`）、平坦 Arena Flex 布局、`DisplayList`、纯 Zynx `ARGB8888` 软件光栅器、内置 5×7 ASCII 字体图集、`presentStatus`（供 `@bind("zx-ui")` CLI/UI 切换）；**仅 Windows Win32 完成弹窗实测，Linux（Wayland/X11）与 macOS（AppKit）后端仍为实验性、仅通过交叉编译与格式校验，待实机验证** | `std/ffi`, `std/math`, `std/mem`, `std/os`, `std/result` |

## 从 `Zynx v0.5.0` 升级至 `v0.6.0`

`Zynx v0.6.0` 精简标准库后，以下原标准库能力已迁入本仓库对应官方包：

| 原 `Zynx v0.5.0` 标准库位置 | `Zynx v0.6.0` 官方替代包 | 备注 |
| --- | --- | --- |
| `std/crypto.zx` | `zx-crypto` | 熵源仍由工具链 `std/entropy` 提供 |
| `std/math.zx` 中的 `Complex` / `complex*` / `Matrix` | `zx-matrix` | 标量数学函数保留在 `std/math` |
| `std/net.zx` 中的 `HttpRequestLine` / `parseHttpRequestLine` | `zx-http` | 改用 `HttpRequest` / `HttpResponse` / `parseRequestLine` |

- 消费者需使用 `Zynx >= 0.6.0` 才能加载多模块 `ZXA1` 包（如 `zx-ui`）及完整的 `alias::Type` / `ffi_call_abi` 特性。
- `zx-http` 等官方包使用各自独立 SemVer；仓库整体兼容性与发版使用下方全局版本标识。

## 全局版本规则（`V<MAJOR>.<MINOR>.<PATCH>`）

仓库根目录 [VERSION](VERSION) 为全局版本唯一事实来源（SSOT），发布 Git tag 使用相同的大写 `V` 前缀（无预发布后缀）：

- **第一位（`MAJOR`）**：兼容的 Zynx 主版本号（`Zynx v0.x.y` → `0`，`Zynx v1.x.y` → `1`）。
- **第二位（`MINOR`）**：工具包发生**破坏性更新**时 `+1`，**不随第一位更新而重置**。
- **第三位（`PATCH`）**：工具包发生常规更新时 `+1`，**第二位更新时重置为 `0`**（不随第一位单独更新而重置）。

合法与非法演进示例：

| 变更场景 | 演进示例 | 结果 |
| --- | --- | --- |
| 常规包更新 | `V0.0.0` → `V0.0.1` | 合法 |
| 破坏性包更新 | `V0.0.5` → `V0.1.0` | 合法（`PATCH` 归零） |
| 仅升级兼容 Zynx 主版本 | `V0.1.3` → `V1.1.3` | 合法（`MINOR`/`PATCH` 保持） |
| 升级 Zynx 主版本 + 破坏性更新 | `V0.1.3` → `V1.2.0` | 合法（`MINOR` 递增且 `PATCH` 归零） |
| 升级 Zynx 主版本时重置 `MINOR` | `V0.1.3` → `V1.0.0` | **非法** |
| `MINOR` 递增时 `PATCH` 未归零 | `V0.1.3` → `V0.2.1` | **非法** |
| 小写 `v` / 预发布后缀 / 前导零 | `v0.0.0` / `V0.0.0-rc.1` / `V0.01.0` | **非法** |

## 构建与校验

`scripts/build.{ps1,sh}` 与 `scripts/verify.{ps1,sh}` 均按以下优先级定位 `zxpkg` 与 `zynxc`：

1. 显式参数 `-BinDir` / `--bin-dir`
2. 环境变量 `ZYNX_BIN_DIR`
3. 仓库本地 `.toolchain/`（仅当同时存在 `zxpkg` 与 `zynxc`）
4. `<ZynxHome>/target/bootstrap-native`（`<ZynxHome>` 由 `-ZynxHome` / `--zynx-home` / `ZYNX_HOME` 指定，默认为同级 `../Zynx`）

```powershell
# PowerShell (Windows / 跨平台 pwsh)
pwsh -NoProfile -File scripts/build.ps1
pwsh -NoProfile -File scripts/build.ps1 -Package zx-example
pwsh -NoProfile -File scripts/verify.ps1

# 使用解压后的 Zynx 便携 Release 目录（可执行文件位于根目录）
pwsh -NoProfile -File scripts/build.ps1 -ZynxHome <zynx-dir> -BinDir <zynx-dir>
pwsh -NoProfile -File scripts/verify.ps1 -ZynxHome <zynx-dir> -BinDir <zynx-dir>
```

```bash
# Bash (Linux / macOS)
bash scripts/build.sh
bash scripts/build.sh --package zx-example
bash scripts/verify.sh

# 使用解压后的 Zynx 便携 Release 目录
bash scripts/build.sh --zynx-home <zynx-dir> --bin-dir <zynx-dir>
bash scripts/verify.sh --zynx-home <zynx-dir> --bin-dir <zynx-dir>
```

辅助校验与索引脚本：

```bash
python3 scripts/validate_version.py --version-file VERSION --zynx-version 0.6.0
python3 scripts/validate_version.py --version-file VERSION --tag V0.1.0 --zynx-version 0.6.0 --check-git-tags
```

## CI/CD 与发布

仓库采用 GitHub Actions（对齐 `Zynx` 仓库的 Node 24 主版本 Actions）：

- **`.github/workflows/ci.yml`**：在 `push main`、`push tags: ["V*"]`、`pull_request`、`workflow_dispatch` 触发，调用可复用工作流并自动上传 `zynx-packages-bundle` Artifact（推送 `V*` tag 时同时传入 `release_tag` 以校验版本并写入 `index.json` 的 `download_url`）。
- **`.github/workflows/release.yml`**：通过 `workflow_run` 监听 `CI` 工作流完成事件，仅当 `V*` tag 的 `CI` **全部通过**后自动触发，复用该次通过的 `CI` 构建产物（无需重复三平台编译）并以 `prerelease: false` 发布正式 GitHub Release（也支持 `workflow_dispatch` 指定 `tag` 补发）。
- **`.github/workflows/verify-and-package.yml`**：
  1. `resolve-toolchain`：仅通过 GitHub Releases API `releases/latest` 解析 **Zynx 最新正式版**（拒绝草稿与预发布），确认三平台便携包与 `SHA256SUMS.txt` 齐全，并调用 `scripts/validate_version.py` 校验 `VERSION`（含 `MAJOR == zynx_major` 及 tag 递进规则）。
  2. `build-and-verify`：在 `ubuntu-latest`（`linux-x64`）、`windows-latest`（`windows-x64`）、`macos-latest`（`macos-arm64`）上校验便携包 SHA-256、拉取同 tag 的 `scripts/verify_binfmt.py`、执行 `build.*` 与 `verify.*`。
  3. `aggregate-and-index`：跨平台逐字节比对 `SHA256SUMS` 与所有 `.zp` 产物，调用 `scripts/generate_index.py` 生成确定性 `index.json` 与 `VERSION_INFO.txt`，将版本与校验和表写入 Run Summary 并打包上传 `zynx-packages-bundle`。

可选仓库配置：
- Repository Variable `ZYNX_REPO`：默认 `Zynx-Projects/Zynx`，用于覆盖上游 Zynx Release 仓库路径。
- Repository Secret `GH_TOKEN`：可选，用于请求 `api.github.com` 时避免共享 Runner 匿名限流。

Release 附带资产：
- `<name>-<version>.zp`：全部官方包确定性跨平台产物。
- `SHA256SUMS`：标准 SHA-256 校验清单（`sha256sum -c SHA256SUMS`）。
- `index.json`：含 `global_version`、工具链版本、各包元数据/SHA-256 与 `download_url` 的包索引。
- `VERSION_INFO.txt`：可读版本与工具链摘要（同步写入 Release body 与 Actions Run Summary）。

## 消费者导入说明

从本地构建目录或 GitHub Release 下载 `.zp` 与 `SHA256SUMS`（或参考 `index.json`）后，使用 `zxpkg import` 校验并导入：

```powershell
zxpkg import dist/zx-example-0.1.0.zp --dir <project> --sha256 <sha256>
zxpkg verify --dir <project>
zxpkg list --dir <project>
```

通过 `zynxc -L <dir>` 直接加载 `.zp` 包时，编译器按 `<spec>.zp` 查找，需将文件命名为 `zx-example.zp`（多模块包会在内存直接解析 `ZXA1`，无需手动解包）；包名含 `-` 时使用 `import "zx-example" as zx_example;`。
