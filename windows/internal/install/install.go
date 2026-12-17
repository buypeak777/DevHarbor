// Package install installs verified Windows x64 distributions without running them.
package install

import (
	"context"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/hex"
	"errors"
	"fmt"
	"hash"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

var commands = map[string][]string{
	"java":   {"bin/java.exe", "bin/javac.exe"},
	"maven":  {"bin/mvn.cmd"},
	"gradle": {"bin/gradle.bat"},
	"node":   {"node.exe"},
}

// Validate applies the same stable version formats as the macOS installer.
func Validate(tool, version string) error {
	example := map[string]string{"java": "17", "maven": "3.9.11", "gradle": "8.8 或 8.14.3", "node": "22 或 22.11.0"}[tool]
	if example == "" {
		return errors.New("不支持的开发工具")
	}
	invalid := fmt.Errorf("%s 版本格式无效，请输入 %s 这样的版本号", tool, example)
	if len(version) == 0 || len(version) > 32 || version[0] == '0' {
		return invalid
	}
	parts := strings.Split(version, ".")
	n := len(parts)
	if tool == "java" && n != 1 || tool == "maven" && n != 3 || tool == "gradle" && n != 2 && n != 3 || tool == "node" && n != 1 && n != 3 {
		return invalid
	}
	for _, part := range parts {
		if part == "" || len(part) > 1 && part[0] == '0' || strings.Trim(part, "0123456789") != "" {
			return invalid
		}
	}
	return nil
}

// Install returns the tool home. Node's node.exe lives directly in this directory.
func Install(ctx context.Context, base, tool, version string, log func(string)) (string, error) {
	return install(ctx, base, tool, version, log, officialClient)
}

func install(ctx context.Context, base, tool, version string, log func(string), client *http.Client) (string, error) {
	if err := Validate(tool, version); err != nil {
		return "", err
	}
	if err := ctx.Err(); err != nil {
		return "", err
	}
	if log == nil {
		log = func(string) {}
	}
	base = filepath.Clean(base)
	if !filepath.IsAbs(base) || filepath.Dir(base) == base {
		return "", errors.New("请选择本机工具目录")
	}
	parent := filepath.Join(base, tool)
	target := filepath.Join(parent, version)
	var parentInfo os.FileInfo
	for _, dir := range []string{base, parent} {
		if err := os.MkdirAll(dir, 0700); err != nil {
			return "", err
		}
		info, err := os.Lstat(dir)
		if err != nil {
			return "", err
		}
		if !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
			return "", fmt.Errorf("安装目录不能是链接：%s", dir)
		}
		parentInfo = info
	}
	if err := unused(target); err != nil {
		return "", err
	}
	log("正在查询官方发行包 " + tool + " " + version)
	pkg, err := resolve(ctx, client, tool, version)
	if err != nil {
		return "", err
	}
	work, err := os.MkdirTemp(parent, ".install-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(work)
	archive := filepath.Join(work, "download.zip")
	log("正在下载 " + pkg.name())
	if err := download(ctx, client, pkg, archive); err != nil {
		return "", err
	}
	log("校验通过，正在解压 " + pkg.name())
	home := filepath.Join(work, "home")
	if err := unpack(ctx, archive, home, tool); err != nil {
		return "", err
	}
	if err := ctx.Err(); err != nil {
		return "", err
	}
	current, err := os.Lstat(parent)
	if err != nil || !os.SameFile(parentInfo, current) {
		return "", errors.New("安装目录已被替换")
	}
	if err := unused(target); err != nil {
		return "", err
	}
	if err := os.Rename(home, target); err != nil {
		return "", err
	}
	log("安装完成：" + target)
	return target, nil
}

func unused(target string) error {
	if _, err := os.Lstat(target); err == nil {
		return fmt.Errorf("目标已存在，已取消安装以防止覆盖：%s", target)
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

type cancellable struct {
	ctx context.Context
	src io.Reader
}

func (r cancellable) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	return r.src.Read(p)
}

func download(ctx context.Context, client *http.Client, pkg release, dest string) error {
	resp, err := request(ctx, client, pkg.url)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	const limit = 1 << 30
	if resp.ContentLength > limit {
		return errors.New("安装包超过 1 GiB")
	}
	out, err := os.OpenFile(dest, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	var h hash.Hash = sha256.New()
	if len(pkg.digest) == sha512.Size*2 {
		h = sha512.New()
	}
	n, err := io.Copy(io.MultiWriter(out, h), io.LimitReader(cancellable{ctx, resp.Body}, limit+1))
	closeErr := out.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if n > limit {
		return errors.New("安装包超过 1 GiB")
	}
	if !strings.EqualFold(hex.EncodeToString(h.Sum(nil)), pkg.digest) {
		return errors.New("官方校验和不匹配，已取消安装")
	}
	return nil
}
