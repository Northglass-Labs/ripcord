class Ripcord < Formula
  desc "Ask a person to approve what an agent is about to do"
  homepage "https://getripcord.app"
  license "Apache-2.0"

  on_macos do
    on_arm do
      url "https://github.com/Northglass-Labs/ripcord/releases/download/v1.2.0/ripcord-1.2.0-aarch64-apple-darwin.tar.gz"
      sha256 "767aba76a602818aad9a82839047a07c0dd41f5b568228b352b4f6471ce285a9"
    end
    on_intel do
      url "https://github.com/Northglass-Labs/ripcord/releases/download/v1.2.0/ripcord-1.2.0-x86_64-apple-darwin.tar.gz"
      sha256 "f88f927eeb82eecd3dfb0e2f15ac7eeedf18a4cd2157ce03302ceca4f0a5e8ac"
    end
  end

  on_linux do
    on_arm do
      url "https://github.com/Northglass-Labs/ripcord/releases/download/v1.2.0/ripcord-1.2.0-aarch64-unknown-linux-musl.tar.gz"
      sha256 "06a5d14d30f8dd6f30623c02efe4e11f2bba4f1048f24b5e6a87c42c065aacac"
    end
    on_intel do
      url "https://github.com/Northglass-Labs/ripcord/releases/download/v1.2.0/ripcord-1.2.0-x86_64-unknown-linux-musl.tar.gz"
      sha256 "2689f8e7c479ebe94b70a665de436fe38276fdf4289ea3426a4883b28c05749d"
    end
  end

  def install
    bin.install "ripcord"
  end

  def caveats
    <<~EOS
      Pair your iPhone and tell your agents about Ripcord:
        ripcord setup
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/ripcord --version")
    assert_match "Ask every paired phone", shell_output("#{bin}/ripcord help ask")
  end
end
