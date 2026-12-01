#!/bin/bash
# ArkMesh Go 核心统一入口: build(默认) / generate / check / clean / dev
# 注意: OHOS 交叉构建的 CGO 标志必须用白名单允许的分参写法, 路径用 8.3 短名避免空格
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
DEST_DIR="$SRC_DIR/../../ohos/entry/src/main/cpp/third_party/go/arm64-v8a"
LOCAL_SO="$SRC_DIR/libarkmesh_core.so"
LOCAL_H="$SRC_DIR/libarkmesh_core.h"
DEST_SO="$DEST_DIR/libarkmesh_core.so"
DEST_H="$DEST_DIR/libarkmesh_core.h"

cd "$SRC_DIR"

# 用户需要通过环境变量配置交叉构建工具链:
#   GOROOT    - OHOS 定制 Go 工具链路径 (例如 /path/to/ohos-go126/goroot)
#   OHOS_NDK  - HarmonyOS NDK 路径 (例如 /path/to/DevEco-Studio/sdk/default/openharmony/native)
# 示例:
#   export GOROOT=/path/to/ohos-go126/goroot
#   export OHOS_NDK=/path/to/DevEco-Studio/sdk/default/openharmony/native
#   export PATH="$GOROOT/bin:$PATH"

configure_go() {
    if [ "${GO_PATH_READY:-0}" != "1" ] && [ -n "${GOROOT:-}" ]; then
        local go_bin="$GOROOT/bin"
        # Git Bash 的 PATH 使用 Unix 格式; 同时接受 D:/... 和 /d/... 形式的 GOROOT。
        if command -v cygpath >/dev/null 2>&1; then
            case "$go_bin" in
                [A-Za-z]:/*|[A-Za-z]:\\*) go_bin="$(cygpath -u "$go_bin")" ;;
            esac
        fi
        export PATH="$go_bin:$PATH"
        GO_PATH_READY=1
    fi
    if ! command -v go >/dev/null 2>&1; then
        echo "!! 找不到 go; 请把宿主机 Go 加入 PATH, 或设置 GOROOT" >&2
        return 1
    fi

    # 必须用本地工具链: 自动下载的官方工具链没有 OHOS 补丁, check 也不自动安装工具链。
    export GOTOOLCHAIN=local
    export GOPROXY=https://goproxy.cn,direct
    export GOSUMDB=off
}

host_go() {
    # main.go/ifprobe.go 的 cgo 导出只在 OHOS 产物中需要; 宿主机测试关闭 CGO,
    # 避免误用 OHOS clang/sysroot, 也不要求额外安装宿主 C 编译器。
    GOOS="$HOST_GOOS" GOARCH="$HOST_GOARCH" CGO_ENABLED=0 go "$@"
}

check_contract() {
    echo "=== 状态契约生成物同步检查 ==="
    node "$SRC_DIR/generate_status_contract.js" --check
}

check_core() {
    configure_go || return 1
    HOST_GOOS="$(go env GOHOSTOS)" || return 1
    HOST_GOARCH="$(go env GOHOSTARCH)" || return 1

    echo "=== gofmt 检查 ==="
    local unformatted
    unformatted="$(gofmt -l "$SRC_DIR"/*.go)" || return 1
    if [ -n "$unformatted" ]; then
        echo "!! 以下文件需要 gofmt:" >&2
        echo "$unformatted" >&2
        return 1
    fi

    echo "=== go vet ($HOST_GOOS/$HOST_GOARCH) ==="
    host_go vet ./... || return 1
    echo "=== go test ($HOST_GOOS/$HOST_GOARCH) ==="
    host_go test ./... || return 1
}

file_sha256() {
    local output
    if command -v sha256sum >/dev/null 2>&1; then
        output="$(sha256sum "$1")"
    elif command -v shasum >/dev/null 2>&1; then
        output="$(shasum -a 256 "$1")"
    else
        echo "!! 需要 Git Bash 自带的 sha256sum (或 shasum) 计算产物摘要" >&2
        return 1
    fi
    printf '%s\n' "${output%% *}"
}

build_core() {
    : "${GOROOT:?请设置 GOROOT 环境变量 (需要 OHOS 定制 Go 工具链)}"
    : "${OHOS_NDK:?请设置 OHOS_NDK 环境变量}"
    configure_go || return 1

    export GOOS=openharmony
    export GOARCH=arm64
    export CGO_ENABLED=1
    export CC="$OHOS_NDK/llvm/bin/clang"
    export CGO_CFLAGS="-target aarch64-linux-ohos --sysroot $OHOS_NDK/sysroot -D __MUSL__"
    export CGO_LDFLAGS="-target aarch64-linux-ohos --sysroot $OHOS_NDK/sysroot"

    local strip="$OHOS_NDK/llvm/bin/llvm-strip"
    local readelf="$OHOS_NDK/llvm/bin/llvm-readelf"
    if [ ! -d "$DEST_DIR" ]; then
        echo "!! OHOS 产物目录不存在: $DEST_DIR" >&2
        return 1
    fi

    echo "=== go version ==="
    go version || return 1
    echo "=== build (openharmony/arm64) ==="
    go build -buildmode=c-shared -o "$LOCAL_SO" . || return 1

    echo "=== strip (去掉 DWARF, 保留 symtab) ==="
    cp "$LOCAL_SO" "$DEST_SO" || return 1
    cp "$LOCAL_H" "$DEST_H" || return 1
    "$strip" --strip-debug "$DEST_SO" || return 1

    echo "=== 校验: TLS 重定位必须为 0 ==="
    local relocations tls_count
    relocations="$("$readelf" -r "$DEST_SO")" || return 1
    tls_count="$(printf '%s\n' "$relocations" | grep -ci tls || true)"
    echo "TLS relocs = $tls_count"
    if [ "$tls_count" != "0" ]; then
        echo "!! 存在 TLS 重定位, OHOS 加载器会拒绝 dlopen" >&2
        return 1
    fi

    echo "=== 构建完成 ==="
    ls -lh "$DEST_SO" || return 1
    local tailscale_version digest
    tailscale_version="$(go list -m -f '{{.Version}}' tailscale.com)" || return 1
    digest="$(file_sha256 "$DEST_SO")" || return 1
    echo "Go: $(go version)"
    echo "Tailscale: $tailscale_version"
    echo "产物: $DEST_SO"
    echo "SHA-256: $digest"
}

clean_core() {
    # 只删除 build 明确生成的四个文件; 不清 Go 缓存, 不递归删除目录。
    local artifact
    for artifact in "$LOCAL_SO" "$LOCAL_H" "$DEST_SO" "$DEST_H"; do
        if [ -f "$artifact" ]; then
            rm -f -- "$artifact" || return 1
            echo "已删除: $artifact"
        fi
    done
}

dev_snapshot() {
    local file
    for file in "$SRC_DIR"/*.go "$SRC_DIR/go.mod" "$SRC_DIR/go.sum" "$SRC_DIR/build.sh" \
        "$SRC_DIR/status_contract.schema.json" "$SRC_DIR/generate_status_contract.js"; do
        [ -f "$file" ] || continue
        printf '%s: ' "$file"
        file_sha256 "$file"
    done
}

dev_cycle() {
    echo "=== $(date '+%Y-%m-%d %H:%M:%S') check + build ==="
    if check_contract && check_core && build_core; then
        echo "=== 本轮完成, 等待文件变化 ==="
    else
        echo "!! 本轮失败, 修正文件后会自动重试" >&2
    fi
}

dev_core() {
    trap 'echo; echo "开发轮询已停止"; exit 0' INT TERM
    echo "开发轮询已启动 (每 2 秒检查 *.go/go.mod/go.sum/build.sh, Ctrl-C 退出)"
    local previous current
    previous="$(dev_snapshot)"
    dev_cycle
    while true; do
        sleep 2
        current="$(dev_snapshot)"
        if [ "$current" != "$previous" ]; then
            echo "=== 检测到文件变化 ==="
            dev_cycle
            # 保留触发本轮时的快照; 构建期间发生的修改会在下一轮继续触发。
            previous="$current"
        fi
    done
}

usage() {
    echo "用法: bash build.sh [build|generate|check|clean|dev]"
}

case "${1:-build}" in
    build) check_contract && build_core ;;
    generate) node "$SRC_DIR/generate_status_contract.js" ;;
    check) check_contract && check_core ;;
    clean) clean_core ;;
    dev) dev_core ;;
    *)
        usage >&2
        exit 2
        ;;
esac
