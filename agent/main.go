package main

import (
	"bufio"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

func main() {
	port := flag.Int("port", DefaultControlPort, "TCP control port")
	daemon := flag.Bool("daemon", false, "Detach and run in background (survives ADB disconnect)")
	flag.Parse()

	if *daemon {
		if err := daemonize(*port); err != nil {
			fmt.Fprintf(os.Stderr, "daemonize error: %v\n", err)
			os.Exit(1)
		}
		return
	}

	killPreviousDaemon()
	writePIDFile()

	log.SetFlags(log.LstdFlags | log.Lmicroseconds)
	log.Printf("TabGlide Agent starting on :%d (pid=%d)", *port, os.Getpid())

	vinput, err := NewVirtualInput()
	if err != nil {
		log.Fatalf("Failed to initialize /dev/uhid: %v", err)
	}
	defer vinput.Close()
	log.Printf("Virtual HID Mouse + Keyboard registered via /dev/uhid")

	deviceName := queryDeviceName()
	cachedW, cachedH := queryScreenSize()
	var infoMu sync.Mutex
	getCachedInfo := func() HelloPacket {
		infoMu.Lock()
		defer infoMu.Unlock()
		return HelloPacket{ScreenW: cachedW, ScreenH: cachedH, DeviceName: deviceName}
	}
	refreshInfo := func() HelloPacket {
		w, h := queryScreenSize()
		infoMu.Lock()
		cachedW, cachedH = w, h
		infoMu.Unlock()
		return HelloPacket{ScreenW: w, ScreenH: h, DeviceName: deviceName}
	}

	disc := NewDiscoveryService(*port, getCachedInfo)
	disc.Start()
	defer disc.Stop()

	ln, err := net.Listen("tcp4", fmt.Sprintf("0.0.0.0:%d", *port))
	if err != nil {
		log.Fatalf("TCP listen :%d failed: %v", *port, err)
	}
	defer ln.Close()
	log.Printf("Listening for Mac host on 0.0.0.0:%d (device=%q)", *port, deviceName)

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		sig := <-sigCh
		log.Printf("Received signal %v, shutting down cleanly", sig)
		_ = ln.Close()
	}()

	var activeMu sync.Mutex
	var activeConn net.Conn

	for {
		conn, err := ln.Accept()
		if err != nil {
			log.Printf("Accept loop exited: %v", err)
			break
		}

		if tc, ok := conn.(*net.TCPConn); ok {
			_ = tc.SetNoDelay(true)
			_ = tc.SetKeepAlive(true)
			_ = tc.SetKeepAlivePeriod(3 * time.Second)
		}

		// Replace any stale connection immediately (critical when switching Wi-Fi/hotspots!)
		activeMu.Lock()
		if activeConn != nil {
			log.Printf("Replacing previous connection from %s with %s", activeConn.RemoteAddr(), conn.RemoteAddr())
			_ = activeConn.Close()
		}
		activeConn = conn
		disc.SetConnected(true)
		activeMu.Unlock()

		go func(c net.Conn) {
			handleClient(c, vinput, refreshInfo)
			activeMu.Lock()
			if activeConn == c {
				activeConn = nil
				disc.SetConnected(false)
				vinput.ReleaseAll()
			}
			activeMu.Unlock()
		}(conn)
	}
}

func handleClient(conn net.Conn, vinput *VirtualInput, getInfo func() HelloPacket) {
	defer conn.Close()
	log.Printf("Mac connected from %s", conn.RemoteAddr())

	var writeMu sync.Mutex
	writePacket := func(data []byte) error {
		writeMu.Lock()
		defer writeMu.Unlock()
		_ = conn.SetWriteDeadline(time.Now().Add(2 * time.Second))
		_, err := conn.Write(data)
		return err
	}

	if err := writePacket(EncodeHello(getInfo())); err != nil {
		log.Printf("Failed sending hello: %v", err)
		return
	}

	reader := bufio.NewReaderSize(conn, 4096)
	for {
		// Expect a ping every 1s from Mac; 12s deadline tolerates brief hotspot powersave spikes.
		_ = conn.SetReadDeadline(time.Now().Add(12 * time.Second))
		ev, err := ReadClientMessage(reader)
		if err != nil {
			if err != io.EOF {
				log.Printf("Client %s disconnected: %v", conn.RemoteAddr(), err)
			} else {
				log.Printf("Client %s closed connection", conn.RemoteAddr())
			}
			return
		}

		switch ev.Type {
		case MsgMouseMove:
			vinput.MoveMouse(ev.DX, ev.DY)
		case MsgMouseButton:
			vinput.SetMouseButtons(ev.Buttons)
		case MsgMouseScroll:
			vinput.ScrollMouse(ev.VWheel, ev.HPan)
		case MsgKeyReport:
			vinput.SetKeyReport(ev.KeyReport)
		case MsgPing:
			if err := writePacket(EncodePong(ev.PingSeq)); err != nil {
				return
			}
		case MsgReleaseAll:
			vinput.ReleaseAll()
		case MsgTypeText:
			go vinput.TypeASCII(ev.Text)
		case MsgEnterEdge:
			vinput.PushCursorToEdge(ev.Edge)
		case MsgScreenQuery:
			if err := writePacket(EncodeHello(getInfo())); err != nil {
				return
			}
		}
	}
}

func queryDeviceName() string {
	for _, prop := range []string{"ro.product.marketname", "ro.product.model"} {
		out, err := exec.Command("getprop", prop).Output()
		if err == nil {
			s := strings.TrimSpace(string(out))
			if s != "" {
				return s
			}
		}
	}
	return "Android Tablet"
}

var wmSizeRe = regexp.MustCompile(`(\d+)x(\d+)`)
var logicalFrameRe = regexp.MustCompile(`Viewport INTERNAL:.*?logicalFrame=\[0,\s*0,\s*(\d+),\s*(\d+)\]`)
var rotRe = regexp.MustCompile(`mCurrentOrientation=(\d)|SurfaceOrientation:\s*(\d)|rotation=(\d)|orientation=(\d)`)

func queryScreenSize() (uint16, uint16) {
	// Default Galaxy Tab S9 FE landscape resolution if wm isn't available
	var w, h int = 2304, 1440

	// Best source on modern Android / Samsung One UI: dumpsys input logicalFrame (already accounts for rotation!)
	if out, err := exec.Command("dumpsys", "input").Output(); err == nil {
		s := string(out)
		if m := logicalFrameRe.FindStringSubmatch(s); len(m) == 3 {
			lw, _ := strconv.Atoi(m[1])
			lh, _ := strconv.Atoi(m[2])
			if lw > 0 && lh > 0 {
				return uint16(lw), uint16(lh)
			}
		}
		if outWm, err := exec.Command("wm", "size").Output(); err == nil {
			lines := strings.Split(strings.TrimSpace(string(outWm)), "\n")
			for i := len(lines) - 1; i >= 0; i-- {
				if m := wmSizeRe.FindStringSubmatch(lines[i]); len(m) == 3 {
					pw, _ := strconv.Atoi(m[1])
					ph, _ := strconv.Atoi(m[2])
					if pw > 0 && ph > 0 {
						w, h = pw, ph
						break
					}
				}
			}
		}
		if m := rotRe.FindStringSubmatch(s); len(m) > 0 {
			for _, g := range m[1:] {
				if g == "1" || g == "3" {
					w, h = h, w
					break
				}
			}
		}
	}

	return uint16(w), uint16(h)
}
