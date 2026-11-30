# Render with js/scripts/package-cli.rb to bind the version and archive checksums.
class Otc < Formula
    desc "OpenTideConstants tide and current command-line tools"
    homepage "https://opentideconstants.org"
    version "__OTC_VERSION__"
    license "MIT"

    depends_on :macos

    on_arm do
        url "https://github.com/opentideconstants/sdk/releases/download/otc-v#{version}/otc-#{version}-darwin-arm64.tar.gz"
        sha256 "__ARM64_SHA256__"
    end

    on_intel do
        url "https://github.com/opentideconstants/sdk/releases/download/otc-v#{version}/otc-#{version}-darwin-x64.tar.gz"
        sha256 "__X64_SHA256__"
    end

    def install
        libexec.install "bin", "lib", "artifact-manifest.json"
        bin.write_exec_script libexec/"bin/otc"
    end

    test do
        assert_match "otc stations", shell_output("#{bin}/otc --help")
    end
end
