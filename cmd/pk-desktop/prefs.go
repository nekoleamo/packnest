package main

// 界面自己的偏好文件（主题/语言/上次的页）：只写 App 配置目录，不碰 pk 的任何文件。

import (
	"bytes"
	"encoding/json"
	"log"
	"os"
	"path/filepath"
)

// prefsSchema 是 gui.json 的格式版本（GUI 1.0 契约，见 docs/gui.md）：字段只增不改；读到更新的版本整份放弃、不回写、不删文件。
const prefsSchema = 1

// prefs 是落盘的三项偏好 + 格式版本。
type prefs struct {
	Schema int    `json:"schema"`
	Theme  int    `json:"theme"`
	Lang   string `json:"lang"`
	Page   string `json:"page"`
}

func prefsPath() string { return filepath.Join(appDir(), "gui.json") }

func (g *gui) prefsLoad() {
	b, err := os.ReadFile(prefsPath())
	if err != nil {
		return
	}
	var p prefs
	// 文件是用户目录里的 JSON（Windows 编辑器可能写 UTF-8 BOM），解析前剥掉。
	if json.Unmarshal(bytes.TrimPrefix(b, []byte("\xef\xbb\xbf")), &p) != nil {
		return
	}
	// schema 缺省（1.0 之前没有此字段）视为当前版本；比本程序新 → 整份放弃、不回写（未知新字段反序列化时自然忽略）。
	if p.Schema > prefsSchema {
		g.prefsFrozen = true
		// langcheck:ignore 日志（界面上不会显示；写日志时语言本身就还没定）
		log.Printf("偏好文件由更新版本（schema %d > %d）写入，本次按默认值运行且不回写：%s",
			p.Schema, prefsSchema, prefsPath())
		return
	}
	g.themeMode = p.Theme
	themeModeSeen = p.Theme
	if p.Lang == "en" || p.Lang == "zh" {
		g.setLang(p.Lang)
	}
	for _, pg := range pages {
		if pg.id == p.Page {
			g.page = p.Page
		}
	}
	pageSeen = g.page
}

func (g *gui) prefsSave() {
	if g.prefsFrozen {
		return
	}
	if err := os.MkdirAll(appDir(), 0o755); err != nil {
		log.Printf("pk-desktop: save prefs: mkdir %s: %v", appDir(), err)
		return
	}
	b, err := json.Marshal(prefs{Schema: prefsSchema, Theme: g.themeMode, Lang: g.lang, Page: g.page})
	if err != nil {
		log.Printf("pk-desktop: save prefs: marshal: %v", err)
		return
	}
	if err := os.WriteFile(prefsPath(), b, 0o644); err != nil {
		log.Printf("pk-desktop: save prefs: write %s: %v", prefsPath(), err)
	} // 写盘失败至少留一条可诊断日志
}
