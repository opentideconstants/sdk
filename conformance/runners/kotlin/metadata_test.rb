require "json"
require "open3"

root = File.expand_path("../../..", __dir__)
case_files = Dir[File.join(root, "conformance/cases/*.json")]
cases = case_files.flat_map { |file| JSON.parse(File.read(file)).fetch("cases", []) }
ids = %w[release/metadata-20991231.2 release/stats-20991231.2 release/attribution-all-20991231.2]
selected = ids.map { |id| cases.find { |item| item["id"] == id } || abort("missing case #{id}") }
station_ids = %w[stations/OTC-T-0001 stations/OTC-T-0002 stations/OTC-T-0003 release/licences release/licence-lookup stations/unknown-and-removed release/conventions release/convention-lookup sets/OTC-T-0001/noaa sets/OTC-T-0001/gesla-fit sets/OTC-T-0002/fallback]
station_cases = station_ids.map { |id| cases.find { |item| item["id"] == id } || abort("missing case #{id}") }
supported = %w[recommended_set constant_sets subordinate_offsets reference_station subordinates_of licences licence tombstone conventions convention constant_set station_validation constituents constituent provenance set_validation]
checks = selected.map { |item| [item.fetch("id"), item.fetch("steps").first] }
station_cases.each do |item|
    item.fetch("steps").each do |step|
        checks << ["#{item.fetch('id')}/#{step.fetch('op')}", step] if supported.include?(step["op"]) && step.key?("expect")
    end
end
fixture = File.join(root, "conformance/fixtures/good/OTC_20991231.2.jsonl")
requests = [{ op: "open", args: { file: fixture, mode: "stream" } }] + checks.map { |_, step| step.slice("op", "args") }
knc = File.join(root, "conformance/fixtures/knc/OTC_20991231.2.jsonl")
requests << { op: "open", args: { file: knc, mode: "stream", commercial_only: true, commercial_basis: "as_published_upstream", historical_offsets_policy: "exclude" } }
requests << { op: "search", args: { name: "KNC 0182" } }
input = requests.map { |request| JSON.generate(request) }.join("\n") + "\n"
out, err, status = Open3.capture3("ruby", "conformance/runners/kotlin/run.rb", stdin_data: input, chdir: root)
abort "runner failed: #{err}" unless status.success?
rows = out.lines.map { |line| JSON.parse(line) }
abort "open failed: #{rows[1]}" unless rows[1]["ok"]
failures = []
checks.each_with_index do |(id, step), index|
    actual = rows.fetch(index + 2)
    expected = step.fetch("expect")
    if actual["ok"] && actual["result"] == expected
        puts "PASS #{id}"
    else
        puts "FAIL #{id}: #{JSON.generate(actual)}"
        failures << id
    end
end
policy_open, policy_search = rows.last(2)
if policy_open["ok"] && policy_search.dig("result", "station_ids") == []
    puts "PASS open policies and commercial discovery"
else
    puts "FAIL open policies: #{JSON.generate([policy_open, policy_search])}"
    failures << "open policies"
end
abort "failed: #{failures.join(', ')}" unless failures.empty?
