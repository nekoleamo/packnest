# packnest 的 Homebrew formula（自有 tap：brew install nekoleamo/packnest/packnest）
#
# formula 名是 packnest，装出来的命令是 pk（brew 允许两者不同名，先例 ripgrep→rg）。
# 由 scripts/gen-manifests.sh 生成，别手改。
class Packnest < Formula
  desc "国内网络开箱可用的多语言运行时安装器（node/pnpm/bun/go/python）"
  homepage "https://gitee.com/null_593_5354/packnest"
  version "1.10.3"
  license "MIT"

  on_macos do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.3/packnest_1.10.3_darwin_arm64.tar.gz"
      sha256 "359d50411f96aabd9d804996ff372f76a9d8a6f8226448451df5de58dcbe45d7"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.3/packnest_1.10.3_darwin_amd64.tar.gz"
      sha256 "0263413f7811e7ed22f62e27b76f16f4c212ffbeb8b367321cb197296814ad47"
    end
  end

  on_linux do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.3/packnest_1.10.3_linux_arm64.tar.gz"
      sha256 "6e048e4956d7c41a6cca6df95180ca1bace73ba15b4043b6b5236501d7d6ba23"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.3/packnest_1.10.3_linux_amd64.tar.gz"
      sha256 "c85ff0196db6348186443da769b2a7b431234f8cb391cd0083135d4b8cf7e66b"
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
