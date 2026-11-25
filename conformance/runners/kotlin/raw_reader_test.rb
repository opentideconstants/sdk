require "json"
require "open3"

root = File.expand_path("../../..", __dir__)
fixture = File.join(root, "conformance/fixtures/good/OTC_20991231.2.jsonl")
station = File.foreach(fixture).map { |line| JSON.parse(line) }.find { |row| row["station_id"] == "OTC-T-0001" }
set = station.fetch("constant_sets").find { |row| row["set_id"] == "OTC-T-0001/noaa" }
requests = [
    { op: "open", args: { file: fixture, mode: "stream" } },
    { op: "raw", args: { object: "station", station_id: "OTC-T-0001" } },
    { op: "raw", args: { object: "set", station_id: "OTC-T-0001", set_id: "OTC-T-0001/noaa" } },
    { op: "raw", args: { object: "set", station_id: "OTC-T-0001" } },
    { op: "raw", args: { object: "station", station_id: "missing" } },
    { op: "raw", args: { object: "unsupported", station_id: "OTC-T-0001" } },
    { op: "station_count", args: {} }
]
input = requests.map { |request| JSON.generate(request) }.join("\n") + "\n"
out, err, status = Open3.capture3("ruby", "conformance/runners/kotlin/run.rb", stdin_data: input, chdir: root)
abort "runner failed: #{err}" unless status.success?
rows = out.lines.map { |line| JSON.parse(line) }
abort "runner response count mismatch" unless rows.size == requests.size + 1
abort "runner request failed: #{out}" unless rows[1..5].all? { |row| row["ok"] }
abort "station raw differs from source" unless rows.fetch(2).dig("result", "raw") == station
abort "set raw differs from source" unless rows.fetch(3).dig("result", "raw") == set
abort "default set raw differs from source" unless rows.fetch(4).dig("result", "raw") == set
abort "missing station raw must be null" unless rows.fetch(5).dig("result", "raw").nil?
abort "unsupported raw object must fail" unless rows.fetch(6)["ok"] == false
abort "runner did not recover after error" unless rows.fetch(7).dig("result", "station_count") == 20
puts "PASS raw station and set values match the unchanged source"
