#!/usr/bin/env ruby
# Report accounting only. This command never schedules jobs or runs an SDK.
require 'json'
require 'open3'
require 'optparse'
require 'yaml'
require 'digest'
require_relative 'compare_predictions'

module Coverage
    STATUSES = %w[PASS FAIL SKIP XFAIL XPASS].freeze
    SKIP_KEYS = %w[windows missing_features missing_roles runners scope].freeze

    def self.merge_kotlin_shards(root:, shards:, python:)
        raise 'two or three shard reports are required' unless [2, 3].include?(shards.length)
        first = shards.first.fetch('metadata')
        raise 'shards must be scoped Kotlin runs' unless first['profile'] == 'kotlin' && first['scope'] == 'kotlin-non-mutating'
        spec = first.slice('profile', 'os_family', 'scope')
        universe = universe(root, spec.merge('id' => first.fetch('run_id') || 'local'), python)
        raise 'stale shard fingerprint' unless first['source_fingerprint'] == universe.fetch('source_fingerprint')
        expected = universe.fetch('cases').to_h { |row| [row.fetch('id'), row] }
        indices = []
        common_args = nil
        shards.each do |shard|
            meta = shard.fetch('metadata')
            raise 'shard identities differ' unless meta.reject { |k, _| k == 'driver_args' } == first.reject { |k, _| k == 'driver_args' }
            raise 'shard runners differ' unless shard.fetch('runner') == shards.first.fetch('runner')
            args = meta.fetch('driver_args').dup
            raise 'filtered shard is not canonical' if args.any? { |arg| arg.match?(/\A--(?:only|cases)(?:=|$)/) }
            extract = lambda do |flag|
                position = args.index(flag)
                raise "missing or duplicate #{flag}" unless position && args.count(flag) == 1 && args[position + 1]
                args.slice!(position, 2).last
            end
            index = extract.call('--shard-index')
            raise 'invalid shard count' unless extract.call('--shard-count') == shards.length.to_s
            extract.call('--report')
            raise 'invalid shard index' unless (0...shards.length).map(&:to_s).include?(index)
            indices << index
            common_args ||= args
            raise 'shard arguments differ' unless args == common_args
            rows = shard.fetch('cases')
            ids = rows.map { |row| row.fetch('id') }
            wanted = expected.keys.select { |id| Digest::SHA256.hexdigest(id).to_i(16) % shards.length == index.to_i }
            raise 'shard case inventory differs' unless ids.uniq.length == ids.length && ids.sort == wanted.sort
            counts = STATUSES.to_h { |status| [status, rows.count { |row| row['status'] == status }] }
            raise 'shard counts differ' unless shard.fetch('counts') == counts
            raise 'shard did not pass' unless counts.values_at('FAIL', 'XFAIL', 'XPASS').all?(&:zero?)
            rows.each do |row|
                allowed = expected.fetch(row.fetch('id'))
                if row['status'] == 'SKIP'
                    raise 'unallowlisted shard skip' unless allowed['skip'] && row.slice(*SKIP_KEYS) == allowed['skip'] && !allowed.fetch('allowance').empty?
                else
                    raise 'excluded case was run' if allowed.dig('skip', 'scope')
                    raise 'invalid shard pass' unless row['status'] == 'PASS' && row.fetch('failures', []).empty?
                end
            end
            steps = shard.fetch('steps')
            raise 'shard had harness errors' unless steps.fetch('harness_errors') == 0 && !steps['abort'] && steps.fetch('steps_failed') == 0
        end
        raise 'shard indices are incomplete or duplicated' unless indices.sort == (0...shards.length).map(&:to_s)
        rows = shards.flat_map { |shard| shard.fetch('cases') }
        counts = STATUSES.to_h { |status| [status, rows.count { |row| row['status'] == status }] }
        steps = %w[steps_compared steps_failed harness_errors].to_h { |key| [key, shards.sum { |shard| shard.fetch('steps').fetch(key) }] }
        {'metadata' => first.merge('sharded' => true), 'runner' => shards.first.fetch('runner'), 'counts' => counts,
         'steps' => steps, 'cases' => rows, 'shard_reports' => shards}
    end

    def self.full_build_required?(expected)
        # A permanent platform/C omission remains inapplicable in the full build.
        reasons = expected.fetch('allowance')
        !reasons.empty? && reasons.all? { |reason| reason.fetch('category') == 'build-variant' }
    end

    def self.universe(root, run, python)
        stdout, stderr, status = Open3.capture3(python, File.join(root, 'conformance/driver.py'), '--coverage-universe', stdin_data: JSON.generate(run))
        raise "#{run.fetch('id')}: driver universe failed: #{stderr.strip}" unless status.success?
        JSON.parse(stdout)
    end

    def self.workflow_problems(root, paths)
        problems = []
        paths.each do |relative|
            path = File.join(root, relative)
            next unless File.file?(path) # Future parity/release jobs are not created by this coverage check.
            workflow = YAML.safe_load(File.read(path))
            workflow.fetch('jobs').each do |job, body|
                body.fetch('steps', []).each_with_index do |step, index|
                    command = step.fetch('run', '')
                    next unless command.include?('conformance/driver.py')
                    if command.match?(/--(?:only|cases)(?:[\s=]|$)/)
                        problems << "#{relative}/#{job}/steps/#{index}: gate driver may not use --only or --cases"
                    end
                end
            end
        end
        problems
    end

    def self.check(root:, runs_path:, reports_path:, event:, source_commit:, python:, requirement: nil, reuse_proof: nil)
        configuration = JSON.parse(File.read(runs_path))
        raise 'runs.json: unsupported schema_version' unless configuration.fetch('schema_version') == 1
        runs = configuration.fetch('runs')
        raise 'runs.json: expected a nonempty run list' unless runs.is_a?(Array) && !runs.empty?
        ids = runs.map { |run| run.fetch('id') }
        raise 'runs.json: duplicate run identity' unless ids.uniq == ids
        runs.each do |run|
            %w[id profile os_family os job build_variant runtime_instance].each do |key|
                raise "runs.json: empty #{key}" unless run[key].is_a?(String) && !run[key].empty?
            end
            raise "#{run['id']}: invalid events" unless run['events'].is_a?(Array) && !run['events'].empty? && run['events'].uniq == run['events']
            raise "#{run['id']}: full_build is not a run" if run['full_build'] && !ids.include?(run['full_build'])
        end
        selection_event = RequirementSelection.event_key(requirement: requirement, event: event)
        selected = RequirementSelection.select(runs, requirement: requirement, event: event)
        raise "runs.json: no runs for requirement #{requirement.inspect} / event #{event}" if selected.empty?
        problems = workflow_problems(root, configuration.fetch('gate_workflows'))
        by_id = runs.to_h { |run| [run.fetch('id'), run] }
        reports = {}
        Dir.glob(File.join(reports_path, '**/*.json')).sort.each do |path|
            begin
                report = JSON.parse(File.read(path))
            rescue JSON::ParserError => error
                problems << "#{path}: invalid report JSON: #{error.message}" if File.basename(path).include?('report')
                next
            end
            next unless report.is_a?(Hash)
            # run_vectors.py artifacts share runner/counts, but are not driver reports.
            next if report.key?('vectors') && report.key?('pins') && !report.key?('cases') && !report.key?('metadata')
            next unless report.key?('runner') || report.key?('cases') && report.key?('counts')
            metadata = report['metadata']
            unless metadata.is_a?(Hash)
                problems << "#{path}: missing report metadata (legacy reports cannot prove coverage)"
                next
            end
            if metadata.key?('recording_schema_version')
                known_profiles = runs.flat_map { |candidate| [candidate.fetch('profile'), *candidate.fetch('members', {}).values.filter_map { |member| member['profile'] }] }
                unless PredictionComparison.raw_recording?(report) && known_profiles.include?(metadata['profile']) &&
                        report.dig('runner', 'runner') == PredictionComparison.runner_identity(root, python, metadata) && report.dig('runner', 'features').is_a?(Array)
                    problems << "#{path}: invalid raw recording envelope"
                end
                next # Raw replies are comparison inputs, never SDK coverage reports.
            end
            run = by_id[metadata['run_id']]
            unless run
                problems << "#{path}: unknown run/profile/OS identity #{metadata['run_id'].inspect}"
                next
            end
            id = run.fetch('id')
            if reports.key?(id)
                problems << "#{id}: duplicate report; one report cannot satisfy multiple runtime instances"
                next
            end
            reports[id] = report
            expected_metadata = run.slice('profile', 'os_family', 'job', 'build_variant', 'runtime_instance').merge('event' => event, 'source_commit' => source_commit, 'schema_version' => 1)
            expected_metadata['scope'] = run['scope'] if run['scope']
            expected_metadata.each do |key, value|
                problems << "#{id}: report #{key} #{metadata[key].inspect} != #{value.inspect}" unless metadata[key] == value
            end
            problems << "#{id}: report not applicable to requirement #{requirement.inspect} / event #{event}" unless run.fetch('events').include?(selection_event)
            args = metadata['driver_args']
            unless args.is_a?(Array) && args.all? { |argument| argument.is_a?(String) }
                problems << "#{id}: driver_args missing or invalid"
            else
                problems << "#{id}: report driver used --only or --cases" if args.any? { |argument| argument.match?(/\A--(?:only|cases)(?:=|$)/) }
            end
            if run['kind'] == 'prediction-comparison'
                validate_comparison(root, run, runs_path, reports_path, event, report, problems, python, reuse_proof, requirement)
                next
            end
            begin
                sharded = metadata['sharded'] == true
                if sharded
                    rebuilt = merge_kotlin_shards(root: root, shards: report.fetch('shard_reports'), python: python)
                    raise 'merged report differs from verified shard reports' unless rebuilt == report
                end
                universe = universe(root, run.merge('driver_args' => args), python)
                problems << "#{id}: report driver used a partial source" unless universe.fetch('canonical_source') || sharded

                problems << "#{id}: stale source fingerprint" unless metadata['source_fingerprint'] == universe.fetch('source_fingerprint')
                expected_cases = universe.fetch('cases').to_h { |row| [row.fetch('id'), row] }
                expected_members = run['members']
                hello = report.fetch('runner')
                if run['profile'] == 'cross'
                    raise 'cross runner hello is missing' unless hello['runner'] == 'cross' && hello.fetch('runners').keys.sort == expected_members.keys.sort
                    expected_profiles = expected_members.transform_values { |member| member.fetch('profile') }
                    problems << "#{id}: wrong cross member profile identities" unless metadata['member_profiles'] == expected_profiles
                    expected_members.each do |name, member|
                        validate_hello(root, run, member, hello.fetch('runners').fetch(name), problems, python, name)
                    end
                else
                    validate_hello(root, run, run, hello, problems, python, 'main')
                end
                cases = report.fetch('cases')
                raise 'cases must be an array' unless cases.is_a?(Array)
                observed = {}
                counts = STATUSES.to_h { |status| [status, 0] }
                cases.each do |row|
                    case_id = row.fetch('id')
                    problems << "#{id}: duplicate case #{case_id}" if observed.key?(case_id)
                    observed[case_id] = row
                    expected = expected_cases[case_id]
                    unless expected
                        problems << "#{id}: unexpected case #{case_id}"
                        next
                    end
                    status = row['status']
                    unless STATUSES.include?(status)
                        problems << "#{id}: invalid status for #{case_id}: #{status.inspect}"
                        next
                    end
                    counts[status] += 1
                    if status == 'SKIP'
                        reason = row.slice(*SKIP_KEYS)
                        unless expected['skip'] && reason == expected['skip'] && !expected.fetch('allowance').empty?
                            problems << "#{id}: unallowlisted SKIP #{case_id}: #{reason.inspect}"
                        end
                    elsif status != 'PASS'
                        problems << "#{id}: #{case_id}: #{status} is not accepted coverage"
                    elsif !row.fetch('failures', []).empty?
                        problems << "#{id}: #{case_id}: PASS contains failures"
                    end
                end
                missing = expected_cases.keys - observed.keys
                missing.each { |case_id| problems << "#{id}: missing case #{case_id}" }
                problems << "#{id}: counts do not match actual case rows" unless report['counts'] == counts
                steps = report.fetch('steps')
                problems << "#{id}: aborted run or harness errors" unless steps['harness_errors'] == 0 && !steps['abort']
                report['_coverage_expected'] = expected_cases
                report['_coverage_observed'] = observed
            rescue KeyError, TypeError, ArgumentError, RuntimeError => error
                problems << "#{id}: #{error.message}"
            end
        end
        selected.each do |run|
            id = run.fetch('id')
            report = reports[id]
            unless report
                problems << "#{id}: missing report"
                next
            end
            report.fetch('_coverage_expected', {}).each do |case_id, expected|
                next unless report.fetch('_coverage_observed', {}).dig(case_id, 'status') == 'SKIP'
                next unless full_build_required?(expected)
                full_id = run['full_build']
                full = full_id && reports[full_id]
                # Missing-feature precedence in a reduced build can hide a permanent exclusion.
                # The designated full build's canonical classification decides applicability.
                full_expected = full && full.fetch('_coverage_expected', {})[case_id]
                next if full_expected && full_expected['skip'] && !full_build_required?(full_expected)
                unless full && full.fetch('_coverage_observed', {}).dig(case_id, 'status') == 'PASS'
                    problems << "#{id}: build-variant exclusion #{case_id} lacks covering full-build PASS (#{full_id.inspect})"
                end
            end
        end
        [problems, selected.length, reports.length]
    end

    def self.validate_comparison(root, run, runs_path, reports_path, event, report, problems, python, reuse_proof, requirement = nil)
        id = run.fetch('id')
        begin
            raise 'wrong comparison kind or runner' unless report.dig('metadata', 'kind') == 'prediction-comparison' && report['runner'] == { 'runner' => 'comparison' }
            expected = PredictionComparison.compare(root: root, runs: runs_path, recordings: reports_path,
                calls: File.join(root, run.fetch('calls')), event: event, requirement: requirement, python: python, reuse_proof: reuse_proof)
            %w[calls_sha256 recordings reuse_proof_sha256].each do |key|
                problems << "#{id}: invalid input binding #{key}" unless report.dig('metadata', key) == expected.dig('metadata', key)
            end
            problems << "#{id}: stale source fingerprint" unless report.dig('metadata', 'source_fingerprint') == expected.dig('metadata', 'source_fingerprint')
            rows = report.fetch('cases')
            raise 'comparison cases must be an array' unless rows.is_a?(Array)
            canonical = expected.fetch('cases').to_h { |row| [row.fetch('id'), row] }
            observed = {}
            rows.each do |row|
                pair_id = row.fetch('id')
                problems << "#{id}: duplicate comparison pair #{pair_id}" if observed.key?(pair_id)
                observed[pair_id] = row
                actual = canonical[pair_id]
                unless actual
                    problems << "#{id}: unexpected comparison pair #{pair_id}"
                    next
                end
                problems << "#{id}: invalid comparison status/reason/failures #{pair_id}" unless row == actual
                problems << "#{id}: #{pair_id}: FAIL is not accepted coverage" if actual['status'] == 'FAIL'
            end
            (canonical.keys - observed.keys).each { |pair_id| problems << "#{id}: missing comparison pair #{pair_id}" }
            counts = %w[PASS FAIL SKIP].to_h { |status| [status, rows.count { |row| row['status'] == status }] }
            problems << "#{id}: comparison counts do not match actual pair rows" unless report['counts'] == counts
        rescue KeyError, TypeError, ArgumentError, RuntimeError => error
            problems << "#{id}: #{error.message}"
        end
    end

    def self.validate_hello(root, run, member, hello, problems, python, name)
        # Ask the same driver for profile features; Ruby never copies its feature/case lists.
        request = member.merge('os_family' => run.fetch('os_family'), 'id' => run.fetch('id'))
        expected_universe = universe(root, request, python)
        expected = expected_universe.fetch('features')
        actual = hello.fetch('features')
        problems << "#{run['id']}: #{name} features do not match required profile/build" unless actual.is_a?(Array) && actual.uniq.length == actual.length && actual.sort == expected
        runner = expected_universe.fetch('runner')
        problems << "#{run['id']}: #{name} wrong runner identity" unless hello['runner'] == runner
    end
end

if $PROGRAM_NAME == __FILE__
    options = { root: File.expand_path('../..', __dir__), event: 'pull_request', python: ENV.fetch('PYTHON', 'python3') }
    parser = OptionParser.new do |cli|
        cli.on('--root PATH') { |path| options[:root] = File.expand_path(path) }
        cli.on('--runs PATH') { |path| options[:runs_path] = File.expand_path(path) }
        cli.on('--reports PATH') { |path| options[:reports_path] = File.expand_path(path) }
        cli.on('--requirement NAME', %w[pr full]) { |value| options[:requirement] = value }
        cli.on('--event NAME') { |event| options[:event] = event }
        cli.on('--reuse-proof PATH') { |path| options[:reuse_proof] = File.expand_path(path) }
        cli.on('--source-commit SHA') { |sha| options[:source_commit] = sha }
    end
    begin
        parser.parse!
        raise 'unexpected arguments' unless ARGV.empty?
        options[:runs_path] ||= File.join(options.fetch(:root), 'conformance/runs.json')
        raise '--reports directory is required' unless options[:reports_path] && File.directory?(options[:reports_path])
        unless options[:source_commit]
            commit, stderr, status = Open3.capture3('git', '-C', options.fetch(:root), 'rev-parse', 'HEAD')
            raise "cannot determine source commit: #{stderr}" unless status.success?
            options[:source_commit] = commit.strip
        end
        raise 'source commit must be an exact Git SHA' unless options[:source_commit].match?(/\A[0-9a-f]{40}\z/)
        problems, required, observed = Coverage.check(**options)
        warn problems.join("\n") unless problems.empty?
        puts "coverage: #{problems.empty? ? 'PASS' : 'FAIL'} (#{required} required runs, #{observed} reports, #{problems.length} problems)"
        exit(problems.empty? ? 0 : 1)
    rescue KeyError, TypeError, ArgumentError, RuntimeError, JSON::ParserError, Psych::Exception, Errno::ENOENT => error
        warn "coverage: FAIL: #{error.message}"
        exit 1
    end
end
