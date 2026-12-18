package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"devharbor/internal/project"
)

func fixture(t *testing.T) *app {
	t.Helper()
	for _, key := range []string{"PATH", "JAVA_HOME", "MAVEN_HOME", "M2_HOME", "GRADLE_HOME", "NODE_HOME", "NVM_HOME", "NVM_SYMLINK", "ProgramFiles", "ProgramFiles(x86)"} {
		t.Setenv(key, "")
	}
	a := &app{host: "127.0.0.1:45678", key: "fixture-key", dir: t.TempDir(), quit: make(chan struct{})}
	if err := a.load(); err != nil {
		t.Fatal(err)
	}
	return a
}

func simulate(a *app, method, path, body string, alter func(*http.Request)) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, "http://"+a.host+path, strings.NewReader(body))
	req.Header.Set("Origin", "http://"+a.host)
	req.Header.Set("X-DevHarbor", a.key)
	if alter != nil {
		alter(req)
	}
	w := httptest.NewRecorder()
	a.handler().ServeHTTP(w, req)
	return w
}

func TestRequestAccess(t *testing.T) {
	a := fixture(t)
	for _, tc := range []struct {
		name  string
		alter func(*http.Request)
	}{
		{"missing token", func(r *http.Request) { r.Header.Del("X-DevHarbor") }},
		{"wrong token", func(r *http.Request) { r.Header.Set("X-DevHarbor", "wrong-token") }},
		{"missing origin", func(r *http.Request) { r.Header.Del("Origin") }},
		{"wrong origin", func(r *http.Request) { r.Header.Set("Origin", "http://127.0.0.1:8888") }},
		{"wrong host", func(r *http.Request) { r.Host = "localhost:45678" }},
	} {
		w := simulate(a, "POST", "/api", `{"Action":"exit"}`, tc.alter)
		if w.Code != 403 {
			t.Errorf("%s returned %d", tc.name, w.Code)
		}
		select {
		case <-a.quit:
			t.Fatal("unauthorized exit")
		default:
		}
	}
	w := simulate(a, "POST", "/api", `{"Action":"status"}`, nil)
	if w.Code != 200 || !json.Valid(w.Body.Bytes()) || w.Header().Get("Content-Type") != "application/json" {
		t.Fatal(w)
	}
	if simulate(a, "GET", "/api", "", nil).Code != 403 {
		t.Fatal("accepted GET on API")
	}
}

func TestStaticAndInvalidInput(t *testing.T) {
	a := fixture(t)
	index := simulate(a, "GET", "/", "", func(r *http.Request) { r.Header.Del("Origin"); r.Header.Del("X-DevHarbor") })
	if index.Code != 200 || !strings.Contains(index.Header().Get("Content-Type"), "text/html") || strings.Contains(index.Body.String(), a.key) {
		t.Fatal("invalid index")
	}
	if index.Header().Get("Cache-Control") != "no-store" || !strings.Contains(index.Header().Get("Content-Security-Policy"), "frame-ancestors 'none'") {
		t.Fatal("missing browser restrictions")
	}
	if simulate(a, "POST", "/", "", nil).Code != 405 || simulate(a, "GET", "/missing", "", nil).Code != 404 {
		t.Fatal("invalid static route")
	}
	for _, body := range []string{`{"Action":"unknown"}`, `{"Action":"status","Unexpected":1}`, `{"Action":"status"}{}`, `{"Action":"scan","Root":"relative"}`, `{"Action":"status","Root":"` + strings.Repeat("a", 32768) + `"}`} {
		w := simulate(a, "POST", "/api", body, nil)
		if w.Code != 400 {
			t.Errorf("unexpected response %d", w.Code)
		}
	}
}

func writeFixture(t *testing.T, dir, file, body string) {
	t.Helper()
	name := filepath.Join(dir, file)
	if err := os.MkdirAll(filepath.Dir(name), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(name, []byte(body), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestProjectPreferences(t *testing.T) {
	a := fixture(t)
	root := t.TempDir()
	other := t.TempDir()
	writeFixture(t, root, ".java-version", "17")
	writeFixture(t, other, ".java-version", "11")
	for _, file := range []string{"java/21/bin/java.exe", "java/21/bin/javac.exe"} {
		writeFixture(t, a.base(), file, "")
	}
	home := filepath.Join(a.base(), "java", "21")
	bound := profile{Tools: map[string]string{"java": "21"}, Paths: map[string]string{"java": home}}
	data, err := json.Marshal(request{Action: "save", Root: root, profile: bound})
	if err != nil {
		t.Fatal(err)
	}
	if w := simulate(a, "POST", "/api", string(data), nil); w.Code != 200 {
		t.Fatal(w.Body)
	}
	loaded := &app{dir: a.dir}
	if err := loaded.load(); err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(loaded.prefs.Projects[root], bound) {
		t.Fatal(loaded.prefs)
	}
	for _, test := range []struct{ path, java string }{{other, "11"}, {root, "21"}, {root, "21"}} {
		result, err := loaded.execute(request{Action: "scan", Root: test.path})
		if err != nil {
			t.Fatal(err)
		}
		if result.(map[string]any)["profile"].(profile).Tools["java"] != test.java {
			t.Fatal(result)
		}
	}
	if !reflect.DeepEqual(loaded.prefs.Recent, []string{root, other}) {
		t.Fatal(loaded.prefs)
	}
	for _, invalid := range []profile{
		{Tools: bound.Tools, Paths: map[string]string{"java": filepath.Join(root, "unknown")}},
		{Tools: map[string]string{"node": strings.Repeat("8", 81)}},
		{Tools: map[string]string{"unexpected": "1"}},
	} {
		if _, err := loaded.execute(request{Action: "save", Root: root, profile: invalid}); err == nil {
			t.Fatal("invalid profile accepted")
		}
	}
	if !reflect.DeepEqual(loaded.prefs.Projects[root], bound) {
		t.Fatal("failed save altered binding")
	}
}

func TestResolveUsesWrapperAndPinnedPath(t *testing.T) {
	local := []project.Local{
		{Tool: "java", Version: "21.0.2", Home: "first", Vendor: "oracle"},
		{Tool: "java", Version: "21.0.1", Home: "second"},
		{Tool: "gradle", Version: "8.5", Home: "global"},
	}
	p := profile{Tools: map[string]string{"java": "21", "gradle": "8.5"}, Paths: map[string]string{"java": "second"}}
	report := project.Report{Wrappers: map[string]string{"gradle": "8.4"}}
	chosen := resolve(p, report, local)
	if len(chosen) != 1 || chosen["java"].Home != "second" {
		t.Fatal(chosen)
	}
	p.Paths["java"] = "missing"
	if len(resolve(p, report, local)) != 0 {
		t.Fatal("pinned path replaced unexpectedly")
	}
	p.Paths = nil
	if resolve(p, report, local)["java"].Home != "first" {
		t.Fatal("wrong default")
	}
	a := fixture(t)
	root := t.TempDir()
	writeFixture(t, root, "gradlew.bat", "")
	writeFixture(t, root, "gradle/wrapper/gradle-wrapper.properties", "distributionUrl=https://example.invalid/gradle-8.4-bin.zip")
	result, err := a.execute(request{Action: "check", Root: root, profile: p})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(result.(map[string]any)["conflict"].(string), "8.4") {
		t.Fatal(result)
	}
}

func TestInstallValidationAndExit(t *testing.T) {
	a := fixture(t)
	for _, in := range []request{{Action: "install", Tool: "unknown", Version: "17"}, {Action: "install", Tool: "java", Version: "bad"}} {
		if _, err := a.execute(in); err == nil || a.job.Running || a.cancel != nil {
			t.Fatal("invalid install was started")
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	a.job.Running = true
	a.cancel = cancel
	if _, err := a.execute(request{Action: "exit"}); err == nil {
		t.Fatal("exit accepted while busy")
	}
	select {
	case <-a.quit:
		t.Fatal("quit prematurely")
	default:
	}
	if _, err := a.execute(request{Action: "cancel"}); err != nil || ctx.Err() == nil {
		t.Fatal("cancel failed")
	}
	a.job.Running = false
	for i := 0; i < 2; i++ {
		if _, err := a.execute(request{Action: "exit"}); err != nil {
			t.Fatal(err)
		}
		select {
		case <-a.quit:
		default:
			t.Fatal("no exit signal")
		}
	}
}
