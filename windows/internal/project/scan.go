package project

import (
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"unicode/utf8"
)

type Report struct {
	Versions map[string]string `json:"versions"`
	Wrappers map[string]string `json:"wrappers"`
	Services []string          `json:"services"`
	Warnings []string          `json:"warnings"`
	Clues    []string          `json:"clues"`
	Gradle   bool              `json:"gradle"`
	Maven    bool              `json:"maven"`
}

func capture(s, pattern string) string {
	m := regexp.MustCompile(pattern).FindStringSubmatch(s)
	if len(m) > 1 {
		return m[1]
	}
	return ""
}

// os.Root confines access even if the project tree changes while scanning.
func inspect(root *os.Root, name string) (os.FileInfo, error) {
	current := "."
	var info os.FileInfo
	var err error
	for _, part := range strings.Split(name, "/") {
		current = filepath.Join(current, part)
		info, err = root.Lstat(current)
		if err != nil {
			return nil, err
		}
		if info.Mode()&os.ModeSymlink != 0 {
			return nil, errors.New("已跳过符号链接")
		}
	}
	return info, nil
}

func children(root *os.Root, dir string) []os.DirEntry {
	if info, err := inspect(root, dir); err != nil || !info.IsDir() {
		return nil
	}
	f, err := root.Open(filepath.FromSlash(dir))
	if err != nil {
		return nil
	}
	defer f.Close()
	entries, _ := f.ReadDir(256)
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })
	return entries
}

func read(root *os.Root, name string) (string, error) {
	const limit = 1 << 20
	info, err := inspect(root, name)
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() || info.Size() > limit {
		return "", errors.New("不是普通文件或超过 1 MiB")
	}
	f, err := root.Open(filepath.FromSlash(name))
	if err != nil {
		return "", err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil {
		return "", err
	}
	if len(b) > limit || !utf8.Valid(b) {
		return "", errors.New("文本超过 1 MiB 或编码错误")
	}
	return strings.TrimPrefix(string(b), "\ufeff"), nil
}

func (r *Report) version(tool, raw, source string) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return
	}
	v := raw
	switch tool {
	case "java":
		v = capture(raw, `(?i)^(?:[a-z]+[-@]?)?(?:1[._])?([0-9]{1,2})(?:[._+-][a-z0-9._+-]+)?$`)
	case "node":
		v = capture(raw, `^v?([0-9. xX*<>=|~^+-]{1,64})$`)
	}
	if !numeric.MatchString(v) && !(tool == "node" && number.MatchString(v)) {
		r.Warnings = append(r.Warnings, source+" 中的 "+tool+" 版本为动态值或无法识别")
		return
	}
	r.Clues = append(r.Clues, source+" · "+tool+" "+v)
	if old := r.Versions[tool]; old != "" && old != v {
		r.Warnings = append(r.Warnings, fmt.Sprintf("%s 指定 %s %s，优先采用 %s", source, tool, v, old))
	} else {
		r.Versions[tool] = v
	}
}

func Scan(dir string) (Report, error) {
	r := Report{Versions: map[string]string{}, Wrappers: map[string]string{}, Services: []string{}, Warnings: []string{}, Clues: []string{}}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return r, err
	}
	defer root.Close()
	text := func(name string) string {
		data, err := read(root, name)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			r.Warnings = append(r.Warnings, "无法读取 "+name+"，请检查文件类型、编码及 1 MiB 大小限制")
		}
		return data
	}
	exists := func(name string) bool { info, err := inspect(root, name); return err == nil && info.Mode().IsRegular() }
	r.version("java", capture(text(".java-version"), `(?m)^[ \t]*([^\s#]+)`), ".java-version")
	r.version("node", capture(text(".nvmrc"), `(?m)^[ \t]*([^\s#]+)`), ".nvmrc")
	for _, file := range []string{".sdkmanrc", ".tool-versions"} {
		data := text(file)
		sep := `[ \t]+`
		if file == ".sdkmanrc" {
			sep = `[ \t]*=[ \t]*`
		}
		for _, p := range programs {
			key := p.tool
			if key == "node" {
				key = "node(?:js)?"
			}
			r.version(p.tool, capture(data, `(?m)^[ \t]*`+key+sep+`([^\s#]+)`), file)
		}
	}
	if data := text("package.json"); data != "" {
		var pkg struct{ Engines struct{ Node string } }
		if json.Unmarshal([]byte(data), &pkg) != nil {
			r.Warnings = append(r.Warnings, "package.json 格式错误")
		} else {
			r.version("node", pkg.Engines.Node, "package.json · engines.node")
		}
	}
	for _, w := range []struct{ tool, file, script, pattern string }{
		{"gradle", "gradle/wrapper/gradle-wrapper.properties", "gradlew.bat", `gradle-([0-9.]+)-(?:bin|all)\.zip$`},
		{"maven", ".mvn/wrapper/maven-wrapper.properties", "mvnw.cmd", `apache-maven-([0-9.]+)-bin\.(?:zip|tar\.gz)$`},
	} {
		data := text(w.file)
		v := capture(capture(data, `(?m)^[ \t]*distributionUrl[ \t]*=[ \t]*([^\s?#]+)`), w.pattern)
		if exists(w.script) {
			if !numeric.MatchString(v) {
				v = "未知"
				r.Warnings = append(r.Warnings, w.script+" 版本无法静态识别")
			}
			r.Wrappers[w.tool] = v
			r.Clues = append(r.Clues, w.script+" · "+v)
		} else if data != "" {
			r.version(w.tool, v, w.file)
			r.Warnings = append(r.Warnings, "未发现 "+w.script+"，可使用本地工具")
		}
	}
	r.Maven = exists("pom.xml") || r.Wrappers["maven"] != ""
	if data := text("pom.xml"); data != "" {
		r.pom(data)
	}
	r.Gradle = exists("settings.gradle") || exists("settings.gradle.kts") || r.Wrappers["gradle"] != ""
	for _, file := range []string{"build.gradle.kts", "build.gradle"} {
		if !exists(file) {
			continue
		}
		r.Gradle = true
		data := regexp.MustCompile(`(?ms)/\*.*?\*/|^[\t ]*//[^\r\n]*`).ReplaceAllString(text(file), "")
		for _, pattern := range []string{
			`JavaLanguageVersion\s*\.\s*of\s*\(\s*['"]?([^\s'")]+)`,
			`jvmToolchain\s*\(\s*([^\s)]+)`,
			`\bsourceCompatibility\s*(?:=|\()?\s*(?:JavaVersion\.VERSION_|JavaVersion\.toVersion\()?['"]?([^\s'";)]+)`,
			`\btargetCompatibility\s*(?:=|\()?\s*(?:JavaVersion\.VERSION_|JavaVersion\.toVersion\()?['"]?([^\s'";)]+)`,
		} {
			r.version("java", capture(data, pattern), file)
		}
	}
	r.spring(root, text)
	return r, nil
}

func (r *Report) pom(data string) {
	type field struct {
		XMLName xml.Name
		Value   string `xml:",chardata"`
	}
	var project struct {
		XMLName    xml.Name `xml:"project"`
		Properties struct {
			Fields []field `xml:",any"`
		} `xml:"properties"`
		Plugins []struct {
			ID            string `xml:"artifactId"`
			Configuration struct {
				Fields []field `xml:",any"`
			} `xml:"configuration"`
		} `xml:"build>plugins>plugin"`
	}
	if strings.Contains(data, "<!DOCTYPE") || xml.Unmarshal([]byte(data), &project) != nil {
		r.Warnings = append(r.Warnings, "无法安全解析 pom.xml")
		return
	}
	props := map[string]string{}
	for _, field := range project.Properties.Fields {
		props[field.XMLName.Local] = strings.TrimSpace(field.Value)
	}
	declare := func(key, v string) {
		if ref := capture(v, `^\$\{([a-zA-Z0-9._-]+)\}$`); ref != "" && props[ref] != "" {
			v = props[ref]
		}
		r.version("java", v, "pom.xml · "+key)
	}
	for _, key := range []string{"maven.compiler.release", "java.version", "maven.compiler.source", "maven.compiler.target"} {
		declare(key, props[key])
	}
	for _, plugin := range project.Plugins {
		if plugin.ID != "maven-compiler-plugin" {
			continue
		}
		for _, field := range plugin.Configuration.Fields {
			switch field.XMLName.Local {
			case "release", "source", "target":
				declare(field.XMLName.Local, strings.TrimSpace(field.Value))
			}
		}
	}
}

func (r *Report) spring(root *os.Root, text func(string) string) {
	dirs := []string{"src/main/resources", "src/main/resources/config", "config", "."}
	excluded := regexp.MustCompile(`(?i)^(?:build|target|out|dist|bin|node_modules|vendor|coverage|generated|generated-sources|classes|src|config)$`)
	for _, entry := range children(root, ".") {
		if !entry.IsDir() || strings.HasPrefix(entry.Name(), ".") || excluded.MatchString(entry.Name()) {
			continue
		}
		dir := path.Join(entry.Name(), "src/main/resources")
		if info, err := inspect(root, dir); err != nil || !info.IsDir() {
			continue
		}
		if len(dirs) >= 4+32*2 {
			r.Warnings = append(r.Warnings, "只检查前 32 个有资源目录的一级子模块")
			break
		}
		dirs = append(dirs, dir, dir+"/config")
	}
	hints := []struct {
		service string
		pattern *regexp.Regexp
	}{
		{"MySQL", regexp.MustCompile(`(?i)\bjdbc:mysql:|\bcom\.mysql\.|\bmysql[.:]`)},
		{"Redis", regexp.MustCompile(`(?i)\bredis(?:\.|\s*[:=])`)},
		{"Nacos", regexp.MustCompile(`(?i)\bnacos(?:\.|\s*[:=])`)},
		{"RabbitMQ", regexp.MustCompile(`(?i)\brabbitmq(?:\.|\s*[:=])|\bamqps?://`)},
	}
	config := regexp.MustCompile(`^(?:application|bootstrap)(?:-[\w.-]+)?\.(?:ya?ml|properties)$`)
	comments := regexp.MustCompile(`(?m)(?:^|[ \t])[#!][^\r\n]*`)
	found := map[string]bool{}
	count := 0
	for _, dir := range dirs {
		for _, entry := range children(root, dir) {
			if !config.MatchString(entry.Name()) || !entry.Type().IsRegular() {
				continue
			}
			if count >= 32 {
				r.Warnings = append(r.Warnings, "只检查前 32 份 Spring 配置")
				return
			}
			count++
			name := path.Join(dir, entry.Name())
			data := comments.ReplaceAllString(text(name), "")
			for _, hint := range hints {
				if !found[hint.service] && hint.pattern.MatchString(data) {
					found[hint.service] = true
					r.Services = append(r.Services, hint.service)
					r.Clues = append(r.Clues, name+" · "+hint.service)
				}
			}
		}
	}
}
