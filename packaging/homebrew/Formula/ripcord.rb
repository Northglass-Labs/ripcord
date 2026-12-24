class Ripcord < Formula
  desc "Ask a person to approve what an agent is about to do"
  homepage "https://getripcord.app"
  license "Apache-2.0"

  on_macos do
    on_arm do
      url "https://github.com/Northglass-Labs/ripcord/releases/download/v1.2.0/ripcord-1.2.0-aarch64-apple-darwin.tar.gz"
      sha256 "0000000000000000000000000000000000000000000000000000000000000000"
    end
    on_intel do
      url "https://github.com/Northglass-Labs/ripcord/releases/download/v1.2.0/ripcord-1.2.0-x86_64-apple-darwin.tar.gz"
      sha256 "0000000000000000000000000000000000000000000000000000000000000000"
    end
  end

  on_linux do
    on_arm do
      url "https://github.com/Northglass-Labs/ripcord/releases/download/v1.2.0/ripcord-1.2.0-aarch64-unknown-linux-musl.tar.gz"
      sha256 "0000000000000000000000000000000000000000000000000000000000000000"
    end
    on_intel do
      url "https://github.com/Northglass-Labs/ripcord/releases/download/v1.2.0/ripcord-1.2.0-x86_64-unknown-linux-musl.tar.gz"
      sha256 "0000000000000000000000000000000000000000000000000000000000000000"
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
