# packnest 的 Homebrew formula（自有 tap：brew install nekoleamo/packnest/packnest）
#
# formula 名是 packnest，装出来的命令是 pk（brew 允许两者不同名，先例 ripgrep→rg）。
# 由 scripts/gen-manifests.sh 生成，别手改。
class Packnest < Formula
  desc "国内网络开箱可用的多语言运行时安装器（node/pnpm/bun/go/python）"
  homepage "https://gitee.com/null_593_5354/packnest"
  version "1.10.0"
  license "MIT"

  on_macos do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.0/packnest_1.10.0_darwin_arm64.tar.gz"
      sha256 "2197b3baaac4b7a3dc0f65f574ff5a8f44cf08bed0f75359b64973a7b6084026"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.0/packnest_1.10.0_darwin_amd64.tar.gz"
      sha256 "0db803589bacd9b83682c5af55b782f619718a1c0a6f2e6fee4fe22a42a8d5ca"
    end
  end

  on_linux do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.0/packnest_1.10.0_linux_arm64.tar.gz"
      sha256 "62e937868ac851d835d8925339102dd2ce4255dcedb93ce19792b1fefe8e7d89"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.0/packnest_1.10.0_linux_amd64.tar.gz"
      sha256 "27deca1f52c896e4b5607f2e9bdae4690cd8aea062740522e92c3a6159a9c663"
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
