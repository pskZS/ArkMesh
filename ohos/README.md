# ArkMesh 鸿蒙版客户端

ArkMesh 是 HarmonyOS NEXT 上的开源 VPN 客户端，可接入自行部署或单位提供的 Headscale 兼容服务器，让设备加入同一个私有网络。

## 功能特性

- 支持预授权密钥与浏览器登录，具体取决于服务器配置
- WireGuard 加密隧道，无法直连时按服务器配置中继
- STUN / NAT 穿透，优先建立点对点连接
- 节点列表、连接状态与连接质量查看
- 连接诊断与出口节点
- 只访问内网或全隧道连接
- 后台连接与自动重连
- 中英双语界面
- 配置与节点身份本地保存，不同控制面使用不同身份

## 快速开始

### 环境要求

- **DevEco Studio**: 5.0+
- **HarmonyOS SDK**: API 12+ (HarmonyOS NEXT)
- **NDK**: 已安装
- **CMake**: 3.10+
- **OpenSSL**: 开发库

### 构建步骤

1. **克隆项目**

   ```bash
   git clone <your-repo-url>
   cd ArkMesh/ohos
   ```

2. **在 DevEco Studio 中打开**
   - 打开 DevEco Studio
   - 选择 `File` -> `Open`
   - 选择 `ohos` 目录
   - 等待 Gradle 同步完成

3. **编译运行**
   - 点击菜单栏 `Build` -> `Build Hap(s)`
   - 或点击 `Run` 按钮运行到真机；模拟器不支持 VPN 扩展

### 使用流程

1. **填写服务器地址**
   - 输入 Headscale 或兼容服务器地址，例如 `https://headscale.example.com`。
   - 输入网络提供方给出的预授权密钥；服务器支持交互式注册时，也可以留空密钥，在浏览器中完成登录。

2. **连接并确认 VPN**
   - 点击“连接”，在系统 VPN 确认框中允许连接。
   - 首次注册、网络切换或重建隧道时，系统可能再次要求确认。

3. **查看状态**
   - 首页显示连接状态与分配的 IP 地址。
   - 在“节点”页查看网络设备，在“诊断”页检查连接问题。

4. **修改配置**
   - 在“设置”页修改服务器地址、设备名称与连接方式。
   - 配置自动保存在本机；服务器地址或身份相关配置变更后，需要重新连接。

## 项目架构

```
ohos/entry/src/main/
├── cpp/                          # C++ 原生核心层
│   ├── napi_init.cpp             # NAPI 模块注册与接口导出
│   ├── arkmesh_core.cpp          # 核心控制逻辑
│   └── src/
│       ├── api/headscale_client.{h,cpp}   # Headscale HTTP API 通信
│       ├── key/key_manager.{h,cpp}        # Curve25519 密钥管理
│       ├── noise/noise_protocol.{h,cpp}   # Noise XX 握手协议
│       ├── wireguard/wireguard_tunnel.{h,cpp}  # WireGuard 隧道
│       ├── stun/stun_client.{h,cpp}       # STUN / NAT 穿透
│       └── utils/crypto_utils.{h,cpp}     # Base64/SHA256 工具
├── ets/
│   ├── core/
│   │   ├── ArkMeshCore.ts        # ArkTS 业务核心
│   │   ├── ArkMeshNative.ts      # NAPI 封装层
│   │   ├── ArkMeshStatus.ts      # 状态枚举
│   │   ├── StorageUtils.ts       # 持久化存储
│   │   ├── PowerManager.ets      # 电源管理与后台保活
│   │   └── NetworkMonitor.ets    # 网络状态监听
│   ├── entryability/EntryAbility.ets
│   ├── pages/
│   │   ├── Index.ets             # 主界面
│   │   ├── Settings.ets          # 设置页面
│   │   └── Nodes.ets             # 节点列表
│   └── vpn/ArkMeshVpnAbility.ets  # VPN 扩展能力
└── resources/                     # 资源文件
```

## 技术栈

- **UI 层**: ArkTS + 声明式 UI
- **原生层**: C++17 + NAPI
- **加密**: OpenSSL (Curve25519, ChaCha20-Poly1305, SHA256)
- **协议**: WireGuard, Noise Protocol, STUN
- **网络**: TCP/UDP Socket, HTTP Client (OpenSSL TLS)
- **VPN**: VpnExtensionAbility

## Headscale 服务器配置

确保你的 Headscale 服务器满足以下要求：

1. **版本**: Headscale 0.24.0+
2. **HTTPS**: 必须使用 HTTPS（可通过 nginx 反向代理 + Let's Encrypt 实现）
3. **注册方式**: 在 Headscale 后台生成 Auth Key；服务器允许交互式注册时，也可在浏览器中完成登录

   ```bash
   headscale preauthkeys create --reusable --expiration 90d
   ```

## 注意事项

### TLS/HTTPS 支持

当前版本 HTTP 客户端已完整支持基于 OpenSSL 的 TLS/HTTPS：

- 使用 `TLS_client_method()` 建立 TLS 连接
- 支持 SNI（Server Name Indication）
- 支持系统 CA 证书验证
- 线程安全的全局 SSL 初始化（`std::call_once`）

### 已知限制

- 原生库只提供 `arm64-v8a`，不支持 x86 设备或模拟器。
- 模拟器不支持 VPN Extension，隧道功能需在真机验证。
- 受 HarmonyOS 平台限制，分流模式下其他 App 的域名解析不会进入隧道；访问私有网络域名请使用全隧道模式，或改用 IP 直连。
- 浏览器登录能否完成取决于服务器是否允许交互式注册。

### 调试技巧

- 查看日志：在 DevEco Studio 的 Logcat 窗口查看应用日志
- C++ 调试：在 `.cpp` 文件中设置断点，使用 LLDB 调试
- ArkTS 调试：在 `.ets` 文件中设置断点

## 常见问题

### Q: 编译时报错 "getContext is not defined"
A: 确保已导入 `import { getContext } from '@kit.UIAbilityKit'`

### Q: 编译时报错 "Cannot find module 'libarkmesh.so'"
A: 确保 NDK 已正确安装，CMake 编译成功

### Q: 连接时提示需要 VPN 授权
A: 在系统确认框中允许连接。若误点了取消，重新点击“连接”并确认；部分系统版本需在系统设置中管理 VPN 授权。

### Q: 连接失败，提示 "Failed to connect to server"
A:
1. 检查服务器地址是否正确
2. 确认服务器可访问（尝试在浏览器中打开）
3. 如果使用 HTTPS，确保证书有效

## 贡献指南

欢迎提交 Issue 和 Pull Request。

### 代码风格

- C++ 代码遵循 Google C++ Style Guide
- ArkTS 代码遵循 HarmonyOS 编码规范

## 许可

MIT License

---

**注意**: 本项目按 MIT 许可开源，按“现状”提供，不含任何安全担保；用于生产环境前请自行评估与测试。第三方组件许可见仓库根目录的 `THIRD-PARTY-NOTICES.md`。
