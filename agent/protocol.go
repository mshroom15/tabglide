package main

import (
	"encoding/binary"
	"fmt"
	"io"
)

const (
	DefaultDiscoveryPort = 48291
	DefaultControlPort   = 48292
	DiscoveryMagicAgent  = "TABGLIDE1"
	DiscoveryMagicMac    = "TABGLIDE_PING"
)

// Client (Mac) -> Agent (Android) message types
const (
	MsgMouseMove   byte = 0x01
	MsgMouseButton byte = 0x02
	MsgMouseScroll byte = 0x03
	MsgKeyReport   byte = 0x04
	MsgPing        byte = 0x05
	MsgReleaseAll  byte = 0x06
	MsgTypeText    byte = 0x07
	MsgEnterEdge   byte = 0x08
	MsgScreenQuery byte = 0x09
)

// Agent (Android) -> Client (Mac) message types
const (
	MsgHello byte = 0x81
	MsgPong  byte = 0x85
)

const (
	EdgeRight byte = 1
	EdgeLeft  byte = 2
)

type HelloPacket struct {
	ScreenW    uint16
	ScreenH    uint16
	DeviceName string
}

func EncodeHello(h HelloPacket) []byte {
	name := []byte(h.DeviceName)
	if len(name) > 200 {
		name = name[:200]
	}
	buf := make([]byte, 6+len(name))
	buf[0] = MsgHello
	binary.BigEndian.PutUint16(buf[1:3], h.ScreenW)
	binary.BigEndian.PutUint16(buf[3:5], h.ScreenH)
	buf[5] = byte(len(name))
	copy(buf[6:], name)
	return buf
}

func EncodePong(seq uint32) []byte {
	buf := make([]byte, 5)
	buf[0] = MsgPong
	binary.BigEndian.PutUint32(buf[1:5], seq)
	return buf
}

type InputEvent struct {
	Type       byte
	DX, DY     int16
	Buttons    byte
	VWheel     int8
	HPan       int8
	KeyReport  [8]byte
	PingSeq    uint32
	Text       string
	Edge       byte
	YNorm      uint16
}

func ReadClientMessage(r io.Reader) (InputEvent, error) {
	var tBuf [1]byte
	if _, err := io.ReadFull(r, tBuf[:]); err != nil {
		return InputEvent{}, err
	}
	ev := InputEvent{Type: tBuf[0]}
	switch ev.Type {
	case MsgMouseMove:
		var b [4]byte
		if _, err := io.ReadFull(r, b[:]); err != nil {
			return ev, err
		}
		ev.DX = int16(binary.BigEndian.Uint16(b[0:2]))
		ev.DY = int16(binary.BigEndian.Uint16(b[2:4]))
	case MsgMouseButton:
		var b [2]byte
		if _, err := io.ReadFull(r, b[:]); err != nil {
			return ev, err
		}
		ev.Buttons = b[0]
	case MsgMouseScroll:
		var b [2]byte
		if _, err := io.ReadFull(r, b[:]); err != nil {
			return ev, err
		}
		ev.VWheel = int8(b[0])
		ev.HPan = int8(b[1])
	case MsgKeyReport:
		if _, err := io.ReadFull(r, ev.KeyReport[:]); err != nil {
			return ev, err
		}
	case MsgPing:
		var b [4]byte
		if _, err := io.ReadFull(r, b[:]); err != nil {
			return ev, err
		}
		ev.PingSeq = binary.BigEndian.Uint32(b[:])
	case MsgReleaseAll, MsgScreenQuery:
		// No payload
	case MsgTypeText:
		var lenBuf [2]byte
		if _, err := io.ReadFull(r, lenBuf[:]); err != nil {
			return ev, err
		}
		n := int(binary.BigEndian.Uint16(lenBuf[:]))
		if n > 8192 {
			return ev, fmt.Errorf("type text too long: %d", n)
		}
		payload := make([]byte, n)
		if _, err := io.ReadFull(r, payload); err != nil {
			return ev, err
		}
		ev.Text = string(payload)
	case MsgEnterEdge:
		var b [3]byte
		if _, err := io.ReadFull(r, b[:]); err != nil {
			return ev, err
		}
		ev.Edge = b[0]
		ev.YNorm = binary.BigEndian.Uint16(b[1:3])
	default:
		return ev, fmt.Errorf("unknown message type: 0x%02x", ev.Type)
	}
	return ev, nil
}
