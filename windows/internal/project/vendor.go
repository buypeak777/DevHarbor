package project

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
)

// Both Oracle JDK and Oracle OpenJDK may report IMPLEMENTOR="Oracle Corporation".
// Only use positive branding or license evidence for an automatic Oracle match.
func javaVendor(home, base, version string) string {
	root, err := os.OpenRoot(home)
	if err != nil {
		return "unknown"
	}
	defer root.Close()
	if strings.EqualFold(filepath.Dir(home), filepath.Join(base, "java")) {
		if raw, err := read(root, ".devharbor.json"); err == nil {
			var meta struct{ Tool, Vendor, Version string }
			if json.Unmarshal([]byte(raw), &meta) == nil && meta.Tool == "java" && version == meta.Version {
				switch meta.Vendor {
				case "oracle", "temurin", "zulu":
					return meta.Vendor
				}
			}
		}
	}
	raw, err := read(root, "release")
	if err != nil {
		return "unknown"
	}
	text := strings.ToLower(raw)
	implementor := capture(text, "(?m)^implementor=[\"']?([^\"'\\r\\n]+)")
	switch {
	case strings.Contains(implementor, "adoptium") || strings.Contains(text, "temurin"):
		return "temurin"
	case strings.Contains(implementor, "azul") || strings.Contains(text, "zulu"):
		return "zulu"
	case strings.Contains(implementor, "oracle"):
		if strings.Contains(text, "openjdk") || strings.Contains(strings.ToLower(filepath.Base(home)), "openjdk") {
			return "openjdk"
		}
		if strings.Contains(text, "java(tm)") || strings.Contains(text, "oracle jdk") {
			return "oracle"
		}
		for _, filename := range []string{"LICENSE", "legal/java.base/LICENSE"} {
			if data, err := read(root, filename); err == nil {
				license := strings.ToLower(data)
				if strings.Contains(license, "oracle no-fee") || strings.Contains(license, "oracle technology network license") || strings.Contains(license, "oracle binary code license") {
					return "oracle"
				}
				if strings.Contains(license, "gnu general public license") {
					return "openjdk"
				}
			}
		}
		return "unknown"
	case implementor != "":
		return "other"
	}
	return "unknown"
}
