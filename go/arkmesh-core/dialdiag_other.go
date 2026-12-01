//go:build !linux && !openharmony

package main

// 非 Linux/OHOS 平台提供诊断桩，便于宿主机编译测试。
func diagnoseDialPath(host, port string) []string {
	return []string{"当前宿主机不支持 OHOS 拨号诊断"}
}

func probeNoiseUpgrade(host string) []string {
	return []string{"当前宿主机不支持 OHOS Noise 升级诊断"}
}

func noiseHandshakeProbe(host string) string {
	return "当前宿主机不支持 OHOS Noise 握手诊断"
}
