# packnest · make 门禁（方案 §9.5）
#
# 一条命令 `make check` 跑完 14 项：行数 → 风格/静态 → 英文覆盖 → 契约码表 → 版本指针 →
# 竞态+覆盖率（一趟）→ 6 平台交叉编译 → fuzz（并行）→ 性能 → --json 契约 → GUI 无窗口验收。全绿才可提交。
#
# `make accept` 只跑验收用例（TestAcceptance_*）——"验收是跑测试，不是人工敲命令"。

SHELL := /bin/sh
MODULE := github.com/packnest/packnest
BIN := bin/pk
DIST := dist
BUILD := build

# 覆盖率门禁（已实现包；新增包要在 COVER_PKGS 语境下自然纳入，
# 尚未实现的包（archive/verify/companion/toolchain）等里程碑补实现时再纳入统计）。
# 1.8（E8c）：内部包 85 → 88；编排层 internal/install 单独 92（2026-11-15 达标，实测 92.2）
COVER_INTERNAL_MIN := 88
COVER_INSTALL_MIN := 92
COVER_CMD_MIN := 70

# fuzz 目标（每个都是 parser/路径类红线）。门禁时长 ≈ 单个 $(FUZZ_TIME)（五目标并行），
# 新增目标不需再改时长（除非机器核数少到并行会互相拖慢显着）。
FUZZ_TARGETS := FuzzSpec FuzzSHASUMS FuzzArchivePath FuzzSSHSIG FuzzAllowedSigners
FUZZ_TIME := 30s

# 有 tag 时用 tag（去掉前导 v），否则用默认开发版本号。
VERSION ?= $(shell v=$$(git describe --tags --match 'v[0-9]*' --abbrev=0 2>/dev/null | sed 's/^v//'); echo "$${v:-1.2.0}")
LDFLAGS := -s -w -X main.Version=$(VERSION)
# 归档里所有文件的 mtime（可重复构建的前提；改它会改变所有产物的 sha256）
SOURCE_DATE := 202001010000
PLATFORMS := darwin/amd64 darwin/arm64 linux/amd64 linux/arm64 windows/amd64 windows/arm64

.PHONY: gitee-release help build test race racecover check sync fmt loc vet cover cross fuzz bench golden accept clean dist list-providers release checksums provenance sbom site verify-release publish-manifests github-release gui gui-app gui-serve gui-test gui-cross gui-frontend codes test-installers mcp-smoke

help:
	@echo "make build     构建 ./bin/pk（CGO_ENABLED=0）"
	@echo "make test      零外网单测"
	@echo "make check     14 项门禁（提交前必跑）"
	@echo "make loc       只看行数预算（逐包对 tools/loc-budgets.txt；总量只统计不设硬顶）"
	@echo "make accept    只跑验收用例 TestAcceptance_*"
	@echo "make test-installers  安装脚本集成测试（离线全套）"
	@echo "make mcp-smoke pk-mcp 协议冒烟（需固定系统目录（共享 sysbin 五目录白名单，见 scripts/lib/sign.sh）里的 python3，缺工具 exit 4；优先解包 dist/v<ver> 发布归档）"
	@echo "make cross     6 平台交叉编译到 $(DIST)/"
	@echo "make cover     只看覆盖率明细（internal≥88，internal/install≥92，cmd≥70）"
	@echo "make bench     只看性能预算"
	@echo "make sync      只看版本指针一致性（scripts/latest* ↔ main.go ↔ README/gui.md）"
	@echo "make release   6 平台发布包 + checksums.txt 到 dist/"
	@echo "make gitee-release  上传产物到 gitee release（二进制主源）"
	@echo "    注：npm 分发渠道已于 2026-11-11 停用（见 docs/publishing.md）"
	@echo "make gui      构建 GUI（cmd/pk-desktop，需先装 pk；不计入行数门禁）"
	@echo "make gui-frontend  重建 Vue3 前端到 frontend/dist（需要 npm）"
	@echo "make gui-app  打包 macOS .app 到 dist/gui/（ad-hoc 签名）"
	@echo "make gui-serve  GUI 的浏览器形态（127.0.0.1:7799）"
	@echo "make github-release  同步产物到 GitHub Releases（海外主源）"
	@echo "make site      渲染官网到 site/dist（只注入版本号，无前端工具链）"
	@echo "make verify-release  核对已发布产物与 checksums.txt（发布后必跑；--gui 核对 GUI）"
	@echo "make publish-manifests  verify → 生成并推送 brew/scoop 清单"
	@echo "make clean     清理产物"

build:
	@mkdir -p bin
	CGO_ENABLED=0 go build -trimpath -buildvcs=false -ldflags "$(LDFLAGS)" -o $(BIN) ./cmd/pk
	@echo "已构建 $(BIN)（$(VERSION)）"

test:
	CGO_ENABLED=0 go test ./...

# -race 需要 cgo：单二进制承诺由 cross 目标（CGO_ENABLED=0）守，这里必须开 cgo
race:
	CGO_ENABLED=1 go test -race -count=1 ./...

# 竞态 + 覆盖率一趟出两份判定：原来 race 与 cover 各跑一遍全量 ./...（纯白扬 35~40s）。
# 覆盖率数字读的是 -race 插桩后那一趟（实测与 CGO_ENABLED=0 趟差 <0.5pt，见 docs/progress.md）。
racecover:
	@mkdir -p $(BUILD)
	@CGO_ENABLED=1 go test -race -cover -count=1 ./... > $(BUILD)/race.log 2>&1 || { \
		grep -E '^(--- FAIL|FAIL|panic:|WARNING: DATA RACE)' $(BUILD)/race.log | head -20; \
		echo "✘ 竞态/测试失败（完整日志 $(BUILD)/race.log）"; exit 1; }
	@awk -v IMIN=$(COVER_INTERNAL_MIN) -v IMIN_INSTALL=$(COVER_INSTALL_MIN) -v CMIN=$(COVER_CMD_MIN) -f tools/covercheck.awk $(BUILD)/race.log

lang:
	@go run tools/langcheck.go ./cmd/pk ./cmd/pk-desktop ./internal

# 版本指针一致性：scripts/latest* 是真源，main.go 与 6 份文档必须跟它一致
sync:
	@sh tools/sync-versions.sh

# 问题码契约（完善路线 §E8a + E1）：
#   ① 代码里扫出的 doctor 码 ↔ docs/json-schema.md 的表格
#   ② internal/* 的编码错误常量 ↔ cmd/pk/present/codes.go 的码表（缺文案就会露出机器串）
codes:
	@go run tools/codes.go

keys:
	@sh tools/keys-sync.sh

loc:
	@sh tools/loccheck.sh

fmt:
	@out="$$(gofmt -l . | grep -v '^$$' || true)"; \
	if [ -n "$$out" ]; then echo "gofmt 未通过:"; echo "$$out"; exit 1; fi
	@echo "gofmt 通过"

vet:
	go vet ./...
	@echo "go vet 通过"

cover:
	@mkdir -p $(BUILD)
	@CGO_ENABLED=0 go test -count=1 -cover ./... 2>&1 | tee $(BUILD)/cover.log >/dev/null || true
	@awk -v IMIN=$(COVER_INTERNAL_MIN) -v IMIN_INSTALL=$(COVER_INSTALL_MIN) -v CMIN=$(COVER_CMD_MIN) -f tools/covercheck.awk $(BUILD)/cover.log

# 性能预算：每个基准同时卡 ns/op、B/op、allocs/op（阈值在 tools/benchcheck.awk）。
# -benchtime=500ms -count=6 + 取 best-of：要抓"真的变慢"，不是同机其他进程抢 CPU。
# 500ms 是时长预算下的取舍（5 个基准 × 6 轮 ≈ 25s）：取 best-of 后完全不抖，
# 想看更稳的数字就单跑 `make bench` 并改 -benchtime。
bench:
	@mkdir -p $(BUILD)
	@CGO_ENABLED=0 go test -run='^$$' -bench='Benchmark(ShimResolve|SpecParse|ProviderIndexParse|LedgerLoad|ArchiveExtract)$$' \
		-benchtime=500ms -benchmem -count=6 ./internal/shim ./internal/spec ./internal/provider ./internal/store ./internal/archive \
		| tee $(BUILD)/bench.log >/dev/null
	@awk -f tools/benchcheck.awk $(BUILD)/bench.log

golden:
	CGO_ENABLED=0 go test -count=1 -run 'Golden|NDJSON' ./internal/jsonout
	CGO_ENABLED=0 go test -count=1 -run 'TestHumanSnapshots' ./cmd/pk
	@echo "--json 契约 golden + 人读输出快照通过（改契约/文案请先改 testdata 再跑 -update / -update-snap）"

cross:
	@mkdir -p $(DIST)
	@for p in $(PLATFORMS); do \
		os=$${p%/*}; arch=$${p#*/}; \
		out=$(DIST)/packnest_$(VERSION)_$${os}_$${arch}; \
		mcp=$(DIST)/pk-mcp_$(VERSION)_$${os}_$${arch}; \
		if [ "$$os" = "windows" ]; then out=$$out.exe; mcp=$$mcp.exe; fi; \
		CGO_ENABLED=0 GOOS=$$os GOARCH=$$arch go build -trimpath -buildvcs=false -ldflags "$(LDFLAGS)" -o $$out ./cmd/pk || exit 1; \
		CGO_ENABLED=0 GOOS=$$os GOARCH=$$arch go build -trimpath -buildvcs=false -ldflags "$(LDFLAGS)" -o $$mcp ./cmd/pk-mcp || exit 1; \
		printf '  %-46s %s\n' "$$out" "$$(du -h $$out | cut -f1)"; \
		printf '  %-46s %s\n' "$$mcp" "$$(du -h $$mcp | cut -f1)"; \
	done
	@echo "6 平台交叉编译通过（pk + pk-mcp，CGO 未泄漏）"

# fuzz 五目标并行（各在自己的包目录），总时长 ≈ 单个 $(FUZZ_TIME)。
# 失败要把子进程的退出码抬出来：POSIX `wait` 无参数总返回 0，所以用失败标记文件。
fuzz:
	@mkdir -p $(BUILD); rm -f $(BUILD)/fuzz.fail
	@for t in $(FUZZ_TARGETS); do \
		pkg=$$(grep -rl "func $$t" internal | head -1 | xargs dirname); \
		echo "== $$t ($$pkg, $(FUZZ_TIME), 并行)"; \
		( CGO_ENABLED=0 go test -run='^$$' -fuzz="^$$t$$" -fuzztime=$(FUZZ_TIME) ./$$pkg > $(BUILD)/fuzz-$$t.log 2>&1 || cp $(BUILD)/fuzz-$$t.log $(BUILD)/fuzz.fail ) & \
	done; wait
	@if [ -f $(BUILD)/fuzz.fail ]; then tail -25 $(BUILD)/fuzz.fail; echo "✘ fuzz 失败（日志 $(BUILD)/fuzz-*.log）"; exit 1; fi
	@echo "fuzz $(words $(FUZZ_TARGETS)) 个目标并行通过（各 $(FUZZ_TIME)）"

accept:
	CGO_ENABLED=0 go test -count=1 -run 'TestAcceptance_' -v ./acceptance/... ./cmd/pk

# 安装脚本集成测试（离线：临时目录当静态源 + 临时密钥签 checksums.txt）。
# 不进 make check（要 ssh-keygen 与 python，且仓库外的人未必装了）；CI 用 script-test.yml 跑。
test-installers:
	@sh scripts/test-installers.sh

# pk-mcp 协议冒烟（initialize / tools/list / tools/call pk_list）。
# 不进 make check（需固定系统目录（共享 sysbin 五目录白名单，见 scripts/lib/sign.sh）里的 python3，缺工具 exit 4；且优先解包 dist/v<ver> 发布归档）；CI 有独立 job，由 .github/workflows/ci.yml 的 mcp-smoke 跑。
mcp-smoke:
	@sh scripts/mcp-smoke.sh

# ⭐ 14 项门禁，顺序即"越便宜越先"（loc/lang/keys/codes/sync 是纯统计，紧跟 fmt）。
check: fmt loc lang keys codes sync vet racecover cross fuzz bench golden gui-test
	@echo "===== make check 全部通过（14 项，含 GUI 无窗口验收）====="

# 官网：site/ → site/dist（版本号注入）。部署由 .github/workflows/pages.yml 负责。
site:
	@sh scripts/build-site.sh

# 把已发布产物拉下来和 checksums.txt 对：清单与产物对不上时立刻红。
verify-release:
	@sh scripts/verify-release.sh

# 渠道清单：必须先过 verify-release，否则会把错的 sha256 推进 tap/bucket。
publish-manifests: verify-release
	@sh scripts/gen-manifests.sh
	@PK_SKIP_LIVE_CHECK=1 sh scripts/release-taps.sh

list-providers:
	@go run ./cmd/pk mirror list

# 发布产物（方案 §13.3）：dist/v<version>/packnest_<version>_<os>_<arch>.{tar.gz,zip} + checksums.txt
# 目录结构故意与 gitee release 的 /download/v<version>/<file> 对齐，
# 这样把 dist/ 整个丢到任意静态 host，install.sh --base <url> 就能直接装（不走 gitee/GitHub）。
# 归档必须可重复：同一版本重跑构建要得到同一个 sha256（否则重跑一次 release 就会让
# 已发布的 tap/scoop 清单与产物对不上，0.7.0 就栽在这）。两条规则：
#   1. 打包前把产物 mtime 钉死（SOURCE_DATE）；
#   2. tar 走 `tar -cf - | gzip -n` 只此一种（gzip -n 不写文件名与时间戳），zip 用 -X；
#   3. 构建带 -buildvcs=false（否则 VCS 戳记把提交号写进二进制，提交后再构建一次 hash 就变）。
release:
	@if [ -n "$$(git status --porcelain)" ]; then \
		echo "✘ 工作树不干净：先提交再发版（版本号来自 git tag，脏树会让人分不清产物对应哪份代码）" >&2; exit 1; fi
	# tag 是 release API 按**远端 main** 建的：本地 HEAD 没推就发版，tag 会落在上一个提交上，
	# 而 provenance.json 记的是本地 HEAD —— 两边对不上（2026-11-15 v1.8.1 实测踩到）。
	@if [ -n "$$(git rev-parse @{u} 2>/dev/null)" ] && [ "$$(git rev-parse HEAD)" != "$$(git rev-parse @{u})" ]; then \
		echo "✘ 本地 HEAD 还没推：先 git push（tag 由发布脚本按远端 main 建，否则 tag 与 provenance 不一致）" >&2; exit 1; fi
	# 只清 CLI 自己的产物：dist/gui 属于独立发版的 GUI（自己的 gui-v* tag），
	# 整目录 rm -rf 会把它连带删掉 —— 随后 gen-manifests 找不到 dist/gui/checksums.txt，
	# 而 Scoop 的 GUI 清单还在，发布链就断在这里（2026-11-15 v1.8.1 实测踩到）。
	@rm -rf $(DIST)/v* $(DIST)/latest $(DIST)/install.sh $(DIST)/checksums.txt
	@mkdir -p $(DIST)/v$(VERSION)
	@for p in $(PLATFORMS); do \
		os=$${p%/*}; arch=$${p#*/}; \
		stage="$(CURDIR)/$(BUILD)/pkg/$${os}_$${arch}"; \
		rm -rf $$stage; mkdir -p $$stage; \
		out="$(CURDIR)/$(DIST)/v$(VERSION)"; \
		if [ "$$os" = "windows" ]; then \
			CGO_ENABLED=0 GOOS=$$os GOARCH=$$arch go build -trimpath -buildvcs=false -ldflags "$(LDFLAGS)" -o $$stage/packnest.exe ./cmd/pk || exit 1; \
			CGO_ENABLED=0 GOOS=$$os GOARCH=$$arch go build -trimpath -buildvcs=false -ldflags "$(LDFLAGS)" -o $$stage/pk-mcp.exe ./cmd/pk-mcp || exit 1; \
			touch -t $(SOURCE_DATE) $$stage/packnest.exe $$stage/pk-mcp.exe; \
			(cd $$stage && rm -f "$$out/packnest_$(VERSION)_$${os}_$${arch}.zip" && zip -q -X -o "$$out/packnest_$(VERSION)_$${os}_$${arch}.zip" packnest.exe pk-mcp.exe); \
		else \
			CGO_ENABLED=0 GOOS=$$os GOARCH=$$arch go build -trimpath -buildvcs=false -ldflags "$(LDFLAGS)" -o $$stage/packnest ./cmd/pk || exit 1; \
			CGO_ENABLED=0 GOOS=$$os GOARCH=$$arch go build -trimpath -buildvcs=false -ldflags "$(LDFLAGS)" -o $$stage/pk-mcp ./cmd/pk-mcp || exit 1; \
			touch -t $(SOURCE_DATE) $$stage/packnest $$stage/pk-mcp; \
			(tar -cf - -C $$stage packnest pk-mcp | gzip -n > "$$out/packnest_$(VERSION)_$${os}_$${arch}.tar.gz"); \
		fi; \
	done
	@$(MAKE) --no-print-directory provenance sbom
	@$(MAKE) --no-print-directory checksums
	@printf '%s\n' "$(VERSION)" > $(DIST)/latest
	@printf '%s\n' "$(VERSION)" > scripts/latest
	@echo "已同步 scripts/latest（安装脚本在 gitee API 不可用时的版本来源；记得提交）"
	@cp scripts/install.sh $(DIST)/install.sh
	@echo "可选：用离线私钥签名（PK_SIGNING_KEY=<私钥> sh scripts/sign-release.sh）"
	@echo "自托管基地址就绪：把 $(DIST)/ 整个目录丢到任意静态 host，即可 --base <url>"

# 顺序固定（归档 → provenance → SBOM）：同一版本重跑，checksums.txt 必须字节一致
checksums:
	@cd $(DIST)/v$(VERSION) && { sha256sum packnest_*.tar.gz packnest_*.zip provenance.json sbom.cdx.json 2>/dev/null \
		|| shasum -a 256 packnest_*.tar.gz packnest_*.zip provenance.json sbom.cdx.json; } > checksums.txt
	@cp $(DIST)/v$(VERSION)/checksums.txt $(DIST)/checksums.txt
	@echo "已生成 checksums.txt：" && cat $(DIST)/checksums.txt

# 构建溯源 + 依赖清单（都是随发布物一起签的文件；只读本机事实，无网络）
provenance:
	@mkdir -p $(DIST)/v$(VERSION)
	@go run tools/provenance.go -out $(DIST)/v$(VERSION)/provenance.json -version $(VERSION) \
		-ldflags "$(LDFLAGS)" -source-date $(SOURCE_DATE) -platforms "$(PLATFORMS)"

sbom:
	@mkdir -p $(DIST)/v$(VERSION)
	@go run tools/sbom.go -out $(DIST)/v$(VERSION)/sbom.cdx.json -version $(VERSION)

# GUI（cmd/pk-desktop）：CLI 的可视化补充，必须先有 pk。
# 2026-11-15 起界面是 **mygo 原生 UI（纯 Go、无 cgo、无 webview）**，与 CLI 一样进门禁（按包预算，见 tools/loc-budgets.txt）。
# 剩下的 Vue 前端只是 `--serve` 的冻结兜底页：只有刻意重建它时才跑 gui-frontend。
gui-frontend:
	@echo "注意：浏览器形态已冻结，只有特意要更新那页时才需要重建"
	@cd cmd/pk-desktop/frontend && npm ci --no-audit --no-fund && npm run build
	@echo "前端已重建：cmd/pk-desktop/frontend/dist（记得一起提交）"

gui:
	@cd cmd/pk-desktop && go build -o ../../$(BIN)-desktop .
	@echo "已构建 $(BIN)-desktop（需要本机已安装 pk 才能用）"

# macOS .app（本地自用：ad-hoc 签名；分发要 Developer ID + notarize）
gui-app:
	@sh cmd/pk-desktop/packaging/build-macos.sh $(VERSION)

# 浏览器形态（冻结静态页 + /api/*；原生界面与它共用同一个 internal/state）
gui-serve: gui
	@./$(BIN)-desktop --serve --addr 127.0.0.1:7799

# GUI 侧门禁：state 层单测 + 视图验收（ui.Tester 无窗口跑视图）+ 用真 CLI 校验 --json 契约
gui-test:
	@sh tools/guicov.sh

# 交叉编三平台 GUI（纯 Go，任何一台机器都能出全套；CI 的矩阵因此可以只剩一个 job）
gui-cross:
	@mkdir -p $(DIST)/gui
	@cd cmd/pk-desktop && for t in darwin/arm64 windows/amd64 windows/arm64 linux/amd64 linux/arm64; do \
		os=$${t%/*}; arch=$${t#*/}; ext=""; [ "$$os" = windows ] && ext=".exe"; \
		ldf="-s -w"; [ "$$os" = windows ] && ldf="-s -w -H windowsgui"; \
		CGO_ENABLED=0 GOOS=$$os GOARCH=$$arch go build -trimpath -ldflags "$$ldf" \
			-o "../../$(DIST)/gui/pk-desktop_$${os}_$${arch}$$ext" . || exit 1; \
		echo "  ok $$os/$$arch"; \
	done

# 上传到 gitee release（凭据走 ~/.pi/agent/local/secrets.env 的 GITEE_TOKEN）
gitee-release: release
	@sh scripts/release-gitee.sh

# 同步到 GitHub Releases（海外主源；产物与本机同一批，sha256 必然一致）
github-release:
	@sh scripts/release-github.sh

clean:
	rm -rf $(BUILD) $(DIST) $(BIN) coverage.out
