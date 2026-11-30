# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'tmpdir'

module PublicParity
    ORIGIN = 'https://data.opentideconstants.org'
    DATE = '20261129'
    PREFIX = "OTC_#{DATE}"
    SIDECAR = "#{PREFIX}.sha256"
    NATIVE = "#{PREFIX}.jsonl"
    METADATA = "#{PREFIX}.meta.json"
    COMPRESSED = "#{NATIVE}.gz"
    PINS = {
        SIDECAR => [820, 'c41e18bee6ad739a73086c9ae52f1f58737103e6cd88bdd50c8e6b6237b4cf46'],
        NATIVE => [219416497, '84ec150edcdbaab6ed977580cd7c493d4faef3d0f4c8777209cc41e7cafd813f'],
        METADATA => [959739, 'f4cf18ea3ece24974a2a347d7d869df1bed323cba3df523fcc500c0790d5b163'],
        COMPRESSED => [40578382, '45348d564422ea4e4a3d1feb3fe5f1669d80829517c9eca17f1f2ec883d6d709']
    }.freeze
    CONCEPT_DOI = '10.5281/zenodo.24665685'
    VERSION_DOI = '10.5281/zenodo.24665686'
    COHORT = File.join(__dir__, 'public-cohorts.json')
    GROUP_COUNTS = {'existing' => 25, 'noaa-events' => 33}.freeze
    ROSTERS = {'linux' => %w[python ruby typescript kotlin c], 'macos' => %w[swift]}.freeze
    COMPARISON_PRODUCERS = {'parity.yml/linux' => 'parity-linux', 'parity.yml/macos' => 'parity-macos',
                           'kotlin.yml/jvm' => 'kotlin-jvm-profiles'}.freeze

    class UniqueObject < Hash
        def []=(key, value)
            raise JSON::ParserError, "duplicate JSON member: #{key.inspect}" if key?(key)

            super
        end
    end

    module_function

    def cohort(path = COHORT)
        doc = JSON.parse(File.binread(path))
        raise 'unexpected public cohort format' unless doc.fetch('kind') == 'public_full_release'
        raise 'public cohort groups differ' unless doc.fetch('groups').keys == GROUP_COUNTS.keys

        GROUP_COUNTS.each do |group, count|
            selected = doc.fetch('groups').fetch(group)
            ids = selected.fetch('requests').map { |row| row.fetch('id') }
            raise "#{group}: public request inventory differs" unless ids.size == count && ids.uniq == ids
        end
        doc
    end

    def verify_file(directory, name)
        path = File.join(directory, name)
        bytes, digest = PINS.fetch(name)
        raise "#{name}: not a regular file" unless File.file?(path) && !File.symlink?(path)
        raise "#{name}: public size mismatch" unless File.size(path) == bytes
        raise "#{name}: public SHA-256 mismatch" unless Digest::SHA256.file(path).hexdigest == digest

        path
    end

    def verify_sidecar(directory)
        path = verify_file(directory, SIDECAR)
        lines = File.readlines(path, chomp: true)
        [NATIVE, METADATA, COMPRESSED].each do |name|
            expected = "#{PINS.fetch(name).last}  #{name}"
            raise "#{name}: missing or duplicate sidecar entry" unless lines.count(expected) == 1
        end
    end

    def verify(directory)
        verify_sidecar(directory)
        [NATIVE, METADATA].each { |name| verify_file(directory, name) }
    end

    def fetch(directory)
        FileUtils.mkdir_p(directory)
        Dir.mktmpdir('public-parity-', directory) do |stage|
            [SIDECAR, METADATA, COMPRESSED].each do |name|
                # No redirects or credentials. Check the independently pinned size and hash.
                system('curl', '--disable', '--fail', '--silent', '--show-error', '--proto', '=https',
                    '--connect-timeout', '15', '--max-time', '180', '--max-filesize', PINS.fetch(name).first.to_s,
                    '--output', File.join(stage, name), "#{ORIGIN}/#{name}", exception: true)
                verify_file(stage, name)
                verify_sidecar(stage) if name == SIDECAR
            end
            File.open(File.join(stage, NATIVE), 'wb') do |file|
                system('gzip', '-dc', File.join(stage, COMPRESSED), out: file, exception: true)
            end
            verify(stage)
            [SIDECAR, METADATA, NATIVE].each { |name| File.rename(File.join(stage, name), File.join(directory, name)) }
        end
    end

    def identity(subject:, event:, policy:, run_id:, run_attempt:)
        valid_policy = {'pull_request' => 'pr', 'workflow_dispatch' => 'full', 'local' => 'local'}
        raise 'public parity event/policy mismatch' unless valid_policy.fetch(event) == policy
        raise 'public parity needs an exact source commit' unless subject.match?(/\A[0-9a-f]{40}\z/)
        unless policy == 'local'
            raise 'public parity needs exact run identity' unless [run_id, run_attempt].all? { |value| value.match?(/\A[1-9][0-9]*\z/) }
        end

        {'source_commit' => subject, 'source_kind' => policy == 'local' ? 'checkout_only' : 'workflow_checkout_and_build',
         'event' => event, 'policy' => policy, 'run_id' => run_id, 'run_attempt' => run_attempt,
         'release' => DATE, 'sidecar_sha256' => PINS.fetch(SIDECAR).last, 'input_sha256' => PINS.fetch(NATIVE).last,
         'metadata_sha256' => PINS.fetch(METADATA).last, 'cohort_sha256' => Digest::SHA256.file(COHORT).hexdigest,
         'concept_doi' => CONCEPT_DOI, 'version_doi' => VERSION_DOI}
    end

    def workflow_identity(subject, policy:, event: ENV.fetch('GITHUB_EVENT_NAME', 'local'),
                          run_id: ENV.fetch('GITHUB_RUN_ID', ''), run_attempt: ENV.fetch('GITHUB_RUN_ATTEMPT', ''))
        identity(subject: subject, event: event, policy: policy, run_id: run_id.to_s, run_attempt: run_attempt.to_s)
    end

    def receipt(binding, group, leg, reports)
        {'schema_version' => 1, 'group' => group, 'leg' => leg, 'binding' => binding, 'status' => 'PASS',
         'sdk_count' => reports.length, 'sdks' => reports.keys, 'requests_per_sdk' => GROUP_COUNTS.fetch(group),
         'skips' => 0, 'results' => reports}
    end

    def stage_comparison(root, destination, rows, key)
        comparisons, profiles = rows.partition { |row| row['kind'] == 'prediction-comparison' }
        raise 'expected exactly one selected prediction-comparison row' unless comparisons.length == 1

        by_id = profiles.to_h { |row| [row.fetch('id'), row] }
        inventory = profiles.group_by { |row| COMPARISON_PRODUCERS.fetch(row.fetch('job')) }.transform_values do |producer_rows|
            {'profiles' => producer_rows.map { |row| "#{row.fetch('id')}.json" }, 'recordings' => []}
        end
        comparisons.first.fetch('members').each do |name, member|
            next if member.key?('events') && !member.fetch('events').include?(key)

            source = by_id.fetch(member.fetch('source_run'))
            producer = COMPARISON_PRODUCERS.fetch(source.fetch('job'))
            inventory.fetch(producer).fetch('recordings') << "#{name}.json"
        end
        raise 'unexpected parity producer artifact inventory' unless Dir.children(root).sort == inventory.keys.sort

        paths = inventory.flat_map do |producer, families|
            artifact = File.join(root, producer)
            raise "invalid parity producer directory: #{producer}" if File.symlink?(artifact) || !File.directory?(artifact)

            families.flat_map do |family, expected|
                directory = File.join(artifact, family)
                next [] if expected.empty? && !File.exist?(directory) && !File.symlink?(directory)
                if File.symlink?(directory) || !File.directory?(directory) || Dir.children(directory).sort != expected.sort
                    raise "unexpected parity evidence inventory: #{producer}/#{family}"
                end

                expected.map do |name|
                    path = File.join(directory, name)
                    raise "invalid authoritative parity file: #{producer}/#{family}/#{name}" unless File.file?(path) && !File.symlink?(path)

                    [path, File.join(destination, family, name)]
                end
            end
        end
        raise 'duplicate staged parity evidence' unless paths.map(&:last).uniq.length == paths.length

        paths.each do |source, target|
            raise "duplicate parity evidence: #{target}" if File.exist?(target) || File.symlink?(target)

            FileUtils.mkdir_p(File.dirname(target))
            FileUtils.cp(source, target)
        end
    end

    def read_receipts(root, binding)
        expected_legs = binding.fetch('policy') == 'pr' ? ['linux'] : ROSTERS.keys
        expected_dirs = expected_legs.map { |leg| File.join(root, "parity-#{leg}", 'current-data') }
        actual_dirs = Dir.glob(File.join(root, '*', 'current-data'))
        raise 'public parity evidence leg inventory differs' unless actual_dirs.sort == expected_dirs.sort

        config = cohort
        verified = expected_legs.to_h do |leg|
            directory = File.join(root, "parity-#{leg}", 'current-data')
            inventory = GROUP_COUNTS.keys.map { |group| "#{group}-#{leg}.json" }.sort
            raise "#{leg}: public parity receipt inventory differs" unless Dir.children(directory).sort == inventory
            groups = GROUP_COUNTS.keys.map do |group|
                path = File.join(directory, "#{group}-#{leg}.json")
                raise "#{group}/#{leg}: invalid public parity receipt file" unless File.file?(path) && !File.symlink?(path)
                bytes = File.binread(path)
                observed = JSON.parse(bytes, object_class: UniqueObject)
                requests = config.fetch('groups').fetch(group).fetch('requests').map do |row|
                    {'id' => row.fetch('id'), 'status' => row.fetch('expected_error', 'PASS')}
                end
                expected = receipt(binding, group, leg, ROSTERS.fetch(leg).to_h { |sdk| [sdk, requests] })
                raise "#{group}/#{leg}: public parity receipt differs from the required subject or workload" unless expected == observed

                {'sha256' => Digest::SHA256.hexdigest(bytes), 'receipt' => observed}
            end
            [leg, groups]
        end
        {'schema_version' => 1, 'binding' => binding, 'legs' => verified}
    end

    def verify_summary(root, binding)
        path = File.join(root, 'parity-comparison', 'current-data-summary.json')
        raise 'missing authoritative public current-data summary' unless File.file?(path) && !File.symlink?(path)
        raise 'duplicate authoritative public current-data summary' unless Dir.glob(File.join(root, '**', File.basename(path))) == [path]

        bytes = File.binread(path)
        summary = JSON.parse(bytes, object_class: UniqueObject)
        raise 'public current-data summary differs from independently verified leg receipts' unless summary == read_receipts(root, binding)

        {'summary' => summary, 'sha256' => Digest::SHA256.hexdigest(bytes)}
    end
end

if $PROGRAM_NAME == __FILE__
    action, directory, extra = ARGV
    abort 'Usage: public_release.rb fetch|verify DIRECTORY' if !%w[fetch verify].include?(action) || !directory || extra
    PublicParity.public_send(action, File.expand_path(directory))
    puts "PUBLIC #{PublicParity::DATE}: sidecar, JSONL and metadata verified"
end
