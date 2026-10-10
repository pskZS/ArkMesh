# Third-party notices / 第三方组件许可声明

ArkMesh 自身以 MIT 许可发布（见 [LICENSE](LICENSE)），但发行包内链接了下列开源组件。
每个组件的许可协议原文存放在 `docs/third-party/`，随源码与 HAP 一并分发。

This application is licensed under the MIT License (see [LICENSE](LICENSE)) but links the
following third-party open-source components. Their license texts are shipped in
`docs/third-party/`.

## Go dependencies (compiled into `libarkmesh_core.so`)

The list below is derived from the module information **embedded in the shipped binary**,
so it reflects what actually ships rather than everything in `go.mod`.

| Module | Version | License | License text |
|:---|:---|:---|:---|
| `filippo.io/edwards25519` | `v1.2.0` | BSD-3-Clause | [text](docs/third-party/filippo.io_edwards25519.LICENSE) |
| `github.com/coder/websocket` | `v1.8.14` | ISC | [text](docs/third-party/github.com_coder_websocket.LICENSE) |
| `github.com/creachadair/msync` | `v0.8.1` | BSD-2-Clause | [text](docs/third-party/github.com_creachadair_msync.LICENSE) |
| `github.com/fxamacker/cbor/v2` | `v2.9.0` | MIT | [text](docs/third-party/github.com_fxamacker_cbor_v2.LICENSE) |
| `github.com/gaissmai/bart` | `v0.26.1` | MIT | [text](docs/third-party/github.com_gaissmai_bart.LICENSE) |
| `github.com/go-json-experiment/json` | `v0.0.0-20260214004413-d219187c3433` | BSD-3-Clause | [text](docs/third-party/github.com_go-json-experiment_json.LICENSE) |
| `github.com/godbus/dbus/v5` | `v5.2.2` | BSD-2-Clause | [text](docs/third-party/github.com_godbus_dbus_v5.LICENSE) |
| `github.com/golang/groupcache` | `v0.0.0-20241129210726-2c02b8208cf8` | Apache-2.0 | [text](docs/third-party/github.com_golang_groupcache.LICENSE) |
| `github.com/google/btree` | `v1.1.3` | Apache-2.0 | [text](docs/third-party/github.com_google_btree.LICENSE) |
| `github.com/hdevalence/ed25519consensus` | `v0.2.0` | BSD-3-Clause | [text](docs/third-party/github.com_hdevalence_ed25519consensus.LICENSE) |
| `github.com/huin/goupnp` | `v1.3.0` | BSD-2-Clause | [text](docs/third-party/github.com_huin_goupnp.LICENSE) |
| `github.com/jsimonetti/rtnetlink` | `v1.4.1` | MIT | [text](docs/third-party/github.com_jsimonetti_rtnetlink.LICENSE) |
| `github.com/klauspost/compress` | `v1.19.1` | BSD-3-Clause + Apache-2.0 (dual) | [text](docs/third-party/github.com_klauspost_compress.LICENSE) |
| `github.com/mdlayher/netlink` | `v1.7.3-0.20250113171957-fbb4dce95f42` | MIT | [text](docs/third-party/github.com_mdlayher_netlink.LICENSE) |
| `github.com/mdlayher/socket` | `v0.5.0` | MIT | [text](docs/third-party/github.com_mdlayher_socket.LICENSE) |
| `github.com/mitchellh/go-ps` | `v1.0.0` | MIT | [text](docs/third-party/github.com_mitchellh_go-ps.LICENSE) |
| `github.com/pires/go-proxyproto` | `v0.8.1` | Apache-2.0 | [text](docs/third-party/github.com_pires_go-proxyproto.LICENSE) |
| `github.com/safchain/ethtool` | `v0.3.0` | Apache-2.0 | [text](docs/third-party/github.com_safchain_ethtool.LICENSE) |
| `github.com/tailscale/hujson` | `v0.0.0-20260302212456-ecc657c15afd` | BSD-3-Clause | [text](docs/third-party/github.com_tailscale_hujson.LICENSE) |
| `github.com/tailscale/peercred` | `v0.0.0-20250107143737-35a0c7bd7edc` | BSD-3-Clause | [text](docs/third-party/github.com_tailscale_peercred.LICENSE) |
| `github.com/tailscale/web-client-prebuilt` | `v0.0.0-20250124233751-d4cd19a26976` | BSD-3-Clause | [text](docs/third-party/github.com_tailscale_web-client-prebuilt.LICENSE) |
| `github.com/tailscale/wireguard-go` | `v0.0.0-20260715223240-2e01ba5b00f0` | MIT | [text](docs/third-party/github.com_tailscale_wireguard-go.LICENSE) |
| `github.com/x448/float16` | `v0.8.4` | MIT | [text](docs/third-party/github.com_x448_float16.LICENSE) |
| `go4.org/mem` | `v0.0.0-20240501181205-ae6ca9944745` | Apache-2.0 | [text](docs/third-party/go4.org_mem.LICENSE) |
| `go4.org/netipx` | `v0.0.0-20231129151722-fdeea329fbba` | BSD-3-Clause | [text](docs/third-party/go4.org_netipx.LICENSE) |
| `golang.org/x/crypto` | `v0.54.0` | BSD-3-Clause | [text](docs/third-party/golang.org_x_crypto.LICENSE) |
| `golang.org/x/exp` | `v0.0.0-20260410095643-746e56fc9e2f` | BSD-3-Clause | [text](docs/third-party/golang.org_x_exp.LICENSE) |
| `golang.org/x/net` | `v0.56.0` | BSD-3-Clause | [text](docs/third-party/golang.org_x_net.LICENSE) |
| `golang.org/x/oauth2` | `v0.36.0` | BSD-3-Clause | [text](docs/third-party/golang.org_x_oauth2.LICENSE) |
| `golang.org/x/sync` | `v0.22.0` | BSD-3-Clause | [text](docs/third-party/golang.org_x_sync.LICENSE) |
| `golang.org/x/sys` | `v0.47.0` | BSD-3-Clause | [text](docs/third-party/golang.org_x_sys.LICENSE) |
| `golang.org/x/term` | `v0.45.0` | BSD-3-Clause | [text](docs/third-party/golang.org_x_term.LICENSE) |
| `golang.org/x/text` | `v0.40.0` | BSD-3-Clause | [text](docs/third-party/golang.org_x_text.LICENSE) |
| `golang.org/x/time` | `v0.15.0` | BSD-3-Clause | [text](docs/third-party/golang.org_x_time.LICENSE) |
| `gvisor.dev/gvisor` | `v0.0.0-20260224225140-573d5e7127a8` | BSD-3-Clause + Apache-2.0 (dual) | [text](docs/third-party/gvisor.dev_gvisor.LICENSE) |
| `tailscale.com` | `v1.102.4` | BSD-3-Clause | [text](docs/third-party/tailscale.com.LICENSE) |

## Native and bundled components

| Component | Version | License | Notes |
|:---|:---|:---|:---|
| [OpenSSL](https://www.openssl.org/) | 3.0.12 | Apache-2.0 (dual with the legacy SSLeiy licence) | Cross-compiled for OHOS arm64 by `ohos/entry/src/main/cpp/third_party/build_openssl.sh`; the resulting binaries ship inside the HAP. License body: [Apache-2.0](docs/third-party/Apache-2.0.LICENSE); OpenSSL's own `LICENSE.txt` states the dual terms. |
| [Tailscale](https://tailscale.com/) / [wireguard-go](https://github.com/tailscale/wireguard-go) | see table above | BSD-3-Clause / ISC | `tailscale.com` provides `tsnet`, the control plane, and node key management; the WireGuard data plane comes from the `wireguard-go` fork. |

Trademarks mentioned in this project (Tailscale, Headscale, WireGuard, HarmonyOS, OpenSSL)
belong to their respective owners. ArkMesh is an independent open-source client and is not
sponsored by, or endorsed by, any of them.

## Regenerate after a dependency upgrade

From the repository root, with the OHOS Go toolchain on `PATH`:

```bash
go version -m go/arkmesh-core/libarkmesh_core.so \
  | awk '$1=="dep"||$1=="replace"{print $2"@"$3}' | sort -u > /tmp/deps.txt

cd go/arkmesh-core
GOPROXY=off go list -m -f '{{if .Dir}}{{.Path}}|{{.Version}}|{{.Dir}}{{end}}' \
  $(tr '\n' ' ' < /tmp/deps.txt)
```

For each resolved directory, copy its `LICENSE*` file to
`docs/third-party/<module-path>.LICENSE` (slashes and colons replaced by `_`) and rebuild
the table above.

Generated 2026-10-10 against `libarkmesh_core.so` built with Go 1.26.8 — 36 modules.
