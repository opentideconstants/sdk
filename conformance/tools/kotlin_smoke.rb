#!/usr/bin/env ruby
require 'json'
require 'open3'
require 'digest'

ROOT = File.expand_path('../..', __dir__)
CASES = %w[
    net/latest-stream
    net/second-open-uses-cache
    predict-heights/basic@jsonl-stream
    predict-local/station-zone@jsonl-stream
    stations/OTC-T-0003@jsonl-stream
].freeze

abort 'usage: kotlin_smoke.rb run|check JDK EVENT SMOKE_REPORT VECTORS_REPORT' unless ARGV.length == 5
mode, java, event, report_path, vectors_path = ARGV
abort 'unsupported mode or JDK' unless %w[run check].include?(mode) && %w[11 21].include?(java)
Dir.chdir(ROOT) do
    if mode == 'run'
        pattern = '^(?:' + CASES.map { |id| Regexp.escape(id) }.join('|') + ')$'
        command = [ENV.fetch('PYTHON', 'python3'), 'conformance/driver.py', '--runner', 'ruby conformance/runners/kotlin/run.rb',
            '--profile', 'kotlin', '--scope', 'kotlin-non-mutating', '--only', pattern, '--all-steps', '--no-expected-failures',
            '--event', event, '--job', 'kotlin.yml/smoke', '--run-id', "kotlin-jvm-smoke-jdk#{java}",
            '--runtime-instance', "jdk#{java}", '--build-variant', 'installed-jvm-smoke', '--report', report_path]
        abort 'smoke cases failed' unless system(*command)
        abort 'prediction vectors failed' unless system(ENV.fetch('PYTHON', 'python3'), 'conformance/tools/run_vectors.py',
            '--runner', 'ruby conformance/runners/kotlin/run.rb', '--no-expected-failures', '--report', vectors_path)
    end
    smoke = JSON.parse(File.read(report_path))
    vectors = JSON.parse(File.read(vectors_path))
    commit, status = Open3.capture2('git', 'rev-parse', 'HEAD')
    abort 'cannot identify source' unless status.success?
    metadata = smoke.fetch('metadata')
    expected = {'source_commit' => commit.strip, 'event' => event, 'os_family' => 'linux', 'job' => 'kotlin.yml/smoke',
        'run_id' => "kotlin-jvm-smoke-jdk#{java}", 'runtime_instance' => "jdk#{java}", 'build_variant' => 'installed-jvm-smoke',
        'scope' => 'kotlin-non-mutating', 'profile' => 'kotlin'}
    abort 'wrong smoke identity' unless expected.all? { |key, value| metadata[key] == value }
    universe, error, status = Open3.capture3(ENV.fetch('PYTHON', 'python3'), 'conformance/driver.py', '--coverage-universe',
        stdin_data: JSON.generate({'id' => 'smoke', 'profile' => 'kotlin', 'os_family' => 'linux', 'scope' => 'kotlin-non-mutating'}))
    abort "cannot verify smoke source: #{error}" unless status.success? && JSON.parse(universe).fetch('source_fingerprint') == metadata['source_fingerprint']
    runner = smoke.fetch('runner')
    abort 'wrong smoke runtime' unless runner['runner'] == 'kotlin' && runner.fetch('java_version').split('.').first == java && runner['os_name'] == 'Linux' && runner.fetch('sdk_sha256').match?(/\A[0-9a-f]{64}\z/)
    rows = smoke.fetch('cases')
    abort 'smoke cases incomplete' unless rows.map { |row| row.fetch('id') }.sort == CASES.sort && rows.all? { |row| row['status'] == 'PASS' && row.fetch('failures', []).empty? }
    abort 'smoke harness failed' unless smoke.fetch('steps').fetch('harness_errors') == 0 && smoke.fetch('steps').fetch('steps_failed') == 0
    vector_rows = vectors.fetch('vectors')
    expected_vector_ids = JSON.parse(File.read('conformance/vectors/1.0/vectors.json')).fetch('vectors').map { |row| row.fetch('id') }
    pins = %w[vectors.json vectors-release.json provenance.json].to_h { |name| [name, Digest::SHA256.file("conformance/vectors/1.0/#{name}").hexdigest] }
    abort 'vectors incomplete' unless vectors['runner'] == 'kotlin' && vectors.fetch('counts') == {'PASS' => 60, 'FAIL' => 0, 'XFAIL' => 0, 'XPASS' => 0} &&
        vector_rows.map { |row| row.fetch('id') }.sort == expected_vector_ids.sort && vector_rows.all? { |row| row['status'] == 'PASS' && row.fetch('problems').empty? } && vectors.fetch('pins') == pins
    puts "JDK #{java} smoke and 60 vectors: PASS"
end
