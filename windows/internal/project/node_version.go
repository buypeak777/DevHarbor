package project

import (
	"bytes"
	"debug/pe"
	"encoding/binary"
	"fmt"
	"os"
)

// Official Windows ZIPs omit node_version.h. Read the version resource without
// launching a binary found on PATH or trusting a major-only directory name.
func nodeFileVersion(root *os.Root) string {
	file, err := root.Open("node.exe")
	if err != nil {
		return ""
	}
	defer file.Close()
	image, err := pe.NewFile(file)
	if err != nil {
		return ""
	}
	section := image.Section(".rsrc")
	if section == nil || section.Size > 16<<20 {
		return ""
	}
	data, err := section.Data()
	if err != nil {
		return ""
	}
	return fixedVersion(data)
}

func fixedVersion(data []byte) string {
	// VS_VERSIONINFO has a 6-byte header, UTF-16 key and a DWORD-aligned VS_FIXEDFILEINFO.
	key := []byte("V\x00S\x00_\x00V\x00E\x00R\x00S\x00I\x00O\x00N\x00_\x00I\x00N\x00F\x00O\x00\x00\x00")
	le := binary.LittleEndian
	for cursor := 0; cursor < len(data); {
		pos := bytes.Index(data[cursor:], key)
		if pos < 0 {
			return ""
		}
		start := cursor + pos - 6
		cursor += pos + len(key)
		if start < 0 || start%4 != 0 || len(data)-start < 92 {
			continue
		}
		resource := data[start:]
		size := int(le.Uint16(resource))
		if size < 92 || size > len(resource) || le.Uint16(resource[2:]) != 52 || le.Uint16(resource[4:]) != 0 {
			continue
		}
		info := resource[40:92]
		if le.Uint32(info) != 0xFEEF04BD || le.Uint32(info[4:]) != 0x10000 {
			continue
		}
		high, low := le.Uint32(info[8:]), le.Uint32(info[12:])
		version := fmt.Sprintf("%d.%d.%d", high>>16, high&0xffff, low>>16)
		if numeric.MatchString(version) {
			return version
		}
	}
	return ""
}
