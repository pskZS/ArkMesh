package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"os"
	"runtime"
	"strings"
	"time"
	"unsafe"
)

// init 记录 Go 运行时启动参数。
func init() {
	coreLog("核心加载: GOMAXPROCS=%d NumCPU=%d GODEBUG=%q",
		runtime.GOMAXPROCS(0), runtime.NumCPU(), os.Getenv("GODEBUG"))
}

//export ArkMeshSelfTest
func ArkMeshSelfTest() *C.char {
	return C.CString(strings.Join(runAllProbes(), " | "))
}

//export ArkMeshNetCheck
func ArkMeshNetCheck(host *C.char) *C.char {
	h := C.GoString(host)
	if h == "" {
		return C.CString("ERR 需要 host")
	}
	return C.CString(strings.Join(runNetCheck(h), " | "))
}

//export ArkMeshIfProbe
func ArkMeshIfProbe() *C.char {
	return C.CString(strings.Join(probeIfPrimitives(), " | "))
}

// ArkMeshControlUp 启动控制面；exitNode 为空时仅连接 tailnet。
//
//export ArkMeshControlUp
func ArkMeshControlUp(controlURL, authKey, hostname, stateDir, exitNode *C.char) *C.char {
	if err := controlUp(C.GoString(controlURL), C.GoString(authKey),
		C.GoString(hostname), C.GoString(stateDir), C.GoString(exitNode)); err != nil {
		return C.CString("ERR " + err.Error())
	}
	return C.CString("")
}

// ArkMeshControlUpWithTun 在首次 Up 前挂入预建 VPN fd；返回空串表示已受理。
//
//export ArkMeshControlUpWithTun
func ArkMeshControlUpWithTun(controlURL, authKey, hostname, stateDir, exitNode *C.char, fd, mtu C.int) *C.char {
	if err := controlUpWithTun(C.GoString(controlURL), C.GoString(authKey),
		C.GoString(hostname), C.GoString(stateDir), C.GoString(exitNode), int(fd), int(mtu)); err != nil {
		return C.CString("ERR " + err.Error())
	}
	return C.CString("")
}

//export ArkMeshControlStatus
func ArkMeshControlStatus() *C.char {
	return C.CString(controlStatusJSON())
}

// ArkMeshPingPeers 异步 ping 在线 peer；typ 支持 TSMP/ICMP/disco，结果由状态接口读取。
//
//export ArkMeshPingPeers
func ArkMeshPingPeers(typ *C.char) *C.char {
	if err := controlPingPeers(C.GoString(typ)); err != nil {
		return C.CString("ERR " + err.Error())
	}
	return C.CString("")
}

//export ArkMeshControlDown
func ArkMeshControlDown() {
	controlDown()
}

// ArkMeshDnsProbe 注入 MagicDNS 查询；name 为空时自动选目标，timeoutMs<=0 按 3 秒。
//
//export ArkMeshDnsProbe
func ArkMeshDnsProbe(name *C.char, timeoutMs C.int) *C.char {
	return C.CString(controlDnsProbe(C.GoString(name), time.Duration(timeoutMs)*time.Millisecond))
}

// ArkMeshAttachTun 在控制面 up 后挂接 VPN fd；返回空串表示后台重建已受理。
//
//export ArkMeshAttachTun
func ArkMeshAttachTun(fd, mtu C.int) *C.char {
	if err := controlAttachTun(int(fd), int(mtu)); err != nil {
		return C.CString("ERR " + err.Error())
	}
	return C.CString("")
}

//export ArkMeshFree
func ArkMeshFree(p *C.char) { C.free(unsafe.Pointer(p)) }

func main() {}
