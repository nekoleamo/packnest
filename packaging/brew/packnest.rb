# packnest 的 Homebrew formula（自有 tap：brew install nekoleamo/packnest/packnest）
#
# formula 名是 packnest，装出来的命令是 pk（brew 允许两者不同名，先例 ripgrep→rg）。
# 由 scripts/gen-manifests.sh 生成，别手改。
class Packnest < Formula
  desc "国内网络开箱可用的多语言运行时安装器（node/pnpm/bun/go/python）"
  homepage "https://gitee.com/null_593_5354/packnest"
  version "1.10.1"
  license "MIT"

  on_macos do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.1/packnest_1.10.1_darwin_arm64.tar.gz"
      sha256 "2c0f4314c1a91b1044dbaf8c4a1f80b93c42bb1a838a118f5bbc87981e4b1483"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.1/packnest_1.10.1_darwin_amd64.tar.gz"
      sha256 "7afa42559fb2583e4bf4761fb7cb8af973543757f1fe5afb918626fb6f42e15f"
    end
  end

  on_linux do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.1/packnest_1.10.1_linux_arm64.tar.gz"
      sha256 "1c18479dd469919d9255ec8b13cfafe5f938cd9cb8183f3811907d7534287cee"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.1/packnest_1.10.1_linux_amd64.tar.gz"
      sha256 "36e46d4de33dee5afe0df729e5298c2acac4246061275a9c0ce4fec902f52d0c"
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
