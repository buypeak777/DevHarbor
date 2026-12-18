package project

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

type Local struct {
	Tool    string `json:"tool"`
	Version string `json:"version"`
	Home    string `json:"home"`
	Vendor  string `json:"vendor,omitempty"`
}

var numeric = regexp.MustCompile("^[1-9][0-9]{0,2}([.][0-9]{1,5}){0,3}$")
var number = regexp.MustCompile("[0-9]+([._][0-9]+){0,3}")

func Matches(version, request string) bool {
	v := strings.TrimPrefix(strings.TrimSpace(request), "v")
	return numeric.MatchString(v) && (version == v || strings.HasPrefix(version, v+".") || strings.HasPrefix(version, v+"+"))
}

func parts(v string) [4]int {
	var ns [4]int
	for i, s := range strings.Split(v, ".") {
		if i >= len(ns) {
			break
		}
		ns[i], _ = strconv.Atoi(s)
	}
	return ns
}

// Minimum Gradle runtime releases for JDK 8 through 27. Toolchains are separate.
func Conflict(java, gradle string) string {
	if !numeric.MatchString(java) || !numeric.MatchString(gradle) || !strings.Contains(gradle, ".") {
		return ""
	}
	v := parts(gradle)
	code := v[0]*100 + v[1]
	if code < 200 || code > 908 || v[1] >= 100 {
		return ""
	}
	min, max := 8, 7
	if code >= 900 {
		min = 17
	}
	for _, first := range []int{200, 403, 407, 500, 504, 600, 603, 607, 700, 703, 705, 706, 803, 805, 808, 810, 814, 901, 904, 908} {
		if code >= first {
			max++
		}
	}
	jdk := parts(java)[0]
	if jdk < min || jdk > max {
		return fmt.Sprintf("Gradle %s 需要 JDK %d 至 %d 运行，当前选择 JDK %s。", gradle, min, max, java)
	}
	return ""
}

var programs = []struct{ tool, exe, env string }{
	{"java", "bin/java.exe", "JAVA_HOME"},
	{"maven", "bin/mvn.cmd", "MAVEN_HOME"},
	{"gradle", "bin/gradle.bat", "GRADLE_HOME"},
	{"node", "node.exe", "NODE_HOME"},
}

func localVersion(home, tool string) string {
	name := strings.ToLower(filepath.Base(home))
	root, err := os.OpenRoot(home)
	if err != nil {
		return "?"
	}
	defer root.Close()
	switch tool {
	case "java":
		if data, err := read(root, "release"); err == nil {
			if release := capture(data, "(?m)^JAVA_VERSION=[\"']?([0-9._]+)"); release != "" {
				name = release
			}
		}
	case "node":
		if version := nodeFileVersion(root); version != "" {
			return version
		}
		if data, err := read(root, "include/node/node_version.h"); err == nil {
			var values []string
			for _, key := range []string{"MAJOR", "MINOR", "PATCH"} {
				if n := capture(data, "#define\\s+NODE_"+key+"_VERSION\\s+([0-9]+)"); n != "" {
					values = append(values, n)
				}
			}
			if len(values) == 3 {
				return strings.Join(values, ".")
			}
		}
	case "maven", "gradle":
		for _, entry := range children(root, "lib") {
			if n := capture(entry.Name(), "^"+tool+"-core-([0-9.]+)(?:-[a-zA-Z0-9.-]+)?[.]jar$"); n != "" {
				return n
			}
		}
	}
	if index := strings.Index(name, "jdk"); index >= 0 {
		name = name[index+3:]
	}
	v := strings.ReplaceAll(number.FindString(name), "_", ".")
	if tool == "java" && strings.HasPrefix(v, "1.8") {
		v = strings.TrimPrefix(v, "1.")
	}
	if !numeric.MatchString(v) {
		return "?"
	}
	return v
}

func Discover(base string) []Local {
	result := []Local{}
	seen := map[string]bool{}
	for _, prog := range programs {
		add := func(home string) {
			home = filepath.Clean(strings.Trim(home, "\""))
			key := prog.tool + "|" + strings.ToLower(home)
			if !filepath.IsAbs(home) || seen[key] || strings.HasPrefix(home, "\\\\") {
				return
			}
			seen[key] = true
			regular := func(name string) bool {
				info, err := os.Stat(filepath.Join(home, name))
				return err == nil && info.Mode().IsRegular()
			}
			if !regular(prog.exe) || prog.tool == "java" && !regular("bin/javac.exe") {
				return
			}
			item := Local{Tool: prog.tool, Version: localVersion(home, prog.tool), Home: home}
			if prog.tool == "java" {
				item.Vendor = javaVendor(home, base, item.Version)
			}
			result = append(result, item)
		}
		list := func(dir string) {
			if !filepath.IsAbs(dir) || strings.HasPrefix(dir, "\\\\") {
				return
			}
			root, err := os.OpenRoot(dir)
			if err != nil {
				return
			}
			defer root.Close()
			for _, entry := range children(root, ".") {
				if entry.IsDir() && !strings.HasPrefix(entry.Name(), ".") {
					add(filepath.Join(dir, entry.Name()))
				}
			}
		}
		if base != "" {
			list(filepath.Join(base, prog.tool))
		}
		add(os.Getenv(prog.env))
		if prog.tool == "maven" {
			add(os.Getenv("M2_HOME"))
		}
		if prog.tool == "node" {
			list(os.Getenv("NVM_HOME"))
			add(os.Getenv("NVM_SYMLINK"))
		}
		for _, env := range []string{"ProgramFiles", "ProgramFiles(x86)"} {
			if prefix := os.Getenv(env); prefix != "" {
				switch prog.tool {
				case "java":
					for _, vendor := range []string{"Java", "Eclipse Adoptium", "Microsoft", "Amazon Corretto", "Zulu"} {
						list(filepath.Join(prefix, vendor))
					}
				case "node":
					add(filepath.Join(prefix, "nodejs"))
				default:
					list(filepath.Join(prefix, prog.tool))
				}
			}
		}
		for _, dir := range filepath.SplitList(os.Getenv("PATH")) {
			if prog.tool == "node" {
				add(dir)
			} else if strings.EqualFold(filepath.Base(dir), "bin") {
				add(filepath.Dir(dir))
			}
		}
	}
	sort.SliceStable(result, func(i, j int) bool {
		a, b := result[i], result[j]
		if a.Tool != b.Tool {
			return a.Tool < b.Tool
		}
		left, right := parts(a.Version), parts(b.Version)
		for k := range left {
			if left[k] != right[k] {
				return left[k] > right[k]
			}
		}
		return false
	})
	return result
}
