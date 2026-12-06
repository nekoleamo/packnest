package install

// 编排层的问题码（稳定；文案在 cmd/pk/present 的码表里）。
//
// 命名：`install.*` 是安装/卸载/编排，`lock.*` 是 pk.lock，`project.*` 是 pk.toml / package.json。
const (
	// 安装与产物流转
	CodeNetwork         = "install.network"
	CodeNetworkProbe    = "install.network_probe"
	CodePlatformMissing = "install.platform_missing"
	CodeMinVersion      = "install.min_version"
	CodeExtractFailed   = "install.extract_failed"
	CodeSpecInvalid     = "install.spec_invalid"
	CodeRequiresMissing = "install.requires_missing"
	CodeNotInstalled    = "install.not_installed"
	// 哨兵错误本身（errors.Is 用）：带参数的人读文案由上面那些码渲染
	CodeErrNotInstalled     = "install.sentinel_not_installed"
	CodeErrRequiresMissing  = "install.sentinel_requires_missing"
	CodeErrFrozenMismatch   = "install.sentinel_frozen_mismatch"
	CodeErrCompanionCeiling = "install.sentinel_companion_ceiling"
	CodeErrNetwork          = "install.sentinel_network"
	CodeNpmProviderGone     = "install.npm_provider_missing"
	CodeCorepackAbsent      = "install.corepack_absent"
	CodeCorepackOutput      = "install.corepack_output"
	CodeCorepackEnable      = "install.corepack_enable"
	CodeCompanionLookup     = "install.companion_lookup"
	CodeCompanionIndex      = "install.companion_index"
	CodeCompanionNoVer      = "install.companion_no_version"
	CodeCompanionPlace      = "install.companion_place"
	// mirror/abort 事件的 msg 片段（1.8：内部只给码，CLI 渲染成当前语言）。
	CodeMirrorProbe       = "install.mirror_probe"
	CodeMirrorProbeCached = "install.mirror_probe_cached"
	CodeAbortBatch        = "install.abort_batch"
	CodeAbortNotInstalled = "install.abort_not_installed"
	// CodeUseNotConfirmed 是 `pk use` 发现目标版本没装、用户（或非交互环境）没确认时给的码。
	CodeUseNotConfirmed = "install.use_not_confirmed"
	// 卸载
	CodeNotInLedger     = "install.not_in_ledger"
	CodeStillReferenced = "install.still_referenced"
	CodeRemoveFailed    = "install.remove_failed"
	// CodePathOutsideTools 是 remove_failed 的原因（台账里的路径越界，拒删）。
	CodePathOutsideTools = "install.path_outside_tools"
	CodeNoVersions       = "install.no_versions"
	CodeVersionsRefused  = "install.versions_refused"
	CodeShimRemoveFailed = "install.shim_remove"
	// pk.lock
	CodeLockLoad            = "lock.load"
	CodeLockParse           = "lock.parse"
	CodeLockEncode          = "lock.encode"
	CodeLockMissing         = "lock.missing"
	CodeLockMismatch        = "lock.mismatch"
	CodeLockDeclaredMissing = "lock.declared_missing"
	CodeLockSpecInvalid     = "lock.spec_invalid"
	CodeLockAliasFrozen     = "lock.alias_frozen"
	CodeLockVersionMismatch = "lock.version_mismatch"
	CodeProjectEnginesNode  = "project.engines_node"
	CodeProjectReadFailed   = "project.read_failed"
	CodeProjectParseFailed  = "project.parse_failed"

	// upgrade：为什么没升（Skipped 的人读文案在 present）
	CodeSkipNoStable     = "upgrade.skip_no_stable"
	CodeSkipUpToDate     = "upgrade.skip_up_to_date"
	CodeSkipNpmCompanion = "upgrade.skip_npm_companion"
	CodeSkipNotInstalled = "upgrade.skip_not_installed"
	CodeLockToolMissing  = "lock.tool_missing"
	CodeLockNoInstall    = "lock.no_install"
	CodeLockSHAMismatch  = "lock.sha_mismatch"
	// 项目文件
	CodeProjectRead       = "project.read"
	CodeProjectParse      = "project.parse"
	CodeEnginesUnparsable = "project.engines_unparsable"
)
