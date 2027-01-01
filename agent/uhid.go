package main

import (
	"encoding/binary"
	"fmt"
	"log"
	"os"
	"sync"
	"time"
)

// Linux kernel <linux/uhid.h> constants (packed ABI, little-endian on arm64/x86_64)
const (
	uhidDestroy        uint32 = 1
	uhidStart          uint32 = 2
	uhidStop           uint32 = 3
	uhidOpen           uint32 = 4
	uhidClose          uint32 = 5
	uhidOutput         uint32 = 6
	uhidGetReport      uint32 = 9
	uhidGetReportReply uint32 = 10
	uhidCreate2        uint32 = 11
	uhidInput2         uint32 = 12
	uhidSetReport      uint32 = 13
	uhidSetReportReply uint32 = 14

	uhidDataMax   = 4096
	uhidEventSize = 4 + 128 + 64 + 64 + 2 + 2 + 4 + 4 + 4 + 4 + uhidDataMax // 4376 bytes

	busVirtual uint16 = 0x06
)

// Standard 5-button Relative Mouse + Vertical Wheel + Horizontal AC Pan (5-byte report)
// Byte 0: Buttons (bit0=L, bit1=R, bit2=M, bit3=Back, bit4=Fwd)
// Byte 1: X (-127..127)
// Byte 2: Y (-127..127)
// Byte 3: Wheel (-127..127)
// Byte 4: AC Pan (-127..127)
var mouseReportDescriptor = []byte{
	0x05, 0x01, // Usage Page (Generic Desktop Ctrls)
	0x09, 0x02, // Usage (Mouse)
	0xA1, 0x01, // Collection (Application)
	0x09, 0x01, //   Usage (Pointer)
	0xA1, 0x00, //   Collection (Physical)
	0x05, 0x09, //     Usage Page (Button)
	0x19, 0x01, //     Usage Minimum (0x01)
	0x29, 0x05, //     Usage Maximum (0x05)
	0x15, 0x00, //     Logical Minimum (0)
	0x25, 0x01, //     Logical Maximum (1)
	0x95, 0x05, //     Report Count (5)
	0x75, 0x01, //     Report Size (1)
	0x81, 0x02, //     Input (Data,Var,Abs)
	0x95, 0x01, //     Report Count (1)
	0x75, 0x03, //     Report Size (3)
	0x81, 0x01, //     Input (Const,Array,Abs)
	0x05, 0x01, //     Usage Page (Generic Desktop Ctrls)
	0x09, 0x30, //     Usage (X)
	0x09, 0x31, //     Usage (Y)
	0x09, 0x38, //     Usage (Wheel)
	0x15, 0x81, //     Logical Minimum (-127)
	0x25, 0x7F, //     Logical Maximum (127)
	0x75, 0x08, //     Report Size (8)
	0x95, 0x03, //     Report Count (3)
	0x81, 0x06, //     Input (Data,Var,Rel)
	0x05, 0x0C, //     Usage Page (Consumer)
	0x0A, 0x38, 0x02, // Usage (AC Pan)
	0x15, 0x81, //     Logical Minimum (-127)
	0x25, 0x7F, //     Logical Maximum (127)
	0x75, 0x08, //     Report Size (8)
	0x95, 0x01, //     Report Count (1)
	0x81, 0x06, //     Input (Data,Var,Rel)
	0xC0, //   End Collection
	0xC0, // End Collection
}

// Standard USB HID Boot Keyboard (8-byte report: modifiers, reserved, 6 keycodes)
var keyboardReportDescriptor = []byte{
	0x05, 0x01, // Usage Page (Generic Desktop Ctrls)
	0x09, 0x06, // Usage (Keyboard)
	0xA1, 0x01, // Collection (Application)
	0x05, 0x07, //   Usage Page (Kbrd/Keypad)
	0x19, 0xE0, //   Usage Minimum (0xE0)
	0x29, 0xE7, //   Usage Maximum (0xE7)
	0x15, 0x00, //   Logical Minimum (0)
	0x25, 0x01, //   Logical Maximum (1)
	0x75, 0x01, //   Report Size (1)
	0x95, 0x08, //   Report Count (8)
	0x81, 0x02, //   Input (Data,Var,Abs)
	0x95, 0x01, //   Report Count (1)
	0x75, 0x08, //   Report Size (8)
	0x81, 0x01, //   Input (Const,Array,Abs)
	0x95, 0x05, //   Report Count (5)
	0x75, 0x01, //   Report Size (1)
	0x05, 0x08, //   Usage Page (LEDs)
	0x19, 0x01, //   Usage Minimum (Num Lock)
	0x29, 0x05, //   Usage Maximum (Kana)
	0x91, 0x02, //   Output (Data,Var,Abs)
	0x95, 0x01, //   Report Count (1)
	0x75, 0x03, //   Report Size (3)
	0x91, 0x01, //   Output (Const,Array,Abs)
	0x95, 0x06, //   Report Count (6)
	0x75, 0x08, //   Report Size (8)
	0x15, 0x00, //   Logical Minimum (0)
	0x26, 0xFF, 0x00, // Logical Maximum (255)
	0x05, 0x07, //   Usage Page (Kbrd/Keypad)
	0x19, 0x00, //   Usage Minimum (0x00)
	0x2A, 0xFF, 0x00, // Usage Maximum (255)
	0x81, 0x00, //   Input (Data,Array,Abs)
	0xC0, // End Collection
}

func buildUHIDCreate2(name, phys, uniq string, vendor, product uint32, desc []byte) []byte {
	buf := make([]byte, uhidEventSize)
	binary.LittleEndian.PutUint32(buf[0:4], uhidCreate2)
	copy(buf[4:132], []byte(name))
	copy(buf[132:196], []byte(phys))
	copy(buf[196:260], []byte(uniq))
	binary.LittleEndian.PutUint16(buf[260:262], uint16(len(desc)))
	binary.LittleEndian.PutUint16(buf[262:264], busVirtual)
	binary.LittleEndian.PutUint32(buf[264:268], vendor)
	binary.LittleEndian.PutUint32(buf[268:272], product)
	binary.LittleEndian.PutUint32(buf[272:276], 1) // version
	binary.LittleEndian.PutUint32(buf[276:280], 0) // country
	copy(buf[280:], desc)
	return buf
}

func buildUHIDInput2(report []byte) []byte {
	buf := make([]byte, uhidEventSize)
	binary.LittleEndian.PutUint32(buf[0:4], uhidInput2)
	binary.LittleEndian.PutUint16(buf[4:6], uint16(len(report)))
	copy(buf[6:], report)
	return buf
}

func buildUHIDDestroy() []byte {
	buf := make([]byte, uhidEventSize)
	binary.LittleEndian.PutUint32(buf[0:4], uhidDestroy)
	return buf
}

type UHIDDevice struct {
	name string
	file *os.File
	mu   sync.Mutex
	done chan struct{}
}

func OpenUHID(name, uniq string, vendor, product uint32, desc []byte) (*UHIDDevice, error) {
	f, err := os.OpenFile("/dev/uhid", os.O_RDWR, 0)
	if err != nil {
		return nil, fmt.Errorf("open /dev/uhid for %s: %w", name, err)
	}

	ev := buildUHIDCreate2(name, "tabglide/virtual", uniq, vendor, product, desc)
	if _, err := f.Write(ev); err != nil {
		f.Close()
		return nil, fmt.Errorf("UHID_CREATE2 for %s: %w", name, err)
	}

	dev := &UHIDDevice{
		name: name,
		file: f,
		done: make(chan struct{}),
	}
	go dev.readLoop()
	return dev, nil
}

func (d *UHIDDevice) readLoop() {
	buf := make([]byte, uhidEventSize)
	for {
		n, err := d.file.Read(buf)
		if err != nil {
			select {
			case <-d.done:
				return
			default:
				log.Printf("[uhid %s] read ended: %v", d.name, err)
				return
			}
		}
		if n < 4 {
			continue
		}
		evType := binary.LittleEndian.Uint32(buf[0:4])
		switch evType {
		case uhidGetReport:
			if n >= 8 {
				reqID := binary.LittleEndian.Uint32(buf[4:8])
				reply := make([]byte, uhidEventSize)
				binary.LittleEndian.PutUint32(reply[0:4], uhidGetReportReply)
				binary.LittleEndian.PutUint32(reply[4:8], reqID)
				binary.LittleEndian.PutUint16(reply[8:10], 0) // err = 0
				binary.LittleEndian.PutUint16(reply[10:12], 0)
				d.mu.Lock()
				_, _ = d.file.Write(reply)
				d.mu.Unlock()
			}
		case uhidSetReport:
			if n >= 8 {
				reqID := binary.LittleEndian.Uint32(buf[4:8])
				reply := make([]byte, uhidEventSize)
				binary.LittleEndian.PutUint32(reply[0:4], uhidSetReportReply)
				binary.LittleEndian.PutUint32(reply[4:8], reqID)
				binary.LittleEndian.PutUint16(reply[8:10], 0) // err = 0
				d.mu.Lock()
				_, _ = d.file.Write(reply)
				d.mu.Unlock()
			}
		case uhidStart, uhidStop, uhidOpen, uhidClose, uhidOutput:
			// Kernel status / LED notifications; nothing needed.
		}
	}
}

func (d *UHIDDevice) SendReport(report []byte) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.file == nil {
		return fmt.Errorf("device closed")
	}
	_, err := d.file.Write(buildUHIDInput2(report))
	return err
}

func (d *UHIDDevice) Close() {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.file == nil {
		return
	}
	close(d.done)
	_, _ = d.file.Write(buildUHIDDestroy())
	_ = d.file.Close()
	d.file = nil
}

type VirtualInput struct {
	mouse       *UHIDDevice
	keyboard    *UHIDDevice
	mu          sync.Mutex
	mouseBtns   byte
	lastKeyRep  [8]byte
}

func NewVirtualInput() (*VirtualInput, error) {
	mouse, err := OpenUHID("TabGlide Mouse", "tabglide-mouse-1", 0x18D1, 0x4E11, mouseReportDescriptor)
	if err != nil {
		return nil, err
	}
	kb, err := OpenUHID("TabGlide Keyboard", "tabglide-kb-1", 0x18D1, 0x4E12, keyboardReportDescriptor)
	if err != nil {
		mouse.Close()
		return nil, err
	}
	return &VirtualInput{mouse: mouse, keyboard: kb}, nil
}

func (v *VirtualInput) Close() {
	v.ReleaseAll()
	if v.mouse != nil {
		v.mouse.Close()
	}
	if v.keyboard != nil {
		v.keyboard.Close()
	}
}

func clampInt8(val int) int8 {
	if val > 127 {
		return 127
	}
	if val < -127 {
		return -127
	}
	return int8(val)
}

func (v *VirtualInput) MoveMouse(dx, dy int16) {
	v.mu.Lock()
	defer v.mu.Unlock()
	rx := int(dx)
	ry := int(dy)
	for rx != 0 || ry != 0 {
		sx := clampInt8(rx)
		sy := clampInt8(ry)
		rx -= int(sx)
		ry -= int(sy)
		rep := [5]byte{v.mouseBtns, byte(sx), byte(sy), 0, 0}
		_ = v.mouse.SendReport(rep[:])
	}
}

func (v *VirtualInput) SetMouseButtons(mask byte) {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.mouseBtns = mask & 0x1F
	rep := [5]byte{v.mouseBtns, 0, 0, 0, 0}
	_ = v.mouse.SendReport(rep[:])
}

func (v *VirtualInput) ScrollMouse(vWheel, hPan int8) {
	v.mu.Lock()
	defer v.mu.Unlock()
	rep := [5]byte{v.mouseBtns, 0, 0, byte(vWheel), byte(hPan)}
	_ = v.mouse.SendReport(rep[:])
}

func (v *VirtualInput) SetKeyReport(report [8]byte) {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.lastKeyRep = report
	_ = v.keyboard.SendReport(report[:])
}

func (v *VirtualInput) ReleaseAll() {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.mouseBtns = 0
	var zeroMouse [5]byte
	var zeroKey [8]byte
	v.lastKeyRep = zeroKey
	if v.mouse != nil {
		_ = v.mouse.SendReport(zeroMouse[:])
	}
	if v.keyboard != nil {
		_ = v.keyboard.SendReport(zeroKey[:])
	}
}

// PushCursorToEdge slides Android's relative cursor cleanly to the right (or left) edge
// when entering from the Mac, so visual cursor matches the entry edge immediately.
func (v *VirtualInput) PushCursorToEdge(edge byte) {
	v.mu.Lock()
	defer v.mu.Unlock()
	var step int8 = 127
	if edge == EdgeLeft {
		step = -127
	}
	// ~25 * 127 = 3175px, safely exceeds Galaxy Tab S9 FE width (2304px)
	for i := 0; i < 24; i++ {
		rep := [5]byte{v.mouseBtns, byte(step), 0, 0, 0}
		_ = v.mouse.SendReport(rep[:])
	}
}

// TypeASCII types printable ASCII text via UHID keyboard (used for quick clipboard paste).
func (v *VirtualInput) TypeASCII(text string) {
	v.mu.Lock()
	defer v.mu.Unlock()
	var empty [8]byte
	_ = v.keyboard.SendReport(empty[:])
	for _, r := range text {
		mod, code, ok := asciiToHID(r)
		if !ok {
			continue
		}
		rep := [8]byte{mod, 0, code, 0, 0, 0, 0, 0}
		_ = v.keyboard.SendReport(rep[:])
		time.Sleep(4 * time.Millisecond)
		_ = v.keyboard.SendReport(empty[:])
		time.Sleep(4 * time.Millisecond)
	}
}

func asciiToHID(r rune) (mod byte, code byte, ok bool) {
	const leftShift byte = 0x02
	switch {
	case r >= 'a' && r <= 'z':
		return 0, byte(0x04 + (r - 'a')), true
	case r >= 'A' && r <= 'Z':
		return leftShift, byte(0x04 + (r - 'A')), true
	case r >= '1' && r <= '9':
		return 0, byte(0x1E + (r - '1')), true
	case r == '0':
		return 0, 0x27, true
	case r == '\n' || r == '\r':
		return 0, 0x28, true
	case r == '\t':
		return 0, 0x2B, true
	case r == ' ':
		return 0, 0x2C, true
	case r == '-':
		return 0, 0x2D, true
	case r == '_':
		return leftShift, 0x2D, true
	case r == '=':
		return 0, 0x2E, true
	case r == '+':
		return leftShift, 0x2E, true
	case r == '[':
		return 0, 0x2F, true
	case r == '{':
		return leftShift, 0x2F, true
	case r == ']':
		return 0, 0x30, true
	case r == '}':
		return leftShift, 0x30, true
	case r == '\\':
		return 0, 0x31, true
	case r == '|':
		return leftShift, 0x31, true
	case r == ';':
		return 0, 0x33, true
	case r == ':':
		return leftShift, 0x33, true
	case r == '\'':
		return 0, 0x34, true
	case r == '"':
		return leftShift, 0x34, true
	case r == '`':
		return 0, 0x35, true
	case r == '~':
		return leftShift, 0x35, true
	case r == ',':
		return 0, 0x36, true
	case r == '<':
		return leftShift, 0x36, true
	case r == '.':
		return 0, 0x37, true
	case r == '>':
		return leftShift, 0x37, true
	case r == '/':
		return 0, 0x38, true
	case r == '?':
		return leftShift, 0x38, true
	case r == '!':
		return leftShift, 0x1E, true
	case r == '@':
		return leftShift, 0x1F, true
	case r == '#':
		return leftShift, 0x20, true
	case r == '$':
		return leftShift, 0x21, true
	case r == '%':
		return leftShift, 0x22, true
	case r == '^':
		return leftShift, 0x23, true
	case r == '&':
		return leftShift, 0x24, true
	case r == '*':
		return leftShift, 0x25, true
	case r == '(':
		return leftShift, 0x26, true
	case r == ')':
		return leftShift, 0x27, true
	default:
		return 0, 0, false
	}
}
