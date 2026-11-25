require "json"
require "open3"

root = File.expand_path("../../..", __dir__)
cases = JSON.parse(File.read(File.join(root, "conformance/cases/tolerant.json"))).fetch("cases")
minor = cases.find { |item| item.fetch("id") == "tolerant/format-minor" }
good = cases.find { |item| item.fetch("id") == "tolerant/raw-good" }
raw_steps = minor.fetch("steps").select { |step| step["op"] == "raw" }
tombstone = good.fetch("steps").find { |step| step["op"] == "raw" && step.dig("args", "object") == "tombstone" }
fixture = File.join(root, "conformance/fixtures/bad/format-minor/OTC_20991231.jsonl")
good_fixture = File.join(root, "conformance/fixtures/good/OTC_20991231.2.jsonl")
requests = [{ op: "open", args: { file: fixture, mode: "stream" } }]
requests << { op: "raw", args: { object: "set", station_id: "OTC-T-0001", set_id: "not-a-set" } }
requests.concat(raw_steps.map { |step| { op: "raw", args: step.fetch("args") } })
requests << { op: "open", args: { file: good_fixture, mode: "stream" } }
requests << { op: "raw", args: tombstone.fetch("args") }
input = requests.map { |request| JSON.generate(request) }.join("\n") + "\n"
out, err, status = Open3.capture3("ruby", "conformance/runners/kotlin/run.rb", stdin_data: input, chdir: root)
abort "runner failed: #{err}" unless status.success?
rows = out.lines.map { |line| JSON.parse(line) }
abort "unexpected reply count" unless rows.size == requests.size + 1
abort "unknown set must return null" unless rows.fetch(2).dig("result", "raw").nil? && rows.fetch(2)["ok"]
raw_steps.each_with_index do |step, index|
    reply = rows.fetch(index + 3)
    abort "raw #{step.dig("args", "object")} differs from shared case" unless reply["ok"] && reply.fetch("result") == step.fetch("expect")
end
abort "tombstone differs from shared case" unless rows.last["ok"] && rows.last.fetch("result") == tombstone.fetch("expect")
puts "PASS raw selection and complete shared source values"
