package project

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func put(t *testing.T, root, name, text string) {
	t.Helper()
	p := filepath.Join(root, name)
	if err := os.MkdirAll(filepath.Dir(p), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(text), 0600); err != nil {
		t.Fatal(err)
	}
}
func scan(t *testing.T, dir string) Report {
	t.Helper()
	r, err := Scan(dir)
	if err != nil {
		t.Fatal(err)
	}
	return r
}
func TestWindowsProject(t *testing.T) {
	dir := t.TempDir()
	put(t, dir, ".java-version", "17.0.10\r\n")
	put(t, dir, ".tool-versions", "java temurin-8\nnodejs 20\nmaven 3.9.5")
	put(t, dir, ".sdkmanrc", "java=21.0.2-tem\ngradle=8.6")
	put(t, dir, ".nvmrc", "v22")
	put(t, dir, "package.json", `{"engines":{"node":">=18 <24"}}`)
	put(t, dir, "gradle/wrapper/gradle-wrapper.properties", `distributionUrl=https\://invalid/gradle-8.10.2-bin.zip`)
	put(t, dir, ".mvn/wrapper/maven-wrapper.properties", `distributionUrl=https://invalid/apache-maven-3.9.9-bin.zip`)
	put(t, dir, "gradlew.bat", "")
	put(t, dir, "mvnw.cmd", "")
	r := scan(t, dir)
	want := map[string]string{"java": "17", "node": "22", "maven": "3.9.5", "gradle": "8.6"}
	if !reflect.DeepEqual(r.Versions, want) || !r.Gradle || !r.Maven || r.Wrappers["gradle"] != "8.10.2" || r.Wrappers["maven"] != "3.9.9" {
		t.Fatalf("%+v", r)
	}
	if len(r.Warnings) == 0 || !strings.Contains(strings.Join(r.Clues, " "), ">=18 <24") {
		t.Fatal(r)
	}
}

func TestBuildHints(t *testing.T) {
	for _, test := range []struct{ name, source, expected string }{
		{"pom.xml", `<project xmlns="http://maven.apache.org/POM/4.0.0"><properties><jdk>1.8</jdk><maven.compiler.release>${jdk}</maven.compiler.release></properties></project>`, "8"},
		{"pom.xml", `<project><build><plugins><plugin><artifactId>maven-compiler-plugin</artifactId><configuration><release>21</release></configuration></plugin></plugins></build></project>`, "21"},
		{"build.gradle", "// sourceCompatibility = 21\nsourceCompatibility = JavaVersion.VERSION_1_8", "8"},
		{"build.gradle.kts", "java { toolchain { languageVersion.set(JavaLanguageVersion.of(21)) } }", "21"},
		{"build.gradle", "sourceCompatibility = providers.gradleProperty('jdk')", ""},
		{"package.json", `{"engines":broken}`, ""},
		{"pom.xml", `<!DOCTYPE project SYSTEM "file:///invalid"><project/>`, ""},
	} {
		dir := t.TempDir()
		put(t, dir, test.name, test.source)
		r := scan(t, dir)
		if r.Versions["java"] != test.expected || test.expected == "" && len(r.Warnings) == 0 {
			t.Errorf("%s → %+v", test.source, r)
		}
	}
}

func TestMissingWindowsScript(t *testing.T) {
	dir := t.TempDir()
	put(t, dir, "gradlew", "")
	put(t, dir, "gradle/wrapper/gradle-wrapper.properties", "distributionUrl=https://invalid/gradle-8.9-all.zip")
	r := scan(t, dir)
	if len(r.Wrappers) != 0 || r.Versions["gradle"] != "8.9" || len(r.Warnings) == 0 {
		t.Fatal(r)
	}
}

func TestServiceCluesAreBounded(t *testing.T) {
	dir := t.TempDir()
	put(t, dir, "web/src/main/resources/config/bootstrap.yml", "spring:\n  redis:\n    password: hidden-value\n  nacos:\n    enabled: true\n# rabbitmq: localhost")
	put(t, dir, "jobs/src/main/resources/application-dev.properties", "spring.datasource.url=jdbc:mysql://hidden-value/app")
	for _, skip := range []string{"target", "build", "node_modules", ".hidden", "deep/module"} {
		put(t, dir, skip+"/src/main/resources/application.properties", "spring.rabbitmq.port=5672")
	}
	r := scan(t, dir)
	data, err := json.Marshal(r)
	if err != nil || strings.Contains(string(data), "hidden-value") || !strings.Contains(string(data), `"services"`) || !reflect.DeepEqual(r.Services, []string{"MySQL", "Redis", "Nacos"}) {
		t.Fatal(r)
	}
}

func TestFileLimitsAndLinks(t *testing.T) {
	dir := t.TempDir()
	put(t, dir, ".java-version", strings.Repeat("1", 1<<20+1))
	put(t, dir, ".nvmrc", "20")
	other := t.TempDir()
	put(t, other, "pom.xml", "<project><properties><java.version>21</java.version></properties></project>")
	if err := os.Symlink(filepath.Join(other, "pom.xml"), filepath.Join(dir, "pom.xml")); err != nil {
		t.Log("符号链接不可用", err)
	}
	r := scan(t, dir)
	if r.Versions["java"] != "" || r.Versions["node"] != "20" || len(r.Warnings) == 0 {
		t.Fatal(r)
	}
	if _, err := Scan(filepath.Join(dir, "missing")); err == nil {
		t.Fatal("missing project accepted")
	}
}

func TestDiscoverWindows(t *testing.T) {
	for _, env := range []string{"JAVA_HOME", "MAVEN_HOME", "M2_HOME", "GRADLE_HOME", "NODE_HOME", "NVM_HOME", "NVM_SYMLINK", "ProgramFiles", "ProgramFiles(x86)", "PATH"} {
		t.Setenv(env, "")
	}
	dir := t.TempDir()
	for _, f := range []string{"java/21/bin/java.exe", "java/8/bin/java.exe", "java/8/bin/javac.exe", "maven/3.9.9/bin/mvn.cmd", "gradle/8.9/bin/gradle.bat", "gradle/8.10/bin/gradle.bat", "node/20.1.2/node.exe"} {
		put(t, dir, f, "")
	}
	put(t, dir, "java/8/release", "JAVA_VERSION=\"1.8.0_402\"")
	put(t, dir, "maven/3.9.9/lib/maven-core-3.9.10.jar", "")
	t.Setenv("JAVA_HOME", filepath.Join(dir, "java/8"))
	t.Setenv("PATH", filepath.Join(dir, "java/8/bin"))
	found := Discover(dir)
	var got []string
	for _, local := range found {
		got = append(got, local.Tool+" "+local.Version)
	}
	want := []string{"gradle 8.10", "gradle 8.9", "java 8.0.402", "maven 3.9.10", "node 20.1.2"}
	if !reflect.DeepEqual(got, want) {
		t.Fatal(got)
	}
}

func TestMatchesAndRuntime(t *testing.T) {
	if !Matches("17.0.12", "17") || !Matches("22.1", "v22") || Matches("18.1", "1") || Matches("22.1", ">=22") || Matches("?", "?") {
		t.Fatal("version prefix")
	}
	for _, pair := range [][2]string{{"8", "7.6.4"}, {"17", "7.3"}, {"21", "8.5"}, {"17", "9.0"}, {"21", "Unknown"}, {"27", "10.0"}} {
		if msg := Conflict(pair[0], pair[1]); msg != "" {
			t.Error(msg)
		}
	}
	for _, pair := range [][2]string{{"17", "7.2"}, {"21", "8.4"}, {"11", "9.0"}, {"24", "8.10.2"}} {
		if Conflict(pair[0], pair[1]) == "" {
			t.Error(pair)
		}
	}
}
