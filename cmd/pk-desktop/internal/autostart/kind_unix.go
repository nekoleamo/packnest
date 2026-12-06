//go:build linux

package autostart

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/packnest/packnest/cmd/pk-desktop/internal/msg"
)

// Linux：XDG autostart 目录里的一个 .desktop 文件。
func enabled(st Status) bool {
	_, err := os.Stat(st.Path)
	return err == nil
}

func add(st Status) error {
	if err := os.MkdirAll(filepath.Dir(st.Path), 0o755); err != nil {
		return fmt.Errorf(msg.T("创建 autostart 目录失败: %w", "cannot create the autostart directory: %w"), err)
	}
	body := "[Desktop Entry]\nType=Application\nName=packnest\nComment=packnest desktop (the GUI is only a visual companion to the CLI)\n" +
		"Exec=\"" + st.Self + "\"\nX-GNOME-Autostart-enabled=true\nTerminal=false\n"
	return os.WriteFile(st.Path, []byte(body), 0o644)
}

func remove(st Status) error {
	if err := os.Remove(st.Path); err != nil && !os.IsNotExist(err) {
		return fmt.Errorf(msg.T("删除 %s 失败: %w", "cannot remove %s: %w"), st.Path, err)
	}
	return nil
}
