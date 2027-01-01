package main

import (
	"fmt"
	"log"
	"net"
	"strings"
	"sync/atomic"
	"time"
)

type DiscoveryService struct {
	controlPort int
	getInfo     func() HelloPacket
	connected   atomic.Bool
	lastDiscAt  atomic.Int64
	stopCh      chan struct{}
}

func NewDiscoveryService(controlPort int, getInfo func() HelloPacket) *DiscoveryService {
	d := &DiscoveryService{
		controlPort: controlPort,
		getInfo:     getInfo,
		stopCh:      make(chan struct{}),
	}
	d.lastDiscAt.Store(time.Now().Unix())
	return d
}

// SetConnected pauses periodic UDP broadcasts while a Mac is connected to save tablet battery.
func (d *DiscoveryService) SetConnected(c bool) {
	was := d.connected.Swap(c)
	if was && !c {
		// Just disconnected: burst beacons briefly so Mac can reconnect quickly
		d.lastDiscAt.Store(time.Now().Unix())
	}
}

func (d *DiscoveryService) beaconPayload() []byte {
	info := d.getInfo()
	name := strings.ReplaceAll(info.DeviceName, "|", " ")
	msg := fmt.Sprintf("%s|%s|%d|%dx%d", DiscoveryMagicAgent, name, d.controlPort, info.ScreenW, info.ScreenH)
	return []byte(msg)
}

func (d *DiscoveryService) Start() {
	go d.listenLoop()
	go d.broadcastLoop()
}

func (d *DiscoveryService) Stop() {
	close(d.stopCh)
}

// listenLoop sleeps in the kernel (0% CPU) and responds immediately (unicast) whenever
// the Mac sends TABGLIDE_PING — works even during long idle periods.
func (d *DiscoveryService) listenLoop() {
	addr := &net.UDPAddr{IP: net.IPv4zero, Port: DefaultDiscoveryPort}
	conn, err := net.ListenUDP("udp4", addr)
	if err != nil {
		log.Printf("[discovery] listen udp4 :%d failed: %v", DefaultDiscoveryPort, err)
		return
	}
	defer conn.Close()

	go func() {
		<-d.stopCh
		_ = conn.Close()
	}()

	buf := make([]byte, 512)
	for {
		n, src, err := conn.ReadFromUDP(buf)
		if err != nil {
			select {
			case <-d.stopCh:
				return
			default:
				time.Sleep(500 * time.Millisecond)
				continue
			}
		}
		text := strings.TrimSpace(string(buf[:n]))
		if strings.HasPrefix(text, DiscoveryMagicMac) {
			_, _ = conn.WriteToUDP(d.beaconPayload(), src)
		}
	}
}

// broadcastLoop sends beacons only while disconnected:
// - Every 2s for 30s after startup or disconnect (fast reconnection)
// - Every 12s when idle longer (minimal Wi-Fi radio wakeups; listenLoop still replies instantaneously!)
// - 0 broadcasts while connected (zero unnecessary battery drain)
func (d *DiscoveryService) broadcastLoop() {
	d.sendBeacons()
	for {
		interval := 12 * time.Second
		if !d.connected.Load() {
			if time.Now().Unix()-d.lastDiscAt.Load() < 30 {
				interval = 2 * time.Second
			}
		}
		timer := time.NewTimer(interval)
		select {
		case <-d.stopCh:
			timer.Stop()
			return
		case <-timer.C:
			if !d.connected.Load() {
				d.sendBeacons()
			}
		}
	}
}

func (d *DiscoveryService) sendBeacons() {
	payload := d.beaconPayload()
	targets := collectBroadcastTargets()
	for _, t := range targets {
		laddr := &net.UDPAddr{IP: t.localIP, Port: 0}
		raddr := &net.UDPAddr{IP: t.bcastIP, Port: DefaultDiscoveryPort}
		conn, err := net.DialUDP("udp4", laddr, raddr)
		if err != nil {
			continue
		}
		_, _ = conn.Write(payload)
		_ = conn.Close()
	}
}

type bcastTarget struct {
	localIP net.IP
	bcastIP net.IP
}

func collectBroadcastTargets() []bcastTarget {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var out []bcastTarget
	seen := make(map[string]bool)

	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			ipNet, ok := a.(*net.IPNet)
			if !ok {
				continue
			}
			ip4 := ipNet.IP.To4()
			if ip4 == nil || ip4.IsLoopback() {
				continue
			}
			if strings.HasPrefix(iface.Name, "rmnet") || strings.HasPrefix(iface.Name, "ccmni") {
				continue
			}
			mask := ipNet.Mask
			if len(mask) == 4 {
				bcast := make(net.IP, 4)
				for i := 0; i < 4; i++ {
					bcast[i] = ip4[i] | ^mask[i]
				}
				key := ip4.String() + "->" + bcast.String()
				if !seen[key] {
					seen[key] = true
					out = append(out, bcastTarget{localIP: ip4, bcastIP: bcast})
				}
			}
			keyGlobal := ip4.String() + "->255.255.255.255"
			if !seen[keyGlobal] {
				seen[keyGlobal] = true
				out = append(out, bcastTarget{localIP: ip4, bcastIP: net.IPv4bcast})
			}
		}
	}
	return out
}
