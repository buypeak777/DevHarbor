package desktop

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"unsafe"
)

var system = systemDir()

func systemDir() string {
	get := syscall.NewLazyDLL("kernel32.dll").NewProc("GetSystemDirectoryW")
	buf := make([]uint16, 32768)
	n, _, _ := get.Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	if n == 0 || n >= uintptr(len(buf)) {
		return ""
	}
	return syscall.UTF16ToString(buf[:n])
}

func library(name string) *syscall.LazyDLL {
	if system == "" {
		panic("无法定位 Windows 系统目录")
	}
	return syscall.NewLazyDLL(filepath.Join(system, name))
}

var (
	ole   = library("ole32.dll")
	shell = library("shell32.dll")
	user  = library("user32.dll")
)

// Shell dialogs and shell extensions require a single-threaded COM apartment.
func apartment() (func(), error) {
	runtime.LockOSThread()
	hr, _, _ := ole.NewProc("OleInitialize").Call(0)
	if int32(hr) < 0 {
		runtime.UnlockOSThread()
		return nil, fmt.Errorf("初始化 Windows 桌面组件失败 (0x%x)", uint32(hr))
	}
	return func() {
		ole.NewProc("OleUninitialize").Call()
		runtime.UnlockOSThread()
	}, nil
}

type browseInfo struct {
	owner, root     uintptr
	display, title  *uint16
	flags           uint32
	callback, param uintptr
	image           int32
}

// Choose returns an empty path when the picker is cancelled.
func Choose() (string, error) {
	done, err := apartment()
	if err != nil {
		return "", err
	}
	defer done()
	title, _ := syscall.UTF16PtrFromString("DevHarbor · 选择目录")
	display := make([]uint16, syscall.MAX_PATH)
	const returnOnlyFSDirs, editBox, newDialogStyle = 1, 0x10, 0x40
	info := browseInfo{display: &display[0], title: title, flags: returnOnlyFSDirs | editBox | newDialogStyle}
	item, _, _ := shell.NewProc("SHBrowseForFolderW").Call(uintptr(unsafe.Pointer(&info)))
	if item == 0 {
		return "", nil
	}
	defer ole.NewProc("CoTaskMemFree").Call(item)
	path := make([]uint16, 32768)
	ok, _, _ := shell.NewProc("SHGetPathFromIDListEx").Call(item, uintptr(unsafe.Pointer(&path[0])), uintptr(len(path)), 0)
	if ok == 0 {
		return "", errors.New("无法读取所选目录的文件系统路径")
	}
	return syscall.UTF16ToString(path), nil
}

func Terminal(root string, homes map[string]string) error {
	env, err := terminalEnv(root, homes, system, os.Environ())
	if err != nil {
		return err
	}
	exe, err := syscall.UTF16PtrFromString(filepath.Join(system, "cmd.exe"))
	if err != nil {
		return err
	}
	cwd, err := syscall.UTF16PtrFromString(filepath.Clean(root))
	if err != nil {
		return err
	}
	// No /c or /k: neither the project nor tool paths are parsed as shell commands.
	cmd, _ := syscall.UTF16PtrFromString("cmd.exe /d /v:off")
	var start syscall.StartupInfo
	start.Cb = uint32(unsafe.Sizeof(start))
	var process syscall.ProcessInformation
	const newConsole, unicodeEnvironment = 0x10, 0x400
	err = syscall.CreateProcess(exe, cmd, nil, nil, false, newConsole|unicodeEnvironment, &env[0], cwd, &start, &process)
	if err != nil {
		return fmt.Errorf("启动独立终端失败: %w", err)
	}
	syscall.CloseHandle(process.Thread)
	syscall.CloseHandle(process.Process)
	return nil
}

func OpenURL(raw string) error {
	if !localURL(raw) {
		return errors.New("只允许打开 DevHarbor 本地页面")
	}
	done, err := apartment()
	if err != nil {
		return err
	}
	defer done()
	verb, _ := syscall.UTF16PtrFromString("open")
	target, _ := syscall.UTF16PtrFromString(raw)
	rc, _, _ := shell.NewProc("ShellExecuteW").Call(0, uintptr(unsafe.Pointer(verb)), uintptr(unsafe.Pointer(target)), 0, 0, 1)
	if int64(rc) <= 32 {
		return fmt.Errorf("无法打开默认浏览器 (Windows %d)", rc)
	}
	return nil
}

func Alert(text string) {
	message, _ := syscall.UTF16PtrFromString(strings.ReplaceAll(text, "\x00", " "))
	title, _ := syscall.UTF16PtrFromString("DevHarbor")
	const iconError, foreground = 0x10, 0x10000
	user.NewProc("MessageBoxW").Call(0, uintptr(unsafe.Pointer(message)), uintptr(unsafe.Pointer(title)), iconError|foreground)
}
