# packnest 的 Homebrew formula（自有 tap：brew install nekoleamo/packnest/packnest）
#
# formula 名是 packnest，装出来的命令是 pk（brew 允许两者不同名，先例 ripgrep→rg）。
# 由 scripts/gen-manifests.sh 生成，别手改。
class Packnest < Formula
  desc "国内网络开箱可用的多语言运行时安装器（node/pnpm/bun/go/python）"
  homepage "https://gitee.com/null_593_5354/packnest"
  version "1.9.3"
  license "MIT"

  on_macos do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.9.3/packnest_1.9.3_darwin_arm64.tar.gz"
      sha256 "afbed073296d6165300a0080fe41a55cc163b0db83740b0e5a5893340bf29aaa"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.9.3/packnest_1.9.3_darwin_amd64.tar.gz"
      sha256 "31e01794ba36a928df686df75b94093e89959c996d7f8f5c775cc0ab7b5ff75d"
    end
  end

  on_linux do
    on_arm do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.9.3/packnest_1.9.3_linux_arm64.tar.gz"
      sha256 "478caff638e45eb8e73ff01f955c0fe2268af2bc6b15218e5a66fade1a6a524a"
    end
    on_intel do
      url "https://gitee.com/null_593_5354/packnest/releases/download/v1.9.3/packnest_1.9.3_linux_amd64.tar.gz"
      sha256 "461f72aa7110f12cbc6c656c044c25542918d9d3c91d9a46240a5d4a0153cbee"
    end
  end

  def install
    bin.install "packnest"
    bin.install_symlink "packnest" => "pk"
  end

  test do
    assert_match "packnest v", shell_output("#{bin}/pk --version")
  end
end
