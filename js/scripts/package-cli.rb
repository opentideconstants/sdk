require "digest"
require "fileutils"
require "json"
require "open3"
require "rubygems/package"
require "tmpdir"
require "zlib"

NODE_VERSION = "24.22.3".freeze
NODE_RELEASE_KEY = "5BE8A3F6C8A5C01D106C0AD820B1A390B168D356".freeze
TARGETS = {
    "darwin-arm64" => "tar.gz",
    "darwin-x64" => "tar.gz",
    "linux-arm64" => "tar.xz",
    "linux-x64" => "tar.xz",
}.freeze
LAUNCHER = <<~'SH'.freeze
    #!/bin/sh
    set -eu
    bin_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd -P)
    exec "$bin_dir/../lib/node" "$bin_dir/../lib/sdk/bin/otc.js" "$@"
SH

def run(*argv, **options)
    stdout, stderr, status = Open3.capture3(*argv, **options)
    raise "#{argv.first} failed (#{status.exitstatus}): #{stderr}\n#{stdout}" unless status.success?

    stdout
end

def verified_node_manifest(runtime_dir, scratch)
    manifest = File.join(scratch, "SHASUMS256.txt")
    keyring = File.join(scratch, "node-release.gpg")
    run("gpg", "--batch", "--no-options", "--dearmor", "--output", keyring, File.join(runtime_dir, "node-release-key.asc"))
    status = run("gpgv", "--keyring", keyring, "--status-fd", "1", "--output", manifest,
        File.join(runtime_dir, "SHASUMS256.txt.asc"))
    signers = status.lines.grep(/\A\[GNUPG:\] VALIDSIG /).map { |line| line.split.last }
    raise "Node manifest signer does not match #{NODE_RELEASE_KEY}" unless signers == [NODE_RELEASE_KEY]

    File.readlines(manifest, chomp: true).reject(&:empty?).each_with_object({}) do |line, entries|
        entry = /\A([0-9a-f]{64})\s+(\S+)\z/.match(line)
        raise "Invalid Node checksum entry" unless entry

        sha256, name = entry.captures
        raise "Duplicate Node checksum entry: #{name}" if entries.key?(name)

        entries[name] = sha256
    end
end

def verify_sdk_package(package)
    required = %w[package/package.json package/bin/otc.js package/dist/index.js package/dist/cli/stations.js]
    present = Zlib::GzipReader.open(package) do |gzip|
        Gem::Package::TarReader.new(gzip).each_with_object([]) do |entry, files|
            files << entry.full_name if entry.file? && entry.header.size.positive?
        end
    end
    missing = required - present
    unless missing.empty?
        raise "SDK package is missing required files: #{missing.join(', ')}. Build the SDK before packaging or enable npm lifecycle scripts."
    end
end

def pack_archive(tree, archive, root_name)
    Zlib::GzipWriter.open(archive) do |gzip|
        gzip.mtime = 0
        Gem::Package::TarWriter.new(gzip) do |tar|
            tar.mkdir(root_name, 0o755)
            Dir.glob("**/*", File::FNM_DOTMATCH, base: tree).sort.each do |relative|
                next if relative == "."

                source = File.join(tree, relative)
                name = "#{root_name}/#{relative}"
                info = File.lstat(source)
                if info.directory?
                    tar.mkdir(name, 0o755)
                else
                    raise "Unexpected SDK archive entry: #{relative}" unless info.file?

                    mode = %w[bin/otc lib/node].include?(relative) ? 0o755 : 0o644
                    tar.add_file_simple(name, mode, info.size) do |item|
                        File.open(source, "rb") { |input| IO.copy_stream(input, item) }
                    end
                end
            end
        end
    end
end

def bundle(runtime_dir, manifest, package, provenance, target, extension, out, scratch)
    runtime_name = "node-v#{NODE_VERSION}-#{target}"
    runtime_file = "#{runtime_name}.#{extension}"
    runtime = File.join(runtime_dir, runtime_file)
    expected = manifest.fetch(runtime_file)
    raise "Node archive checksum mismatch: #{runtime_file}" unless Digest::SHA256.file(runtime).hexdigest == expected

    Dir.mktmpdir("target-", scratch) do |tree|
        run("tar", "-xf", runtime, "-C", tree, "#{runtime_name}/bin/node", "#{runtime_name}/LICENSE")
        layout = File.join(tree, "layout")
        FileUtils.mkdir_p([File.join(layout, "bin"), File.join(layout, "lib/sdk")])
        File.rename(File.join(tree, runtime_name, "bin/node"), File.join(layout, "lib/node"))
        File.rename(File.join(tree, runtime_name, "LICENSE"), File.join(layout, "lib/NODE-LICENSE"))
        run("tar", "-xzf", package, "-C", File.join(layout, "lib/sdk"), "--strip-components", "1")
        File.write(File.join(layout, "bin/otc"), LAUNCHER)
        receipt = provenance.merge("target" => target, "node_archive" => runtime_file, "node_sha256" => expected)
        File.write(File.join(layout, "artifact-manifest.json"), JSON.pretty_generate(receipt) + "\n")
        root_name = "otc-#{provenance.fetch('version')}-#{target}"
        file_name = "#{root_name}.tar.gz"
        archive = File.join(out, file_name)
        pack_archive(layout, archive, root_name)
        receipt.merge("archive" => file_name, "sha256" => Digest::SHA256.file(archive).hexdigest)
    end
end

abort "Usage: ruby js/scripts/package-cli.rb NODE_RUNTIME_DIR NEW_OUTPUT_DIR" unless ARGV.length == 2
runtime_dir, output = ARGV.map { |argument| File.expand_path(argument) }
src = File.expand_path("..", __dir__)
raise "Output must be outside the SDK worktree" if output.start_with?(File.dirname(src) + File::SEPARATOR)
raise "Output already exists: #{output}" if File.exist?(output)
dirty = run("git", "status", "--porcelain", "--", ".", chdir: src)
raise "Commit SDK changes before packaging:\n#{dirty}" unless dirty.empty?

commit = run("git", "rev-parse", "HEAD", chdir: src).strip
ENV["SOURCE_DATE_EPOCH"] = run("git", "show", "-s", "--format=%ct", commit, chdir: src).strip
FileUtils.mkdir_p(File.dirname(output))
Dir.mktmpdir(".otc-release-", File.dirname(output)) do |scratch|
    manifest = verified_node_manifest(runtime_dir, scratch)
    packed = JSON.parse(run("npm", "pack", "--json", "--pack-destination", scratch, chdir: src)).fetch(0)
    raise "Unexpected npm package name" unless packed.fetch("name") == "opentideconstants"

    package = File.join(scratch, packed.fetch("filename"))
    verify_sdk_package(package)
    provenance = {
        "version" => packed.fetch("version"),
        "sdk_commit" => commit,
        "sdk_package_sha256" => Digest::SHA256.file(package).hexdigest,
        "node_version" => NODE_VERSION,
        "node_signer" => NODE_RELEASE_KEY,
    }
    out = File.join(scratch, "artifacts")
    Dir.mkdir(out)
    artifacts = TARGETS.map do |target, extension|
        bundle(runtime_dir, manifest, package, provenance, target, extension, out, scratch)
    end
    formula = File.read(File.join(src, "distribution/otc.rb"))
    formula = formula.gsub("__OTC_VERSION__", provenance.fetch("version"))
    %w[arm64 x64].each do |arch|
        artifact = artifacts.find { |item| item.fetch("target") == "darwin-#{arch}" }
        formula = formula.gsub("__#{arch.upcase}_SHA256__", artifact.fetch("sha256"))
    end
    File.write(File.join(out, "otc.rb"), formula)
    File.write(File.join(out, "manifest.json"), JSON.pretty_generate(artifacts) + "\n")
    File.write(File.join(out, "SHA256SUMS"), artifacts.map { |item| "#{item.fetch('sha256')}  #{item.fetch('archive')}\n" }.join)
    File.rename(out, output)
end
puts output
