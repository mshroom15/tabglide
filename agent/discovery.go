package main

import (
	"fmt"
	"log"
	"net"
	"strings"
	"time"
)

type DiscoveryService struct {
	controlPort int
	getInfo     func() HelloPacket
	stopCh      chan struct{}
}

func NewDiscoveryService(controlPort int, getInfo func() HelloPacket) *DiscoveryService {
	return &DiscoveryService{
		controlPort: controlPort,
		getInfo:     getInfo,
		stopCh:      make(chan struct{}),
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

// listenLoop responds directly (unicast) to TABGLIDE_PING packets from the Mac.
// Direct unicast replies often work on personal hotspots even when reverse broadcasts are dropped.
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

// broadcastLoop enumerates EVERY active IPv4 interface (wlan0, swlan0 hotspot, ap0, rndis0, etc.)
// every 1.5 seconds and sends a beacon to each interface's directed broadcast address + 255.255.255.255.
func (d *DiscoveryService) broadcastLoop() {
	ticker := time.NewTicker(1500 * time.Millisecond)
	defer ticker.Stop()

	d.sendBeacons()
	for {
		select {
		case <-d.stopCh:
			return
		case <-ticker.C:
			d.sendBeacons()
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
			// Skip cellular rmnet interfaces (only LAN/Wi-Fi/Hotspot/USB-tether)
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
