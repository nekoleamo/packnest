# packnest 的 Homebrew formula（自有 tap：brew install nekoleamo/packnest/packnest）
#
# formula 名是 packnest，装出来的命令是 pk（brew 允许两者不同名，先例 ripgrep→rg）。
# 由 scripts/gen-manifests.sh 生成，别手改。
class Packnest < Formula
  desc "国内网络开箱可用的多语言运行时安装器（node/pnpm/bun/go/python）"
  homepage "https://gitee.com/null_593_5354/packnest"
  version "1.10.4"
  license "MIT"

  on_macos do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.4/packnest_1.10.4_darwin_arm64.tar.gz"
      sha256 "ab0c39158ed95909bd1ff064ae6cecd32ce68f4f86f7b6e1df5a932639e18489"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.4/packnest_1.10.4_darwin_amd64.tar.gz"
      sha256 "b2c7a841a0b23d45edad8fec365911460964a8b1780b1aab4cf3825956b1b1cf"
    end
  end

  on_linux do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.4/packnest_1.10.4_linux_arm64.tar.gz"
      sha256 "9ef95b786bf39dfe49deb67a2984dbdfd7205236ec9f8afdbd2b8e322f4962bc"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.4/packnest_1.10.4_linux_amd64.tar.gz"
      sha256 "85e52d8dc3837f623403a62f833593a0d3747471ee7e54b0ed2064b61b992dbb"
    end
  end

  def install
    bin.install "packnest"
    bin.install "pk-mcp"
    bin.install_symlink "packnest" => "pk"
  end

  test do
    assert_match "packnest v#{Regexp.escape(version)} \\(", shell_output("#{bin}/pk --version")
    init = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'
    out = shell_output("printf '%s\\n' '#{init}' | PK_BIN=#{bin}/pk #{bin}/pk-mcp")
    assert_match '"name":"pk-mcp"', out
    assert_match "\"version\":\"#{Regexp.escape(version)}\"", out
  end
end
