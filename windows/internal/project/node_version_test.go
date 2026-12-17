package project

import (
	"encoding/binary"
	"testing"
	"unicode/utf16"
)

func TestWindowsNodePatchVersion(t *testing.T) {
	data := make([]byte, 92)
	le := binary.LittleEndian
	le.PutUint16(data, 92)
	le.PutUint16(data[2:], 52)
	for i, c := range utf16.Encode([]rune("VS_VERSION_INFO")) {
		le.PutUint16(data[6+i*2:], c)
	}
	le.PutUint32(data[40:], 0xFEEF04BD)
	le.PutUint32(data[44:], 0x10000)
	le.PutUint32(data[48:], 22<<16|24)
	le.PutUint32(data[52:], 3<<16)
	if got := fixedVersion(data); got != "22.24.3" || !Matches(got, "22") || Matches(got, "22.24.4") {
		t.Fatal(got)
	}
	le.PutUint32(data[52:], 0)
	if got := fixedVersion(data); got != "22.24.0" {
		t.Fatal(got)
	}
	for n := 0; n < len(data); n++ {
		if fixedVersion(data[:n]) != "" {
			t.Fatal("truncated resource accepted")
		}
	}
	data[40] = 0
	if fixedVersion(data) != "" {
		t.Fatal("invalid signature accepted")
	}
}
