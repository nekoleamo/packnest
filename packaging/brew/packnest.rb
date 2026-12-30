# packnest 的 Homebrew formula（自有 tap：brew install nekoleamo/packnest/packnest）
#
# formula 名是 packnest，装出来的命令是 pk（brew 允许两者不同名，先例 ripgrep→rg）。
# 由 scripts/gen-manifests.sh 生成，别手改。
class Packnest < Formula
  desc "国内网络开箱可用的多语言运行时安装器（node/pnpm/bun/go/python）"
  homepage "https://gitee.com/null_593_5354/packnest"
  version "1.10.2"
  license "MIT"

  on_macos do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.2/packnest_1.10.2_darwin_arm64.tar.gz"
      sha256 "3f08a267acb98f3a3d9c8629396c15c22819e61421f7cdec525809732b1b5c49"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.2/packnest_1.10.2_darwin_amd64.tar.gz"
      sha256 "c0d0388a9a0125cfdaab7daa1d44ed6ab2cab1cad1cc739fd2412c27b7a0c53a"
    end
  end

  on_linux do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.2/packnest_1.10.2_linux_arm64.tar.gz"
      sha256 "fbde2ba0a925e57b3fe5deb39b5f1c67f345f50507871fba4b83affe76bbfe61"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.10.2/packnest_1.10.2_linux_amd64.tar.gz"
      sha256 "5ab78d1b1241b60601f7f401978241616d9d18209820a24a5b5c045450cb1738"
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
