package main

import (
	"bytes"
	"encoding/binary"
	"testing"
)

func TestUHIDEventStructLayout(t *testing.T) {
	if uhidEventSize != 4376 {
		t.Fatalf("expected uhidEventSize=4376, got %d", uhidEventSize)
	}
	ev := buildUHIDCreate2("TabGlide Mouse", "tabglide/virtual", "u1", 0x18D1, 0x4E11, mouseReportDescriptor)
	if len(ev) != 4376 {
		t.Fatalf("expected create2 len 4376, got %d", len(ev))
	}
	if got := binary.LittleEndian.Uint32(ev[0:4]); got != uhidCreate2 {
		t.Fatalf("expected type %d, got %d", uhidCreate2, got)
	}
	if got := binary.LittleEndian.Uint16(ev[260:262]); int(got) != len(mouseReportDescriptor) {
		t.Fatalf("expected rd_size %d, got %d", len(mouseReportDescriptor), got)
	}
	if got := binary.LittleEndian.Uint16(ev[262:264]); got != busVirtual {
		t.Fatalf("expected busVirtual %d, got %d", busVirtual, got)
	}
	if !bytes.Equal(ev[280:280+len(mouseReportDescriptor)], mouseReportDescriptor) {
		t.Fatalf("mouse report descriptor mismatch")
	}
}

func TestProtocolRoundTrip(t *testing.T) {
	var buf bytes.Buffer
	// MouseMove dx=-320, dy=45
	buf.WriteByte(MsgMouseMove)
	_ = binary.Write(&buf, binary.BigEndian, int16(-320))
	_ = binary.Write(&buf, binary.BigEndian, int16(45))

	// MouseScroll v=-2, h=1
	vScroll := int8(-2)
	hScroll := int8(1)
	buf.Write([]byte{MsgMouseScroll, byte(vScroll), byte(hScroll)})

	// KeyReport: Left Ctrl + C (0x06)
	buf.Write([]byte{MsgKeyReport, 0x01, 0x00, 0x06, 0, 0, 0, 0, 0})

	// Ping seq=42
	buf.WriteByte(MsgPing)
	_ = binary.Write(&buf, binary.BigEndian, uint32(42))

	// TypeText "Hi!"
	buf.WriteByte(MsgTypeText)
	_ = binary.Write(&buf, binary.BigEndian, uint16(3))
	buf.WriteString("Hi!")

	ev1, err := ReadClientMessage(&buf)
	if err != nil || ev1.Type != MsgMouseMove || ev1.DX != -320 || ev1.DY != 45 {
		t.Fatalf("unexpected ev1: %+v err=%v", ev1, err)
	}
	ev2, err := ReadClientMessage(&buf)
	if err != nil || ev2.Type != MsgMouseScroll || ev2.VWheel != -2 || ev2.HPan != 1 {
		t.Fatalf("unexpected ev2: %+v err=%v", ev2, err)
	}
	ev3, err := ReadClientMessage(&buf)
	if err != nil || ev3.Type != MsgKeyReport || ev3.KeyReport[0] != 0x01 || ev3.KeyReport[2] != 0x06 {
		t.Fatalf("unexpected ev3: %+v err=%v", ev3, err)
	}
	ev4, err := ReadClientMessage(&buf)
	if err != nil || ev4.Type != MsgPing || ev4.PingSeq != 42 {
		t.Fatalf("unexpected ev4: %+v err=%v", ev4, err)
	}
	ev5, err := ReadClientMessage(&buf)
	if err != nil || ev5.Type != MsgTypeText || ev5.Text != "Hi!" {
		t.Fatalf("unexpected ev5: %+v err=%v", ev5, err)
	}
}

func TestEncodeHello(t *testing.T) {
	pkt := EncodeHello(HelloPacket{ScreenW: 2304, ScreenH: 1440, DeviceName: "Galaxy Tab S9 FE"})
	if pkt[0] != MsgHello {
		t.Fatalf("bad type: 0x%x", pkt[0])
	}
	w := binary.BigEndian.Uint16(pkt[1:3])
	h := binary.BigEndian.Uint16(pkt[3:5])
	nLen := int(pkt[5])
	name := string(pkt[6 : 6+nLen])
	if w != 2304 || h != 1440 || name != "Galaxy Tab S9 FE" {
		t.Fatalf("bad hello decode: %dx%d %q", w, h, name)
	}
}
