package main

import (
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"sync"
	"sync/atomic"
	"time"

	"github.com/tailscale/wireguard-go/tun"
)

// MagicDNS 诊断探针用到的常量。
const (
	// diagDNSPort 是 DNS 探针专用源端口。
	diagDNSPort = 53999
	// magicDNSAddr 是 tailscale 的 MagicDNS 解析器地址(quad-100)。
	magicDNSAddr = "100.100.100.100"
	// probePollInterval 是探针激活期间 Read 的轮询周期。
	probePollInterval = 100 * time.Millisecond
)

// ohosTun 将 HarmonyOS VPN fd 包装为 wireguard-go tun.Device。
// fd 报文为裸 IP；Close 不关闭 fd，fd 生命周期由 ArkTS 管理。
type ohosTun struct {
	file   *os.File
	name   string
	mtu    int
	events chan tun.Event

	closed    atomic.Bool
	closeOnce sync.Once

	// 计数器用于确认报文是否到达 VPN fd。
	outPkts  atomic.Uint64 // Read: 手机 -> 隧道
	outBytes atomic.Uint64
	inPkts   atomic.Uint64 // Write: 隧道 -> 手机
	inBytes  atomic.Uint64
	readErrs atomic.Uint64

	// DNS 计数与最近查询/应答用于区分系统未送入隧道和 Go 侧未应答。
	dnsQ  atomic.Uint64
	dnsR  atomic.Uint64
	dnsMu sync.Mutex
	lastQ string
	lastR string

	// probeArmed 控制 Read 的探针轮询；inj/probeReply 传递合成查询与应答。
	probeArmed atomic.Bool
	inj        chan []byte
	probeReply chan dnsProbeResult
}

// dnsProbeResult 是探针捕获到的一条 DNS 应答的解析结果。
type dnsProbeResult struct {
	Rcode int      // DNS 响应码: 0=NOERROR, 3=NXDOMAIN, 2=SERVFAIL...
	AN    int      // 应答记录数
	Addrs []string // 解析出的 A/AAAA 地址
	Err   string   // 非空表示这条结果本身有问题(如应答过短)
}

// newOHOSTun 接管有效 VPN fd，并返回可读取流量计数器的具体类型。
func newOHOSTun(fd int, name string, mtu int) (*ohosTun, error) {
	if fd < 0 {
		return nil, errors.New("无效的 VPN fd")
	}
	if mtu <= 0 {
		mtu = 1420
	}

	// fd 必须为非阻塞，以便 os.NewFile 使用 netpoller。
	if err := setNonblock(fd); err != nil {
		return nil, err
	}

	f := os.NewFile(uintptr(fd), name)
	if f == nil {
		return nil, errors.New("os.NewFile 返回 nil")
	}

	t := &ohosTun{
		file:       f,
		name:       name,
		mtu:        mtu,
		events:     make(chan tun.Event, 1),
		inj:        make(chan []byte, 4),
		probeReply: make(chan dnsProbeResult, 1),
	}
	// 带缓冲且只发一次, 不会阻塞; 事件读端在 device.Close 时会退出。
	t.events <- tun.EventUp
	return t, nil
}

func (t *ohosTun) File() *os.File { return t.file }

func (t *ohosTun) Read(bufs [][]byte, sizes []int, offset int) (int, error) {
	if len(bufs) == 0 || len(sizes) == 0 {
		return 0, errors.New("Read: 空的 buffers")
	}
	for {
		if t.closed.Load() {
			return 0, os.ErrClosed
		}
		// 探针激活时优先交付注入查询，并设置短读 deadline。
		if t.probeArmed.Load() {
			select {
			case pkt := <-t.inj:
				n := copy(bufs[0][offset:], pkt)
				sizes[0] = n
				t.outPkts.Add(1)
				t.outBytes.Add(uint64(n))
				t.observeDNS(bufs[0][offset:offset+n], true)
				return 1, nil
			default:
			}
			_ = t.file.SetReadDeadline(time.Now().Add(probePollInterval))
		}

		n, err := t.file.Read(bufs[0][offset:])
		if err != nil {
			// Read 不能向 wireguard-go 返回瞬时超时。
			if t.closed.Load() {
				return 0, os.ErrClosed
			}
			if isTimeoutErr(err) {
				// 清除探针留下的读 deadline 后重试，避免忙等。
				_ = t.file.SetReadDeadline(time.Time{})
				continue
			}
			t.readErrs.Add(1)
			return 0, err
		}
		if t.probeArmed.Load() {
			_ = t.file.SetReadDeadline(time.Time{})
		}
		sizes[0] = n
		t.outPkts.Add(1)
		t.outBytes.Add(uint64(n))
		t.observeDNS(bufs[0][offset:offset+n], true)
		return 1, nil
	}
}

// isTimeoutErr 判断是不是 SetReadDeadline 触发的超时(而非真正的 IO 错误)。
func isTimeoutErr(err error) bool {
	var ne net.Error
	return errors.As(err, &ne) && ne.Timeout()
}

// Write 将解密包写入内核；offset == -1 是 wireguard-go 的关闭约定。
func (t *ohosTun) Write(bufs [][]byte, offset int) (int, error) {
	if offset == -1 {
		_ = t.Close()
		return 0, io.EOF
	}
	if t.closed.Load() {
		return 0, os.ErrClosed
	}

	for _, buf := range bufs {
		if len(buf) <= offset {
			continue
		}
		if _, err := t.file.Write(buf[offset:]); err != nil {
			return 0, err
		}
		t.inPkts.Add(1)
		t.inBytes.Add(uint64(len(buf) - offset))
		t.observeDNS(buf[offset:], false)
		t.captureProbeReply(buf[offset:])
	}
	return len(bufs), nil
}

// observeDNS 统计 UDP:53 查询和应答，并记录最近域名与应答码。
func (t *ohosTun) observeDNS(pkt []byte, query bool) {
	udp, ok := udpPayload(pkt)
	if !ok {
		return
	}
	port := uint16(udp[2])<<8 | uint16(udp[3]) // 目的端口
	if !query {
		port = uint16(udp[0])<<8 | uint16(udp[1]) // 应答包看源端口
	}
	if port != 53 {
		return
	}
	if query {
		t.dnsQ.Add(1)
		if len(udp) >= 20 {
			t.setLastQ(dnsQueryName(udp[20:]))
		}
	} else {
		t.dnsR.Add(1)
		if len(udp) >= 8+12 {
			hdr := udp[8:]
			t.setLastR(fmt.Sprintf("rc=%d an=%d", uint16(hdr[3])&0x0f,
				uint16(hdr[6])<<8|uint16(hdr[7])))
		}
	}
}

// udpPayload 从一个裸 IP 包里取出 UDP 段(含 8 字节 UDP 头)。支持 IPv4/IPv6,
// 非 UDP 或长度不足时返回 false。observeDNS 和探针回包捕获共用它。
func udpPayload(pkt []byte) ([]byte, bool) {
	switch {
	case len(pkt) >= 20 && pkt[0]>>4 == 4 && pkt[9] == 17:
		ihl := int(pkt[0]&0x0f) * 4
		if ihl < 20 || len(pkt) < ihl+8 {
			return nil, false
		}
		return pkt[ihl:], true
	case len(pkt) >= 48 && pkt[0]>>4 == 6 && pkt[6] == 17:
		if len(pkt) < 40+8 {
			return nil, false
		}
		return pkt[40:], true
	}
	return nil, false
}

func (t *ohosTun) setLastQ(q string) {
	t.dnsMu.Lock()
	t.lastQ = q
	t.dnsMu.Unlock()
}

func (t *ohosTun) setLastR(r string) {
	t.dnsMu.Lock()
	t.lastR = r
	t.dnsMu.Unlock()
}

// dnsQueryName 解 DNS 报文里的 QNAME(label 序列)。只取前 63 字节, 够认名字。
func dnsQueryName(p []byte) string {
	name := ""
	i := 0
	for i < len(p) {
		n := int(p[i])
		if n == 0 {
			break
		}
		if n > 63 || i+1+n > len(p) {
			break
		}
		if name != "" {
			name += "."
		}
		name += string(p[i+1 : i+1+n])
		i += 1 + n
		if len(name) > 63 {
			break
		}
	}
	return name
}

// captureProbeReply 在探针激活时捕获发往 diagDNSPort 的 DNS 应答。
func (t *ohosTun) captureProbeReply(pkt []byte) {
	if !t.probeArmed.Load() {
		return
	}
	udp, ok := udpPayload(pkt)
	if !ok || len(udp) < 8+12 {
		return
	}
	if uint16(udp[2])<<8|uint16(udp[3]) != diagDNSPort {
		return
	}
	res := parseDNSResponse(udp[8:])
	select {
	case t.probeReply <- res:
	default: // 已有一条待取的结果, 丢弃后来的
	}
}

// runDNSProbe 注入 MagicDNS 查询并等待应答；srcIP 必须是本机 tailnet 地址。
func (t *ohosTun) runDNSProbe(srcIP netip.Addr, name string, timeout time.Duration) dnsProbeResult {
	pkt, err := buildDNSQuery(srcIP, name)
	if err != nil {
		return dnsProbeResult{Err: err.Error()}
	}
	// 清掉上一轮可能残留的应答
	select {
	case <-t.probeReply:
	default:
	}

	t.probeArmed.Store(true)
	defer t.probeArmed.Store(false)

	select {
	case t.inj <- pkt:
	default:
		return dnsProbeResult{Err: "注入队列满"}
	}
	// 唤醒可能正阻塞在 fd 上的 reader; 它醒来后会看到 probeArmed 并取走注入包。
	_ = t.file.SetReadDeadline(time.Now())

	select {
	case r := <-t.probeReply:
		return r
	case <-time.After(timeout):
		return dnsProbeResult{Err: "等待应答超时"}
	}
}

// buildDNSQuery 构造 IPv4+UDP DNS 查询；IP 头校验和必须正确。
func buildDNSQuery(srcIP netip.Addr, name string) ([]byte, error) {
	if !srcIP.Is4() {
		return nil, fmt.Errorf("探针只支持 IPv4 源地址, 得到 %s", srcIP)
	}
	dstIP, err := netip.ParseAddr(magicDNSAddr)
	if err != nil {
		return nil, err
	}
	msg := buildDNSMessage(name)

	udpLen := 8 + len(msg)
	udp := make([]byte, udpLen)
	putU16(udp[0:], diagDNSPort)
	putU16(udp[2:], 53)
	putU16(udp[4:], uint16(udpLen))
	putU16(udp[6:], 0) // checksum 占位, 稍后填
	copy(udp[8:], msg)
	putU16(udp[6:], udpChecksum(srcIP, dstIP, udp))

	ip := make([]byte, 20, 20+len(udp))
	ip[0] = 0x45 // version=4, IHL=5
	ip[1] = 0
	putU16(ip[2:], uint16(20+len(udp)))           // total length
	putU16(ip[4:], uint16(time.Now().UnixNano())) // identification
	putU16(ip[6:], 0)                             // flags + fragment offset
	ip[8] = 64                                    // TTL
	ip[9] = 17                                    // protocol = UDP
	putU16(ip[10:], 0)                            // checksum, 稍后填
	copy(ip[12:16], srcIP.AsSlice())
	copy(ip[16:20], dstIP.AsSlice())
	putU16(ip[10:], ipChecksum(ip))

	return append(ip, udp...), nil
}

// udpChecksum 按 RFC 768 计算带伪头部的 UDP 校验和。
func udpChecksum(src, dst netip.Addr, udp []byte) uint16 {
	var sum uint32
	sb := src.AsSlice()
	db := dst.AsSlice()
	for i := 0; i+1 < len(sb); i += 2 {
		sum += uint32(sb[i])<<8 | uint32(sb[i+1])
		sum += uint32(db[i])<<8 | uint32(db[i+1])
	}
	sum += 17               // protocol
	sum += uint32(len(udp)) // udp length
	for i := 0; i+1 < len(udp); i += 2 {
		sum += uint32(udp[i])<<8 | uint32(udp[i+1])
	}
	if len(udp)%2 == 1 {
		sum += uint32(udp[len(udp)-1]) << 8
	}
	for sum>>16 != 0 {
		sum = (sum & 0xffff) + sum>>16
	}
	c := ^uint16(sum)
	if c == 0 {
		c = 0xffff // 0 表示"无校验和", 这里要避开
	}
	return c
}

// buildDNSMessage 构造 A/IN DNS 查询报文。
func buildDNSMessage(name string) []byte {
	var m []byte
	id := uint16(time.Now().UnixNano())
	m = append(m, byte(id>>8), byte(id))
	m = append(m, 0x01, 0x00) // flags: RD=1
	m = append(m, 0x00, 0x01) // QDCOUNT=1
	m = append(m, 0x00, 0x00) // ANCOUNT
	m = append(m, 0x00, 0x00) // NSCOUNT
	m = append(m, 0x00, 0x00) // ARCOUNT
	for _, label := range splitDNSName(name) {
		m = append(m, byte(len(label)))
		m = append(m, label...)
	}
	m = append(m, 0x00)       // QNAME 结束
	m = append(m, 0x00, 0x01) // QTYPE = A
	m = append(m, 0x00, 0x01) // QCLASS = IN
	return m
}

// splitDNSName 把域名切成 label, 忽略末尾的点。
func splitDNSName(name string) []string {
	if len(name) > 0 && name[len(name)-1] == '.' {
		name = name[:len(name)-1]
	}
	if name == "" {
		return nil
	}
	out := []string{}
	cur := ""
	for i := 0; i < len(name); i++ {
		if name[i] == '.' {
			out = append(out, cur)
			cur = ""
			continue
		}
		cur += string(name[i])
	}
	out = append(out, cur)
	return out
}

// parseDNSResponse 解析 DNS 应答: 取 rcode/ancount, 跳过问题段, 再从应答段里
// 收集 A(type=1)/AAAA(type=28) 地址。能处理名字压缩指针。
func parseDNSResponse(msg []byte) dnsProbeResult {
	if len(msg) < 12 {
		return dnsProbeResult{Err: "应答过短"}
	}
	res := dnsProbeResult{
		Rcode: int(msg[3] & 0x0f),
		AN:    int(msg[6])<<8 | int(msg[7]),
	}
	off := 12
	off = dnsSkipName(msg, off) // 问题段 QNAME
	off += 4                    // QTYPE + QCLASS
	for i := 0; i < res.AN && off < len(msg); i++ {
		off = dnsSkipName(msg, off) // 应答记录 NAME
		if off+10 > len(msg) {
			break
		}
		rtype := int(msg[off])<<8 | int(msg[off+1])
		rdlen := int(msg[off+8])<<8 | int(msg[off+9])
		off += 10
		if off+rdlen > len(msg) {
			break
		}
		rd := msg[off : off+rdlen]
		switch {
		case rtype == 1 && rdlen == 4:
			res.Addrs = append(res.Addrs, fmt.Sprintf("%d.%d.%d.%d", rd[0], rd[1], rd[2], rd[3]))
		case rtype == 28 && rdlen == 16:
			var b [16]byte
			copy(b[:], rd)
			res.Addrs = append(res.Addrs, netip.AddrFrom16(b).Unmap().String())
		}
		off += rdlen
	}
	return res
}

// dnsSkipName 跳过一个 DNS 名字(可能是 label 序列, 也可能是 2 字节压缩指针),
// 返回名字之后的偏移。
func dnsSkipName(msg []byte, off int) int {
	for off < len(msg) {
		n := int(msg[off])
		if n == 0 {
			return off + 1
		}
		if n&0xc0 == 0xc0 { // 压缩指针
			return off + 2
		}
		off += 1 + n
	}
	return off
}

// ipChecksum 算 IPv4 头校验和(RFC 1071 反码求和)。
func ipChecksum(b []byte) uint16 {
	var sum uint32
	for i := 0; i+1 < len(b); i += 2 {
		sum += uint32(b[i])<<8 | uint32(b[i+1])
	}
	if len(b)%2 == 1 {
		sum += uint32(b[len(b)-1]) << 8
	}
	for sum>>16 != 0 {
		sum = (sum & 0xffff) + sum>>16
	}
	return ^uint16(sum)
}

func putU16(b []byte, v uint16) {
	b[0] = byte(v >> 8)
	b[1] = byte(v)
}

func (t *ohosTun) MTU() (int, error) { return t.mtu, nil }

func (t *ohosTun) Name() (string, error) { return t.name, nil }

func (t *ohosTun) Events() <-chan tun.Event { return t.events }

// BatchSize 返回 1，表示不执行 readv 批量读取。
func (t *ohosTun) BatchSize() int { return 1 }

// stats 返回一行可读的流量计数, 供 controlStatus 回传给 ArkTS。
func (t *ohosTun) stats() string {
	q := ""
	r := ""
	t.dnsMu.Lock()
	q = t.lastQ
	r = t.lastR
	t.dnsMu.Unlock()
	return fmt.Sprintf("out=%d包/%dB in=%d包/%dB readErr=%d dnsQ=%d dnsR=%d lastQ=%s lastR=%s",
		t.outPkts.Load(), t.outBytes.Load(),
		t.inPkts.Load(), t.inBytes.Load(),
		t.readErrs.Load(), t.dnsQ.Load(), t.dnsR.Load(), q, r)
}

func (t *ohosTun) Close() error {
	var err error
	t.closeOnce.Do(func() {
		t.closed.Store(true)
		close(t.events)
		// Close 通过读 deadline 唤醒 Read，不关闭 fd。
		err = t.file.SetReadDeadline(time.Now())
	})
	return err
}
