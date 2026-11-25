require "digest"
require "json"
require "open3"

root = File.expand_path("../../..", __dir__)
fixture = File.join(root, "conformance/fixtures/good/OTC_20991231.2.jsonl")
unknown_fixture = File.join(root, "conformance/fixtures/bad/unknown-enums/OTC_20991231.jsonl")
requests = [
    { op: "open", args: { file: fixture, mode: "stream" } },
    { op: "station", args: { station_id: "OTC-T-0001" } },
    { op: "search", args: { name: "pier" } },
    { op: "release_files", args: {} },
    { op: "open", args: { file: unknown_fixture, mode: "stream" } },
    { op: "station", args: { station_id: "OTC-T-0014" } },
    { op: "open", args: { file: fixture, mode: "stream" } },
    { op: "station_by_alias", args: { system: "noaa", alias_id: "9900001" } },
    { op: "stations", args: { country: "USA" } },
    { op: "iter_stations", args: { country: "USA" } },
    { op: "bbox", args: { south: 37.8, west: -122.5, north: 37.9, east: -122.4 } },
    { op: "near", args: { lat: 37.8063, lon: -122.4659, radius_km: 1, limit: 1 } },
    { op: "nearest", args: { lat: 37.8063, lon: -122.4659 } },
    { op: "tombstone_count", args: {} },
    { op: "constituent_names", args: {} },
    { op: "citation", args: {} }
]
input = requests.map { |request| JSON.generate(request) }.join("\n") + "\n"
out, err, status = Open3.capture3("ruby", "conformance/runners/kotlin/run.rb", stdin_data: input, chdir: root)
abort "runner failed: #{err}" unless status.success?
rows = out.lines.map { |line| JSON.parse(line) }
abort "runner request failed: #{out}" unless rows.drop(1).all? { |row| row["ok"] }
cases = JSON.parse(File.read(File.join(root, "conformance/cases/stations.json"))).fetch("cases")
expected = cases.find { |item| item.fetch("id") == "stations/OTC-T-0001" }.fetch("steps").first.fetch("expect").fetch("station")
abort "station differs from shared expected data" unless rows.fetch(2).fetch("result").fetch("station") == expected
abort "search differs from shared expected data" unless rows.fetch(3).fetch("result").fetch("station_ids") == %w[OTC-T-0022 OTC-T-0004]
files = rows.fetch(4).fetch("result").fetch("files")
abort "fixture digest differs" unless files.any? { |file| file["name"] == File.basename(fixture) && file["sha256"] == Digest::SHA256.file(fixture).hexdigest }
abort "unknown source type must be represented as other" unless rows.fetch(6).fetch("result").fetch("station").fetch("type") == "other"
abort "alias mismatch" unless rows.fetch(8).dig("result", "station_id") == "OTC-T-0001"
expected_ids = %w[OTC-T-0001 OTC-T-0003 OTC-T-0004 OTC-T-0019 OTC-T-0020]
abort "station listing mismatch" unless rows.fetch(9).dig("result", "station_ids") == expected_ids && rows.fetch(10)["result"] == rows.fetch(9)["result"]
abort "bbox mismatch" unless rows.fetch(11).dig("result", "station_ids") == ["OTC-T-0001"]
abort "near mismatch" unless rows.fetch(12).dig("result", "station_ids") == ["OTC-T-0001"] && rows.fetch(13).dig("result", "station_id") == "OTC-T-0001"
abort "tombstone count mismatch" unless rows.fetch(14).dig("result", "tombstone_count") == 2
abort "constituent names mismatch" unless rows.fetch(15).dig("result", "names") == %w[K1 M2 N2 O1 S2]
abort "citation mismatch" unless rows.fetch(16).dig("result", "citation").include?("20991231.2")
puts "PASS real local runner station, discovery, release files and unknown type"
