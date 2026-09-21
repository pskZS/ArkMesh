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

//
//export ArkMeshControlUp
func ArkMeshControlUp(controlURL, authKey, hostname, stateDir, exitNode *C.char) *C.char {
	if err := controlUp(C.GoString(controlURL), C.GoString(authKey),
		C.GoString(hostname), C.GoString(stateDir), C.GoString(exitNode)); err != nil {
		return C.CString("ERR " + err.Error())
	}
	return C.CString("")
}

//export ArkMeshControlStatus
func ArkMeshControlStatus() *C.char {
	return C.CString(controlStatusJSON())
}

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

//
//export ArkMeshDnsProbe
func ArkMeshDnsProbe(name *C.char, timeoutMs C.int) *C.char {
	return C.CString(controlDnsProbe(C.GoString(name), time.Duration(timeoutMs)*time.Millisecond))
}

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
