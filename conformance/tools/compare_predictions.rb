#!/usr/bin/env ruby
require 'json'
require 'open3'
require 'optparse'
require 'digest'
require 'time'
require 'tmpdir'
require 'fileutils'

# Requirement policy selects rows; event always identifies the observed producer trigger.
module RequirementSelection
    EVENTS = { 'pr' => 'pull_request', 'full' => 'release' }.freeze

    def self.event_key(requirement: nil, event:)
        raise ArgumentError, 'observed event must be a nonempty string' unless event.is_a?(String) && !event.empty?
        return event if requirement.nil?
        EVENTS.fetch(requirement) { raise ArgumentError, "unknown requirement #{requirement.inspect}" }
    end

    def self.select(runs, requirement: nil, event:)
        key = event_key(requirement: requirement, event: event)
        runs.select { |run| run.fetch('events').include?(key) }
    end
end

module PredictionComparison
    C_PREDICTION_OMISSIONS = %w[requested_profile resolved_profile selection_evidence selection_status source].freeze

    def self.assertion_matches?(assertion, value)
        return assertion == value unless assertion.is_a?(Hash)
        return false unless assertion.length == 1
        operation, expected = assertion.first
        case operation
        when '$contains' then value.is_a?(String) && value.include?(expected)
        when '$all' then expected.all? { |part| assertion_matches?(part, value) }
        when '$any_of' then expected.any? { |part| assertion_matches?(part, value) }
        else false
        end
    end

    def self.message_assertions(root, calls)
        cases = Dir.glob(File.join(root, 'conformance/cases/*.json')).flat_map { |file| JSON.parse(File.read(file)).fetch('cases') }
            .to_h { |row| [row.fetch('id'), row] }
        calls.to_h do |row|
            source_case = cases[row.fetch('case_id').split('@').first]
            index = row.fetch('step') - (source_case&.key?('matrix') ? 1 : 0)
            step = index >= 0 ? source_case&.dig('steps', index) : nil
            [row.fetch('id'), step&.dig('expect', 'error_message')]
        end
    end

    def self.differences(left, right, path = 'reply', left_parent = {}, right_parent = {}, **context)
        if path == 'reply'
            [left, right].each do |reply|
                next unless reply.is_a?(Hash) && reply['ok'] == false
                error = reply['error']
                return ['reply.error: malformed canonical error'] unless error.is_a?(Hash) && error['code'].is_a?(String)
                return ['reply.error.message: required string'] unless error['message'].is_a?(String)
                return ['reply.error.fields: must be an optional object'] if error.key?('fields') && !error['fields'].is_a?(Hash)
                assertion = context[:message_assertion]
                return ['reply.error.message: explicit canonical assertion failed'] if assertion && !assertion_matches?(assertion, error['message'])
            end
        end
        if left.is_a?(Hash) && right.is_a?(Hash)
            # Projection is confined to absent protocol fields; raw recordings stay untouched.
            if path == 'reply.error'
                left = { 'fields' => {} }.merge(left)
                right = { 'fields' => {} }.merge(right)
            elsif path == 'reply.result.prediction'
                left, right = left.dup, right.dup
                C_PREDICTION_OMISSIONS.each do |key|
                    right.delete(key) if %w[c c-fetch].include?(context[:left_profile]) && !left.key?(key)
                    left.delete(key) if %w[c c-fetch].include?(context[:right_profile]) && !right.key?(key)
                end
            end
            unless left.keys.sort == right.keys.sort
                return ["#{path}: object keys differ (left-only=#{(left.keys - right.keys).sort.join(',')}; right-only=#{(right.keys - left.keys).sort.join(',')})"]
            end
            return left.keys.flat_map { |key| differences(left[key], right[key], "#{path}.#{key}", left, right, **context) }.first(20)
        end
        if left.is_a?(Array) && right.is_a?(Array)
            return ["#{path}: counts differ (#{left.length}/#{right.length})"] unless left.length == right.length
            return left.each_index.flat_map { |index| differences(left[index], right[index], "#{path}[#{index}]", left_parent, right_parent, **context) }.first(20)
        end
        key = path.split('.').last
        if path == 'reply.error.message'
            return left.is_a?(String) && right.is_a?(String) ? [] : ['reply.error.message: required string']
        end
        if path == 'reply.result.prediction.tz_version'
            valid = [left, right].all? { |value| value.nil? || value.is_a?(String) && value.match?(/\A[0-9]{4}[a-z](?:-rearguard)?\z/) }
            return valid ? [] : ["#{path}: invalid runtime provenance"]
        end
        if path == 'reply.result.value' && context[:operation] == 'equilibrium_argument' && left.is_a?(Numeric) && right.is_a?(Numeric)
            return ["#{path}: nonfinite value"] unless left.finite? && right.finite?
            return (left - right).abs <= 1e-9 ? [] : ["#{path}: scalar equilibrium argument difference exceeds 1e-9"]
        end
        if left.is_a?(Numeric) && right.is_a?(Numeric) && path.start_with?('reply.result.prediction.items[')
            return ["#{path}: nonfinite value"] unless left.finite? && right.finite?
            tolerance = if key == 'height_m'
                1e-6
            elsif %w[velocity_major_ms velocity_minor_ms speed_ms velocity_ms].include?(key)
                1e-6
            elsif %w[height velocity_major velocity_minor speed velocity].include?(key)
                units = left_parent['units']
                factor = { 'feet' => 0.3048, 'knots' => 1852.0 / 3600, 'm' => 1.0, 'm/s' => 1.0 }.fetch(units, 1.0)
                1e-6 / factor
            end
            return (left - right).abs <= tolerance ? [] : ["#{path}: physical difference exceeds tolerance"] if tolerance
            if key == 'direction_deg'
                return ["#{path}: invalid angle"] unless left >= 0 && left < 360 && right >= 0 && right < 360
                speeds = [left_parent, right_parent].map { |item| item.fetch('speed_ms', item.fetch('velocity_ms', 0)).abs }
                return [] if speeds.max < 0.01
                return ((left - right + 180) % 360 - 180).abs <= 1e-4 ? [] : ["#{path}: circular direction difference exceeds tolerance"]
            end
        end
        if %w[extremes current_events].include?(context[:operation]) && key == 'time' && path.match?(/\Areply\.result\.prediction\.items\[\d+\]\.time\z/) && left.is_a?(String) && right.is_a?(String)
            begin
                return (Time.iso8601(left) - Time.iso8601(right)).abs <= 1 ? [] : ["#{path}: event time difference exceeds 1s"]
            rescue ArgumentError
                return ["#{path}: invalid instant"]
            end
        end
        same_type = left.class == right.class || (left.is_a?(Numeric) && right.is_a?(Numeric))
        left == right && same_type ? [] : ["#{path}: exact value/type differs"]
    end

    def self.universe(root, python, profile, family)
        stdout, stderr, status = Open3.capture3(python, File.join(root, 'conformance/driver.py'), '--prediction-universe',
            stdin_data: JSON.generate({ profile: profile, os_family: family }))
        raise "#{profile}: prediction universe failed: #{stderr.strip}" unless status.success?
        JSON.parse(stdout)
    end

    def self.runner_identity(root, python, producer)
        stdout, stderr, status = Open3.capture3(python, File.join(root, 'conformance/driver.py'), '--coverage-universe',
            stdin_data: JSON.generate(producer))
        raise "#{producer.fetch('profile')}: runner universe failed: #{stderr.strip}" unless status.success?
        JSON.parse(stdout).fetch('runner')
    end

    def self.raw_recording?(report)
        report.is_a?(Hash) && report.keys.sort == %w[calls metadata runner] &&
            report['metadata'].is_a?(Hash) && report['metadata']['schema_version'] == 1 &&
            report['metadata']['recording_schema_version'] == 1 && report['calls'].is_a?(Array) &&
            report['runner'].is_a?(Hash) && report['runner']['runner'].is_a?(String)
    end

    def self.machine_universe(root, python, run, runs, event, requirement: nil)
        # This read-only driver request selects policy; producer metadata keeps event below.
        request = run.merge('event' => RequirementSelection.event_key(requirement: requirement, event: event), 'runs_path' => File.expand_path(runs))
        stdout, stderr, status = Open3.capture3(python, File.join(root, 'conformance/driver.py'), '--coverage-universe',
            stdin_data: JSON.generate(request))
        raise "comparison universe failed: #{stderr.strip}" unless status.success?
        JSON.parse(stdout)
    end

    def self.git(root, *arguments)
        stdout, stderr, status = Open3.capture3('git', '-C', root, *arguments)
        raise "source proof: git failed: #{stderr.strip}" unless status.success?
        stdout
    end

    def self.reuse_context(root, proof_path, python, canonical)
        return nil unless proof_path
        proof = JSON.parse(File.read(proof_path))
        frozen = proof.fetch('frozen_commit')
        source = proof.fetch('execution_source_parent')
        raise 'reuse proof requires exact source commits' unless [frozen, source].all? { |value| value.match?(/\A[0-9a-f]{40}\z/) }
        pins = proof.fetch('source_pins')
        pins.each do |path, hash|
            raise "reuse proof: frozen input differs: #{path}" unless Digest::SHA256.hexdigest(git(root, 'show', "#{frozen}:#{path}")) == hash
        end
        historical_changes = git(root, 'diff', '--name-only', source, frozen).lines.map(&:strip)
        raise 'reuse proof: unbound historical source changes' unless (historical_changes - pins.keys).empty?
        adapters = %w[conformance/driver.py conformance/runs.json conformance/tools/check_coverage.rb
            conformance/tests/test_coverage.rb conformance/tools/compare_predictions.rb conformance/tests/test_compare_predictions.rb]
        current_changes = git(root, 'diff', '--name-only', frozen).lines.map(&:strip)
        raise 'reuse proof: relevant execution inputs changed' unless (current_changes - adapters).empty?
        # Re-run only the historical machine interface, never an SDK, to prove call/skip equivalence.
        Dir.mktmpdir('otc-reuse-inputs-') do |copy|
            FileUtils.cp_r(File.join(root, 'conformance'), copy)
            File.binwrite(File.join(copy, 'conformance/driver.py'), git(root, 'show', "#{frozen}:conformance/driver.py"))
            canonical.fetch('members').each do |name, member|
                original = universe(copy, python, name, member.fetch('producer').fetch('os_family'))
                current = universe(root, python, name, member.fetch('producer').fetch('os_family'))
                raise "#{name}: changed canonical calls or skip policy" unless original.fetch('calls') == current.fetch('calls')
                member['recording_fingerprint'] = original.fetch('source_fingerprint')
            end
        end
        { 'source_commit' => source, 'proof_sha256' => Digest::SHA256.file(proof_path).hexdigest,
          'recordings' => proof.fetch('complete_actual_recordings'), 'frozen_commit' => frozen }
    end

    def self.inputs(root:, runs:, recordings:, calls:, python:, event:, requirement: nil, reuse_proof: nil)
        raise ArgumentError, 'named requirements cannot use historical local proof' if requirement && reuse_proof
        configuration = JSON.parse(File.read(runs))
        raise 'runs.json: unsupported schema' unless configuration.fetch('schema_version') == 1
        rows = RequirementSelection.select(configuration.fetch('runs'), requirement: requirement, event: event).select { |row| row['kind'] == 'prediction-comparison' }
        raise 'requires exactly one prediction-comparison row for event' unless rows.length == 1
        run = rows.first
        raise 'comparison calls path differs from required row' unless File.expand_path(calls) == File.expand_path(run.fetch('calls'), root)
        canonical = machine_universe(root, python, run, runs, event, requirement: requirement)
        reuse = reuse_context(root, reuse_proof, python, canonical)
        source = git(root, 'rev-parse', 'HEAD').strip
        corpus = JSON.parse(File.read(calls))
        raise 'call corpus differs from canonical runtime calls' unless corpus.keys.sort == %w[calls schema_version] && corpus['schema_version'] == 1 &&
            corpus.fetch('calls').sort_by { |row| row.fetch('id') } == canonical.fetch('calls').sort_by { |row| row.fetch('id') }
        names = canonical.fetch('members').keys
        found = Hash.new { |hash, key| hash[key] = [] }
        Dir.glob(File.join(recordings, '**/*.json')).sort.each do |path|
            begin
                recording = JSON.parse(File.read(path))
            rescue JSON::ParserError
                raise "invalid recording JSON: #{File.basename(path)}" if names.include?(File.basename(path, '.json'))
                next
            end
            next unless raw_recording?(recording)
            name = recording.dig('metadata', 'profile')
            found[name] << [path, recording] if names.include?(name)
        end
        by_library, bindings = {}, {}
        names.each do |name|
            artifacts = found.fetch(name, [])
            raise "missing recording: #{name}" if artifacts.empty?
            raise "duplicate producer artifact: #{name}" unless artifacts.length == 1
        end
        names.each do |name|
            artifacts = found.fetch(name, [])
            path, recording = artifacts.first
            info = recording.fetch('metadata')
            member = canonical.fetch('members').fetch(name)
            producer = member.fetch('producer')
            artifact_hash = Digest::SHA256.file(path).hexdigest
            historical = reuse && info['source_commit'] == reuse.fetch('source_commit')
            if historical
                raise "#{name}: stale source fingerprint" unless info['source_fingerprint'] == member.fetch('recording_fingerprint')
                # Legacy local recordings retain nil run_id. They can only prove a local row.
                raise "#{name}: local historical proof cannot satisfy hosted event" unless event == 'local' && info['event'] == 'local'
            else
                raise "#{name}: stale source commit" unless info['source_commit'] == source
                raise "#{name}: stale source fingerprint" unless info['source_fingerprint'] == canonical.fetch('source_fingerprint')
            end
            expected_identity = producer.slice('profile', 'os_family', 'job', 'build_variant', 'runtime_instance').merge('event' => event)
            expected_identity.each { |key, value| raise "#{name}: wrong producer #{key}" unless info[key] == value }
            unless info['run_id'] == member.fetch('source_run') || historical && info['run_id'].nil?
                raise "#{name}: conflicting producer source_run"
            end
            raise "#{name}: recording/profile mismatch" unless recording.fetch('runner')['runner'] == runner_identity(root, python, producer)
            raise "#{name}: mismatched call corpus" unless info['calls_sha256'] == Digest::SHA256.file(calls).hexdigest
            args = info['driver_args']
            raise "#{name}: invalid recording driver_args" unless args.is_a?(Array) && args.all? { |arg| arg.is_a?(String) } && !args.any? { |arg| arg.match?(/\A--(?:only|cases)(?:=|$)/) }
            rows = recording.fetch('calls')
            ids = rows.map { |row| row.fetch('id') }
            expected = member.fetch('classifications')
            raise "#{name}: missing, duplicate or extra call IDs" unless ids.uniq == ids && ids.sort == expected.keys.sort
            rows.each do |row|
                classification = expected.fetch(row.fetch('id'))
                if classification.fetch('skip')
                    raise "#{name}/#{row['id']}: unauthorized skip" unless row['status'] == 'SKIP' && row['skip'] == classification['skip'] && row['allowance'] == classification['allowance'] && !row.key?('reply')
                else
                    reply = row['reply']
                    valid = reply.is_a?(Hash) && [true, false].include?(reply['ok'])
                    valid &&= reply['ok'] ? reply['result'].is_a?(Hash) : reply['error'].is_a?(Hash) && reply['error']['code'].is_a?(String) && reply['error']['message'].is_a?(String)
                    raise "#{name}/#{row['id']}: malformed reply or unauthorized skip" unless row['status'] == 'PASS' && valid && !row.key?('skip')
                end
            end
            raise "#{name}: reused artifact bytes differ" if historical && reuse.fetch('recordings').fetch(name).fetch('sha256') != artifact_hash
            by_library[name] = rows.to_h { |row| [row.fetch('id'), row] }
            bindings[name] = { 'artifact_sha256' => artifact_hash, 'source_run' => member.fetch('source_run'), 'producer_identity' => info }
        end
        [run, canonical, by_library, bindings, reuse]
    end

    def self.compare(runs:, recordings:, calls:, root:, python:, event: 'pull_request', requirement: nil, reuse_proof: nil, driver_args: [])
        run, canonical, by_library, bindings, reuse = inputs(root: root, runs: runs, recordings: recordings, calls: calls,
            python: python, event: event, requirement: requirement, reuse_proof: reuse_proof)
        assertions = message_assertions(root, canonical.fetch('calls'))
        calls_by_id = canonical.fetch('calls').to_h { |row| [row.fetch('id'), row] }
        results = canonical.fetch('cases').map do |pair|
            id = pair.fetch('id')
            call_id, left, right = id.match(/\A(.*)\[([^~]+)~([^\]]+)\]\z/).captures
            a, b = by_library.fetch(left).fetch(call_id), by_library.fetch(right).fetch(call_id)
            call = calls_by_id.fetch(call_id)
            operation = call.fetch('call').fetch('op')
            if operation == 'to_local'
                # Localization retains the held prediction's sample/event semantics.
                origin = call.fetch('setup').reverse.find { |step| %w[heights heights_at extremes currents current_events].include?(step['op']) }
                operation = origin && origin.fetch('op')
            end
            failures = pair['skip'] ? [] : differences(a.fetch('reply'), b.fetch('reply'),
                operation: operation, left_profile: left, right_profile: right,
                message_assertion: assertions.fetch(call_id))
            { 'id' => id, 'status' => pair['skip'] ? 'SKIP' : failures.empty? ? 'PASS' : 'FAIL',
              'failures' => failures, **(pair['skip'] ? { 'skip_reason' => pair['skip'] } : {}) }
        end
        metadata = run.slice('profile', 'os_family', 'job', 'build_variant', 'runtime_instance', 'kind').merge(
            'schema_version' => 1, 'run_id' => run.fetch('id'), 'event' => event, 'source_commit' => git(root, 'rev-parse', 'HEAD').strip,
            'source_fingerprint' => canonical.fetch('source_fingerprint'), 'driver_args' => driver_args,
            'calls_sha256' => Digest::SHA256.file(calls).hexdigest, 'recordings' => bindings,
            'reuse_proof_sha256' => reuse && reuse.fetch('proof_sha256'))
        { 'metadata' => metadata, 'runner' => { 'runner' => 'comparison' },
          'counts' => %w[PASS FAIL SKIP].to_h { |status| [status, results.count { |row| row['status'] == status }] }, 'cases' => results }
    end

end

if $PROGRAM_NAME == __FILE__
    options = { root: File.expand_path('../..', __dir__), python: ENV.fetch('PYTHON', 'python3'), driver_args: ARGV.dup }
    OptionParser.new do |parser|
        parser.on('--runs PATH') { |value| options[:runs] = value }
        parser.on('--recordings PATH') { |value| options[:recordings] = value }
        parser.on('--calls PATH') { |value| options[:calls] = value }
        parser.on('--root PATH') { |value| options[:root] = File.expand_path(value) }
        parser.on('--python PATH') { |value| options[:python] = value }
        parser.on('--requirement NAME', %w[pr full]) { |value| options[:requirement] = value }
        parser.on('--event NAME') { |value| options[:event] = value }
        parser.on('--reuse-proof PATH') { |value| options[:reuse_proof] = value }
        parser.on('--report PATH') { |value| options[:report] = value }
    end.parse!
    begin
        raise 'requires --runs and --recordings' unless options[:runs] && options[:recordings] && ARGV.empty?
        options[:calls] ||= File.join(options[:root], 'conformance/cross/predict.json')
        report_path = options.delete(:report)
        report = PredictionComparison.compare(**options)
        File.write(report_path, JSON.pretty_generate(report) + "\n") if report_path
        report.fetch('cases').each { |row| puts "#{row.fetch('status')} #{row.fetch('id')} #{row.fetch('failures').join('; ')}" }
        exit(report.fetch('counts').fetch('FAIL').zero? ? 0 : 1)
    rescue StandardError => error
        warn "comparison: #{error.message}"
        exit 2
    end
end
