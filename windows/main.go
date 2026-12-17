package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"devharbor/internal/desktop"
	"devharbor/internal/install"
	"devharbor/internal/project"
)

//go:embed web
var content embed.FS

type profile struct {
	Tools map[string]string
	Paths map[string]string
}

type settings struct {
	Projects map[string]profile
	Recent   []string
}

type request struct {
	Action, Root, Tool, Version string
	profile
}

type task struct {
	Running bool
	Logs    []string
	Error   string
}

type app struct {
	dir, host, key string
	quit           chan struct{}
	mu             sync.Mutex
	prefs          settings
	job            task
	cancel         context.CancelFunc
	last           time.Time
}

var tools = []string{"java", "maven", "gradle", "node"}

func main() {
	if err := run(); err != nil {
		desktop.Alert(err.Error())
	}
}

func run() error {
	dir, err := os.UserCacheDir()
	if err != nil {
		return err
	}
	if runtime.GOOS == "windows" {
		dir = os.Getenv("LOCALAPPDATA")
		if !filepath.IsAbs(dir) {
			return errors.New("LOCALAPPDATA unavailable")
		}
	}
	a := &app{dir: filepath.Join(dir, "DevHarbor"), quit: make(chan struct{}), last: time.Now()}
	if err := a.load(); err != nil {
		return fmt.Errorf("DevHarbor settings: %w", err)
	}
	var token [32]byte
	if _, err := rand.Read(token[:]); err != nil {
		return err
	}
	a.key = hex.EncodeToString(token[:])
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer listener.Close()
	a.host = listener.Addr().String()
	srv := http.Server{Handler: a.handler(), ReadHeaderTimeout: 4 * time.Second, ReadTimeout: 10 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16384}
	result := make(chan error, 1)
	go func() { result <- srv.Serve(listener) }()
	url := "http://" + a.host + "/#" + a.key
	if runtime.GOOS == "windows" {
		if err := desktop.OpenURL(url); err != nil {
			return err
		}
	} else {
		fmt.Println(url)
	}
	tick := time.NewTicker(30 * time.Second)
	defer tick.Stop()
	for {
		select {
		case err := <-result:
			return err
		case <-a.quit:
		case <-tick.C:
			a.mu.Lock()
			idle := !a.job.Running && time.Since(a.last) > 5*time.Minute
			a.mu.Unlock()
			if !idle {
				continue
			}
		}
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		return srv.Shutdown(ctx)
	}
}

func (a *app) load() error {
	data, err := os.ReadFile(filepath.Join(a.dir, "projects.json"))
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	if err == nil {
		if err = json.Unmarshal(data, &a.prefs); err != nil {
			return err
		}
	}
	if a.prefs.Projects == nil {
		a.prefs.Projects = make(map[string]profile)
	}
	return nil
}

func (a *app) persist(root string, p *profile) error {
	next := settings{Projects: make(map[string]profile), Recent: []string{root}}
	for path, saved := range a.prefs.Projects {
		next.Projects[path] = saved
	}
	if p != nil {
		next.Projects[root] = *p
	}
	for _, path := range a.prefs.Recent {
		if !strings.EqualFold(path, root) && len(next.Recent) < 10 {
			next.Recent = append(next.Recent, path)
		}
	}
	data, err := json.MarshalIndent(next, "", "  ")
	if err != nil {
		return err
	}
	if err = os.MkdirAll(a.dir, 0700); err != nil {
		return err
	}
	file, err := os.CreateTemp(a.dir, "prefs-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	_, err = file.Write(data)
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err = os.Rename(file.Name(), filepath.Join(a.dir, "projects.json")); err != nil {
		return err
	}
	a.prefs = next
	return nil
}

func (a *app) handler() http.Handler {
	web, _ := fs.Sub(content, "web")
	static := http.FileServer(http.FS(web))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Security-Policy", "default-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		if r.Host != a.host {
			http.Error(w, "host", 403)
			return
		}
		if r.URL.Path != "/api" {
			if r.Method != "GET" {
				http.Error(w, "method", 405)
				return
			}
			static.ServeHTTP(w, r)
			return
		}
		if r.Method != "POST" || r.Header.Get("Origin") != "http://"+a.host ||
			subtle.ConstantTimeCompare([]byte(r.Header.Get("X-DevHarbor")), []byte(a.key)) != 1 {
			http.Error(w, "denied", 403)
			return
		}
		var req request
		dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 32768))
		dec.DisallowUnknownFields()
		if dec.Decode(&req) != nil || dec.Decode(&struct{}{}) != io.EOF {
			http.Error(w, "invalid request", 400)
			return
		}
		if req.Action == "choose" {
			root, err := desktop.Choose()
			if err != nil {
				http.Error(w, err.Error(), 400)
				return
			}
			if root == "" {
				w.Write([]byte("null"))
				return
			}
			req.Action = "scan"
			req.Root = root
		}
		a.mu.Lock()
		defer a.mu.Unlock()
		a.last = time.Now()
		payload, err := a.execute(req)
		if err != nil {
			http.Error(w, err.Error(), 400)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(payload)
	})
}

func (a *app) base() string { return filepath.Join(a.dir, "Tools") }

func (a *app) execute(q request) (any, error) {
	switch q.Action {
	case "status":
		return a.job, nil
	case "cancel":
		if a.cancel != nil {
			a.cancel()
		}
		return a.job, nil
	case "exit":
		if a.job.Running {
			return nil, errors.New("请先停止安装任务")
		}
		select {
		case <-a.quit:
		default:
			close(a.quit)
		}
		return true, nil
	case "install":
		if a.job.Running {
			return nil, errors.New("已有安装任务")
		}
		if err := install.Validate(q.Tool, q.Version); err != nil {
			return nil, err
		}
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Minute)
		a.cancel = cancel
		a.job = task{Running: true, Logs: []string{q.Tool + " " + q.Version}}
		go a.download(ctx, q.Tool, q.Version)
		return a.job, nil
	case "home":
		return map[string]any{"local": project.Discover(a.base()), "recent": a.prefs.Recent, "base": a.base(), "job": a.job}, nil
	case "scan", "save", "terminal", "check":
	default:
		return nil, errors.New("unknown action")
	}
	if !filepath.IsAbs(q.Root) || (runtime.GOOS == "windows" && strings.HasPrefix(q.Root, `\\`)) {
		return nil, errors.New("请使用本机项目绝对路径")
	}
	root := filepath.Clean(q.Root)
	report, err := project.Scan(root)
	if err != nil {
		return nil, err
	}
	if q.Action == "scan" {
		saved, ok := a.prefs.Projects[root]
		if !ok {
			saved = profile{Tools: report.Versions}
		}
		if err := a.persist(root, nil); err != nil {
			return nil, err
		}
		return map[string]any{"root": root, "report": report, "profile": saved, "recent": a.prefs.Recent}, nil
	}
	local := project.Discover(a.base())
	chosen := resolve(q.profile, report, local)
	gradle := report.Wrappers["gradle"]
	if gradle == "" {
		gradle = q.Tools["gradle"]
	}
	conflict := project.Conflict(q.Tools["java"], gradle)
	switch q.Action {
	case "check":
		return map[string]any{"selected": chosen, "conflict": conflict}, nil
	case "save":
		for key, v := range q.Tools {
			if !validKey(key) || len(v) > 80 {
				return nil, errors.New("无效的版本方案")
			}
		}
		for key, path := range q.Paths {
			if path != "" && chosen[key].Home != path {
				return nil, errors.New("请重新选择本机版本")
			}
		}
		return true, a.persist(root, &q.profile)
	}
	if conflict != "" {
		return nil, errors.New(conflict)
	}
	homes := map[string]string{}
	for _, key := range tools {
		if q.Tools[key] == "" || report.Wrappers[key] != "" {
			continue
		}
		if chosen[key].Home == "" {
			return nil, fmt.Errorf("%s %s 未匹配", key, q.Tools[key])
		}
		homes[key] = chosen[key].Home
	}
	return true, desktop.Terminal(root, homes)
}

func validKey(key string) bool {
	for _, k := range tools {
		if k == key {
			return true
		}
	}
	return false
}

func resolve(p profile, r project.Report, local []project.Local) map[string]project.Local {
	selected := map[string]project.Local{}
	for _, item := range local {
		key := item.Tool
		if r.Wrappers[key] != "" || p.Tools[key] == "" || selected[key].Home != "" {
			continue
		}
		if path := p.Paths[key]; path != "" && item.Home != path {
			continue
		}
		if project.Matches(item.Version, p.Tools[key]) {
			selected[key] = item
		}
	}
	return selected
}

func (a *app) download(ctx context.Context, tool, v string) {
	log := func(s string) {
		a.mu.Lock()
		defer a.mu.Unlock()
		a.job.Logs = append(a.job.Logs, s)
		if len(a.job.Logs) > 100 {
			a.job.Logs = a.job.Logs[1:]
		}
	}
	_, err := install.Install(ctx, a.base(), tool, v, log)
	a.mu.Lock()
	defer a.mu.Unlock()
	a.cancel()
	a.cancel = nil
	a.job.Running = false
	a.last = time.Now()
	if err != nil {
		a.job.Error = err.Error()
	}
}
