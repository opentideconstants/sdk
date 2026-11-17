#!/usr/bin/env ruby
# These controls exercise the actual driver's expansion; no SDK replies are mocked.
require 'json'
require 'open3'
require 'optparse'
require 'rbconfig'
require 'fileutils'
require 'tmpdir'
require_relative '../tools/check_coverage'

root = File.expand_path('../..', __dir__)
python = ENV.fetch('PYTHON', 'python3')
actual_report = nil
vector_report = nil
raw_recording = nil
comparison_report = nil
recordings = nil
comparison_runs = nil
reuse_proof = nil
proof_output = nil
OptionParser.new do |parser|
    parser.on('--root PATH') { |path| root = File.expand_path(path) }
    parser.on('--actual-report PATH') { |path| actual_report = File.expand_path(path) }
    parser.on('--raw-recording PATH') { |path| raw_recording = File.expand_path(path) }
    parser.on('--comparison-report PATH') { |path| comparison_report = File.expand_path(path) }
    parser.on('--recordings PATH') { |path| recordings = File.expand_path(path) }
    parser.on('--comparison-runs PATH') { |path| comparison_runs = File.expand_path(path) }
    parser.on('--reuse-proof PATH') { |path| reuse_proof = File.expand_path(path) }
    parser.on('--proof-output PATH') { |path| proof_output = File.expand_path(path) }
    parser.on('--vector-report PATH') { |path| vector_report = File.expand_path(path) }
end.parse!
abort 'unexpected arguments' unless ARGV.empty?
failures = []
request = { 'profile' => 'cross', 'os_family' => 'macos', 'members' => {
    'python' => { 'profile' => 'python' }, 'ruby' => { 'profile' => 'ruby' },
    'c-fetch' => { 'profile' => 'c-fetch' }
} }
stdout, stderr, status = Open3.capture3(python, File.join(root, 'conformance/driver.py'), '--coverage-universe', stdin_data: JSON.generate(request))
if status.success?
    universe = JSON.parse(stdout)
    definitions = Dir.glob(File.join(root, 'conformance/cross/*.json')).sum { |path| document = JSON.parse(File.read(path)); File.basename(path) == 'predict.json' && document.key?('calls') ? 0 : document.fetch('cases').length }
    rows = universe.fetch('cases')
    failures << 'ordered cross permutations are missing or repeated' unless rows.length == definitions * 6 && rows.map { |row| row.fetch('id') }.uniq.length == rows.length
    eager = rows.select { |row| row.fetch('id').include?('cache-offline-eager') && row.fetch('id').end_with?('>c-fetch]') }
    failures << 'C eager permutations must be visible, classified skips' unless eager.length == 2 && eager.all? { |row| row.fetch('skip', {}).fetch('missing_roles', {}).values.any? { |features| features.include?('eager') } && row.fetch('allowance', []).any? { |reason| reason['category'] == 'c-scope' } }
    puts "PASS: #{rows.length} actual driver cross permutations, including C eager-role skips" if failures.empty?
else
    failures << "actual driver universe unavailable (exit=#{status.exitstatus})\n#{stdout}#{stderr}"
end
%w[python-no-tz ruby-no-tz c-no-predict c-no-localtime typescript-browser].each do |profile|
    request = { 'profile' => profile, 'os_family' => 'windows' }
    stdout, stderr, status = Open3.capture3(python, File.join(root, 'conformance/driver.py'), '--coverage-universe', stdin_data: JSON.generate(request))
    unless status.success?
        failures << "#{profile}: actual universe failed: #{stderr}"
        next
    end
    universe = JSON.parse(stdout)
    rows = universe.fetch('cases')
    failures << "#{profile}: missing Windows rule" unless rows.any? { |row| row.fetch('skip', nil)&.key?('windows') }
    if profile.end_with?('-no-tz')
        # An alternative expectation must execute; it must not become a missing-feature skip.
        applicable = Dir.glob(File.join(root, 'conformance/cases/*.json')).flat_map { |path| JSON.parse(File.read(path)).fetch('cases') }.find do |item|
            !item.fetch('requires', []).include?('localtime') && item.fetch('steps').any? { |step| step.fetch('expect_if_missing', {}).key?('localtime') }
        end
        expected_id = applicable.fetch('id') + (applicable['matrix'] ? '@jsonl-stream' : '')
        row = rows.find { |item| item['id'] == expected_id }
        failures << "#{profile}: expect_if_missing was incorrectly excluded" unless row && row['skip'].nil?
    end
end
puts 'PASS: actual reduced/no-tz/browser universes and Windows skip rule' if failures.empty?
request = { 'profile' => 'c', 'os_family' => 'linux' }
stdout, stderr, status = Open3.capture3(python, File.join(root, 'conformance/driver.py'), '--coverage-universe', stdin_data: JSON.generate(request))
raise stderr unless status.success?
rows = JSON.parse(stdout).fetch('cases')
mixed = rows.find { |row| row.fetch('id').end_with?('@server') && row.fetch('allowance').map { |reason| reason['category'] }.uniq.sort == %w[build-variant c-scope] }
variant_only = rows.find { |row| !row.fetch('allowance').empty? && row.fetch('allowance').all? { |reason| reason['category'] == 'build-variant' } }
raise 'actual C universe must exhibit both exclusion classes' unless mixed && variant_only
failures << 'permanent C scope must not require an impossible full-build PASS' if Coverage.full_build_required?(mixed)
failures << 'pure build-variant skip must require a real full-build PASS' unless Coverage.full_build_required?(variant_only)
puts "PASS: actual mixed permanent C scope #{mixed.fetch('id')} and pure build-variant #{variant_only.fetch('id')} retain distinct coverage requirements"

# The machine interface validates recorded arguments with the actual CLI parser.
%w[--cas --case= --cases --cases= --on --only=].each do |flag|
    argument = flag.end_with?('=') ? [flag + 'alternate'] : [flag, 'alternate']
    request = { 'profile' => 'ruby', 'os_family' => 'macos', 'driver_args' => ['--runner', 'unused', *argument] }
    stdout, stderr, status = Open3.capture3(python, File.join(root, 'conformance/driver.py'), '--coverage-universe', stdin_data: JSON.generate(request))
    failures << "parsed alternate source/filter #{flag} accepted" unless status.success? && JSON.parse(stdout)['canonical_source'] == false
end
puts 'PASS: parsed alternate case sources and filters rejected' if failures.empty?

# Accounting contract fixtures use actual universes; they are not SDK execution proof.
Dir.mktmpdir('otc-accounting-') do |directory|
    profiles = { 'python-no-tz' => 'python', 'ruby-no-tz' => 'ruby', 'c-no-predict' => 'c-fetch' }
    specs = (profiles.keys + profiles.values).uniq.map do |profile|
        { 'id' => profile, 'profile' => profile, 'os_family' => 'macos', 'os' => 'local', 'job' => 'contract',
          'build_variant' => profile, 'runtime_instance' => 'contract', 'events' => ['local'],
          **(profiles[profile] ? { 'full_build' => profiles[profile] } : {}) }
    end
    source = Open3.capture2('git', '-C', root, 'rev-parse', 'HEAD').first.strip
    documents = specs.to_h do |spec|
        universe = Coverage.universe(root, spec, python)
        rows = universe.fetch('cases').map do |row|
            row['skip'] ? { 'id' => row['id'], 'status' => 'SKIP', **row['skip'] } : { 'id' => row['id'], 'status' => 'PASS' }
        end
        document = { 'runner' => { 'runner' => universe.fetch('runner'), 'features' => universe.fetch('features') },
            'metadata' => spec.slice('profile', 'os_family', 'job', 'build_variant', 'runtime_instance').merge(
                'run_id' => spec.fetch('id'), 'schema_version' => 1, 'source_commit' => source,
                'source_fingerprint' => universe.fetch('source_fingerprint'), 'event' => 'local', 'driver_args' => []),
            'cases' => rows, 'counts' => Coverage::STATUSES.to_h { |status| [status, rows.count { |row| row['status'] == status }] },
            'steps' => { 'harness_errors' => 0, 'abort' => false } }
        [spec.fetch('id'), document]
    end
    reports = File.join(directory, 'reports')
    FileUtils.mkdir_p(reports)
    documents.each { |id, report| File.write(File.join(reports, "#{id}.json"), JSON.generate(report)) }
    runs = File.join(directory, 'runs.json')
    File.write(runs, JSON.generate('schema_version' => 1, 'gate_workflows' => [], 'runs' => specs))
    check = lambda { Coverage.check(root: root, runs_path: runs, reports_path: reports, event: 'local', source_commit: source, python: python).first }
    baseline = check.call
    failures << "canonical platform skip accounting failed: #{baseline.inspect}" unless baseline.empty?
    full = documents.fetch('ruby')
    expected = Coverage.universe(root, specs.find { |spec| spec['id'] == 'ruby-no-tz' }, python)
    applicable = expected.fetch('cases').find do |row|
        row['skip'] && Coverage.full_build_required?(row) && full.fetch('cases').any? { |candidate| candidate['id'] == row['id'] && candidate['status'] == 'PASS' }
    end
    raise 'no actual applicable build-variant control' unless applicable
    path = File.join(reports, 'ruby.json')
    bytes = File.binread(path)
    full.fetch('cases').reject! { |row| row['id'] == applicable.fetch('id') }
    File.write(path, JSON.generate(full))
    failures << 'missing genuinely applicable full-build PASS accepted' unless check.call.any? { |problem| problem.include?("build-variant exclusion #{applicable.fetch('id')} lacks covering full-build PASS") }
    File.binwrite(path, bytes)
    failures << 'restored accounting fixtures failed' unless check.call.empty?
    puts 'PASS: four universe accounting contradictions corrected; applicable full-build PASS remains mandatory' if baseline.empty?
end

if actual_report
    actual = JSON.parse(File.read(actual_report))
    metadata = actual.fetch('metadata')
    raise 'actual report must be an unfiltered cross execution' unless metadata['profile'] == 'cross' && !metadata.fetch('driver_args').any? { |argument| argument.match?(/\A--(?:only|cases)(?:=|$)/) }
    Dir.mktmpdir('otc-coverage-') do |copy|
        paths = %w[conformance/driver.py conformance/server.py conformance/stream_index.py conformance/api.json conformance/subsets-allowlist.json .github/workflows/c.yml]
        paths += Dir.glob(File.join(root, 'conformance/{cases,cross}/*.json')).map { |path| path.delete_prefix(root + '/') }
        paths.each do |relative|
            target = File.join(copy, relative)
            FileUtils.mkdir_p(File.dirname(target))
            FileUtils.cp(File.join(root, relative), target)
        end
        reports = File.join(copy, 'artifacts')
        FileUtils.mkdir_p(reports)
        path = File.join(reports, 'actual-report.json')
        FileUtils.cp(actual_report, path)
        run = metadata.slice('profile', 'os_family', 'job', 'build_variant', 'runtime_instance').merge('id' => metadata.fetch('run_id'), 'os' => 'actual-local', 'events' => [metadata.fetch('event')])
        run['members'] = metadata.fetch('member_profiles').transform_values { |profile| { 'profile' => profile } }
        runs = File.join(copy, 'runs.json')
        File.write(runs, JSON.generate('schema_version' => 1, 'runs' => [run], 'gate_workflows' => ['.github/workflows/c.yml']))
        last_result = nil
        check = lambda do
            stdout, stderr, status = Open3.capture3({ 'PYTHON' => python }, RbConfig.ruby, File.join(root, 'conformance/tools/check_coverage.rb'),
                '--root', copy, '--runs', runs, '--reports', reports, '--event', metadata.fetch('event'), '--source-commit', metadata.fetch('source_commit'))
            last_result = { 'stdout' => stdout, 'stderr' => stderr, 'exit' => status.exitstatus }
            status.success? ? [] : stderr.lines.map(&:chomp)
        end
        baseline = check.call
        failures << "actual report baseline failed: #{baseline.join('; ')}" unless baseline.empty?
        if vector_report
            vector = JSON.parse(File.read(vector_report))
            raise 'expected an authentic vector artifact' unless vector.key?('vectors') && vector.key?('pins') && !vector.key?('cases')
            FileUtils.cp(vector_report, File.join(reports, 'actual-vectors.json'))
            coexist = check.call
            abort "FAIL: actual driver report with authentic vector artifact: #{coexist.join('; ')}" unless coexist.empty?
            puts 'PASS: actual driver report coexists with authentic vector artifact'
        end
        if raw_recording
            raw = JSON.parse(File.read(raw_recording))
            raise 'expected an authentic raw recording' unless PredictionComparison.raw_recording?(raw)
            FileUtils.cp(raw_recording, File.join(reports, 'actual-recording.json'))
            failures << 'actual raw recording incorrectly consumed SDK coverage' unless check.call.empty?
            File.delete(path)
            failures << 'raw recording incorrectly supplies missing SDK coverage' unless check.call.any? { |problem| problem.include?('missing report') }
            FileUtils.cp(actual_report, path)
            failures << 'restored authentic SDK + raw artifacts failed' unless check.call.empty?
            puts 'PASS: authentic raw recording coexists with SDK report and gives no SDK credit'
        end
        original = File.binread(path)
        mutations = [
            ['missing actual PASS', 'missing case', lambda { |report| report.fetch('cases').delete_at(report.fetch('cases').index { |row| row['status'] == 'PASS' }) }],
            ['missing actual cross permutation', 'missing case', lambda { |report| report.fetch('cases').pop }],
            ['unauthorized SKIP', 'unallowlisted SKIP', lambda { |report| row = report.fetch('cases').find { |item| item['status'] == 'PASS' }; row['status'] = 'SKIP'; row['missing_features'] = ['invented'] }],
            ['unauthorized profile', 'report profile', lambda { |report| report.fetch('metadata')['profile'] = 'invented' }],
            ['wrong runtime instance', 'report runtime_instance', lambda { |report| report.fetch('metadata')['runtime_instance'] = 'another-job' }],
            ['stale commit', 'report source_commit', lambda { |report| report.fetch('metadata')['source_commit'] = '0' * 40 }],
            ['wrong event', 'report event', lambda { |report| report.fetch('metadata')['event'] = 'release' }],
            ['wrong OS family', 'report os_family', lambda { |report| report.fetch('metadata')['os_family'] = 'windows' }],
            ['wrong build variant', 'report build_variant', lambda { |report| report.fetch('metadata')['build_variant'] = 'another-build' }],
            ['unknown status', 'invalid status', lambda { |report| report.fetch('cases').first['status'] = 'UNKNOWN' }],
            ['duplicate actual case', 'duplicate case', lambda { |report| report.fetch('cases') << report.fetch('cases').first.dup }],
            ['filtered report --only', 'report driver used', lambda { |report| report.fetch('metadata').fetch('driver_args').concat(['--only', 'cross/']) }],
            ['filtered report --cases', 'report driver used', lambda { |report| report.fetch('metadata').fetch('driver_args') << '--cases=conformance/cross' }]
        ]
        if actual.fetch('runner').fetch('runners').key?('swift')
            mutations << ['missing actual Swift permutation', 'missing case', lambda { |report| report.fetch('cases').delete_at(report.fetch('cases').index { |row| row.fetch('id').include?('swift') }) }]
        end
        mutations.each do |name, expected, mutation|
            report = JSON.parse(original)
            mutation.call(report)
            File.write(path, JSON.generate(report))
            problems = check.call
            if problems.empty? || !problems.any? { |problem| problem.include?(expected) }
                failures << "#{name}: actual mutation was not rejected: #{problems.inspect}"
            else
                puts "PASS: #{name} rejected (exit=#{last_result.fetch('exit')}): #{problems.find { |problem| problem.include?(expected) }}"
            end
            File.binwrite(path, original)
            failures << "#{name}: restored actual report did not pass" unless check.call.empty?
        end
        File.delete(path)
        failures << 'missing actual report accepted' unless check.call.any? { |problem| problem.include?('missing report') }
        puts 'PASS: missing actual report rejected'
        File.binwrite(path, original)
        duplicate = File.join(reports, 'duplicate-report.json')
        File.binwrite(duplicate, original)
        failures << 'duplicate actual report accepted' unless check.call.any? { |problem| problem.include?('duplicate report') }
        File.delete(duplicate)
        workflow = File.join(copy, '.github/workflows/c.yml')
        source = File.binread(workflow)
        %w[only cases].each do |option|
            changed = source.sub('conformance/driver.py --runner', "conformance/driver.py --#{option} control --runner")
            raise 'actual workflow mutation did not apply' if source == changed
            File.binwrite(workflow, changed)
            failures << "real gate --#{option} accepted" unless check.call.any? { |problem| problem.include?('gate driver may not use') }
            puts "PASS: actual C gate --#{option} mutation rejected"
            File.binwrite(workflow, source)
            failures << "restored actual gate after --#{option} did not pass" unless check.call.empty?
        end
        puts 'PASS: restored same actual reports/source' if check.call.empty?
    end
end

if comparison_report
    raise 'comparison controls require --recordings and --comparison-runs' unless recordings && comparison_runs
    actual = JSON.parse(File.read(comparison_report))
    raise 'actual comparison baseline must be semantic GREEN' unless actual.fetch('counts').fetch('FAIL').zero?
    configuration = JSON.parse(File.read(comparison_runs))
    event = actual.fetch('metadata').fetch('event')
    # The local structural gate selects only comparison; producer rows remain explicit input references.
    configuration.fetch('runs').each { |run| run['events'] = ['recording-only'] unless run['kind'] == 'prediction-comparison' }
    configuration['gate_workflows'] = []
    FileUtils.mkdir_p(proof_output) if proof_output
    Dir.mktmpdir('otc-comparison-controls-') do |copy|
        artifacts = File.join(copy, 'artifacts')
        FileUtils.mkdir_p(artifacts)
        Dir.glob(File.join(recordings, '*.json')).each { |file| FileUtils.cp(file, artifacts) }
        report_path = File.join(artifacts, 'comparison-report.json')
        FileUtils.cp(comparison_report, report_path)
        runs_path = File.join(copy, 'runs.json')
        File.write(runs_path, JSON.generate(configuration))
        check = lambda do |label, expected = nil|
            argv = [RbConfig.ruby, File.join(root, 'conformance/tools/check_coverage.rb'), '--root', root,
                '--runs', runs_path, '--reports', artifacts, '--event', event,
                '--source-commit', actual.fetch('metadata').fetch('source_commit')]
            argv.concat(['--reuse-proof', reuse_proof]) if reuse_proof
            stdout, stderr, status = Open3.capture3({ 'PYTHON' => python }, *argv)
            if proof_output
                File.write(File.join(proof_output, "#{label}.json"), JSON.pretty_generate({ argv: argv, stdout: stdout, stderr: stderr, exit: status.exitstatus }) + "\n")
            end
            okay = expected ? !status.success? && stderr.include?(expected) : status.success?
            failures << "#{label}: unexpected gate result exit=#{status.exitstatus}: #{stderr}" unless okay
            puts "#{okay ? 'PASS' : 'FAIL'}: #{label} actual gate exit=#{status.exitstatus}"
        end
        check.call('baseline')
        original = File.binread(report_path)
        mutations = {
            'missing-pair' => ['missing comparison pair', lambda { |report| report.fetch('cases').pop }],
            'duplicate-pair' => ['duplicate comparison pair', lambda { |report| report.fetch('cases') << report.fetch('cases').first.dup }],
            'unauthorized-skip' => ['invalid comparison status/reason/failures', lambda { |report| report.fetch('cases').find { |row| row['status'] == 'PASS' }.merge!('status' => 'SKIP', 'skip_reason' => { 'invented' => true }) }],
            'wrong-counts' => ['comparison counts', lambda { |report| report['counts']['PASS'] += 1 }],
            'wrong-calls-hash' => ['invalid input binding calls_sha256', lambda { |report| report['metadata']['calls_sha256'] = '0' * 64 }],
            'wrong-input-binding' => ['invalid input binding recordings', lambda { |report| report['metadata']['recordings'].values.first['source_run'] = 'conflicting' }],
            'wrong-source' => ['report source_commit', lambda { |report| report['metadata']['source_commit'] = '0' * 40 }],
            'wrong-event' => ['report event', lambda { |report| report['metadata']['event'] = 'release' }],
            'wrong-profile' => ['report profile', lambda { |report| report['metadata']['profile'] = 'python' }],
            'wrong-runtime' => ['report runtime_instance', lambda { |report| report['metadata']['runtime_instance'] = 'invented' }]
        }
        mutations.each do |label, (expected, mutate)|
            changed = JSON.parse(original)
            mutate.call(changed)
            # Keep counts internally consistent for duplicate/missing/status controls.
            unless label == 'wrong-counts'
                changed['counts'] = %w[PASS FAIL SKIP].to_h { |status| [status, changed.fetch('cases').count { |row| row['status'] == status }] }
            end
            File.write(report_path, JSON.generate(changed))
            check.call(label, expected)
            File.binwrite(report_path, original)
            check.call("restored-#{label}")
        end
        File.delete(report_path)
        check.call('missing-comparison', 'missing report')
        File.binwrite(report_path, original)
        check.call('restored-missing-comparison')
        producer = File.join(artifacts, 'python.json')
        producer_bytes = File.binread(producer)
        File.delete(producer)
        check.call('missing-producer', 'missing recording: python')
        File.binwrite(producer, producer_bytes)
        check.call('restored-missing-producer')
        duplicate = File.join(artifacts, 'duplicate-producer.json')
        File.binwrite(duplicate, producer_bytes)
        check.call('duplicate-producer', 'duplicate producer artifact')
        conflicting = JSON.parse(producer_bytes)
        conflicting.fetch('metadata')['runtime_instance'] = 'conflicting'
        File.write(duplicate, JSON.generate(conflicting))
        check.call('conflicting-producer', 'duplicate producer artifact')
        File.delete(duplicate)
        check.call('restored-duplicate-producer')
        {
            'missing-call' => ['missing, duplicate or extra call IDs', lambda { |raw| raw.fetch('calls').pop }],
            'duplicate-call' => ['missing, duplicate or extra call IDs', lambda { |raw| raw.fetch('calls') << raw.fetch('calls').first.dup }],
            'raw-unauthorized-skip' => ['unauthorized skip', lambda { |raw| raw.fetch('calls').find { |row| row['status'] == 'PASS' }.merge!('status' => 'SKIP', 'skip' => { 'invented' => true }) }],
            'raw-stale-source' => ['stale source commit', lambda { |raw| raw.fetch('metadata')['source_commit'] = '0' * 40 }]
        }.each do |label, (expected, mutate)|
            changed = JSON.parse(producer_bytes)
            mutate.call(changed)
            File.write(producer, JSON.generate(changed))
            check.call(label, expected)
            File.binwrite(producer, producer_bytes)
            check.call("restored-#{label}")
        end
        check.call('restored-all')
    end
end

warn failures.join("\n") unless failures.empty?
puts "coverage controls: #{failures.empty? ? 'PASS' : 'FAIL'}"
exit(failures.empty? ? 0 : 1)
