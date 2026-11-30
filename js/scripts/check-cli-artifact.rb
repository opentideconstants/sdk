require "digest"
require "fileutils"
require "json"
require "net/http"
require "open3"
require "rbconfig"
require "socket"
require "timeout"
require "tmpdir"

RELEASE = "20261130".freeze
DATA_SHA256 = {
    "jsonl" => "815383719e1dc4b04e051089e235df5118b80e35f81be6eec0843d0c334a160d",
    "jsonl.gz" => "ebcf1e4999f6a8ae4f3caec1c8f907a1369d3d26db4e546dd2da60be7f7390fc",
    "meta.json" => "252249380e95df2d5cf42df7147555d4c0a25e0e8268d294e0dfae1f15d5f354",
    "sha256" => "e69a3b073d16c8b8558851a0a12c19b625c7e3f5aab73ac2fffd9e5952285994",
}.freeze
TIDE = "OTC-ee4593cd".freeze
CURRENT = "OTC-0034ae14".freeze
START = "2026-11-29T00:00:00-08:00".freeze
STOP = "2026-11-30T00:00:00-08:00".freeze
# Sealed offline timeline in order, encoded as JSON pairs of timestamp and height in millimetres.
TIDE_TIMELINE_SHA256 = "0b282a0fb6e2336f16c66b9d9d9268b401bffffcd5e700f7977500065e182a32".freeze
DARWIN_LOOPBACK_ONLY = '(version 1) (allow default) (deny network-outbound) (allow network-outbound (remote ip "localhost:*"))'.freeze

def require_check(ok, message)
    raise message unless ok
end

def command(env, *argv)
    options = { unsetenv_others: true }
    stdout, stderr, status = Open3.capture3(env, *argv, options)
    require_check(status.success?, "#{argv.join(' ')} failed (#{status.exitstatus}): #{stderr}")
    stdout
end

def offline_prefix
    return ["/usr/bin/sandbox-exec", "-p", DARWIN_LOOPBACK_ONLY] if RbConfig::CONFIG.fetch("host_os").include?("darwin")

    network_up = Socket.getifaddrs.any? do |interface|
        (interface.flags & Socket::IFF_UP) != 0 && (interface.flags & Socket::IFF_LOOPBACK).zero?
    end
    require_check(!network_up, "Run Linux offline checks in a network-disabled environment")
    []
end

def data_file(path)
    extension = File.basename(path).delete_prefix("OTC_#{RELEASE}.")
    require_check(%w[jsonl jsonl.gz].include?(extension), "Use the pinned public OTC_#{RELEASE}.jsonl[.gz]")
    dir = File.dirname(path)
    files = {
        path => extension,
        File.join(dir, "OTC_#{RELEASE}.meta.json") => "meta.json",
        File.join(dir, "OTC_#{RELEASE}.sha256") => "sha256",
    }
    files.each do |file, ext|
        require_check(Digest::SHA256.file(file).hexdigest == DATA_SHA256.fetch(ext), "Public fixture checksum mismatch: #{file}")
    end
    path
end

def prediction(document, station)
    result = document.fetch("prediction")
    require_check(result.fetch("station_id") == station && result.fetch("release") == RELEASE, "Prediction identity mismatch")
    require_check(!result.fetch("items").empty?, "Prediction has no items")
    result
end

def serve(env, prefix, launcher, file_args, tide)
    Open3.popen3(env, *prefix, launcher, "serve", *file_args, "--port", "0", unsetenv_others: true) do |input, stdout, stderr, wait|
        input.close
        begin
            announcement = Timeout.timeout(90) { stdout.gets }
            match = /\AListening on http:\/\/127\.0\.0\.1:(\d+)/.match(announcement.to_s)
            require_check(match, "Serve failed to bind to loopback: #{announcement || stderr.read}")
            http = Net::HTTP.new("127.0.0.1", Integer(match[1]), nil)
            http.open_timeout = 5
            http.read_timeout = 30
            query = URI.encode_www_form(from: START, to: STOP, step: "3600", units: "meters")
            route = "/stations/#{TIDE}/timeline?#{query}"
            response = http.get(route)
            require_check(response.code == "200", "Serve timeline failed: #{response.code}")
            served = prediction(JSON.parse(response.body).fetch("result"), TIDE)
            rows = ->(result) { result.fetch("items").map { |item| item.values_at("time", "height") } }
            require_check(rows.call(tide) == rows.call(served), "CLI and serve tide values differ")
            require_check(http.request(Net::HTTP::Options.new(route)).code == "204", "Serve preflight did not return 204")
        ensure
            Process.kill("TERM", wait.pid) if wait.alive?
            Process.kill("KILL", wait.pid) unless wait.join(5)
            wait.join
        end
    end
end

def check_offline(env, launcher, archive_info, file)
    prefix = offline_prefix
    file_args = ["--offline", "--file", data_file(file)]
    cli = ->(*argv) { JSON.parse(command(env, *prefix, launcher, *argv, *file_args, "--json")) }
    nearby = cli.call("stations", "--near", "37.8,-122.4", "--country", "US", "--limit", "2").fetch("stations")
    require_check(!nearby.empty? && nearby.all? { |row| row.fetch("country") == "USA" }, "Country-filtered discovery failed")
    info = cli.call("info", TIDE)
    require_check(info.fetch("version") == archive_info.fetch("version") && info.fetch("release") == RELEASE &&
        info.fetch("station").fetch("station_id") == TIDE, "Installed version or release does not match")
    bounds = ["--from", START, "--to", STOP]
    tide = prediction(cli.call("timeline", TIDE, *bounds, "--step", "3600"), TIDE)
    require_check(tide.fetch("items").length == 24, "SDK tide timeline must cover the stop-exclusive day at hourly steps")
    current = prediction(cli.call("currents", "events", CURRENT, "--bin", "1", *bounds), CURRENT)
    require_check(current.fetch("bin_number") == 1 && !current.fetch("reference_station_id").nil?, "Reference current bin changed")
    serve(env, prefix, launcher, file_args, tide)
    { "discovery" => nearby.size, "tide_samples" => 24, "current_events" => current.fetch("items").length, "serve" => "pass" }
end

def check_sparse(env, launcher, scratch)
    cache = File.join(scratch, "fresh sparse cache")
    raw = command(env, launcher, "timeline", TIDE, "--from", START, "--to", STOP, "--step", "3600",
        "--release", RELEASE, "--base-url", "https://data.opentideconstants.org", "--mode", "stream", "--cache-dir", cache, "--json")
    result = prediction(JSON.parse(raw), TIDE)
    manifests = Dir.glob(File.join(cache, "**/OTC_#{RELEASE}.sha256"))
    require_check(manifests.size == 1 && Digest::SHA256.file(manifests.first).hexdigest == DATA_SHA256.fetch("sha256"),
        "Sparse release manifest differs from the pinned public release")
    items = result.fetch("items")
    require_check(items.length == 24, "Sparse tide timeline must cover the stop-exclusive day at hourly steps")
    timeline = items.map { |item| [item.fetch("time"), (item.fetch("height_m") * 1000).round] }
    require_check(Digest::SHA256.hexdigest(JSON.generate(timeline)) == TIDE_TIMELINE_SHA256,
        "Sparse tide timeline differs from the pinned offline values")
    records = Dir.glob(File.join(cache, "**/station-records/*.json"))
    require_check(!records.empty?, "No station row passed through the packaged range worker")
    records.each do |file|
        require_check(Digest::SHA256.file(file).hexdigest == File.basename(file, ".json"), "Range cache row digest mismatch")
    end
    whole = Dir.glob(File.join(cache, "**/OTC_#{RELEASE}.{jsonl,jsonl.gz,json,json.gz}"))
    require_check(whole.empty?, "Sparse test fetched a complete release body")
    { "tide_samples" => items.length, "verified_range_records" => records.size, "full_release_files" => 0 }
end

usage = "Usage: ruby js/scripts/check-cli-artifact.rb ARCHIVE RECEIPT_DIR RELEASE_FILE --offline|--sparse"
abort usage unless ARGV.length == 4 && %w[--offline --sparse].include?(ARGV.last)
archive, receipt_dir, file = ARGV.first(3).map { |argument| File.expand_path(argument) }
scope = ARGV.last
name = File.basename(archive)
sha256 = Digest::SHA256.file(archive).hexdigest
checksum = File.readlines(File.join(File.dirname(archive), "SHA256SUMS")).find { |line| line.split.last == name }
require_check(checksum&.split&.first == sha256, "Artifact checksum does not match SHA256SUMS")

Dir.mktmpdir("otc relocated archive ") do |scratch|
    env = { "PATH" => "/usr/bin:/bin", "HOME" => scratch }
    command(env, "/usr/bin/tar", "-xzf", archive, "-C", scratch)
    root = File.join(scratch, name.delete_suffix(".tar.gz"))
    archive_info = JSON.parse(File.read(File.join(root, "artifact-manifest.json")))
    os = RbConfig::CONFIG.fetch("host_os").include?("darwin") ? "darwin" : "linux"
    arch = RbConfig::CONFIG.fetch("host_cpu").match?(/\A(aarch64|arm64)\z/) ? "arm64" : "x64"
    require_check(archive_info.fetch("target") == "#{os}-#{arch}", "Run the smoke on the matching target platform")
    launcher = File.join(root, "bin/otc")
    require_check(command(env, launcher, "--help").include?("otc stations"), "No-Node --help check failed")
    checks = if scope == "--offline"
        check_offline(env, launcher, archive_info, file)
    else
        check_sparse(env, launcher, scratch)
    end
    FileUtils.mkdir_p(receipt_dir)
    receipt = archive_info.merge("archive_sha256" => sha256, "mode" => scope.delete_prefix("--"), "checks" => checks)
    File.write(File.join(receipt_dir, "receipt.json"), JSON.pretty_generate(receipt) + "\n")
    puts JSON.generate(receipt)
end
