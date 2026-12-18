package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"devharbor/internal/core"
	"devharbor/internal/project"
)

type receipt struct{ Tool, Version, Vendor, Token string }
type software struct {
	project.Local
	Managed  bool     `json:"managed"`
	Projects []string `json:"projects"`
}

func (a *app) inventory() []software {
	local := project.Discover(a.base())
	protected := map[string][]string{}
	for root, saved := range a.prefs.Projects {
		for _, item := range resolve(saved, project.Report{}, local) {
			protected[item.Home] = append(protected[item.Home], root)
		}
		for _, path := range saved.Paths {
			for _, item := range local {
				if strings.EqualFold(path, item.Home) && !slices.Contains(protected[item.Home], root) {
					protected[item.Home] = append(protected[item.Home], root)
				}
			}
		}
	}
	result := make([]software, 0, len(local))
	for _, item := range local {
		entry := software{Local: item, Projects: protected[item.Home]}
		if strings.EqualFold(filepath.Dir(item.Home), filepath.Join(a.base(), item.Tool)) {
			meta := marker(item.Home)
			entry.Managed = meta.Tool == item.Tool && meta.Version == item.Version
		}
		result = append(result, entry)
	}
	return result
}

// Check ownership for the UI. The core revalidates it immediately before moving files.
func marker(home string) receipt {
	info, err := os.Lstat(home)
	if err != nil || !info.IsDir() {
		return receipt{}
	}
	path := filepath.Join(home, ".devharbor.json")
	info, err = os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > 4096 {
		return receipt{}
	}
	f, err := os.Open(path)
	if err != nil {
		return receipt{}
	}
	defer f.Close()
	var data receipt
	if json.NewDecoder(io.LimitReader(f, 4096)).Decode(&data) != nil || !validKey(data.Tool) || !number.MatchString(data.Version) {
		return receipt{}
	}
	return data
}

func recycleBin(base string) []receipt {
	dir := filepath.Join(base, ".recycle")
	info, err := os.Lstat(dir)
	if err != nil || !info.IsDir() {
		return nil
	}
	files, _ := os.ReadDir(dir)
	var items []receipt
	for _, entry := range files {
		if !entry.IsDir() || !validToken.MatchString(entry.Name()) {
			continue
		}
		meta := marker(filepath.Join(dir, entry.Name()))
		if meta.Tool != "" {
			meta.Token = entry.Name()
			items = append(items, meta)
		}
	}
	return items
}

func (a *app) invoke(ctx context.Context, q core.Request, log func(string)) (core.Event, error) {
	if a.engine != nil {
		return a.engine(ctx, q, log)
	}
	return core.Run(ctx, q, log)
}

var number = regexp.MustCompile("^[1-9][0-9]{0,2}([.](0|[1-9][0-9]{0,4})){0,3}$")
var validToken = regexp.MustCompile("^[a-f0-9]{32}$")

func vendorFor(q request) (string, error) {
	if !validKey(q.Tool) {
		return "", errors.New("不支持的开发工具")
	}
	if q.Tool != "java" {
		return "", nil
	}
	if q.Vendor == "" {
		return "oracle", nil
	}
	if q.Vendor != "oracle" && q.Vendor != "temurin" && q.Vendor != "zulu" {
		return "", errors.New("请选择 Oracle JDK、Temurin 或 Zulu")
	}
	return q.Vendor, nil
}

// A slow release provider must not block task progress, cancellation or project edits.
func (a *app) list(w http.ResponseWriter, r *http.Request, q request) {
	vendor, err := vendorFor(q)
	if err != nil {
		http.Error(w, err.Error(), 400)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
	defer cancel()
	ev, err := a.invoke(ctx, core.Request{Action: "list", Base: a.base(), Tool: q.Tool, Vendor: vendor}, nil)
	if err != nil {
		http.Error(w, err.Error(), 502)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(ev)
}

func (a *app) start(q request) (any, error) {
	if a.job.Running {
		return nil, errors.New("已有任务正在运行")
	}
	args := core.Request{Action: q.Action, Base: a.base()}
	job := task{Action: q.Action, Running: true}
	switch q.Action {
	case "install":
		vendor, err := vendorFor(q)
		if err != nil {
			return nil, err
		}
		if !number.MatchString(q.Version) {
			return nil, errors.New("请选择一个版本，或输入数字版本号")
		}
		args.Tool, args.Version, args.Vendor = q.Tool, q.Version, vendor
		job.Tool, job.Version, job.Vendor = args.Tool, args.Version, args.Vendor
	case "remove":
		for _, item := range a.inventory() {
			if !strings.EqualFold(q.Home, item.Home) || !item.Managed || item.Tool != q.Tool {
				continue
			}
			if len(item.Projects) > 0 {
				return nil, fmt.Errorf("以下项目仍在使用此版本，请先切换绑定：\n%s", strings.Join(item.Projects, "\n"))
			}
			if path := q.Paths[item.Tool]; strings.EqualFold(path, item.Home) {
				return nil, errors.New("当前项目正在使用此版本，请先切换")
			}
			args.Home, args.Tool = item.Home, item.Tool
			job.Tool, job.Home, job.Version, job.Vendor = item.Tool, item.Home, item.Version, item.Vendor
			break
		}
		if args.Home == "" {
			return nil, errors.New("只能移除 DevHarbor 管理的安装")
		}
	case "restore":
		for _, receipt := range a.removed {
			if receipt.Token == q.Token && validToken.MatchString(q.Token) {
				args.Token = q.Token
				job.Tool, job.Version, job.Vendor, job.Token = receipt.Tool, receipt.Version, receipt.Vendor, q.Token
				break
			}
		}
		if args.Token == "" {
			return nil, errors.New("找不到可还原的安装")
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Minute)
	if args.Action == "install" {
		a.cancel = cancel
	}
	job.Logs = []string{job.Tool + " " + job.Version}
	a.job = job
	go func() {
		defer cancel()
		ev, err := a.invoke(ctx, args, func(s string) {
			a.mu.Lock()
			defer a.mu.Unlock()
			a.job.Logs = append(a.job.Logs, s)
			if len(a.job.Logs) > 100 {
				a.job.Logs = a.job.Logs[1:]
			}
		})
		a.mu.Lock()
		defer a.mu.Unlock()
		a.cancel = nil
		a.job.Running = false
		a.job.Cancelling = false
		a.last = time.Now()
		if err != nil {
			a.job.Error = err.Error()
			return
		}
		switch args.Action {
		case "install":
			a.job.Home = ev.Home
			if ev.Version != "" {
				a.job.Version = ev.Version
			}
		case "remove":
			if !validToken.MatchString(ev.Token) {
				a.job.Error = "已移除，但没有收到有效的还原凭据"
				return
			}
			a.removed = append(a.removed, receipt{job.Tool, job.Version, job.Vendor, ev.Token})
		case "restore":
			a.removed = slices.DeleteFunc(a.removed, func(item receipt) bool { return item.Token == args.Token })
			a.job.Home = ev.Home
		}
	}()
	return job, nil
}
