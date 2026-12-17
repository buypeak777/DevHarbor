package desktop

import (
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"unicode/utf16"
)

func TestLocalURL(t *testing.T) {
	if !localURL("http://127.0.0.1:51232/#a9_Q-e") {
		t.Fatal("valid URL rejected")
	}
	for _, raw := range []string{
		"file:///app", "http://localhost:42/#x", "http://127.0.0.1:0/#x",
		"http://127.0.0.1:65099/#", "http://127.0.0.1:65536/#x",
		"http://user@127.0.0.1:9/#x", "http://127.0.0.1:8/?other#x",
		"http://127.0.0.1:7777/#x&other", "http://127.0.0.1:8/#x%20",
	} {
		if localURL(raw) {
			t.Errorf("unsafe URL accepted %q", raw)
		}
	}
}

func toolFile(t *testing.T, path string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, nil, 0600); err != nil {
		t.Fatal(err)
	}
}

func TestTerminalEnvironment(t *testing.T) {
	dir := t.TempDir()
	root := filepath.Join(dir, "项目 & demo %TMP%")
	toolFile(t, filepath.Join(root, "java.exe"))
	homes := map[string]string{}
	for _, v := range tools {
		home := filepath.Join(dir, v.name+" & kit")
		homes[v.name] = home
		if v.name != "node" {
			home = filepath.Join(home, "bin")
		}
		toolFile(t, filepath.Join(home, v.command))
	}
	system := filepath.Join(dir, "Windows", "System32")
	data, err := terminalEnv(root, homes, system, []string{"Path=bad", "USERPROFILE=me", "JAVACMD=bad", "ComSpec=bad", "PROMPT=bad", "JAVA_TOOL_OPTIONS=bad"})
	if err != nil {
		t.Fatal(err)
	}
	block := string(utf16.Decode(data))
	if !strings.HasSuffix(block, "\x00\x00") || strings.Contains(block, "bad") {
		t.Fatal("broken environment")
	}
	entries := strings.Split(strings.TrimSuffix(block, "\x00\x00"), "\x00")
	if !sort.StringsAreSorted(entries) {
		t.Fatal("unsorted environment")
	}
	env := map[string]string{}
	for _, line := range entries {
		key, val, _ := strings.Cut(line, "=")
		env[key] = val
	}
	for k, v := range homes {
		if env[strings.ToUpper(k)+"_HOME"] != v {
			t.Errorf("wrong home %s", k)
		}
	}
	bins := strings.Split(env["PATH"], ";")
	if len(bins) < 5 || bins[0] != filepath.Join(homes["java"], "bin") || bins[3] != homes["node"] || bins[4] != system || strings.Contains(env["PATH"], root) {
		t.Fatal("unexpected PATH")
	}
	if env["USERPROFILE"] != "me" || env["COMSPEC"] != filepath.Join(system, "cmd.exe") || env["NODEFAULTCURRENTDIRECTORYINEXEPATH"] != "1" {
		t.Fatal("unsafe cmd environment")
	}
}

func TestRejectInvalidTools(t *testing.T) {
	root := t.TempDir()
	toolFile(t, filepath.Join(root, "node.exe"))
	for _, homes := range []map[string]string{nil, {"unknown": root}, {"node": root}, {"java": root}, {"node": "relative"}, {"node": root + ";bad"}} {
		if _, err := terminalEnv(root, homes, root, nil); err == nil {
			t.Fatal("accepted invalid tools")
		}
	}
}
