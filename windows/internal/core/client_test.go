package core

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"testing"
	"time"
)

func TestMain(m *testing.M) {
	if os.Getenv("DEVHARBOR_ENGINE_TEST") != "1" {
		os.Exit(m.Run())
	}
	var request Request
	if err := json.NewDecoder(os.Stdin).Decode(&request); err != nil || request.Platform != "windows-x64" {
		os.Exit(2)
	}
	switch request.Action {
	case "list":
		fmt.Println("{\"event\":\"result\",\"versions\":[\"17.0.11\"]}")
	case "install":
		fmt.Println("{\"event\":\"progress\",\"message\":\"下载 65%\"}")
		if request.Cancel == "" {
			os.Exit(3)
		}
		for i := 0; i < 100; i++ {
			if _, err := os.Stat(request.Cancel); err == nil {
				fmt.Println("{\"event\":\"error\",\"message\":\"已取消\"}")
				os.Exit(1)
			}
			time.Sleep(10 * time.Millisecond)
		}
		os.Exit(4)
	case "error":
		fmt.Println("{\"event\":\"error\",\"message\":\"校验和不符\"}")
		os.Exit(1)
	default:
		fmt.Println("invalid")
	}
	os.Exit(0)
}

func useTestProcess(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("DEVHARBOR_CORE", exe)
	t.Setenv("DEVHARBOR_ENGINE_TEST", "1")
}

func TestCoreProtocol(t *testing.T) {
	useTestProcess(t)
	ev, err := Run(t.Context(), Request{Action: "list"}, nil)
	if err != nil || len(ev.Versions) != 1 || ev.Versions[0] != "17.0.11" {
		t.Fatal(ev, err)
	}
	if _, err = Run(t.Context(), Request{Action: "error"}, nil); err == nil || !strings.Contains(err.Error(), "校验和不符") {
		t.Fatal(err)
	}
	if _, err = Run(t.Context(), Request{Action: "unknown"}, nil); err == nil {
		t.Fatal("invalid output accepted")
	}
}

func TestCancellationMarker(t *testing.T) {
	useTestProcess(t)
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	var msg string
	_, err := Run(ctx, Request{Action: "install"}, func(s string) { msg = s; cancel() })
	if msg != "下载 65%" || err == nil || err.Error() != "已取消" {
		t.Fatal(msg, err)
	}
}

func TestNoPathLookup(t *testing.T) {
	t.Setenv("DEVHARBOR_CORE", "harbor-core.exe")
	if _, err := Run(t.Context(), Request{}, nil); err == nil {
		t.Fatal("relative executable accepted")
	}
}
