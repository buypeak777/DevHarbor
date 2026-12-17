package install

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/sha512"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

var versions = map[string]string{"java": "17", "node": "22", "gradle": "8.14.3", "maven": "3.9.11"}

func TestValidate(t *testing.T) {
	for tool, v := range versions {
		if err := Validate(tool, v); err != nil {
			t.Error(err)
		}
	}
	for _, pair := range [][2]string{{"java", "17.0.1"}, {"java", "0"}, {"gradle", "8.09"}, {"maven", "3.9"}, {"node", "22.3"}, {"node", "22/.."}, {"node", "22\n"}, {"node", "２２"}, {"unknown", "8"}} {
		if Validate(pair[0], pair[1]) == nil {
			t.Error(pair)
		}
	}
}

func archive(t *testing.T, names ...string) []byte {
	t.Helper()
	var buf bytes.Buffer
	w := zip.NewWriter(&buf)
	for _, name := range names {
		h := &zip.FileHeader{Name: name}
		if name == "root/link" {
			h.SetMode(os.ModeSymlink | 0700)
		}
		f, err := w.CreateHeader(h)
		if err != nil {
			t.Fatal(err)
		}
		if !strings.HasSuffix(name, "/") {
			if _, err = f.Write([]byte("sample")); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

type mockTransport struct {
	data    []byte
	corrupt bool
}

func (m mockTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	digest := fmt.Sprintf("%x", sha256.Sum256(m.data))
	var body []byte
	switch {
	case req.URL.Host == "api.adoptium.net":
		body = []byte(fmt.Sprintf("[{\"binary\":{\"package\":{\"link\":\"https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17/OpenJDK17U-jdk_x64_windows_hotspot_17.zip\",\"checksum\":\"%s\"}}}]", digest))
	case strings.HasSuffix(req.URL.Path, ".sha512"):
		body = []byte(fmt.Sprintf("%x", sha512.Sum512(m.data)))
	case strings.HasSuffix(req.URL.Path, ".sha256"):
		body = []byte(digest)
	case strings.HasSuffix(req.URL.Path, "SHASUMS256.txt"):
		body = []byte(digest + "  node-v22.11.0-win-x64.zip")
	case strings.HasSuffix(req.URL.Path, ".zip"):
		body = m.data
		if m.corrupt {
			body = []byte("wrong")
		}
	default:
		return nil, errors.New("unexpected URL")
	}
	return &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(body)), ContentLength: int64(len(body))}, nil
}

func TestInstall(t *testing.T) {
	for tool, version := range versions {
		t.Run(tool, func(t *testing.T) {
			base := t.TempDir()
			names := []string{"root/", "root/bin/"}
			for _, name := range commands[tool] {
				names = append(names, "root/"+name)
			}
			client := &http.Client{Transport: mockTransport{archive(t, names...), false}}
			home, err := install(t.Context(), base, tool, version, nil, client)
			if err != nil {
				t.Fatal(err)
			}
			if home != filepath.Join(base, tool, version) {
				t.Fatal(home)
			}
			for _, name := range commands[tool] {
				if _, err := os.Stat(filepath.Join(home, name)); err != nil {
					t.Fatal(err)
				}
			}
			if _, err := Install(t.Context(), base, tool, version, nil); err == nil || !strings.Contains(err.Error(), "目标已存在") {
				t.Fatal(err)
			}
		})
	}
}

func TestRejectUnsafeZip(t *testing.T) {
	for _, name := range []string{"root/../other", "root/C:/data", "root/aux.txt", "root/COM1", "root/node.exe:payload", "root/a\\b", "root/./x", "/root/abs", "root/trailing.", "root/trailing ", "root/NODE.EXE", "root/link", "extra/file"} {
		dir := t.TempDir()
		src := filepath.Join(dir, "bad.zip")
		if err := os.WriteFile(src, archive(t, "root/node.exe", name), 0600); err != nil {
			t.Fatal(err)
		}
		if err := unpack(t.Context(), src, filepath.Join(dir, "home"), "node"); err == nil {
			t.Errorf("accepted %s", name)
		}
	}
}

func TestFailuresLeaveNoInstall(t *testing.T) {
	for _, mode := range []string{"checksum", "missing-javac", "cancel"} {
		t.Run(mode, func(t *testing.T) {
			base := t.TempDir()
			client := &http.Client{Transport: mockTransport{archive(t, "root/bin/java.exe"), mode == "checksum"}}
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			log := func(line string) {
				if mode == "cancel" && strings.Contains(line, "正在解压") {
					cancel()
				}
			}
			_, err := install(ctx, base, "java", "17", log, client)
			want := map[string]string{"checksum": "校验和", "missing-javac": "javac", "cancel": "context canceled"}[mode]
			if err == nil || !strings.Contains(err.Error(), want) {
				t.Fatal(err)
			}
			left, err := os.ReadDir(filepath.Join(base, "java"))
			if err != nil || len(left) != 0 {
				t.Fatal(left, err)
			}
		})
	}
}

func TestOfficialMetadata(t *testing.T) {
	if os.Getenv("DEVHARBOR_CHECK_RELEASES") != "1" {
		t.Skip("live metadata only")
	}
	for tool, version := range versions {
		t.Run(tool, func(t *testing.T) {
			t.Parallel()
			pkg, err := resolve(t.Context(), officialClient, tool, version)
			if err != nil {
				t.Fatal(err)
			}
			t.Log(pkg.name(), len(pkg.digest)*4)
		})
	}
}
