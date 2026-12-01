//go:build !linux && !openharmony

package main

func probeIfPrimitives() []string {
	return []string{"当前宿主机不支持 OHOS 接口原语诊断"}
}
