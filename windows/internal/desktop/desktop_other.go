//go:build !windows

package desktop

import "errors"

var unsupported = errors.New("该功能仅支持 Windows")

func Choose() (string, error)                             { return "", unsupported }
func Terminal(root string, homes map[string]string) error { return unsupported }
func OpenURL(raw string) error                            { return unsupported }
func Alert(text string)                                   {}
