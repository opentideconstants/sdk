# frozen_string_literal: true

# Fixed native-data agreement cohort. This is not an independent scientific oracle.
require 'json'
require 'digest'
require 'open3'
require 'optparse'
require 'timeout'
require 'tmpdir'
require 'time'
require 'rbconfig'
require_relative 'public_release'

$stdout.sync = true

ROOT = File.expand_path('../..', __dir__)
COHORT_PATH = File.join(__dir__, 'cohort.json')
COMMANDS = {
    'python' => ['python3', 'conformance/runners/python/runner.py'],
    'ruby' => [RbConfig.ruby, 'conformance/runners/ruby/runner.rb'],
    'typescript' => ['node', 'conformance/runners/node/runner.mjs'],
    'kotlin' => [RbConfig.ruby, 'conformance/runners/kotlin/run.rb', '--installed'],
    'swift' => ['swift', 'run', '--skip-build', '--configuration', 'release', '--package-path', 'conformance/runners/otc-swift', 'Runner']
}.freeze
PUBLIC_COMMANDS = COMMANDS.merge('kotlin' => [RbConfig.ruby, 'conformance/runners/kotlin/run.rb'],
                                 'c' => ['c/build/otc_runner']).freeze
PUBLIC_REFUSAL_FIELDS = {'extremes_only' => {}, 'datum_unavailable' => {'missing' => 'msl_offset_m'}}.freeze
PUBLIC_RESULT_KEYS = %w[heights heights_at extremes currents current_events].to_h { |name| [name, 'prediction'] }
    .merge('datums' => 'datums', 'constituents' => 'constituents').freeze

def require_equal(want, got, where)
    path = difference_path(want, got, where)
    raise "#{path}: exact value/type differs" if path
end

def difference_path(want, got, path)
    case want
    when Hash
        return path unless got.is_a?(Hash) && want.keys.sort == got.keys.sort

        want.each do |key, value|
            difference = difference_path(value, got.fetch(key), "#{path}.#{key}")
            return difference if difference
        end
        nil
    when Array
        return path unless got.is_a?(Array) && want.length == got.length

        want.each_with_index do |value, index|
            difference = difference_path(value, got.fetch(index), "#{path}[#{index}]")
            return difference if difference
        end
        nil
    when Numeric
        path unless got.is_a?(Numeric) && got.finite? && want == got
    else
        path unless want.class == got.class && want == got
    end
end

def number?(value)
    value.is_a?(Numeric) && value.finite?
end

# Mechanically follows conformance/tools/run_vectors.py compare_prediction:
# exact metadata, keys, count and order; tolerance only for its named quantities.
def compare_prediction(want, got, op, tolerances)
    raise 'prediction keys differ' unless got.is_a?(Hash) && want.keys.sort == got.keys.sort
    require_equal(want.reject { |key, _| key == 'items' }, got.reject { |key, _| key == 'items' }, 'prediction metadata')
    items = got.fetch('items')
    expected = want.fetch('items')
    raise 'ordered item count differs' unless items.is_a?(Array) && items.length == expected.length
    expected.zip(items).each_with_index do |(a, b), index|
        raise "item #{index} keys differ" unless b.is_a?(Hash) && a.keys.sort == b.keys.sort
        a.each do |key, value|
            observed = b.fetch(key)
            where = "items[#{index}].#{key}"
            case key
            when 'time'
                if %w[extremes current_events].include?(op)
                    pattern = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/
                    raise "#{where}: invalid event time" unless value.is_a?(String) && observed.is_a?(String) && value.match?(pattern) && observed.match?(pattern)
                    raise "#{where}: paired event time differs" if (Time.iso8601(value) - Time.iso8601(observed)).abs > tolerances.fetch('time_s')
                else
                    require_equal(value, observed, where)
                end
            when 'direction_deg'
                if value.nil?
                    require_equal(nil, observed, where)
                else
                    raise "#{where}: invalid direction" unless number?(observed) && observed >= 0 && observed < 360
                    speed = a.fetch('speed_ms', a.fetch('velocity_ms', 0).abs)
                    if speed >= tolerances.fetch('direction_min_speed_ms') && ((observed - value + 180) % 360 - 180).abs > tolerances.fetch('direction_deg')
                        raise "#{where}: circular angle differs"
                    end
                end
            when 'height_m', 'velocity_major_ms', 'velocity_minor_ms', 'speed_ms', 'velocity_ms'
                tolerance = tolerances.fetch(key == 'height_m' ? 'height_m' : 'velocity_ms')
                raise "#{where}: numeric difference exceeds #{tolerance}" unless number?(observed) && (observed - value).abs <= tolerance
            else
                require_equal(value, observed, where)
            end
        end
    end
end

def compare_reply(row, want, got, tolerances)
    require_equal(want.keys.sort, got.keys.sort, row.fetch('id') + ' reply keys')
    require_equal(want.fetch('ok'), got.fetch('ok'), row.fetch('id') + ' ok')
    if row['expected_error']
        error = got.fetch('error')
        require_equal(want.fetch('error').keys.sort, error.keys.sort, 'error keys')
        require_equal(want.fetch('error').reject { |key, _| key == 'message' }, error.reject { |key, _| key == 'message' }, 'typed refusal')
        raise 'error message missing' unless error['message'].is_a?(String) && !error['message'].empty?
    elsif row.dig('request', 'op') && want.fetch('result').key?('prediction')
        require_equal(['prediction'], got.fetch('result').keys, 'result keys')
        compare_prediction(want.fetch('result').fetch('prediction'), got.fetch('result').fetch('prediction'), row.fetch('request').fetch('op'), tolerances)
    else
        require_equal(want, got, row.fetch('id'))
    end
end

def authenticate(cohort, native, directory = __dir__)
    raise 'expected test subset label' unless cohort.fetch('kind') == 'test_subset_not_whole_release'
    pins = cohort.fetch('slice').fetch('files')
    pins.each do |name, digest|
        path = File.join(directory, name)
        raise "#{name}: not a regular file" unless File.file?(path) && !File.symlink?(path)
        raise "#{name}: SHA-256 mismatch" unless Digest::SHA256.file(path).hexdigest == digest
    end
    sidecar = pins.map { |name, digest| "#{digest}  #{name}\n" }.join
    require_equal(sidecar, File.read(File.join(directory, 'OTC_20261011.sha256')), 'subset checksum sidecar')
    selected = cohort.fetch('slice').fetch('stations')
    slice = {}
    File.foreach(File.join(directory, 'OTC_20261011.jsonl')) do |line|
        id = JSON.parse(line).fetch('station_id')
        raise 'duplicate slice station' if slice.key?(id)
        slice[id] = {'sha256' => Digest::SHA256.hexdigest(line), 'bytes' => line.bytesize}
    end
    require_equal(selected, slice, 'complete raw station identities')
    raise 'expected a nonempty pinned station subset' if selected.empty?
    require_equal(selected.length, slice.length, 'pinned station count')
    return unless native

    source = cohort.fetch('source')
    raise 'full frozen native size mismatch' unless File.size(native) == source.fetch('bytes')
    raise 'full frozen native SHA-256 mismatch' unless Digest::SHA256.file(native).hexdigest == source.fetch('sha256')
    metadata = native.sub(/\.jsonl\z/, '.meta.json')
    raise 'full metadata SHA-256 mismatch' unless Digest::SHA256.file(metadata).hexdigest == source.fetch('metadata_sha256')
    raw = {}
    File.foreach(native) do |line|
        id = JSON.parse(line).fetch('station_id')
        next unless selected.key?(id)
        raise 'duplicate native station' if raw.key?(id)
        raw[id] = {'sha256' => Digest::SHA256.hexdigest(line), 'bytes' => line.bytesize}
    end
    require_equal(selected, raw, 'slice versus full native raw lines')
end

# The frozen replies predate profile metadata. Bind its exact values to the
# authenticated station records and these fixed explicit-set/offset calls.
def prediction_reference(cohort, directory = __dir__)
    return cohort.fetch('python_reference') if cohort['group'] == 'noaa_events'

    stations = File.foreach(File.join(directory, 'OTC_20261011.jsonl')).map { |line| JSON.parse(line) }.to_h { |row| [row.fetch('station_id'), row] }
    reference = JSON.parse(JSON.generate(cohort.fetch('python_reference')))
    cohort.fetch('requests').each do |row|
        prediction = reference.fetch(row.fetch('id')).dig('result', 'prediction')
        next unless prediction
        args = row.fetch('request').fetch('args')
        station = stations.fetch(args.fetch('station_id'))
        raise 'unexpected profile selection in frozen request' if args.key?('profile') || args.key?('offset_id') || station.key?('prediction_profiles')
        model_station = station
        if prediction.fetch('method') == 'offsets'
            raise 'unexpected set selection for frozen offsets' if args['set_id']
            reference_id = prediction.fetch('reference_station_id')
            offsets = [station['subordinate_offsets'], *(station['current_offsets'] || [])].compact
            raise 'frozen offsets reference differs' unless offsets.any? { |offset| offset['reference_station_id'] == reference_id }
            model_station = stations.fetch(reference_id)
            raise 'frozen reference selection differs' unless model_station['recommended_set_id'] == prediction.fetch('set_id')
        else
            raise 'frozen explicit set differs' unless args['set_id'] == prediction.fetch('set_id') && !args['set_id'].nil?
        end
        raise 'unexpected profile bindings in frozen model' if model_station.key?('prediction_profiles')
        models = model_station.fetch('constant_sets').select { |set| set['set_id'] == prediction.fetch('set_id') }
        raise 'frozen model source is ambiguous' unless models.length == 1 && models.first['source'].is_a?(String)
        prediction.merge!('requested_profile' => nil, 'resolved_profile' => nil, 'selection_status' => nil,
                          'selection_evidence' => nil, 'source' => models.first.fetch('source'))
    end
    reference
end

# Six datum cells independently bind source values/labels and actual height shifts.
def value_checks(cohort, replies, directory = __dir__, records = nil)
    records ||= File.foreach(File.join(directory, 'OTC_20261011.jsonl')).map { |line| JSON.parse(line) }.to_h { |station| [station.fetch('station_id'), station] }
    return routing_value_checks(cohort, replies, records) if cohort['group'] == 'noaa_events'

    rows = cohort.fetch('requests').to_h { |row| [row.fetch('id'), row] }
    %w[noaa ticon belfast].each do |label|
        args = rows.fetch(label + '-datums').fetch('request').fetch('args')
        station = records.fetch(args.fetch('station_id'))
        source = if args['set_id']
            station.fetch('constant_sets').find { |set| set['set_id'] == args['set_id'] }.fetch('datum')
        else
            station.fetch('subordinate_offsets').fetch('datum')
        end
        info = replies.fetch(label + '-datums').fetch('result').fetch('datums')
        %w[lat hat].each do |datum|
            level = info.fetch('levels').find { |entry| entry['key'] == datum }
            basis = source.fetch('basis').fetch(datum)
            require_equal(source.fetch('named').fetch(datum), level.fetch('value_m'), label + ' source value')
            %w[kind method source_name uncertainty_m uncertainty_basis].each { |key| require_equal(basis[key], level[key], label + ' source ' + key) }
            require_equal(basis['fallback'], level['fallback'], label + ' fallback warning')
            op = label == 'belfast' ? 'events' : 'heights'
            baseline = label == 'belfast' ? 'mllw' : 'mean_level'
            original = replies.fetch("#{label}-#{op}-#{baseline}").fetch('result').fetch('prediction')
            shifted = replies.fetch("#{label}-#{op}-#{datum}").fetch('result').fetch('prediction')
            mean = label == 'belfast' ? source.fetch('named').fetch('mllw') : source.fetch('msl_offset_m', 0.0)
            shift = mean - source.fetch('named').fetch(datum)
            raise 'empty datum value check' if original.fetch('items').empty?
            require_equal(original.fetch('items').length, shifted.fetch('items').length, 'datum item count')
            require_equal(datum, shifted.fetch('datum_name'), 'datum label')
            require_equal(basis.fetch('kind'), shifted.fetch('datum_kind'), 'datum kind')
            require_equal(basis['uncertainty_m'], shifted.fetch('datum_uncertainty_m'), 'datum uncertainty')
            original.fetch('items').zip(shifted.fetch('items')).each do |a, b|
                require_equal(a.fetch('time'), b.fetch('time'), 'datum pairing')
                raise 'datum source shift differs' if (b.fetch('height_m') - a.fetch('height_m') - shift).abs > cohort.fetch('tolerances').fetch('height_m')
            end
            puts "VALUE #{label}/#{datum}: source=#{level.fetch('value_m')}m kind=#{level.fetch('kind')} shift=#{shift}m; labels/warnings PASS"
        end
    end
    constituents = replies.fetch('fes-constituents').fetch('result').fetch('constituents')
    raise 'FES full34 constituents missing' unless constituents.length == 34 && %w[MSQM MTM].all? { |name| constituents.any? { |c| c['name'] == name } }
    prediction = replies.fetch('subordinate-events').fetch('result').fetch('prediction')
    {'bin_number' => 1, 'reference_bin' => 13, 'reference_station_id' => 'OTC-0cfcf1db', 'method' => 'offsets'}.each { |key, value| require_equal(value, prediction.fetch(key), 'subordinate ' + key) }
end

# Paired routing checks supplement the complete reference comparison.
def routing_value_checks(cohort, replies, records)
    cohort.fetch('cells').each do |cell|
        station_id = cell.fetch('station_id')
        calls = cell.fetch('calls').transform_values { |id| replies.fetch(id) }
        prediction = lambda { |key| calls.fetch(key).fetch('result').fetch('prediction') }
        events = prediction.call('default_events')
        explicit = prediction.call('explicit_noaa_events')
        chart = prediction.call('default_chart_events')
        require_equal(events.fetch('items'), explicit.fetch('items'), 'default versus explicit NOAA events')
        require_equal(chart.fetch('items'), explicit.fetch('items'), 'chart versus explicit NOAA events')
        %w[default_events default_chart_events explicit_noaa_events].each do |key|
            result = prediction.call(key)
            require_equal('noaa', result.fetch('source'), 'event source')
            require_equal('mllw', result.fetch('datum_name'), 'event datum')
            datum = records.fetch(station_id).fetch('subordinate_offsets').fetch('datum')
            require_equal(datum.fetch('basis').fetch('mllw').fetch('kind'), result.fetch('datum_kind'), 'source MLLW qualification')
        end
        %w[default_events default_chart_events].each do |key|
            result = prediction.call(key)
            require_equal(['observed-best', 'observed-best', 'unmeasured', nil],
                          result.values_at('requested_profile', 'resolved_profile', 'selection_status', 'selection_evidence'), 'default event profile metadata')
        end
        require_equal([nil, nil, nil, nil], explicit.values_at('requested_profile', 'resolved_profile', 'selection_status', 'selection_evidence'), 'explicit offset metadata')
        continuous = prediction.call('default_continuous_grid')
        fes = prediction.call('explicit_fes_continuous_grid')
        require_equal(continuous.fetch('items'), fes.fetch('items'), 'default versus explicit FES continuous')
        %w[default_continuous_at default_continuous_grid explicit_fes_continuous_grid explicit_fes_events explicit_official_profile_events explicit_observed_best_profile_events].each do |key|
            require_equal('fes2022', prediction.call(key).fetch('source'), 'model source')
        end
        require_equal('datum_unavailable', calls.fetch('default_chart_continuous_at').fetch('error').fetch('code'), 'unbound chart refusal')
        require_equal('extremes_only', calls.fetch('explicit_noaa_continuous_at').fetch('error').fetch('code'), 'offset curve refusal')
        puts "VALUE #{station_id}: NOAA events=#{events.fetch('items').length} first_height_m=#{events.fetch('items').first.fetch('height_m')} MLLW=#{events.fetch('datum_kind')}; FES continuous=#{continuous.fetch('items').length} first_height_m=#{continuous.fetch('items').first.fetch('height_m')}; paired values/profile/source/qualification/refusals PASS"
    end
end

def run_sdk(name, command, input, cohort, log_dir, reference, directory = __dir__, kotlin_sha256 = nil,
            release: '20261011', records: nil, references: {})
    replies = {}
    Dir.mktmpdir('otc-current-data-') do |cache|
        env = {'PYTHONDONTWRITEBYTECODE' => '1', 'OPENTIDECONSTANTS_OFFLINE' => '1', 'XDG_CACHE_HOME' => cache}
        Open3.popen3(env, *command, chdir: ROOT, pgroup: true) do |stdin, stdout, stderr, waiter|
            drainer = Thread.new { File.open(File.join(log_dir, name + '.stderr'), 'w') { |file| IO.copy_stream(stderr, file) } }
            begin
                read = lambda { Timeout.timeout(180) { JSON.parse(stdout.gets || raise('runner closed early')) } }
                hello = read.call.fetch('hello')
                if records && hello.fetch('runner') != name
                    raise "#{name}: expected runner identity #{name}, got #{hello.fetch('runner')}"
                end
                raise 'prediction feature absent' unless hello.fetch('features').include?('predict')
                require_equal(kotlin_sha256, hello.fetch('sdk_sha256'), 'installed Kotlin artifact') if name == 'kotlin'
                calls = [{'id' => 'open', 'request' => {'op' => 'open', 'args' => {'file' => input, 'mode' => 'stream'}}}] + cohort.fetch('requests') + [{'id' => 'close', 'request' => {'op' => 'close'}}]
                File.open(File.join(log_dir, name + '.jsonl'), 'w') do |log|
                    calls.each do |row|
                        stdin.puts(JSON.generate(row.fetch('request')))
                        stdin.flush
                        reply = read.call
                        log.puts(JSON.generate({'id' => row.fetch('id'), 'reply' => reply}))
                        log.flush
                        if row['expected_error']
                            raise "#{row['id']}: expected typed refusal" unless reply['ok'] == false && reply.dig('error', 'code') == row['expected_error']
                            if records
                                error = reply.fetch('error')
                                require_equal(%w[code fields message], error.keys.sort, row.fetch('id') + ' refusal keys')
                                require_equal(PUBLIC_REFUSAL_FIELDS.fetch(row.fetch('expected_error')), error.fetch('fields'), row.fetch('id') + ' refusal fields')
                                raise "#{row['id']}: missing refusal message" unless error['message'].is_a?(String) && !error['message'].empty?
                            end
                        else
                            raise "#{row['id']}: native operation failed: #{reply.dig('error', 'code')}" unless reply['ok'] == true
                            if records && !%w[open close].include?(row.fetch('id'))
                                key = PUBLIC_RESULT_KEYS.fetch(row.fetch('request').fetch('op'))
                                result = reply['result']
                                raise "#{row['id']}: expected a successful result object" unless result.is_a?(Hash)
                                require_equal([key], result.keys, row.fetch('id') + ' result keys')
                                validate_public_result(row.fetch('id'), key, result.fetch(key), references)
                            end
                            prediction = reply.dig('result', 'prediction')
                            raise "#{row['id']}: no prediction items" if prediction && prediction.fetch('items').empty?
                        end
                        if row['id'] == 'open'
                            require_equal(release, reply.fetch('result').fetch('datestamp'), 'opened release')
                            require_equal('file', reply.fetch('result').fetch('loaded_from'), 'opened source')
                        elsif row['id'] != 'close'
                            compare_reply(row, reference.fetch(row.fetch('id')), reply, cohort.fetch('tolerances')) if reference
                            replies[row.fetch('id')] = reply
                        end
                    end
                end
                stdin.close
                raise 'runner exit timeout' unless waiter.join(30)
                raise "runner #{name} exited unsuccessfully" unless waiter.value.success?
            ensure
                stdin.close unless stdin.closed?
                unless waiter.join(1)
                    Process.kill('KILL', -waiter.pid)
                    waiter.join
                end
                drainer.join
            end
        end
    end
    value_checks(cohort, replies, directory, records)
    puts "#{name}: #{replies.length}/#{cohort.fetch('requests').length} fixed requests PASS (zero skips)"
    replies
end

def validate_public_result(id, key, value, references)
    case key
    when 'prediction'
        items = value['items'] if value.is_a?(Hash)
        raise "#{id}: expected a nonempty prediction item array" unless items.is_a?(Array) && !items.empty?
        require_equal(references.fetch(id), value['reference_station_id'], id + ' native offset reference') if references.key?(id)
    when 'datums'
        raise "#{id}: expected datum information" unless value.is_a?(Hash) && !value.empty?
    when 'constituents'
        raise "#{id}: expected a nonempty constituent array" unless value.is_a?(Array) && !value.empty?
    end
end

def public_station_records(native, requests)
    requested = requests.map { |row| row.fetch('request').fetch('args').fetch('station_id') }.uniq.to_h { |id| [id, true] }
    records = {}
    ids = {}
    references = {}
    File.foreach(native) do |line|
        station = JSON.parse(line)
        id = station.fetch('station_id')
        raise 'duplicate public station ID' if ids.key?(id)

        ids[id] = true
        records[id] = station if requested.key?(id)
    end
    requests.each do |row|
        args = row.fetch('request').fetch('args')
        id = args.fetch('station_id')
        station = records.fetch(id)
        if args['set_id'] && station.fetch('constant_sets').none? { |set| set.fetch('set_id') == args['set_id'] }
            raise "#{row.fetch('id')}: selected set is absent from the verified public release"
        end
        next unless args['offset_id']

        offsets = [station['subordinate_offsets'], *station.fetch('subordinate_offset_alternatives', [])].compact
        offset = offsets.find { |candidate| ids[candidate.fetch('reference_station_id')] && "#{id}/subordinate-offsets/#{candidate.fetch('reference_station_id')}" == args['offset_id'] }
        unless offset
            raise "#{row.fetch('id')}: selected offset or reference is absent from the verified public release"
        end
        references[row.fetch('id')] = offset.fetch('reference_station_id') unless row.key?('expected_error')
    end
    [records, ids, references]
end

def public_subject
    subject, errors, status = Open3.capture3('git', 'rev-parse', 'HEAD', chdir: ROOT)
    raise "cannot bind public parity source: #{errors}" unless status.success?
    tracked, errors, status = Open3.capture3('git', 'status', '--porcelain=v1', '--untracked-files=no', chdir: ROOT)
    raise "cannot inspect public parity tracked source: #{errors}" unless status.success?

    # Generated SDK builds are not checkout source. Reject untracked code in the loaded source roots.
    paths = %w[conformance/current-data conformance/runners/python conformance/runners/ruby conformance/runners/node
               conformance/runners/c conformance/runners/kotlin/src conformance/runners/otc-swift/Sources
               python/src ruby/lib js/src c/src c/include kotlin/src swift/Sources]
    untracked, errors, status = Open3.capture3('git', 'ls-files', '--others', '--exclude-standard', '--', *paths, chdir: ROOT)
    raise "cannot inspect public parity untracked source: #{errors}" unless status.success?
    raise 'public parity requires a clean source checkout' unless tracked.empty? && untracked.empty?

    subject.strip
end

def public_run(options, cohort_path)
    subject = public_subject
    native = options.fetch(:native)
    raise 'public mode requires the verified dated JSONL path' unless File.basename(native) == PublicParity::NATIVE
    raise 'public mode does not accept frozen references, continuations or raw logs' if options[:capture] || options[:continuation] || options[:logs]
    config = PublicParity.cohort(cohort_path)
    raise 'public mode requires the checked-in cohort bytes' unless Digest::SHA256.file(cohort_path).hexdigest == Digest::SHA256.file(PublicParity::COHORT).hexdigest
    group = options.fetch(:group)
    cohort = config.fetch('groups').fetch(group).merge('tolerances' => config.fetch('tolerances'))
    cohort['group'] = 'noaa_events' if group == 'noaa-events'
    directory = File.dirname(native)
    PublicParity.verify(directory)
    records, station_ids, references = public_station_records(native, cohort.fetch('requests'))
    cohort.fetch('cells', []).each do |cell|
        calls = cell.fetch('calls')
        native_reference = references.fetch(calls.fetch('explicit_noaa_events'))
        %w[default_events default_chart_events].each { |name| references[calls.fetch(name)] = native_reference }
    end
    puts "BINDING: verified public release #{PublicParity::DATE} and #{records.size} requested station records PASS"

    selected = options.fetch(:sdks)
    raise 'public mode requires an explicit unique SDK selection' if selected.empty? || selected.uniq != selected

    policy = ENV.fetch('OTC_REQUIREMENT', 'local')
    binding = PublicParity.workflow_identity(subject, policy: policy)
    leg = ENV.fetch('GITHUB_JOB', 'local')
    if policy != 'local' && PublicParity::ROSTERS.fetch(leg) != selected
        raise 'public parity selected SDKs differ from the required leg'
    end
    kotlin_sha256 = Digest::SHA256.file(ENV.fetch('OTC_KOTLIN_SDK_JAR')).hexdigest if selected.include?('kotlin')
    result = Dir.mktmpdir('otc-public-parity-') do |logs|
        # Generate the oracle on this runner from the authenticated public data.
        reference = run_sdk('python', PUBLIC_COMMANDS.fetch('python'), native, cohort, logs, nil,
                            release: PublicParity::DATE, records: records, references: references)
        selected.to_h do |name|
            replies = name == 'python' ? reference : run_sdk(name, PUBLIC_COMMANDS.fetch(name), native, cohort, logs,
                reference, directory, kotlin_sha256, release: PublicParity::DATE, records: records, references: references)
            rows = replies.map do |id, reply|
                reference_id = reply.dig('result', 'prediction', 'reference_station_id')
                raise "#{id}: output reference is absent from the verified public release" if reference_id && !station_ids[reference_id]

                {'id' => id, 'status' => reply.fetch('ok') ? 'PASS' : reply.fetch('error').fetch('code')}
            end
            [name, rows]
        end
    end
    raise 'public parity source changed during the run' unless public_subject == subject
    report = PublicParity.receipt(binding, group, leg, result)
    File.write(options[:report], JSON.pretty_generate(report) + "\n") if options[:report]
    puts "GREEN: #{selected.join(', ')} passed all #{cohort.fetch('requests').length} public #{group} requests (zero skips)"
end

# Verify recorded outputs for the other SDKs, then run only Swift.
def retained_batch(cohort, directory)
    binding = cohort.fetch('retained_full_native')
    require_equal(cohort.fetch('source').fetch('sha256'), binding.fetch('source_sha256'), 'retained full source')
    require_equal(cohort.fetch('source').fetch('metadata_sha256'), binding.fetch('metadata_sha256'), 'retained metadata')
    require_equal(Digest::SHA256.hexdigest(JSON.generate(cohort.fetch('requests'))), binding.fetch('requests_sha256'), 'retained fixed requests')
    require_equal(Digest::SHA256.hexdigest(JSON.generate(cohort.fetch('python_reference'))), binding.fetch('reference_sha256'), 'retained Python reference')
    require_equal(cohort.fetch('sdk_base'), binding.fetch('sdk_base'), 'retained SDK source base')
    _, error, status = Open3.capture3('git', 'diff', '--quiet', binding.fetch('sdk_base'), '--', 'python', 'ruby', 'js', 'swift', 'conformance/runners', chdir: ROOT)
    raise "retained SDK source changed: #{error}" unless status.success?
    expected_ids = ['open'] + cohort.fetch('requests').map { |row| row.fetch('id') } + ['close']
    require_equal(%w[python ruby typescript], binding.fetch('outputs').keys, 'retained SDK legs')
    binding.fetch('outputs').each do |name, digest|
        path = File.join(directory, name + '.jsonl')
        raise 'retained output must be a regular file' unless File.file?(path) && !File.symlink?(path)
        require_equal(digest, Digest::SHA256.file(path).hexdigest, name + ' retained output bytes')
        records = File.foreach(path).map { |line| JSON.parse(line) }
        require_equal(expected_ids, records.map { |row| row.fetch('id') }, name + ' retained request order/count')
        records.each { |row| require_equal(%w[id reply], row.keys.sort, 'retained record keys') }
        opened = records.first.fetch('reply')
        require_equal(true, opened.fetch('ok'), name + ' retained open')
        require_equal('file', opened.fetch('result').fetch('loaded_from'), name + ' retained source')
        require_equal('20261011', opened.fetch('result').fetch('datestamp'), name + ' retained release')
        require_equal(true, records.last.fetch('reply').fetch('ok'), name + ' retained close')
        cohort.fetch('requests').zip(records[1...-1]).each do |row, record|
            want = cohort.fetch('python_reference').fetch(row.fetch('id'))
            require_equal(want, record.fetch('reply'), 'retained captured Python reply') if name == 'python'
            compare_reply(row, want, record.fetch('reply'), cohort.fetch('tolerances'))
        end
        value_checks(cohort, records[1...-1].to_h { |row| [row.fetch('id'), row.fetch('reply')] })
        puts "VERIFY #{name}: #{records.length - 2}/#{cohort.fetch('requests').length} recorded requests and output bindings PASS"
    end
end

options = {sdks: []}
OptionParser.new do |parser|
    parser.on('--cohort PATH') { |value| options[:cohort] = File.expand_path(value) }
    parser.on('--sdk NAME', PUBLIC_COMMANDS.keys) { |value| options[:sdks] << value }
    parser.on('--group NAME', PublicParity::GROUP_COUNTS.keys) { |value| options[:group] = value }
    parser.on('--native PATH') { |value| options[:native] = File.expand_path(value) }
    parser.on('--capture-reference') { options[:capture] = true }
    parser.on('--report PATH') { |value| options[:report] = value }
    parser.on('--logs PATH') { |value| options[:logs] = File.expand_path(value) }
    parser.on('--continue-swift PATH') { |value| options[:continuation] = File.expand_path(value) }
end.parse!
raise 'unexpected arguments' unless ARGV.empty?
raise 'reference capture requires full frozen native' if options[:capture] && !options[:native]
raise 'reference capture requires Python as the first selected SDK' if options[:capture] && !options[:sdks].empty? && options[:sdks].first != 'python'
raise 'Swift continuation requires native input and retained reference' if options[:continuation] && (!options[:native] || options[:capture])
cohort_path = options[:cohort] || COHORT_PATH
directory = File.dirname(cohort_path)
cohort = JSON.parse(File.read(cohort_path))
if cohort['kind'] == 'public_full_release'
    public_run(options, cohort_path)
    exit
end
raise '--group requires a public cohort descriptor' if options[:group]
raise 'C requires the public parity input' if options[:sdks].include?('c')
raise 'routing input group requires --cohort' if cohort['group'] == 'noaa_events' && !options[:cohort]
authenticate(cohort, options[:native], directory)
puts "BINDING: frozen source pins and #{cohort.fetch('slice').fetch('stations').length} complete test-subset station records PASS"
input = options[:native] || File.join(directory, 'OTC_20261011.jsonl')
reference = options[:capture] ? nil : prediction_reference(cohort, directory)
selected = options[:sdks].empty? ? COMMANDS.keys : options[:sdks].uniq
raise 'expected a nonempty SDK selection' if selected.empty?
commands = options[:continuation] ? COMMANDS.slice('swift') : COMMANDS.slice(*selected)
retained_batch(cohort, options[:continuation]) if options[:continuation]
kotlin_sha256 = nil
if commands.key?('kotlin')
    build = [File.join(ROOT, 'kotlin', 'gradlew'), '-p', File.join(ROOT, 'kotlin'), '--offline',
             '--dependency-verification', 'strict', '--no-daemon', '--max-workers=2', '--rerun-tasks',
             'publishAllPublicationsToTestRepository']
    gradle_env = ENV['OTC_GRADLE_JAVA_HOME'] ? {'JAVA_HOME' => ENV.fetch('OTC_GRADLE_JAVA_HOME')} : {}
    raise 'installed Kotlin artifact build failed' unless system(gradle_env, *build, chdir: ROOT, out: $stderr, err: $stderr)
    version = File.read(File.join(ROOT, 'VERSION')).strip
    jar = File.join(ROOT, 'kotlin', 'build', 'test-repository', 'org', 'opentideconstants', 'opentideconstants', version, "opentideconstants-#{version}.jar")
    kotlin_sha256 = Digest::SHA256.file(jar).hexdigest
end
Dir.mktmpdir('otc-current-logs-') do |temporary|
    logs = options[:logs] || temporary
    Dir.mkdir(logs) unless Dir.exist?(logs)
    commands.each do |name, command|
        replies = run_sdk(name, command, input, cohort, logs, reference, directory, kotlin_sha256)
        if name == 'python' && options[:capture]
            reference = replies
            cohort['python_reference'] = replies
            File.write(cohort_path, JSON.pretty_generate(cohort) + "\n")
        end
    end
end
source_commit, source_error, source_status = Open3.capture3('git', 'rev-parse', 'HEAD', chdir: ROOT)
raise "cannot bind current-data source: #{source_error}" unless source_status.success?
report = {'source_commit' => source_commit.strip, 'cohort_sha256' => Digest::SHA256.file(cohort_path).hexdigest, 'input_sha256' => Digest::SHA256.file(input).hexdigest, 'status' => 'PASS', 'sdk_count' => commands.length, 'sdks' => commands.keys, 'requests_per_sdk' => cohort.fetch('requests').length, 'skips' => 0, 'input' => options[:native] ? 'full_frozen_native' : 'test_subset', 'scientific_accuracy_claim' => false}
if kotlin_sha256
    tracked, error, status = Open3.capture3('git', 'status', '--porcelain', '--untracked-files=no', chdir: ROOT)
    raise "cannot inspect tracked source state: #{error}" unless status.success?
    untracked, error, status = Open3.capture3('git', 'ls-files', '--others', '--exclude-standard', '--', 'kotlin/src', 'kotlin/gradle', 'conformance/runners/kotlin/src', chdir: ROOT)
    raise "cannot inspect untracked source state: #{error}" unless status.success?
    report['source_dirty'] = !tracked.empty? || !untracked.empty?
    report['kotlin_sdk_sha256'] = kotlin_sha256
end
File.write(options[:report], JSON.pretty_generate(report) + "\n") if options[:report]
puts "GREEN: #{commands.length} SDKs (#{commands.keys.join(', ')}) agree with retained reference replies; fixed current-data binding PASS"
