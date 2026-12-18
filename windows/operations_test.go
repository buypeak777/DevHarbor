package main

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"devharbor/internal/core"
)

func awaitJob(t *testing.T, a *app) task {
	t.Helper()
	for i := 0; i < 300; i++ {
		a.mu.Lock()
		job := a.job
		a.mu.Unlock()
		if !job.Running {
			return job
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("job still running")
	return task{}
}

func TestIndependentCatalogAndCancellation(t *testing.T) {
	a := fixture(t)
	ready := make(chan struct{})
	a.engine = func(ctx context.Context, r core.Request, log func(string)) (core.Event, error) {
		if r.Action == "list" && r.Vendor == "zulu" {
			return core.Event{Versions: []string{"17.0.8"}}, nil
		}
		if r.Action == "install" && r.Version == "17.0.8" && r.Vendor == "zulu" {
			log("45%")
			close(ready)
			<-ctx.Done()
			return core.Event{}, errors.New("已取消")
		}
		return core.Event{}, errors.New("bad request")
	}
	start := "{\"action\":\"install\",\"tool\":\"java\",\"vendor\":\"zulu\",\"version\":\"17.0.8\"}"
	if w := simulate(a, "POST", "/api", start, nil); w.Code != 200 {
		t.Fatal(w.Body)
	}
	select {
	case <-ready:
	case <-time.After(time.Second):
		t.Fatal("no progress")
	}
	if w := simulate(a, "POST", "/api", start, nil); w.Code != 400 {
		t.Fatal("duplicate install accepted")
	}
	list := "{\"action\":\"list\",\"tool\":\"java\",\"vendor\":\"zulu\"}"
	if w := simulate(a, "POST", "/api", list, nil); w.Code != 200 || !strings.Contains(w.Body.String(), "17.0.8") {
		t.Fatal(w.Body)
	}
	if w := simulate(a, "POST", "/api", "{\"action\":\"cancel\"}", nil); w.Code != 200 {
		t.Fatal(w.Body)
	}
	job := awaitJob(t, a)
	if job.Error != "已取消" || job.Logs[1] != "45%" || a.cancel != nil {
		t.Fatal(job)
	}
	a.engine = func(context.Context, core.Request, func(string)) (core.Event, error) {
		return core.Event{Home: "jdk", Version: "17.0.8"}, nil
	}
	if w := simulate(a, "POST", "/api", start, nil); w.Code != 200 {
		t.Fatal(w.Body)
	}
	if job := awaitJob(t, a); job.Error != "" || job.Home != "jdk" {
		t.Fatal(job)
	}
}

func TestOracleDefaultAndExplicitSelection(t *testing.T) {
	a := fixture(t)
	for _, name := range []string{"25.0.2-oracle", "25.0.4-openjdk", "25.0.5-temurin", "25.0.8-zulu", "25.0.1-plain"} {
		for _, file := range []string{"bin/java.exe", "bin/javac.exe"} {
			writeFixture(t, a.base(), "java/"+name+"/"+file, "")
		}
		implementor := "Oracle Corporation"
		if strings.HasSuffix(name, "temurin") {
			implementor = "Eclipse Adoptium"
		}
		if strings.HasSuffix(name, "zulu") {
			implementor = "Azul Systems, Inc."
		}
		release := "JAVA_VERSION=\"" + strings.Split(name, "-")[0] + "\"\nIMPLEMENTOR=\"" + implementor + "\""
		writeFixture(t, a.base(), "java/"+name+"/release", release)
	}
	writeFixture(t, a.base(), "java/25.0.2-oracle/legal/java.base/LICENSE", "Oracle No-Fee Terms and Conditions")
	p := profile{Tools: map[string]string{"java": "25"}}
	root := t.TempDir()
	check := func(want string) {
		t.Helper()
		data, err := a.execute(request{Action: "check", Root: root, profile: p})
		if err != nil {
			t.Fatal(err)
		}
		b, _ := json.Marshal(data)
		var got struct {
			Selected map[string]struct{ Vendor string }
		}
		if err := json.Unmarshal(b, &got); err != nil || got.Selected["java"].Vendor != want {
			t.Fatal(string(b), err)
		}
	}
	check("oracle")
	p.Paths = map[string]string{"java": filepath.Join(a.base(), "java", "25.0.4-openjdk")}
	check("openjdk")
	p.Paths["java"] = filepath.Join(a.base(), "java", "25.0.5-temurin")
	check("temurin")
	p.Paths["java"] = filepath.Join(a.base(), "java", "25.0.8-zulu")
	check("zulu")
	p.Paths = nil
	p.Tools["java"] = "25.0.1"
	check("")
	a.engine = func(ctx context.Context, r core.Request, log func(string)) (core.Event, error) {
		if r.Vendor != "oracle" {
			return core.Event{}, errors.New("incorrect vendor")
		}
		return core.Event{Versions: []string{"25.0.2"}}, nil
	}
	if w := simulate(a, "POST", "/api", "{\"action\":\"list\",\"tool\":\"java\"}", nil); w.Code != 200 {
		t.Fatal(w.Body)
	}
	if w := simulate(a, "POST", "/api", "{\"action\":\"install\",\"tool\":\"java\",\"version\":\"25\"}", nil); w.Code != 200 {
		t.Fatal(w.Body)
	}
	if job := awaitJob(t, a); job.Error != "" || job.Vendor != "oracle" {
		t.Fatal(job)
	}
}

func TestProtectAndRestoreManagedTool(t *testing.T) {
	a := fixture(t)
	home := filepath.Join(a.base(), "java", "17.0.8-zulu")
	for _, file := range []string{"bin/java.exe", "bin/javac.exe"} {
		writeFixture(t, home, file, "")
	}
	req := request{Action: "remove", Home: home, Tool: "java"}
	if _, err := a.execute(req); err == nil {
		t.Fatal("unmanaged tool accepted")
	}
	metadata := "{\"tool\":\"java\",\"version\":\"17.0.8\",\"vendor\":\"zulu\"}"
	writeFixture(t, home, ".devharbor.json", metadata)
	a.prefs.Projects["api"] = profile{Tools: map[string]string{"java": "17"}, Paths: map[string]string{"java": home}}
	if _, err := a.execute(req); err == nil || !strings.Contains(err.Error(), "api") {
		t.Fatal(err)
	}
	delete(a.prefs.Projects, "api")
	token := strings.Repeat("a", 32)
	a.engine = func(context.Context, core.Request, func(string)) (core.Event, error) {
		return core.Event{Token: token}, nil
	}
	if _, err := a.execute(req); err != nil {
		t.Fatal(err)
	}
	if job := awaitJob(t, a); job.Error != "" || a.removed[0].Token != token {
		t.Fatal(job)
	}
	writeFixture(t, filepath.Join(a.base(), ".recycle", token), ".devharbor.json", metadata)
	if err := a.load(); err != nil || len(a.removed) != 1 {
		t.Fatal(err)
	}
	if _, err := a.execute(request{Action: "restore", Token: "../"}); err == nil {
		t.Fatal("unsafe receipt accepted")
	}
	if _, err := a.execute(request{Action: "restore", Token: token}); err != nil {
		t.Fatal(err)
	}
	if job := awaitJob(t, a); job.Error != "" || len(a.removed) != 0 {
		t.Fatal(job)
	}
}

func TestProjectDeclarationChanges(t *testing.T) {
	a := fixture(t)
	root := t.TempDir()
	writeFixture(t, root, ".java-version", "17")
	writeFixture(t, root, ".nvmrc", "22")
	p := profile{Tools: map[string]string{"java": "17.0.9", "node": "22.24.0"}}
	_, err := a.execute(request{Root: root, Action: "save", profile: p})
	if err != nil {
		t.Fatal(err)
	}
	if err := a.load(); err != nil {
		t.Fatal(err)
	}
	writeFixture(t, root, ".java-version", "21")
	result, err := a.execute(request{Root: root, Action: "scan"})
	if err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(result)
	var got struct {
		Profile profile
		Changed []string
	}
	if err := json.Unmarshal(data, &got); err != nil {
		t.Fatal(err)
	}
	if len(got.Changed) != 1 || got.Changed[0] != "java" || got.Profile.Tools["java"] != "21" || got.Profile.Tools["node"] != "22.24.0" {
		t.Fatal(got)
	}
	if a.prefs.Projects[root].Tools["java"] != "17.0.9" {
		t.Fatal("scan changed saved profile")
	}
	if _, err := a.execute(request{Root: root, Action: "save", profile: p, Declared: a.prefs.Declarations[root]}); err == nil {
		t.Fatal("stale save accepted")
	}
}
