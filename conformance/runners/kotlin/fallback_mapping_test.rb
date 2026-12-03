require "json"
require "open3"
require "tmpdir"
require "fileutils"

root = File.expand_path("../../..", __dir__)
fixtures = File.join(root, "conformance/fixtures")
files = %w[stations search geo knc]
items = files.flat_map { |name| JSON.parse(File.read(File.join(root, "conformance/cases/#{name}.json"))).fetch("cases") }
ids = %w[stations/qfilt-labelled-fallback search/qfilt-labelled-fallback geo/qfilt-labelled-fallback knc/qfilt-labelled-fallback-strict knc/qfilt-labelled-fallback-as_published_upstream]
Dir.mktmpdir("otc-fallback-cases-") do |temp|
    requests = []
    checks = []
    ids.each_with_index do |id, index|
        item = items.find { |row| row["id"] == id } || abort("missing #{id}")
        folder = File.join(temp, index.to_s)
        FileUtils.mkdir_p(folder)
        source = File.join(fixtures, "good/OTC_20991231.2.json")
        target = File.join(folder, File.basename(source))
        FileUtils.cp(source, target)
        setup = item.fetch("steps").find { |step| step["driver"] == "json_set" }
        document = JSON.parse(File.read(target))
        document.fetch("stations").fetch(1).fetch("constant_sets").fetch(0)["fallback"] = setup.fetch("value")
        File.write(target, JSON.generate(document))
        open = item.fetch("steps").find { |step| step["op"] == "open" }
        requests << { "op" => "open", "args" => open.fetch("args").merge("file" => target) }
        checks << nil
        step = item.fetch("steps").find { |value| value["op"] == "constant_set" }
        requests << step.slice("op", "args")
        checks << [id, step.fetch("expect")]
    end
    item = items.find { |row| row["id"] == "stations/removed-error-tombstone" } || abort("missing removed case")
    fixture = File.join(fixtures, "bad/tombstone-no-merged-into/OTC_20991231.jsonl")
    requests << { "op" => "open", "args" => { "file" => fixture, "mode" => "stream" } }
    checks << nil
    step = item.fetch("steps").find { |value| value["op"] == "require_station" }
    requests << step.slice("op", "args")
    checks << [item.fetch("id"), step.fetch("expect")]
    requests << { "op" => "station", "args" => { "station_id" => "OTC-T-0001" } }
    checks << ["valid control", { "station_id" => "OTC-T-0001" }]
    out, err, status = Open3.capture3("ruby", "conformance/runners/kotlin/run.rb", stdin_data: requests.map { |r| JSON.generate(r) }.join("\n") + "\n", chdir: root)
    abort "runner failed: #{err}" unless status.success?
    rows = out.lines.map { |line| JSON.parse(line) }.drop(1)
    abort "response count mismatch" unless rows.length == checks.length
    checks.zip(rows).each do |check, reply|
        if check.nil?
            abort "fixture open failed: #{reply}" unless reply["ok"]
            next
        end
        id, expected = check
        pass = if expected.key?("error")
            !reply["ok"] && reply.dig("error", "code") == expected["error"] && reply.dig("error", "fields", "tombstone") == expected.dig("error_fields", "tombstone")
        elsif id == "valid control"
            reply.dig("result", "station", "station_id") == expected["station_id"]
        else
            reply["ok"] && reply["result"] == expected
        end
        abort "FAIL #{id}: #{reply}" unless pass
        puts "PASS #{id}"
    end
end
