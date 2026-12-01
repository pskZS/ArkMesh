//go:build !linux && !openharmony

package main

import (
	"net"

	"tailscale.com/net/netmon"
)

// registerInterfaceGetter 在非 OHOS 平台使用标准库接口枚举。
func registerInterfaceGetter() {
	netmon.RegisterInterfaceGetter(ohosInterfaceList)
}

func ohosInterfaceList() ([]netmon.Interface, error) {
	ifs, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	out := make([]netmon.Interface, len(ifs))
	for i := range ifs {
		out[i] = netmon.Interface{Interface: &ifs[i]}
	}
	return out, nil
}
