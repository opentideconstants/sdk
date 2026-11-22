#!/usr/bin/env ruby
require 'minitest/autorun'
require 'tmpdir'
require 'rbconfig'
require 'digest'
require_relative '../tools/compare_predictions'
require_relative '../tools/check_coverage'

class PredictionComparisonTest < Minitest::Test
    def item(values)
        { 'ok' => true, 'result' => { 'prediction' => { 'items' => [values] } } }
    end

    def test_physical_tolerances_and_types
        left = item({ 'height_m' => 1.0, 'velocity_ms' => 0.5, 'type' => 'high' })
        near = item({ 'height_m' => 1.0000009, 'velocity_ms' => 0.5000009, 'type' => 'high' })
        assert_empty PredictionComparison.differences(left, near)
        far = item({ 'height_m' => 1.0000011, 'velocity_ms' => 0.5000011, 'type' => 'low' })
        assert_equal 3, PredictionComparison.differences(left, far).length
        refute_empty PredictionComparison.differences(item({ 'height_m' => nil }), item({ 'height_m' => 0.0 }))
        assert_empty PredictionComparison.differences({ 'ok' => true, 'result' => { 'datum_uncertainty_m' => 1 } },
            { 'ok' => true, 'result' => { 'datum_uncertainty_m' => 1.0 } })
    end

    def test_selected_feet_values_are_measured_in_meters
        left = item({ 'height' => 1.0, 'units' => 'feet' })
        assert_empty PredictionComparison.differences(left, item({ 'height' => 1.000003, 'units' => 'feet' }))
        refute_empty PredictionComparison.differences(left, item({ 'height' => 1.000004, 'units' => 'feet' }))
    end

    def test_direction_uses_circular_distance_and_speed_threshold
        left = item({ 'direction_deg' => 359.99999, 'speed_ms' => 0.01 })
        assert_empty PredictionComparison.differences(left, item({ 'direction_deg' => 0.00001, 'speed_ms' => 0.01 }))
        refute_empty PredictionComparison.differences(left, item({ 'direction_deg' => 0.0002, 'speed_ms' => 0.01 }))
        assert_empty PredictionComparison.differences(item({ 'direction_deg' => 30.0, 'speed_ms' => 0.009 }),
            item({ 'direction_deg' => 200.0, 'speed_ms' => 0.009 }))
        refute_empty PredictionComparison.differences(item({ 'direction_deg' => nil, 'speed_ms' => 0.0 }),
            item({ 'direction_deg' => 0.0, 'speed_ms' => 0.0 }))
    end

    def test_time_comparison_and_exact_metadata
        left = item({ 'time' => '2021-03-01T00:00:00Z' })
        assert_empty PredictionComparison.differences(left, item({ 'time' => '2021-03-01T00:00:01Z' }), operation: 'extremes')
        refute_empty PredictionComparison.differences(left, item({ 'time' => '2021-03-01T00:00:02Z' }), operation: 'extremes')
        refute_empty PredictionComparison.differences({ 'ok' => false, 'error' => { 'code' => 'missing', 'fields' => {} } },
            { 'ok' => false, 'error' => { 'code' => 'missing', 'fields' => nil } })
        refute_empty PredictionComparison.differences({ 'ok' => true, 'result' => { 'set_id' => 'a' } },
            { 'ok' => true, 'result' => { 'set_id' => 'b' } })
    end

    def test_missing_actual_recordings_are_rejected
        Dir.mktmpdir do |directory|
            error = assert_raises(RuntimeError) do
                PredictionComparison.compare(runs: File.expand_path('../runs.json', __dir__), recordings: directory,
                    calls: File.expand_path('../cross/predict.json', __dir__), root: File.expand_path('../..', __dir__),
                    python: ENV.fetch('PYTHON', 'python3'))
            end
            assert_match(/missing recording/, error.message)
        end
    end

    def test_reduced_ruby_recording_preserves_profile_and_physical_runner
        root = File.expand_path("../..", __dir__)
        corpus = JSON.parse(File.read(File.join(root, "conformance/cross/predict.json")))
        call = corpus.fetch("calls").find { |row| row.fetch("id") == "not-built/otc_heights@json#1" }
        Dir.mktmpdir do |directory|
            calls = File.join(directory, "calls.json")
            output = File.join(directory, "recording.json")
            File.write(calls, JSON.generate({ schema_version: 1, calls: [call] }))
            environment = { "GEM_HOME" => directory, "GEM_PATH" => directory }
            stdout, stderr, status = Open3.capture3(environment, ENV.fetch("PYTHON", "python3"),
                File.join(root, "conformance/driver.py"), "--record", "ruby-no-tz",
                "--runner", "#{RbConfig.ruby} conformance/runners/ruby/runner.rb",
                "--calls", calls, "--out", output, chdir: root)
            assert status.success?, stdout + stderr
            recording = JSON.parse(File.read(output))
            assert_equal "ruby-no-tz", recording.fetch("metadata").fetch("profile")
            assert_equal "ruby", recording.fetch("runner").fetch("runner")
            assert_equal recording.fetch("runner").fetch("runner"), PredictionComparison.runner_identity(
                root, ENV.fetch("PYTHON", "python3"), recording.fetch("metadata"))
            refute_includes recording.fetch("runner").fetch("features"), "localtime"
            assert_equal "PASS", recording.fetch("calls").first.fetch("status")
            assert_equal true, recording.fetch("calls").first.fetch("reply").fetch("ok")
            request = { root: root, runs_path: File.join(root, "conformance/runs.json"), reports_path: directory,
                event: "pull_request", source_commit: PredictionComparison.git(root, "rev-parse", "HEAD").strip,
                python: ENV.fetch("PYTHON", "python3"), requirement: "pr" }
            problems, selected, reports = Coverage.check(**request)
            refute problems.any? { |problem| problem.include?("invalid raw recording envelope") }, problems.join("\n")
            assert_equal 0, reports
            assert_equal selected, problems.grep(/: missing report$/).length

            controls = {
                "wrong physical runner" => ->(value) { value.fetch("runner")["runner"] = "ruby-no-tz" },
                "unknown profile" => ->(value) { value.fetch("metadata")["profile"] = "unknown-profile" },
                "missing features" => ->(value) { value.fetch("runner").delete("features") }
            }
            controls.each do |name, mutate|
                invalid = Marshal.load(Marshal.dump(recording))
                mutate.call(invalid)
                File.write(output, JSON.generate(invalid))
                rejected, _, credited = Coverage.check(**request)
                assert rejected.any? { |problem| problem.include?("invalid raw recording envelope") }, name
                assert_equal 0, credited, name
            end
        end
    end

    def test_recorder_rejects_malformed_and_duplicate_actual_call_ids
        root = File.expand_path('../..', __dir__)
        corpus = JSON.parse(File.read(File.join(root, 'conformance/cross/predict.json')))
        original = corpus.fetch('calls').find { |row| row.fetch('id') == 'predict-heights/basic@json#1' }
        controls = {
            'duplicate' => [original, original],
            'unknown' => [original.merge('id' => 'unregistered')],
            'malformed' => [original.merge('step' => -1)],
            'expected-value' => [original.merge('call' => original.fetch('call').merge('expect' => {}))]
        }
        Dir.mktmpdir do |directory|
            controls.each do |name, rows|
                calls = File.join(directory, 'calls.json')
                output = File.join(directory, 'output.json')
                File.write(calls, JSON.generate({ schema_version: 1, calls: rows }))
                python = ENV.fetch('PYTHON', 'python3')
                stdout, stderr, status = Open3.capture3(python, File.join(root, 'conformance/driver.py'),
                    '--record', 'python', '--runner', "#{python} conformance/runners/python/runner.py",
                    '--calls', calls, '--out', output, chdir: root)
                assert_equal 2, status.exitstatus, "#{name}: #{stdout}#{stderr}"
                refute File.exist?(output), name
            end
        end
    end

    def test_generated_corpus_covers_every_authoritative_prediction_call
        root = File.expand_path('../..', __dir__)
        python = ENV.fetch('PYTHON', 'python3')
        stdout, stderr, status = Open3.capture3(python, File.join(root, 'conformance/driver.py'), '--prediction-universe',
            stdin_data: JSON.generate({ profile: 'python', os_family: 'macos' }))
        assert status.success?, stderr
        expected = JSON.parse(stdout).fetch('calls').map { |row| row.fetch('id') }.sort
        actual = JSON.parse(File.read(File.join(root, 'conformance/cross/predict.json'))).fetch('calls').map { |row| row.fetch('id') }.sort
        assert_empty expected - actual, 'source calls missing from corpus'
        assert_empty actual - expected, 'corpus calls absent from source'
    end
end

class PredictionComparisonTest
    def error_reply(message = 'human explanation', fields = {})
        { 'ok' => false, 'error' => { 'code' => 'invalid_argument', 'message' => message, 'fields' => fields } }
    end

    def test_error_equivalence_keeps_canonical_details_and_message_contract
        left = error_reply
        assert_empty PredictionComparison.differences(left, error_reply('another explanation'))
        absent = error_reply('another explanation')
        absent['error'].delete('fields')
        assert_empty PredictionComparison.differences(left, absent)
        [nil, [], ''].each { |fields| refute_empty PredictionComparison.differences(left, error_reply('x', fields)) }
        refute_empty PredictionComparison.differences(left, error_reply('x', { 'name' => 'wrong' }))
        refute_empty PredictionComparison.differences(left, error_reply.tap { |reply| reply['error']['code'] = 'wrong' })
        [nil, 4].each { |message| refute_empty PredictionComparison.differences(left, error_reply(message)) }
        missing = error_reply
        missing['error'].delete('message')
        refute_empty PredictionComparison.differences(missing, missing)
        refute_empty PredictionComparison.differences(left, error_reply('wrong'), message_assertion: { '$contains' => 'required' })
        assert_empty PredictionComparison.differences(error_reply('required left'), error_reply('required right'),
            message_assertion: { '$contains' => 'required' })
    end

    def test_only_frozen_absent_c_prediction_fields_are_excluded
        full = { 'ok' => true, 'result' => { 'prediction' => {
            'requested_profile' => 'a', 'resolved_profile' => 'b', 'selection_evidence' => [],
            'selection_status' => 'selected', 'source' => 'primary', 'station_id' => 'station' } } }
        omitted = Marshal.load(Marshal.dump(full))
        %w[requested_profile resolved_profile selection_evidence selection_status source].each { |key| omitted['result']['prediction'].delete(key) }
        assert_empty PredictionComparison.differences(omitted, full, left_profile: 'c-fetch')
        refute_empty PredictionComparison.differences(omitted, full, left_profile: 'python')
        wrong = Marshal.load(Marshal.dump(full))
        wrong['result']['prediction']['source'] = 'contradiction'
        refute_empty PredictionComparison.differences(wrong, full, left_profile: 'c-fetch')
        omitted['result']['prediction'].delete('station_id')
        refute_empty PredictionComparison.differences(omitted, full, left_profile: 'c-fetch')
        extra = Marshal.load(Marshal.dump(full))
        extra['result']['prediction']['new_metadata'] = 'unknown'
        refute_empty PredictionComparison.differences(full, extra, right_profile: 'c-fetch')
    end

    def test_timezone_provenance_never_ignores_time_zone_or_offset
        prediction = lambda { |version| { 'ok' => true, 'result' => { 'prediction' => {
            'tz' => 'Europe/London', 'tz_version' => version, 'items' => [{ 'utc_offset_s' => 0, 'local_time' => 'local' }] } } } }
        left = prediction.call('2026e')
        assert_empty PredictionComparison.differences(left, prediction.call('2026f-rearguard'))
        [42, {}, '', 'invented'].each { |bad| refute_empty PredictionComparison.differences(left, prediction.call(bad)) }
        assert_empty PredictionComparison.differences(prediction.call(nil), prediction.call('2026e'))
        %w[tz utc_offset_s local_time].each do |key|
            wrong = prediction.call('2026f-rearguard')
            target = key == 'tz' ? wrong['result']['prediction'] : wrong['result']['prediction']['items'][0]
            target[key] = 'wrong'
            refute_empty PredictionComparison.differences(left, wrong)
        end
    end

    def test_only_scalar_equilibrium_argument_gets_existing_absolute_tolerance
        scalar = lambda { |value| { 'ok' => true, 'result' => { 'value' => value } } }
        assert_empty PredictionComparison.differences(scalar.call(166.0), scalar.call(166.0 + 3e-11), operation: 'equilibrium_argument')
        refute_empty PredictionComparison.differences(scalar.call(166.0), scalar.call(166.0 + 2e-9), operation: 'equilibrium_argument')
        refute_empty PredictionComparison.differences(scalar.call(166.0), scalar.call(166.0 + 3e-11), operation: 'node_factor')
        refute_empty PredictionComparison.differences(scalar.call(166.0), scalar.call('166.0'), operation: 'equilibrium_argument')
        refute_empty PredictionComparison.differences(scalar.call(Float::INFINITY), scalar.call(Float::INFINITY), operation: 'equilibrium_argument')
    end
end

class PredictionComparisonTest
    def test_every_advertised_comparison_event_has_applicable_producers
        root = File.expand_path('../..', __dir__)
        runs = File.join(root, 'conformance/runs.json')
        rows = JSON.parse(File.read(runs)).fetch('runs')
        run = rows.find { |row| row['kind'] == 'prediction-comparison' }
        run.fetch('events').each do |event|
            selected = RequirementSelection.select(rows, event: event)
            assert_includes selected, run
            universe = PredictionComparison.machine_universe(root, ENV.fetch('PYTHON', 'python3'), run, runs, event)
            assert_operator universe.fetch('members').length, :>=, 2, event
            universe.fetch('members').each do |name, member|
                producer = rows.find { |row| row.fetch('id') == member.fetch('source_run') }
                assert_includes selected, producer, "#{event}: #{name} producer must be required"
                assert_equal name, producer.fetch('profile')
                assert_equal producer, member.fetch('producer')
            end
        end
    end

    def test_push_comparison_is_inapplicable_before_recording_validation
        root = File.expand_path('../..', __dir__)
        runs = File.join(root, 'conformance/runs.json')
        rows = JSON.parse(File.read(runs)).fetch('runs')
        run = rows.find { |row| row['kind'] == 'prediction-comparison' }
        refute_includes RequirementSelection.select(rows, event: 'push'), run
        request = run.merge('event' => 'push', 'runs_path' => runs)
        stdout, stderr, status = Open3.capture3(ENV.fetch('PYTHON', 'python3'), File.join(root, 'conformance/driver.py'),
            '--coverage-universe', stdin_data: JSON.generate(request))
        assert_equal 2, status.exitstatus
        assert_empty stdout
        assert_equal "coverage universe: comparison is not required for this event\n", stderr
        Dir.mktmpdir do |directory|
            stdout, stderr, status = Open3.capture3(RbConfig.ruby, File.join(root, 'conformance/tools/compare_predictions.rb'),
                '--root', root, '--runs', runs, '--recordings', directory,
                '--python', ENV.fetch('PYTHON', 'python3'), '--event', 'push')
            assert_equal 2, status.exitstatus
            assert_empty stdout
            assert_equal "comparison: requires exactly one prediction-comparison row for event\n", stderr
        end
    end

    def test_comparison_members_and_pairs_come_from_event_policy
        root = File.expand_path('../..', __dir__)
        configuration = JSON.parse(File.read(File.join(root, 'conformance/runs.json')))
        run = configuration.fetch('runs').find { |row| row['kind'] == 'prediction-comparison' }
        refute_nil run, 'comparison must own a required run identity'
        rows = configuration.fetch('runs')
        calls = JSON.parse(File.read(File.join(root, 'conformance/cross/predict.json'))).fetch('calls')
        { 'pr' => %w[c-fetch python ruby typescript],
          'full' => %w[c-fetch python ruby swift typescript typescript-browser] }.each do |requirement, members|
            selected = RequirementSelection.select(rows, requirement: requirement, event: 'workflow_dispatch')
            assert_equal requirement == 'pr' ? 11 : 42, selected.length
            assert_includes selected, run
            if requirement == 'pr'
                assert_equal ['linux'], selected.map { |row| row.fetch('os_family') }.uniq
            else
                %w[c-conformance-macos-c-clang c-conformance-fetch-macos-c-fetch-clang].each do |id|
                    assert_includes selected.map { |row| row.fetch('id') }, id
                end
            end
            universe = PredictionComparison.machine_universe(root, ENV.fetch('PYTHON', 'python3'), run,
                File.join(root, 'conformance/runs.json'), 'workflow_dispatch', requirement: requirement)
            names = universe.fetch('members').keys
            assert_equal members, names.sort
            assert_equal calls.map { |call| call.fetch('id') }.sort, universe.fetch('calls').map { |call| call.fetch('id') }.sort
            assert_equal calls.length * names.combination(2).count, universe.fetch('cases').length
            ids = universe.fetch('cases').map { |row| row.fetch('id') }
            assert_equal ids.uniq, ids
            assert universe.fetch('cases').any? { |row| row['skip'] && row['skip'].fetch('skipped_members').key?('c-fetch') }
        end
        assert_empty RequirementSelection.select(rows, event: 'schedule')
        request = run.merge('event' => 'schedule', 'runs_path' => File.join(root, 'conformance/runs.json'))
        stdout, stderr, status = Open3.capture3(ENV.fetch('PYTHON', 'python3'), File.join(root, 'conformance/driver.py'),
            '--coverage-universe', stdin_data: JSON.generate(request))
        assert_equal 2, status.exitstatus
        assert_empty stdout
        assert_match(/comparison is not required for this event/, stderr)
    end
end

class RequirementSelectionTest < Minitest::Test
    def test_named_requirements_are_independent_of_observed_event
        rows = JSON.parse(File.read(File.expand_path('../runs.json', __dir__))).fetch('runs')
        { 'pr' => 'pull_request', 'full' => 'release' }.each do |requirement, key|
            expected = rows.select { |row| row.fetch('events').include?(key) }
            %w[local workflow_dispatch pull_request].each do |event|
                assert_equal expected, RequirementSelection.select(rows, requirement: requirement, event: event)
                assert_equal key, RequirementSelection.event_key(requirement: requirement, event: event)
            end
        end
    end

    def test_named_requirement_cannot_admit_historical_local_reuse
        root = File.expand_path('../..', __dir__)
        error = assert_raises(ArgumentError) do
            PredictionComparison.inputs(root: root, runs: File.join(root, 'conformance/runs.json'),
                recordings: root, calls: File.join(root, 'conformance/cross/predict.json'),
                python: ENV.fetch('PYTHON', 'python3'), event: 'local', requirement: 'full', reuse_proof: 'historical-local-proof')
        end
        assert_match(/named requirements cannot use historical local proof/, error.message)
    end

    def test_legacy_event_selection_and_unknown_requirement_rejection
        rows = [{ 'events' => ['local'] }, { 'events' => ['release'] }]
        assert_equal [rows.first], RequirementSelection.select(rows, event: 'local')
        assert_raises(ArgumentError) { RequirementSelection.select(rows, requirement: 'schedule', event: 'local') }
    end

    def test_named_requirement_still_requires_an_observed_event
        [nil, ''].each do |event|
            assert_raises(ArgumentError) { RequirementSelection.event_key(requirement: 'full', event: event) }
        end
    end

    def test_comparison_machine_interface_selects_members_by_requirement_key
        root = File.expand_path('../..', __dir__)
        runs = File.join(root, 'conformance/runs.json')
        run = JSON.parse(File.read(runs)).fetch('runs').find { |row| row['kind'] == 'prediction-comparison' }
        result = PredictionComparison.machine_universe(root, ENV.fetch('PYTHON', 'python3'), run, runs, 'local', requirement: 'full')
        legacy = PredictionComparison.machine_universe(root, ENV.fetch('PYTHON', 'python3'), run, runs, 'release')
        assert_equal legacy, result
    end
end

class PredictionComparisonTest
    def test_browser_recorder_serves_authenticated_vector_bytes_over_http
        root = File.expand_path('../..', __dir__)
        corpus = JSON.parse(File.read(File.join(root, 'conformance/cross/predict.json')))
        calls = corpus.fetch('calls').select { |row| row.fetch('id').start_with?('vectors/') }.first(3)
        expected = Digest::SHA256.file(File.join(root, 'conformance/vectors/1.0/vectors-release.json')).hexdigest
        Dir.mktmpdir do |directory|
            runner = File.join(directory, 'transport.rb')
            input = File.join(directory, 'calls.json')
            output = File.join(directory, 'recording.json')
            # A transport probe, not an SDK prediction implementation. Real browser proof is separate.
            File.write(runner, <<~'RUBY_RUNNER')
                require 'json'
                require 'net/http'
                require 'digest'
                $stdout.sync = true
                puts JSON.generate({ hello: { runner: 'typescript-browser', features: %w[fetch json eager stream predict prediction_units station_bbox localtime_module localtime] } })
                digest = nil
                STDIN.each_line do |line|
                    message = JSON.parse(line)
                    if message.fetch('op') == 'open'
                        args = message.fetch('args')
                        raise 'browser cannot open a file' if args.key?('file')
                        base = args.fetch('base_url')
                        name = "OTC_#{args.fetch('release')}.json"
                        manifest = Net::HTTP.get(URI.join(base, "OTC_#{args.fetch('release')}.sha256"))
                        bytes = Net::HTTP.get(URI.join(base, name))
                        digest = Digest::SHA256.hexdigest(bytes)
                        raise 'network bytes differ from manifest' unless manifest.lines.any? { |row| row.strip == "#{digest}  #{name}" }
                    end
                    puts JSON.generate({ ok: true, result: { digest: digest } })
                end
            RUBY_RUNNER
            File.write(input, JSON.generate({ schema_version: 1, calls: calls }))
            stdout, stderr, status = Open3.capture3(ENV.fetch('PYTHON', 'python3'), File.join(root, 'conformance/driver.py'),
                '--record', 'typescript-browser', '--runner', "#{RbConfig.ruby} #{runner}", '--calls', input, '--out', output, chdir: root)
            assert status.success?, "#{stdout}#{stderr}"
            recorded = JSON.parse(File.read(output)).fetch('calls')
            assert_equal calls.map { |row| row.fetch('id') }, recorded.map { |row| row.fetch('id') }
            recorded.each do |row|
                assert_equal 'PASS', row.fetch('status')
                assert_equal expected, row.fetch('reply').fetch('result').fetch('digest')
            end
        end
    end
end

class PredictionComparisonTest
    def test_sample_instants_are_exact_and_events_keep_the_approved_tolerance
        left = item({ 'time' => '2021-03-01T00:00:00Z' })
        shifted = item({ 'time' => '2021-03-01T00:00:01Z' })
        %w[heights heights_at currents].each do |operation|
            refute_empty PredictionComparison.differences(left, shifted, operation: operation)
            assert_empty PredictionComparison.differences(left, left, operation: operation)
        end
        %w[extremes current_events].each do |operation|
            assert_empty PredictionComparison.differences(left, shifted, operation: operation)
        end
        refute_empty PredictionComparison.differences(left, shifted)
    end
end
