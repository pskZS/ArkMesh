# 安全策略

## 漏洞报告

如果您发现安全漏洞，请通过 GitHub Security Advisory 私下报告，不要创建公开 Issue。

## 签名材料安全

本项目涉及 HarmonyOS 应用签名材料，开发者请注意：

- `sign/` 目录包含证书和密钥文件，**始终排除在版本控制之外**
- `ohos/build-profile.json5` 含签名口令（DevEco 加密串）与本机证书绝对路径，**已从版本库移除并列入 `.gitignore`**；仓库只提供 `ohos/build-profile.template.json5`，克隆后复制成本机文件使用
- 签名信息只通过 DevEco Studio 的 Project Structure → Signing Configs 界面写进本机文件，不要在代码、文档或 Issue 里出现口令与证书路径
- 这类文件一旦被误提交，用 `git filter-branch` 从**全部分支和全部标签**清除后强推——只改分支会漏掉 tag，旧 tag 指向的提交仍然可达

## 密钥管理（当前实现的事实）

- **节点身份密钥由内嵌的 `tailscale.com`（tsnet）库生成并管理**，存放在应用私有目录 `filesDir/tsnet`。这是唯一生效的路径。
- `ets/core/KeyManager.ets`（HUKS）与 `cpp/src/key/key_manager.cpp` **目前没有生产代码调用**；把密钥迁入硬件安全区是待办事项，不是现状，请勿在文档中把它写成已实现。
- 私钥**不在硬件安全元件（HUKS/TEE）内**：受应用沙箱保护，但在已 root 的设备或被提取的完整备份上有泄露风险（隐私政策第 4 节已如实告知用户）。
- 日志脱敏：预认证密钥与服务器 URL 的凭据段统一经 `go/arkmesh-core/control.go` 的 `maskSecret` 处理；不要输出完整状态 JSON、私钥或证书内容。
- 不要在代码、配置或文档中硬编码任何密钥与口令。

## 通信安全

- 与控制服务器之间的通信一律 HTTPS + Noise（TS2021），**不提供明文降级开关**；新增降级选项需先在此文件说明理由。
