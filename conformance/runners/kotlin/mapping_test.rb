require "json"
require "open3"

root = File.expand_path("../../..", __dir__)
load_cases = lambda { |name| JSON.parse(File.read(File.join(root, "conformance/cases/#{name}.json"))).fetch("cases") }
stations = load_cases.call("stations")
rules = load_cases.call("rules")
selections = [
    [stations.find { |item| item["id"] == "stations/filter-wrong-type" }, [0, 1]],
    [rules.find { |item| item["id"] == "rules/pk15/attribution-unknown-station" }, [0]],
    [rules.find { |item| item["id"] == "rules/r2-pk09/quantity-null" }, [3]]
]
requests = []
checks = []
selections.each do |item, indexes|
    matrix = item.fetch("matrix")
    fixture = File.join(root, "conformance/fixtures", matrix.fetch("root"), "OTC_#{matrix.fetch('release')}.jsonl")
    requests << { "op" => "open", "args" => { "file" => fixture, "mode" => "stream" } }
    checks << nil
    indexes.each do |index|
        step = item.fetch("steps").fetch(index)
        requests << step.slice("op", "args")
        checks << [item.fetch("id"), step.fetch("expect")]
    end
end
out, err, status = Open3.capture3("ruby", "conformance/runners/kotlin/run.rb", stdin_data: requests.map { |r| JSON.generate(r) }.join("\n") + "\n", chdir: root)
abort "runner failed: #{err}" unless status.success?
rows = out.lines.map { |line| JSON.parse(line) }.drop(1)
abort "response count mismatch" unless rows.size == checks.size
checks.zip(rows).each do |check, row|
    if check.nil?
        abort "fixture open failed: #{row}" unless row["ok"]
        next
    end
    id, expect = check
    pass = if expect.key?("error")
        !row["ok"] && row.dig("error", "code") == expect["error"]
    else
        row["ok"] && row["result"] == expect
    end
    abort "FAIL #{id}: #{row}" unless pass
    puts "PASS #{id}"
end
