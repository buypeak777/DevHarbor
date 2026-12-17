package desktop

import (
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"unicode/utf16"
)

var fragment = regexp.MustCompile("^[A-Za-z0-9_-]+$")

func localURL(raw string) bool {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() != "127.0.0.1" || !fragment.MatchString(u.Fragment) {
		return false
	}
	port, err := strconv.ParseUint(u.Port(), 10, 16)
	return err == nil && port > 0 && raw == "http://127.0.0.1:"+u.Port()+"/#"+u.Fragment
}

var tools = []struct{ name, command string }{
	{"java", "java.exe"}, {"maven", "mvn.cmd"}, {"gradle", "gradle.bat"}, {"node", "node.exe"},
}

func terminalEnv(root string, homes map[string]string, system string, inherit []string) ([]uint16, error) {
	if len(homes) == 0 {
		return nil, errors.New("请至少选择一个本地工具")
	}
	dir, err := os.Stat(root)
	if err != nil || !dir.IsDir() || !filepath.IsAbs(root) || strings.HasPrefix(filepath.ToSlash(root), "//") {
		return nil, errors.New("请选择本地磁盘上的项目目录")
	}
	env := make(map[string]string)
	for _, pair := range inherit {
		k, v, ok := strings.Cut(pair, "=")
		if !ok {
			continue
		}
		k = strings.ToUpper(k)
		switch k {
		case "TEMP", "TMP", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "PUBLIC", "PROGRAMDATA",
			"HOMEDRIVE", "HOMEPATH", "USERNAME", "USERDOMAIN", "COMPUTERNAME", "OS",
			"PROCESSOR_ARCHITECTURE", "NUMBER_OF_PROCESSORS", "PROGRAMFILES", "PROGRAMFILES(X86)",
			"PROGRAMW6432", "COMMONPROGRAMFILES", "COMMONPROGRAMFILES(X86)", "COMMONPROGRAMW6432":
			env[k] = v
		}
	}
	var bins []string
	for _, tool := range tools {
		home, ok := homes[tool.name]
		if !ok {
			continue
		}
		if !filepath.IsAbs(home) || strings.ContainsAny(home, ";\x00\"") {
			return nil, fmt.Errorf("%s 安装路径无效", tool.name)
		}
		home = filepath.Clean(home)
		bin := home
		if tool.name != "node" {
			bin = filepath.Join(home, "bin")
		}
		fi, err := os.Stat(filepath.Join(bin, tool.command))
		if err != nil || !fi.Mode().IsRegular() {
			return nil, fmt.Errorf("在所选目录中找不到 %s", tool.command)
		}
		if bd, err := os.Stat(bin); err != nil || os.SameFile(dir, bd) {
			return nil, errors.New("不能将项目目录本身作为工具命令目录")
		}
		env[strings.ToUpper(tool.name)+"_HOME"] = home
		bins = append(bins, bin)
	}
	if len(bins) != len(homes) {
		return nil, errors.New("存在不支持的工具类型")
	}
	windows := filepath.Dir(system)
	env["SYSTEMROOT"], env["WINDIR"], env["SYSTEMDRIVE"] = windows, windows, filepath.VolumeName(system)
	env["COMSPEC"] = filepath.Join(system, "cmd.exe")
	env["NODEJS_HOME"] = env["NODE_HOME"]
	env["MAVEN_SKIP_RC"] = "true"
	env["NODE_OPTIONS"] = ""
	env["PATHEXT"] = ".COM;.EXE;.BAT;.CMD"
	env["NODEFAULTCURRENTDIRECTORYINEXEPATH"] = "1"
	env["PATH"] = strings.Join(append(bins, system, windows, filepath.Join(system, "Wbem"), filepath.Join(system, "WindowsPowerShell", "v1.0")), ";")
	// CreateProcessW consumes a sorted, double-NUL terminated UTF-16 block.
	pairs := make([]string, 0, len(env))
	for key, value := range env {
		if value != "" {
			pairs = append(pairs, key+"="+value)
		}
	}
	sort.Strings(pairs)
	return utf16.Encode([]rune(strings.Join(pairs, "\x00") + "\x00\x00")), nil
}
