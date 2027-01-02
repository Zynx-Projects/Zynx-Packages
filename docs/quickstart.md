# Zynx-Packages 快速上手指南

所有官方库遵循统一的易用契约：RAII 自动释放资源、合理的默认参数、静态 `<pkg>ErrorMessage`（无 `str_free` 负担），以及零 C 依赖纯 Zynx 跨平台实现（Windows x64 / Linux x64 / macOS ARM64）。

## `zx-zlib` — DEFLATE / zlib / gzip

```zynx
import "zx-core" as zx_core;
import "zx-zlib" as zx_zlib;

ByteBuf gz = ByteBuf();
zx_zlib::gzipStr("hello zynx!", &gz);
ByteBuf plain = ByteBuf();
zx_zlib::gunzipInto(gz.data, gz.len, &plain);
```

- RFC 1950 zlib：`compressStr` / `compressInto` / `decompressInto`
- RFC 1952 gzip：`gzipStr` / `gzipInto` / `gunzipInto`（支持多成员拼接 gzip）
- 解压接口默认带 `64 MiB` 防炸弹上限。

## `zx-xml` — XML 1.0 解析与构建

```zynx
import "zx-core" as zx_core;
import "zx-xml" as zx_xml;

XmlDoc doc = XmlDoc();
zx_xml::parse("<cfg><host>127.0.0.1</host><port>8080</port></cfg>", &doc);
str host = doc.textOf("cfg/host");
int port = doc.intOf("cfg/port", 80);
```

- 默认禁用 DTD 与外部实体（防 XXE / Billion Laughs）。
- 支持 `XmlBuilder` 流式生成带转义的 XML。

## `zx-serial` — 跨平台串口通信

```zynx
import "zx-core" as zx_core;
import "zx-serial" as zx_serial;

SerialPort sp = SerialPort();
sp.open("COM3", 115200);
sp.writeStr("AT\r\n");
ByteBuf line = ByteBuf();
sp.readLine(&line, 1000);
```

- Windows 自动处理 `\\.\COMn` 与注册表枚举；Linux 使用 `termios2`（`linux_syscall6`，兼容静态 ELF64）；macOS 使用 Darwin `termios` + `IOSSIOSPEED`。
- `zx_serial::listPorts(&outLines)` 枚举可用串口。

## `zx-dns` — DNS 解析（IPv4 / IPv6 / 双栈）

```zynx
import "zx-core" as zx_core;
import "zx-dns" as zx_dns;

match zx_dns::resolveHost("example.com", 3000) {
    Ok(ip) => {},
    Err(e) => { println(dnsErrorMessage(e)); },
}
```

- 支持 `resolveIpv4`（A）、`resolveIpv6`（AAAA）、`resolveHost`（双栈回退）与 `dnsListNameservers`。

## `zx-net` — 易用双栈 TCP / UDP 与 `MemPipe`

```zynx
import "zx-core" as zx_core;
import "zx-net" as zx_net;

NetStream s = NetStream();
s.connect("example.com:80", 5000);
s.sendAll("GET / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n", 5000);
ByteBuf resp = ByteBuf();
s.readAll(&resp, 1048576, 5000);
```

- 统一支持 `"host:port"`、`"127.0.0.1:8080"`、`"[::1]:8080"` 端点格式。
- `NetListener.bind("127.0.0.1:0")` + `localPort()` 支持零配置随机端口绑定。
- 内置 `ByteTransport` 与 `MemPipe`，便于无 socket 的确定性协议测试。

## `zx-crypto` & `zx-x509` — 密码学与证书验证

```zynx
import "zx-core" as zx_core;
import "zx-x509" as zx_x509;

TrustStore roots = TrustStore();
roots.loadSystemRoots();
```

- `zx-crypto 0.2.0` 新增 SHA-384 / HMAC-SHA384 / HKDF-SHA384、AES-128/256-GCM、X25519、Ed25519、NIST P-256、NIST P-384。
- `zx-x509 0.1.0` 提供严格 DER 解析、PEM 多块解码、RSA PKCS#1 v1.5 / PSS、RFC 6125 主机名 SAN 校验及系统根证书加载。
- 安全声明：纯 Zynx 参考实现，尚未经过独立第三方密码学审计；常量时间原语仅表达源码级意图。

## `zx-tls` — 纯 Zynx TLS 1.3 客户端与服务端

```zynx
import "zx-core" as zx_core;
import "zx-tls" as zx_tls;

TlsConfig cfg = TlsConfig();
TlsStream tls = TlsStream();
tls.connect("example.com:443", &cfg);
tls.sendAll("GET / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n");
ByteBuf body = ByteBuf();
tls.readAll(&body, 1048576);
```

- 严格仅支持 TLS 1.3（`0x0304`），无 TLS 1.2 降级。
- 支持 `TLS_AES_128_GCM_SHA256`、`TLS_AES_256_GCM_SHA384`、`TLS_CHACHA20_POLY1305_SHA256`，曲线 `x25519` / `secp256r1` / `secp384r1`（含 `HelloRetryRequest`），以及 `ed25519` / `ecdsa_secp256r1_sha256` / `ecdsa_secp384r1_sha384` / `rsa_pss_rsae_sha256/384/512`。
- 服务端使用 `TlsServerConfig.loadCertAndKeyPem` + `tls.accept(&netStream, &srvCfg)`。

## `zx-http` — HTTP/1.1 与 HTTPS（TLS 1.3）

```zynx
import "zx-core" as zx_core;
import "zx-http" as zx_http;

ByteBuf body = ByteBuf();
zx_http::getText("https://example.com/", &body);
```

- 完整客户端特性：HTTPS、自动 `gzip`/`deflate` 协商解压（带 `maxBodyBytes` 防炸弹）、安全重定向（最多 5 跳、跨源剥离 `Authorization`/`Cookie`、拒绝 `https:// -> http://` 降级）、RFC 6265 `CookieJar`（含 `__Host-`/`__Secure-`）、Keep-Alive `HttpConnPool`、流式 `HttpRequestBuilder`、IPv6 字面量 URL。
- 服务端特性：`srv.listen("127.0.0.1:0")`、`srv.listenTls(...)`、`HttpRouter`（自动 `404`/`405`）、`conn.writeJson` / `writeHtml` / `writeRedirect` / `writeGzip`。
