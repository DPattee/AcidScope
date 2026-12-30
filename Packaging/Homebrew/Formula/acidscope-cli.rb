# frozen_string_literal: true

# Homebrew formula for the standalone cross-platform AcidScope CLI.
class AcidscopeCli < Formula
  desc "Remote control CLI for the AcidScope audio visualizer"
  homepage "https://github.com/DPattee/AcidScope"
  url "https://github.com/DPattee/AcidScope.git",
      tag:      "v1.0.0",
      revision: "0000000000000000000000000000000000000000"
  license "MIT"
  head "https://github.com/DPattee/AcidScope.git", branch: "main"

  on_macos do
    depends_on xcode: ["16.0", :build]
  end

  on_linux do
    depends_on "swift" => :build
  end

  def install
    cd "Apps/AcidScopeCLI" do
      inreplace "Sources/AcidScopeCLICore/CLIVersion.swift",
                /public static let current = ".*"/,
                "public static let current = \"#{version}\""
      args = ["--disable-sandbox", "-c", "release"]
      args << "--static-swift-stdlib" if OS.linux?
      system "swift", "build", *args
      bin.install ".build/release/acidscope"
    end

    generate_completions_from_executable(bin/"acidscope", "completions")
  end

  def caveats
    <<~EOS
      Installing the AcidScope desktop app via Homebrew Cask also links `acidscope`
      into your PATH. Avoid installing both `acidscope` (cask) and `acidscope-cli`
      at the same time to prevent symlink conflicts.
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/acidscope --version")
    assert_match "AcidScope", shell_output("#{bin}/acidscope --help")
  end
end
