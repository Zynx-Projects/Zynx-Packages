# `.zp` 包 `[engines] zynx` 版本范围规范

本规范定义 `Zynx-Packages`（以及未来原生 `zxpkg` / `zynxc`）在 `manifest.zm` 中声明工具链版本兼容范围的语法、语义、校验规则与二进制兼容性约定。语法与预发布版本规则对齐 Node.js [`node-semver`](https://github.com/npm/node-semver)（SemVer 2.0.0）。

## 1. 清单语法

在 `manifest.zm` **尾部**（置于 `[dependencies]` 之后）声明 `[engines]` 段：

```toml
name = "zx-example"
version = "0.1.0"
kind = "lib"
exports = ["src/lib.zx"]

[dependencies]

[engines]
zynx = ">=0.6.0-rc.1 <1.0.0"
```

### 兼容性与约束

- **零二进制格式变更**：`ZPX1` ABI v1 + `ZXA1` v1 已原样打包 `manifest.zm`。将 `[engines]` 放在顶层字段与 `[dependencies]` 之后时，现有 `zynxc` / `zxpkg` 解析器会在首个未知段处忽略后续键，因此对既有 `0.6.0-beta.1`、`0.6.0-rc.1`、`0.6.0` 工具链完全向后兼容。
- **键值规则**：
  - 键名匹配 `[A-Za-z0-9_-]+`，不允许在同一 `[engines]` 段（或重复的 `[engines]` 段）中出现重复键；预留后续扩展键（例如 `zxpkg`）。
  - 值必须为双引号字符串 `"..."`，允许行尾 `#` 或 `//` 注释（位于引号之外）。
  - 禁止空字符串（如 `zynx = ""`）或非法范围语法，解析时立即报错（退出码 `2`）。
- **缺失与显式通配符的区别**：
  - **省略 `[engines]` 或未声明 `zynx`**：视为**未约束**（跳过版本检查，`index.json` 中记录为 `null`）。
  - **显式 `zynx = "*"`**：按严格 `node-semver` 语义解析，**仅匹配正式版**，拒绝预发布版本（如 `0.6.0-rc.1`）。
- **官方包默认范围**：本仓库 8 个官方包统一声明 `zynx = ">=0.6.0-rc.1 <1.0.0"`，允许 `0.6.0-rc.1+` 与 `0.6.x`–`0.9.x` 正式版，拒绝 `0.6.0-beta.1`、`0.5.x` 及 `1.0.0` 及以上版本。

## 2. SemVer 2.0.0 版本解析与优先级

支持格式：`[v]MAJOR.MINOR.PATCH[-prerelease][+build]`

- `MAJOR`、`MINOR`、`PATCH` 为非负十进制整数，**禁止前导零**（如 `01.2.3` 非法）。
- `prerelease` 为 `.` 分隔标识符，仅允许 `[0-9A-Za-z-]`；纯数字标识符禁止前导零（如 `01` 非法）。
- `build` 为 `.` 分隔标识符，仅允许 `[0-9A-Za-z-]`（允许前导零）；参与语法校验，**不参与优先级与范围比较**。
- 优先级（SemVer 2.0.0 §11）：
  1. 按 `(MAJOR, MINOR, PATCH)` 数值比较。
  2. 正式版 > 同三元组预发布版（`0.6.0 > 0.6.0-rc.1`）。
  3. 预发布标识符逐段比较：双方均为数字时按数值比较，双方均为非数字时按 ASCII 字典序比较，数字 < 非数字；公共前缀相等时较短者更小。

示例序：`1.0.0-alpha < 1.0.0-alpha.1 < 1.0.0-alpha.beta < 1.0.0-beta < 1.0.0-beta.2 < 1.0.0-beta.11 < 1.0.0-rc.1 < 1.0.0`。

## 3. Range 语法与退糖规则（`node-semver`）

```text
range          := comparator-set ( "||" comparator-set )*
comparator-set := hyphen-range | comparator+
hyphen-range   := partial " - " partial
comparator     := [ ">=" | "<=" | ">" | "<" | "=" | "^" | "~" ] partial
partial        := ["v" | "="] part [ "." part [ "." part [ "-" prerelease ] [ "+" build ] ] ]
part           := "0" | [1-9][0-9]* | "x" | "X" | "*"
```

说明：

- `||` 为逻辑或（禁止空分支，如 `"1.0.0 ||"` 或 `"|| 1.0.0"`）。
- 空白分隔的多个比较器为逻辑与；允许运算符与版本间存在空白（如 `>= 0.6.0`）。
- 连字符区间两侧的 `-` **必须带空格**（`1.2.3 - 2.3.4`），且边界不得携带运算符。
- 通配符不得与较低位数字混用（如 `1.x.2`、`x.1.2` 非法），且不得与 prerelease / build 混用（如 `1.2.x-alpha` 非法）。

### 运算符退糖表

表中标注 `-0*` 的上界为**合成边界**（synthetic）：它用于排除下一个次/修订版本的预发布版，**不会**为该 `[M, m, p]` 三元组解锁预发布匹配权。

| 写法 | 展开结果 |
| --- | --- |
| `=1.2.3` / `1.2.3` | `=1.2.3` |
| `~1.2.3` | `>=1.2.3 <1.3.0-0*` |
| `~1.2` | `>=1.2.0 <1.3.0-0*` |
| `~1` | `>=1.0.0 <2.0.0-0*` |
| `^1.2.3` | `>=1.2.3 <2.0.0-0*` |
| `^0.2.3` | `>=0.2.3 <0.3.0-0*` |
| `^0.0.3` | `>=0.0.3 <0.0.4-0*` |
| `^0.0.0` | `>=0.0.0 <0.0.1-0*` |
| `^0.0` / `^0.0.x` | `>=0.0.0 <0.1.0-0*` |
| `^0` / `^0.x` | `>=0.0.0 <1.0.0-0*` |
| `1.2.3 - 2.3.4` | `>=1.2.3 <=2.3.4` |
| `1.2 - 2.3` | `>=1.2.0 <2.4.0-0*` |
| `1.x` / `1` | `>=1.0.0 <2.0.0-0*` |
| `1.2.x` | `>=1.2.0 <1.3.0-0*` |
| `*` / `x` / `X` | `ANY`（仅正式版） |
| `>1` | `>=2.0.0` |
| `>1.2` | `>=1.3.0` |
| `<=1.2` | `<1.3.0-0*` |
| `<1.2` | `<1.2.0-0*` |
| `>*` / `<*` | 永不满足（`<0.0.0-0*`） |

## 4. 严格预发布匹配规则

对于任意待测版本 `V` 与某条比较器集合 `S`：

1. `S` 中所有比较器都必须对 `V` 成立。
2. 若 `V` 携带 `prerelease` 标签，则 `S` 中必须**至少存在一个非合成（non-synthetic）比较器 `c`**，同时满足：
   - `c` 携带非空 `prerelease` 标签；且
   - `(c.major, c.minor, c.patch) == (V.major, V.minor, V.patch)`。

以官方包默认范围 `">=0.6.0-rc.1 <1.0.0"` 为例：

| 待测版本 | 结果 | 原因 |
| --- | --- | --- |
| `0.6.0-rc.1` | 通过 | 满足两边界，且 `(0, 6, 0)` 含预发布比较器 `>=0.6.0-rc.1` |
| `0.6.0-rc.2` | 通过 | 同上 |
| `0.6.0` | 通过 | 正式版，满足两边界 |
| `0.6.1` / `0.9.9` | 通过 | 正式版，满足两边界 |
| `0.6.0-beta.1` | 拒绝 | 小于 `0.6.0-rc.1` |
| `0.5.9` | 拒绝 | 小于 `0.6.0-rc.1` |
| `0.6.1-alpha.1` | 拒绝 | `(0, 6, 1)` 无显式预发布比较器 |
| `0.7.0-rc.1` | 拒绝 | `(0, 7, 0)` 无显式预发布比较器 |
| `1.0.0-alpha.1` / `1.0.0-0` | 拒绝 | `(1, 0, 0)` 无显式预发布比较器 |
| `1.0.0` | 拒绝 | 不满足 `<1.0.0` |

## 5. 工具链校验与逃生阀

本仓库由 [semver.py](../scripts/semver.py) 统一实现解析与校验，并接入以下流程：

- **`scripts/build.{ps1,sh}`**：构建/打包前校验目标包及其全部传递依赖的 `[engines] zynx` 是否被当前 `zynxc` 与 `zxpkg` 同时满足；两者版本核心不一致时输出 `[warn]`。
- **`scripts/verify.{ps1,sh}`**：校验 `.zp` 内嵌 `ZXA1/manifest.zm` 的 `[engines] zynx` 与源码 `manifest.zm` **完全一致**，并满足当前 `zynxc` 与 `zxpkg`。内嵌清单漂移**始终**视为硬错误，不可绕过。
- **`scripts/generate_index.py`**：
  - 校验内嵌 `ZXA1/manifest.zm` 与源码一致，且 `--zynx-version` 满足所有包范围。
  - `index.json` 维持 `"schema_version": 1`，在每个 `packages[]` 条目中**增量**写入 `"zynx_range"`（未声明时为 `null`）。
  - `VERSION_INFO.txt` 与 GitHub Actions Markdown 摘要同步展示该范围。
- **CI（`.github/workflows/verify-and-package.yml`）**：在 `resolve-toolchain` 阶段先运行 `tests/scripts/test_semver.py` 与 `semver.py check-all`，若最新正式版 Zynx 不满足任意官方包约束，则在启动三平台构建矩阵前快速失败。
- **调试逃生阀**：版本不匹配默认返回退出码 `1`。仅在调试旧工具链时可显式传入：
  - PowerShell：`-AllowZynxMismatch`
  - Bash / Python：`--allow-zynx-mismatch`（`semver.py` 子命令为 `--allow-mismatch`）
  - 逃生阀**不会**绕过语法错误或 `.zp` 内嵌清单与源码不一致。

## 6. 未来 `..\Zynx` 原生强制校验蓝图

待 `..\Zynx` 引入纯 Zynx 版 SemVer 检查后，推荐按以下切点落地：

1. **共享纯 Zynx 模块**（如 `compiler_zx/semver.zx` 或工具共用库）：
   - 移植本规范第 2–4 节的解析器、退糖器与严格预发布比较器（无浮点、无正则，单趟扫描 ASCII 字节）。
   - 提供 `parseSemver`、`compareSemver`、`parseSemverRange`、`satisfiesSemverRange` 及统一错误码。
2. **`tools/zxpkg/main.zx`**：
   - 扩展 `pkg_parse_manifest_meta` 读取 `[engines]` 段（保留现有顶层键顺序兼容）。
   - `cmd_pack`：校验 `manifest.zm` 中 `[engines].zynx` 语法合法，并默认校验当前 `zxpkg` / `--zynxc` 版本满足声明（提供 `--allow-zynx-mismatch` 调试开关）。
   - `cmd_import`：从 `ZXA1` 解出 `manifest.zm` 后在落盘前检查 `[engines].zynx` 是否满足当前工具链（不匹配则拒绝导入并清理临时目录）。
   - `cmd_verify` / `cmd_list`：在校验与列表输出中核验并展示每个已导入包的 `engines.zynx` 状态（例如 `ok` / `incompatible`）。
3. **`compiler_zx/module.zx`**：
   - 在 `.zm` 清单解析中增加 `[engines]` 段读取，将 `zynx_range` 挂载到模块元数据结构体。
4. **`compiler_zx/native/zp.zx`**：
   - 在 `zp_register_bundle` 注册 `-L` 目录或导入的 `.zp` 时，从 `g_zp_entries` 读取 `manifest.zm` 的 `[engines].zynx` 并与当前编译器版本比对；不匹配时输出结构化诊断（含包名、当前版本、要求范围及 `--allow-zynx-mismatch` 提示）并返回非零退出码。
