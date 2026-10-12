# ArkMesh

**HarmonyOS NEXT 上的开源 Mesh VPN 客户端，兼容 Headscale（Tailscale 协议的自建服务端）**

[中文](#中文说明) | [English](#english)

---

## 中文说明

### 项目简介

ArkMesh 是一款专为 HarmonyOS NEXT 设计的开源 VPN 客户端，连接您自建的 [Headscale](https://github.com/juanfont/headscale) 服务器，让手机、平板与电脑组成同一个私有网络。

它复用 Tailscale 开源客户端库（`tailscale.com`）提供的协议实现——WireGuard 数据面 + Noise 控制面（TS2021），因此能与 Headscale 及其他兼容该协议的控制服务器互操作。ArkMesh 本身是独立项目，与 Tailscale Inc. 无隶属、赞助或背书关系（详见[商标声明](#商标与免责)）。

> 注册设备可以用服务端下发的**预授权密钥**，也可以把密钥留空、改在**浏览器里完成登录**（需服务端允许该注册方式）。界面支持简体中文与 English，可跟随系统或在设置里手动切换。

### 功能特性

- **自建服务器** — 连接您自建的 Headscale 服务器，服务端地址、密钥与节点策略都由您掌控
- **WireGuard 隧道** — 端到端加密；无法直连时按服务端下发的 DERP 配置中继转发，中继只见到加密包
- **Noise 控制面（TS2021）** — 与 Headscale 之间的注册与密钥协商，要求服务端支持 capver ≥ 113
- **STUN / NAT 穿透** — 自动探测公网端点，优先建立 P2P 直连
- **节点管理** — 实时查看网络中所有设备的在线状态与连接信息
- **两种注册方式** — 预授权密钥快速注册；留空密钥则交给浏览器登录
- **节点身份按网络隔离** — 换一个控制面就是一台新设备，不会复用上次登录留下的身份；也可以随时"忘记本机身份"
- **中英界面** — 跟随系统，或手动切换且立即生效
- **失败会说明原因** — 给出可照做的下一步，并附可复制的诊断细节与事件流水
- **断线自愈** — 后台进程被系统回收时自动重连（最多 3 次）并说明发生了什么
- **Exit Node** — 支持将流量经指定节点路由出站
- **后台保活** — VPN 连接持久化，切换应用不断线
- **多设备适配** — 支持手机、平板、2in1 设备
- **零遥测** — 不内置统计、广告或崩溃上报 SDK；日志只写本机

### 截图

| 首页 — 未连接 | 首页 — 已连接 | 节点列表 | 设置 |
|:---:|:---:|:---:|:---:|
| ![home-disconnected](docs/screenshots/home-disconnected.jpg) | ![home-connected](docs/screenshots/home-connected.jpg) | ![nodes](docs/screenshots/nodes.jpg) | ![settings](docs/screenshots/settings.jpg) |


### 架构

```
┌─────────────────────────────────────┐
│         ArkTS UI Layer              │
│  HomeView · NodesView · SettingsView│
├─────────────────────────────────────┤
│        C++ NAPI Bridge              │
│  napi_init.cpp · arkmesh_core.cpp   │
├─────────────────────────────────────┤
│         Go Core (c-shared)          │
│  WireGuard · Noise · STUN · Control │
│       libarkmesh_core.so            │
├─────────────────────────────────────┤
│       HarmonyOS VPN Service         │
│      VpnExtensionAbility (TUN)      │
└─────────────────────────────────────┘
```

| 层级 | 技术 | 说明 |
|:---:|:---:|:---|
| UI | ArkTS | 声明式 UI，响应式状态管理 |
| 桥接 | C++ NAPI | Go ↔ ArkTS 双向通信 |
| 核心 | Go 1.26 (c-shared) | WireGuard 隧道 + Noise 协议 + STUN |
| 加密 | OpenSSL 3.0 | Curve25519 + ChaCha20-Poly1305 |
| VPN | VpnExtensionAbility | 系统级 TUN 接口 |

### 环境要求

| 工具 | 版本 | 说明 |
|:---|:---|:---|
| DevEco Studio | 5.0+ | HarmonyOS NEXT IDE |
| HarmonyOS SDK | API 12+ (6.1.0) | 含 NDK |
| Go | 1.26 (OHOS 定制版) | 仅构建 Go 核心时需要 |
| 真机 | HarmonyOS NEXT | 模拟器不支持 VPN Extension |

### 快速开始

#### 1. 克隆项目

```bash
git clone https://github.com/pskZS/ArkMesh.git
cd ArkMesh
```

克隆后 `ohos/` 下**没有** `build-profile.json5`——它含签名口令与本机证书路径，已从版本库移除。先补上：

```bash
cp ohos/build-profile.template.json5 ohos/build-profile.json5
```

之后由 DevEco Studio 的 Signing Configs 界面写回签名信息（会自动填入 `signingConfigs`），或从你自己的备份手动填。切勿把带口令的版本提交回仓库。

#### 2. 构建 OpenSSL

OpenSSL 需要针对 OHOS 交叉编译，参考 [OpenSSL 构建指南](ohos/docs/OPENSSL_BUILD_GUIDE.md) 或使用 WSL 脚本：

```bash
cd ohos
bash build_openssl.sh
```

#### 3. 构建 Go 核心

需要 OHOS 定制版 Go 工具链（支持 `openharmony/arm64` 目标）：

```bash
export GOROOT=/path/to/ohos-go126/goroot
export OHOS_NDK=/path/to/DevEco-Studio/sdk/default/openharmony/native
export PATH="$GOROOT/bin:$PATH"

cd go/arkmesh-core
bash build.sh
```

构建脚本会自动将 `libarkmesh_core.so` 复制到 OHOS 工程的 `third_party/go/arm64-v8a/` 目录。

#### 4. 构建 HAP

用 DevEco Studio 打开 `ohos/` 目录：

1. 等待项目同步完成
2. 配置签名（Project Structure → Signing Configs）
3. Build → Build Hap(s) 或 Run 到真机

### Headscale 服务器配置

确保您的 Headscale 服务器满足以下条件：

1. **版本** 0.24.0+（需要支持 capver ≥ 113）
2. **可公网访问**，建议配置 HTTPS 证书
3. **（可选）生成预授权密钥**：把密钥留空则改走浏览器交互式登录，需要服务端允许该注册方式。

```bash
headscale preauthkeys create --reusable --expiration 90d
```

### 已知限制

- **注册方式**：预授权密钥与浏览器交互式登录都已接入。后者能否走完取决于服务端是否允许交互式注册（较新的 Headscale 才支持），接入他人运营的网络仍需要更多真机验证。
- **交互式登录的等待窗口**：留空密钥时注册最长等 5 分钟，期间可以随时取消。
- **数据是否经过第三方，取决于你接入的网络**：连接你自己部署的 Headscale 时，控制面与配置都不出你的服务器；但 DERP 中继清单由服务端配置决定——若你的服务端引用了第三方运营的中继，或你接入了他人运营的网络，相应的第三方就会看到连接建立信息（详见[隐私政策](docs/privacy-policy.html)）。
- **DERP 中继**：客户端已内置，走不走、走哪个中继完全由服务端 map 决定；中继只转发 WireGuard 密文包，看不到内容。
- **分流模式的 DNS**：OHOS 不给第三方 App 提供 split-DNS。全隧道（含出口节点）模式下 mesh 域名解析与访问在真机已验证可用；分流模式下其他 App 的域名解析不进隧道，访问 mesh 内部名会失败——请用全隧道模式，或改用 IP 直连。
- **架构覆盖**：Go 核心与原生库只出 `arm64-v8a`，x86 设备与模拟器镜像不在支持范围。
- **模拟器**：不支持 VPN Extension，必须真机测试。

### 项目结构

```
ArkMesh/
├── go/arkmesh-core/          # Go 核心库 (c-shared → libarkmesh_core.so)
│   ├── main.go               # 入口，导出 C API
│   ├── control.go            # 控制面逻辑
│   ├── probe.go              # 网络/环境探针
│   ├── ohostun.go            # OHOS TUN 接口适配
│   └── build.sh              # 交叉编译脚本
│
├── ohos/                      # HarmonyOS NEXT 前端工程
│   ├── build-profile.template.json5  # 复制为 build-profile.json5（含签名口令，不入库）
│   ├── entry/src/main/
│   │   ├── ets/               # ArkTS 业务层
│   │   │   ├── core/          # 核心封装 (TunnelControl, TunnelStatusStore, NetworkMonitor...)
│   │   │   ├── pages/         # 页面 (Index)
│   │   │   ├── view/          # 视图 (HomeView, NodesView, SettingsView)
│   │   │   └── vpn/           # VPN 扩展能力 (ArkMeshVpnAbility)
│   │   └── cpp/               # C++ NAPI 原生层
│   │       ├── napi_init.cpp  # NAPI 绑定入口
│   │       └── src/           # api/ bridge/ key/ noise/ stun/ wireguard/
│   └── entry/build-profile.json5
│
└── docs/                      # 隐私政策、截图、第三方许可原文 (third-party/)
```

### 贡献

欢迎提交 Issue 和 Pull Request。详情请参考 [CONTRIBUTING.md](CONTRIBUTING.md)。

### 许可证

- 本项目源码：[MIT License](LICENSE)
- 随包分发的第三方组件及其许可原文：[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)（36 个 Go 模块 + OpenSSL 等，原文在 `docs/third-party/`）

### 商标与免责

Tailscale、Headscale、WireGuard、HarmonyOS、OpenSSL 及各自项目的标志，均为其相应权利人的商标，在本仓库中仅用于说明技术兼容性。ArkMesh 是独立的开源项目，未获得上述任何机构的赞助、认可或背书，也未与官方服务建立合作关系。

本软件按"现状"提供，不构成任何安全保证；用于生产环境前请自行评估与测试。

---

## English

### Overview

ArkMesh is an open-source Mesh VPN client for **HarmonyOS NEXT** that connects to a self-hosted [Headscale](https://github.com/juanfont/headscale) server, letting your phone, tablet and computers share one private network.

It reuses the protocol implementation from the open-source `tailscale.com` client library — WireGuard data plane plus the Noise (TS2021) control plane — so it interoperates with Headscale and other servers speaking that protocol. ArkMesh is an independent project and is not sponsored by or endorsed by Tailscale Inc. (see [Trademarks](#trademarks)).

Devices register with a pre-auth key or, leaving the key empty, by signing in through your browser (when the server allows that). The interface follows the system language and can also be switched manually between Simplified Chinese and English.

### Key Features

- Connect to your own Headscale server — you control the endpoint, keys and node policy
- WireGuard end-to-end encryption; when a direct link fails, encrypted packets are relayed through DERP as configured by your server
- Noise (TS2021) control plane — registration and key exchange, needs capver ≥ 113
- STUN / NAT traversal, direct P2P preferred
- Real-time node status monitoring
- Pre-auth keys for quick device enrolment
- Exit Node routing
- Background VPN persistence across app switches
- Zero telemetry — no analytics, advertising or crash-reporting SDK; logs stay on the device
- Two ways to register — pre-auth key, or browser sign-in
- Node identity is isolated per control server, with a "forget this device" escape hatch
- Chinese / English interface, applied immediately
- Failures name the cause and carry a copyable diagnostic trail
- Auto-reconnect (up to 3 attempts) when the system reclaims the background process

### Known limitations

- **Registration**: both pre-auth keys and browser sign-in are wired up. Whether interactive login completes depends on the server allowing it (newer Headscale builds only), and joining a network run by someone else still needs more device testing.
- **Login window**: with an empty key, registration waits up to 5 minutes and can be cancelled at any point.
- **Whether traffic crosses a third party depends on the network you join**: with your own Headscale nothing leaves your server, but the DERP relay list comes from your server's map, and relaying through someone else's relay (or joining a network operated by someone else) exposes connection metadata to them. See [privacy policy](docs/privacy-policy.html).
- **Split tunnelling DNS**: OHOS gives third-party apps no split-DNS. In full-tunnel mode (including exit nodes) mesh names resolve and are reachable — verified on a physical device. In split mode other apps' lookups never enter the tunnel, so mesh hostnames fail; use full tunnel or connect by IP.
- **ABI**: arm64-v8a only; x86 devices and emulator images are out of scope.
- **Emulator**: VPN Extension unsupported, physical device required.

### Architecture

- **UI**: ArkTS declarative UI
- **Bridge**: C++ NAPI (Go ↔ ArkTS bidirectional communication)
- **Core**: Go 1.26 c-shared library (WireGuard + Noise + STUN)
- **Crypto**: OpenSSL 3.0 (Curve25519 + ChaCha20-Poly1305)
- **VPN**: VpnExtensionAbility (system-level TUN interface)

### Build

```bash
# 0. Restore the local build profile (gitignored: it holds signing secrets)
cp ohos/build-profile.template.json5 ohos/build-profile.json5
#    then let DevEco Studio's Signing Configs UI populate signingConfigs

# 1. Build OpenSSL for OHOS (requires WSL or Linux)
cd ohos && bash build_openssl.sh

# 2. Build Go core (requires OHOS-patched Go toolchain)
export GOROOT=/path/to/ohos-go126/goroot
export OHOS_NDK=/path/to/sdk/default/openharmony/native
cd go/arkmesh-core && bash build.sh

# 3. Open ohos/ in DevEco Studio 5.0+ and build HAP
```

### Requirements

- DevEco Studio 5.0+
- HarmonyOS SDK API 12+ with NDK
- Go 1.26 (OHOS custom build, for Go core only)
- Physical HarmonyOS NEXT device (emulator does not support VPN Extension)

### License

- Project source: [MIT License](LICENSE)
- Third-party components and their license texts: [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)

### Trademarks

Tailscale, Headscale, WireGuard, HarmonyOS and OpenSSL, along with their respective logos, are trademarks of their owners and are used here only to describe technical compatibility. ArkMesh is an independent open-source project and is not sponsored by, or endorsed by, any of them.

This software is provided "as is", without any security warranty; assess and test it yourself before production use.
