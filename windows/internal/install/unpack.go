package install

import (
	"archive/zip"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

func validName(name string) bool {
	if !fs.ValidPath(name) || name == "." || strings.ContainsAny(name, "\\:*?\"<>|") {
		return false
	}
	for _, part := range strings.Split(name, "/") {
		if strings.HasSuffix(part, ".") || strings.HasSuffix(part, " ") {
			return false
		}
		for _, r := range part {
			if r < 32 {
				return false
			}
		}
		device, _, _ := strings.Cut(part, ".")
		device = strings.ToUpper(strings.TrimRight(device, " "))
		switch device {
		case "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "CLOCK$":
			return false
		}
		if strings.HasPrefix(device, "COM") || strings.HasPrefix(device, "LPT") {
			tail := []rune(device[3:])
			if len(tail) == 1 && strings.ContainsRune("0123456789¹²³", tail[0]) {
				return false
			}
		}
	}
	return true
}

func unpack(ctx context.Context, archive, home, tool string) error {
	z, err := zip.OpenReader(archive)
	if err != nil {
		return err
	}
	defer z.Close()
	if len(z.File) == 0 || len(z.File) > 100000 {
		return errors.New("ZIP 文件数量异常")
	}
	if err = os.Mkdir(home, 0700); err != nil {
		return err
	}
	root, err := os.OpenRoot(home)
	if err != nil {
		return err
	}
	defer root.Close()
	var top string
	seen := map[string]bool{}
	dirs := map[string]bool{}
	var remaining uint64 = 4 << 30
	for _, file := range z.File {
		if err := ctx.Err(); err != nil {
			return err
		}
		name := strings.TrimSuffix(file.Name, "/")
		mode := file.Mode()
		key := strings.ToUpper(name)
		if !validName(name) || seen[key] || file.Flags&1 != 0 || mode.Type() != 0 && mode.Type() != os.ModeDir {
			return fmt.Errorf("ZIP 包含异常路径、链接或重复文件：%q", file.Name)
		}
		seen[key] = true
		first, relative, _ := strings.Cut(name, "/")
		if top == "" {
			top = first
		}
		if top != first || relative == "" && !mode.IsDir() {
			return errors.New("ZIP 应只包含一个顶层目录")
		}
		if relative == "" {
			continue
		}
		local, err := filepath.Localize(relative)
		if err != nil {
			return err
		}
		dir := filepath.Dir(local)
		if mode.IsDir() {
			dir = local
		}
		if dir != "." && !dirs[dir] {
			current := ""
			for _, component := range strings.Split(dir, string(filepath.Separator)) {
				current = filepath.Join(current, component)
				if !dirs[current] {
					if err := root.Mkdir(current, 0700); err != nil {
						return err
					}
					dirs[current] = true
				}
			}
		}
		if mode.IsDir() {
			continue
		}
		if file.UncompressedSize64 > remaining {
			return errors.New("解压后总大小超过 4 GiB")
		}
		remaining -= file.UncompressedSize64
		if err := extract(ctx, root, file, local); err != nil {
			return err
		}
	}
	for _, command := range commands[tool] {
		info, err := root.Lstat(filepath.FromSlash(command))
		if err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
			return fmt.Errorf("缺少有效入口 %s", command)
		}
	}
	return nil
}

func extract(ctx context.Context, root *os.Root, file *zip.File, local string) error {
	r, err := file.Open()
	if err != nil {
		return err
	}
	defer r.Close()
	out, err := root.OpenFile(local, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	_, copyErr := io.Copy(out, cancellable{ctx, r})
	return errors.Join(copyErr, out.Close())
}
