// Package core speaks the line-delimited JSON protocol of the bundled Python engine.
package core

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"time"
)

type Request struct {
	Action   string `json:"action"`
	Tool     string `json:"tool,omitempty"`
	Version  string `json:"version,omitempty"`
	Vendor   string `json:"vendor,omitempty"`
	Base     string `json:"base"`
	Home     string `json:"home,omitempty"`
	Token    string `json:"token,omitempty"`
	Cancel   string `json:"cancel,omitempty"`
	Platform string `json:"platform"`
}

type Event struct {
	Event    string   `json:"event"`
	Message  string   `json:"message"`
	Versions []string `json:"versions,omitempty"`
	Home     string   `json:"home,omitempty"`
	Version  string   `json:"version,omitempty"`
	Vendor   string   `json:"vendor,omitempty"`
	Token    string   `json:"token,omitempty"`
}

func executable() (string, error) {
	if path, ok := os.LookupEnv("DEVHARBOR_CORE"); ok {
		if !filepath.IsAbs(path) {
			return "", errors.New("DEVHARBOR_CORE 需要指定绝对路径")
		}
		return path, nil
	}
	path, err := os.Executable()
	if err != nil {
		return "", err
	}
	return filepath.Join(filepath.Dir(path), "harbor-core.exe"), nil
}

func Run(ctx context.Context, req Request, progress func(string)) (Event, error) {
	path, err := executable()
	if err != nil {
		return Event{}, err
	}
	cmd := exec.CommandContext(ctx, path)
	cmd.Dir = filepath.Dir(path)
	hideConsole(cmd)
	req.Platform = "windows-x64"
	if req.Action == "install" {
		dir, err := os.MkdirTemp("", "devharbor-cancel-*")
		if err != nil {
			return Event{}, err
		}
		defer os.RemoveAll(dir)
		req.Cancel = filepath.Join(dir, "cancel")
		// Let the engine discard staging files and finish any atomic publish.
		cmd.Cancel = func() error { return os.WriteFile(req.Cancel, []byte("1"), 0600) }
		cmd.WaitDelay = 75 * time.Second
	}
	data, err := json.Marshal(req)
	if err != nil {
		return Event{}, err
	}
	cmd.Stdin = bytes.NewReader(append(data, '\n'))
	out, err := cmd.StdoutPipe()
	if err != nil {
		return Event{}, err
	}
	if err := cmd.Start(); err != nil {
		return Event{}, fmt.Errorf("无法启动 Python 引擎，请检查 harbor-core.exe 及其依赖是否完整：%w", err)
	}
	var result Event
	scanner := bufio.NewScanner(out)
	scanner.Buffer(make([]byte, 4096), 2<<20)
	for scanner.Scan() {
		var ev Event
		if err := json.Unmarshal(scanner.Bytes(), &ev); err != nil || result.Event != "" {
			result = Event{Event: "error", Message: "引擎响应格式异常"}
			continue
		}
		switch ev.Event {
		case "progress":
			if progress != nil && ev.Message != "" {
				progress(ev.Message)
			}
		case "result", "error":
			result = ev
		default:
			result = Event{Event: "error", Message: "无法识别引擎响应"}
		}
	}
	if scanner.Err() != nil {
		out.Close()
	}
	runErr := cmd.Wait()
	if result.Event == "result" && scanner.Err() == nil && cmd.ProcessState.Success() {
		return result, nil
	}
	if ctx.Err() == context.Canceled {
		return Event{}, errors.New("已取消")
	}
	if ctx.Err() == context.DeadlineExceeded {
		return Event{}, errors.New("操作超时，请检查网络后重试")
	}
	if result.Event == "error" && result.Message != "" {
		return Event{}, errors.New(result.Message)
	}
	if runErr != nil {
		return Event{}, fmt.Errorf("引擎异常退出：%w", runErr)
	}
	return Event{}, errors.New("未收到引擎的执行结果")
}
