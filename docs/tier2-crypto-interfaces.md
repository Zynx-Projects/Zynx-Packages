# Tier-2 Cryptography Interface Contract (`zx-bigint` + `zx-crypto` -> Future RSA / ECC / X.509 / TLS 1.3)

本文档定义 `Zynx-Packages` `V0.1.1` 中零依赖底层库 **`zx-core 0.1.0`**、**`zx-bigint 0.1.0`** 与 **`zx-crypto 0.1.1`** 为未来 Tier-2 密码学包（RSA / ECC / ASN.1 DER / X.509 / TLS 1.3）提供的稳定原语接口映射，以及当前实现的边界与常量时间说明。

> **安全边界提示**：当前仓库内密码学实现均未经独立第三方安全审计。Zynx 后端目前尚未提供编译器级内存屏障或 volatile 防优化内建（intrinsic），`zx-bigint` 与 `zx-crypto` 中的常量时间（CT）逻辑体现为**源码级无秘密分支 / 无秘密索引**（`ctZeroRaw`、`ctEqualRaw`、掩码选择、Joye-Yen 阶梯等）；未来启用激进优化后端时，必须在运行时/IR 层引入防消除屏障。

## 1. 公共底层原语（`zx-core 0.1.0` & `zx-crypto 0.1.1` 重导出）

`zx-crypto 0.1.1` 通过 `zx-core 0.1.0` 公开重导出以下无符号位运算与端序编解码原语（因 Zynx `int` 为 64 位有符号，`>>` 为算术右移）：

| 类别 | 函数签名 | 用途 |
| --- | --- | --- |
| 32 位位运算 | `u32r`, `rotr32`, `rotl32` | SHA-256、ChaCha20、AES/GHASH（未来） |
| 64 位位运算 | `lshr64`, `rotr64`, `rotl64` | SHA-512、BLAKE2b、Argon2、Poly1305/Curve25519 扩展 |
| 无符号比较与进位 | `ult64`（`zx-core` 另含 `ule64`, `uadd64Carry`, `usub64Borrow`, `umul32x32`） | 大整数 limbs、长度溢出检查 |
| 端序编解码 | `readU16Be/Le`, `writeU16Be/Le`, `readU32Be/Le`, `writeU32Be/Le`, `readU64Be/Le`, `writeU64Be/Le` | DER 长度、TLS 记录头、RFC 8017/8439/7693/9106 |
| 常量时间原语 | `ctEqualRaw`, `ctZeroRaw`, `rangesOverlap`（`zx-core`） | MAC/签名标签校验、密钥擦除、重叠拒绝 |

## 2. 现有密码学原语（`zx-crypto 0.1.1`）

- **哈希与 MAC**：SHA-256（FIPS 180-4，`< 2^61` 字节上限）、SHA-512、BLAKE2b（RFC 7693，支持 keyed 模式）、HMAC-SHA256（RFC 4231，预计算内外 midstate）。
- **KDF 与密码哈希**：HKDF-SHA256（RFC 5869，`info`/`prk` 支持与输出重叠）、PBKDF2-HMAC-SHA256（RFC 7914，零堆分配热点循环，执行 RFC 8018 `(2^32-1)*32` 长度上限）、Argon2d / Argon2i / Argon2id v`0x13`（RFC 9106，含 PHC 编码/常量时间校验、`argon2VerifyPhcWithLimits` 成本上限策略与 `argon2VerifyPhc` 安全默认上限、全块矩阵擦除）。
- **AEAD 与流密码**：ChaCha20 + Poly1305 + ChaCha20-Poly1305 AEAD（RFC 8439，支持 `SealRandomNonce` 与 AAD；允许 `out == in` 原地加解密，拒绝部分重叠及输出与 `key`/`nonce`/`aad`/`tag` 重叠）。
- **编码与随机数**：Hex、Base64、Base64URL（RFC 4648，预校验无部分写入）、OS CSPRNG（`std/entropy`）。

## 3. 大整数原语（`zx-bigint 0.1.0`，零包依赖）

内部采用基数 $2^{30}$ 有符号 `BigInt`（`LIMB_BITS = 30`, `LIMB_MASK = 0x3FFFFFFF`），`~BigInt()` 析构时清零全部 limbs：

- **编码互操作**：RFC 8017 §4.1/4.2 大端 `OS2IP` / `I2OSP`、小端编解码、十六进制与十进制（`10^9` 分块）。
- **基础与模算术**：学校乘法 / Karatsuba（阈值 `32` limbs）、Knuth TAOCP Vol. 2 §4.3.1 Algorithm D（含 Step D6 add-back）、`BarrettCtx`（偶模）、`MontCtx`（Koç-Acar-Kaliski 1996 CIOS，5 步 Dussé-Kaliski `n0Prime`）。
- **指数与逆元**：`montPowModCtInto`（Joye-Yen 2002 蒙哥马利阶梯）、Binary GCD/XGCD、`invModInto`、`invModPrimeCtInto`、`invModOddBlindedInto`。
- **素性检测与生成**：168 个小素数试除 + Miller-Rabin + FIPS 186-5 B.3.3 Strong Lucas / Baillie-PSW、`generateProbablePrime(int bits, *BigInt out, int rounds = 40)`。

## 4. 未来 Tier-2 协议接口映射

| 未来目标协议 / 标准 | 所需原语 | 当前可复用接口 |
| --- | --- | --- |
| **RSA**（RFC 8017：PSS / OAEP / PKCS#1 v1.5） | 2048/3072/4096-bit 模幂、`OS2IP`/`I2OSP`、MGF1-SHA-256/512、素数生成、CRT 盲化 | `zx-bigint::{MontCtx, montPowModCtInto, invModOddBlindedInto, generateProbablePrime, OS2IP/I2OSP}` + `zx-crypto::{sha256, sha512, randomBytes}` |
| **ECC — NIST P-256**（FIPS 186-5 / SEC 2） | 256-bit 素域 $F_p$ 与群阶 $n$ 模运算、固定/可变基标量乘、RFC 6979 确定性 nonce | `zx-bigint::{MontCtx, invModPrimeCtInto, montPowModCtInto}` + `zx-crypto::{sha256, hmacSha256Raw}`；后续可补专有 P-256 约减与 Jacobian/Projective 坐标 |
| **X25519 / Ed25519**（RFC 7748 / RFC 8032） | 专用 $2^{255}-19$ limbs 域算术、SHA-512、常量时间钳位与阶梯 | `zx-crypto::{sha512, lshr64, rotr64, readU64Le, writeU64Le, ctEqualRaw}`；建议实现专用 5×51-bit 或 10×25.5-bit 域模块而非直接套用通用 `BigInt` |
| **ASN.1 DER / X.509**（RFC 5280） | 严格 TLV 解析（禁止非最短长度/BER）、OID、签名验签、SAN 主机名匹配 | `zx-core::{readU16Be, readU32Be, asciiToLower}` + `zx-bigint::{fromBeBytes/toBeBytes}` + 未来 RSA/ECDSA/Ed25519 验签 |
| **TLS 1.3**（RFC 8446） | 记录层、Transcript Hash、HKDF-Expand-Label、AEAD（`TLS_CHACHA20_POLY1305_SHA256`、`TLS_AES_128_GCM_SHA256`）、X25519/P-256 ECDHE | `zx-crypto::{sha256, sha512, hkdfSha256*, chacha20Poly1305*, randomBytes}` + `zx-core::{read/write U16/U24/U32/U64 Be}` |

## 5. 可选后续演进项

- 若后续需在通用奇数模上获得更快的**全常量时间模逆**，可将 `invModOddBlindedInto` 升级为 **Bernstein-Yang (2019) `safegcd` / Pornin (2020) `divsteps`**。
- 在 TLS 1.3 落地前，优先在 `zx-crypto` 中补充 **AES-128/256-GCM**（或先以 `TLS_CHACHA20_POLY1305_SHA256` 起步，可避免无硬件 AES-NI 时的缓存时序风险）。
- 在 Zynx 后端支持 `volatile` / 编译器屏障与栈擦除内建后，同步加固 `zx-bigint::ct*` 与 `zx-crypto::ct*` 的汇编级常量时间保证。
