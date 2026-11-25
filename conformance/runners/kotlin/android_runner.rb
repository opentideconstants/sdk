require 'digest'
require 'fileutils'
require 'find'
require 'json'
require 'open3'
require 'securerandom'
require 'shellwords'
require 'tempfile'
require 'tmpdir'
require 'uri'

$stdout.sync = true

root = File.expand_path('../../..', __dir__)
project = File.join(root, 'kotlin')
sdk_root = ENV.fetch('ANDROID_HOME')
serial = ENV.fetch('ANDROID_SERIAL', 'emulator-5554')
abort 'invalid Android serial' unless serial.match?(/\A[A-Za-z0-9._:-]+\z/)
adb = File.join(sdk_root, 'platform-tools/adb')
d8 = File.join(sdk_root, 'build-tools/36.0.0/d8')
android_jar = File.join(sdk_root, 'platforms/android-26/android.jar')
version = File.read(File.join(root, 'VERSION')).strip
sdk = File.join(project, "build/test-repository/org/opentideconstants/opentideconstants/#{version}/opentideconstants-#{version}.jar")
tool_jar = File.join(__dir__, 'build/tooling/libs/kotlin-conformance.jar')
gradle = [File.join(project, 'gradlew'), '-p', project, '--offline', '--dependency-verification', 'strict', '--no-daemon', '--max-workers=2', '--console=plain']

def run!(*command)
    abort "command failed: #{command.first}" unless system(*command, in: File::NULL, out: $stderr, err: $stderr)
end

def owned_case_cache?(path)
    home = ENV['HOME']
    return false unless home && File.basename(home) == 'home' && File.basename(path) == 'cache'
    root = File.realpath(File.dirname(home))
    return false unless File.basename(root).match?(/\Aotc-conf-[A-Za-z0-9_]+\z/)
    stat = File.stat(root)
    stat.uid == Process.uid && (stat.mode & 0o077).zero? && File.realpath(home) == File.join(root, 'home') && File.realpath(File.dirname(path)) == root
rescue SystemCallError
    false
end

def cache_snapshot(root)
    result = {}
    return result unless File.exist?(root)
    abort 'cache path is a symlink' if File.symlink?(root)
    Find.find(root) do |path|
        next if path == root
        abort 'symlink in Android cache' if File.symlink?(path)
        relative = path.delete_prefix("#{root}/")
        result[relative] = File.directory?(path) ? [:directory] : [:file, Digest::SHA256.file(path).hexdigest]
    end
    result
end

def export_cache!(adb, serial, state)
    host = state.fetch(:host)
    Dir.mktmpdir('otc-android-cache-') do |staging|
        run!(adb, '-s', serial, 'pull', "#{state.fetch(:device)}/.", staging)
        before = state.fetch(:baseline)
        after = cache_snapshot(staging)
        current = cache_snapshot(host)
        changed = (before.keys | after.keys).select { |path| before[path] != after[path] }
        changed.each do |path|
            abort 'cache changed on host during Android operation' unless current[path] == before[path]
        end
        FileUtils.mkdir_p(host)
        changed.select { |path| before[path] && !after[path] }.sort_by { |path| -path.count('/') }.each do |path|
            target = File.join(host, path)
            if before[path].first == :directory
                begin
                    Dir.rmdir(target)
                rescue Errno::ENOTEMPTY
                    # Preserve files created independently on the host.
                end
            else
                File.unlink(target)
            end
        end
        changed.select { |path| after[path]&.first == :directory }.sort_by { |path| path.count('/') }.each do |path|
            FileUtils.mkdir_p(File.join(host, path))
        end
        changed.select { |path| after[path]&.first == :file }.each do |path|
            target = File.join(host, path)
            FileUtils.mkdir_p(File.dirname(target))
            Tempfile.create('.otc-cache-', File.dirname(target)) do |file|
                IO.copy_stream(File.join(staging, path), file)
                file.close
                File.rename(file.path, target)
            end
        end
        state[:baseline] = after
    end
end

Dir.chdir(root) do
    run!(*gradle, 'publishAllPublicationsToTestRepository')
    run!(*gradle, '-PotcInstalledRunner=true', ':kotlin-conformance:jar', ':kotlin-conformance:writeInstalledRunnerClasspath')
    hash = Digest::SHA256.file(sdk).hexdigest
    paths = File.read(File.join(project, 'build/installed-runner-classpath.txt')).split(File::PATH_SEPARATOR).select { |path| File.file?(path) }
    jars = ([sdk, tool_jar] + paths).uniq
    Dir.mktmpdir('otc-art-runner-') do |dir|
        dex = File.join(dir, 'runner.jar')
        run!(d8, '--min-api', '26', '--lib', android_jar, '--output', dex, *jars)
        resources = File.join(dir, 'resources')
        FileUtils.mkdir_p(resources)
        run!('/usr/bin/unzip', '-q', sdk, 'org/opentideconstants/*.json', '-d', resources)
        run!(File.join(ENV.fetch('JAVA_HOME'), 'bin/jar'), 'uf', dex, '-C', resources, 'org')
        remote = "/data/local/tmp/otc-sdk-run-#{SecureRandom.hex(12)}"
        run!(adb, '-s', serial, 'shell', 'mkdir', remote)
        owned_reverses = []
        begin
            run!(adb, '-s', serial, 'shell', 'mkdir', "#{remote}/cache", "#{remote}/tmp")
            run!(adb, '-s', serial, 'push', dex, "#{remote}/runner.jar")
            run!(adb, '-s', serial, 'push', sdk, "#{remote}/sdk.jar")
            boot_vars = %w[BOOTCLASSPATH DEX2OATBOOTCLASSPATH ANDROID_ROOT ANDROID_DATA ANDROID_ART_ROOT ANDROID_I18N_ROOT ANDROID_TZDATA_ROOT ANDROID_RUNTIME_ROOT].filter_map do |name|
                value, status = Open3.capture2(adb, '-s', serial, 'shell', 'printenv', name)
                "#{name}=#{value.strip}" if status.success? && !value.strip.empty?
            end
            vars = boot_vars + ["PATH=/system/bin", "HOME=#{remote}", "XDG_CACHE_HOME=#{remote}/cache", "TMPDIR=#{remote}/tmp", "CLASSPATH=#{remote}/runner.jar", "OTC_ANDROID_SDK_JAR=#{remote}/sdk.jar", "OTC_SDK_SHA256=#{hash}", "OTC_SDK_VERSION=#{version}"]
            command = ['env', '-i', *vars, 'app_process', "-Djava.io.tmpdir=#{remote}/tmp", '/system/bin', 'org.opentideconstants.conformance.RunnerKt'].shelljoin
            Open3.popen3(adb, '-s', serial, 'shell', command) do |input, output, errors, child|
                pending = Queue.new
                seeded_caches = {}
                active_cache = nil
                output_thread = Thread.new do
                    hello = output.gets
                    $stdout.write(hello) if hello
                    output.each_line do |line|
                        transfer = pending.pop
                        if transfer
                            response = JSON.parse(line)
                            if response['ok']
                                if transfer.fetch(:type) == :cache
                                    export_cache!(adb, serial, transfer)
                                else
                                    FileUtils.mkdir_p(transfer.fetch(:host))
                                    response.fetch('result').fetch('paths').each do |name|
                                        abort 'unsupported downloaded filename' unless name.is_a?(String) && name.match?(/\A[A-Za-z0-9._-]+\z/) && !%w[. ..].include?(name)
                                        run!(adb, '-s', serial, 'pull', "#{transfer.fetch(:device)}/#{name}", File.join(transfer.fetch(:host), name))
                                    end
                                end
                            end
                        end
                        $stdout.write(line)
                    end
                end
                error_thread = Thread.new { IO.copy_stream(errors, $stderr) }
                count = 0
                STDIN.each_line do |line|
                    request = JSON.parse(line)
                    base_url = request.dig('args', 'base_url')
                    host_cache = request.dig('args', 'cache_dir')
                    transfer = nil
                    active_cache = nil if request['op'] == 'open'
                    if request['op'] == 'open' && host_cache.is_a?(String)
                        device_cache = "#{remote}/cache-#{Digest::SHA256.hexdigest(host_cache)}"
                        unless seeded_caches[device_cache]
                            abort 'cache path is a symlink' if File.symlink?(host_cache)
                            owned = owned_case_cache?(host_cache)
                            baseline = owned ? cache_snapshot(host_cache) : {}
                            run!(adb, '-s', serial, 'shell', 'mkdir', '-p', device_cache)
                            run!(adb, '-s', serial, 'push', "#{host_cache}/.", device_cache) if owned && File.directory?(host_cache)
                            seeded_caches[device_cache] = { type: :cache, host: host_cache, device: device_cache, baseline: baseline, owned: owned }
                        end
                        request['args']['cache_dir'] = device_cache
                        active_cache = seeded_caches.fetch(device_cache)
                        active_cache[:auto_update] = request['args']['auto_update'] == true
                        transfer = active_cache if active_cache.fetch(:owned)
                    end
                    if active_cache && active_cache.fetch(:owned) && (%w[update prune].include?(request['op']) || (active_cache[:auto_update] && !%w[open download].include?(request['op'])))
                        transfer = active_cache
                    end
                    if request['op'] == 'open' && base_url.is_a?(String)
                        request['args']['cache_dir'] ||= "#{remote}/cache"
                        begin
                            uri = URI.parse(base_url)
                            if %w[http https].include?(uri.scheme) && %w[127.0.0.1 localhost].include?(uri.host)
                                endpoint = "tcp:#{uri.port}"
                                mappings, status = Open3.capture2(adb, '-s', serial, 'reverse', '--list')
                                abort 'cannot inspect Android reverse mappings' unless status.success?
                                mapping = mappings.lines.map(&:split).find { |row| row[-2] == endpoint }
                                abort "Android reverse mapping already in use: #{endpoint}" if mapping && mapping[-1] != endpoint
                                unless mapping
                                    run!(adb, '-s', serial, 'reverse', endpoint, endpoint)
                                    owned_reverses << endpoint
                                end
                            end
                        rescue URI::InvalidURIError
                            # Let the SDK report invalid URLs.
                        end
                    end
                    destination = request.dig('args', 'to')
                    if request['op'] == 'download' && destination.is_a?(String)
                        device = "#{remote}/download-#{Digest::SHA256.hexdigest(destination)}"
                        run!(adb, '-s', serial, 'shell', 'rm', '-rf', device)
                        if File.directory?(destination)
                            run!(adb, '-s', serial, 'shell', 'mkdir', '-p', device)
                            run!(adb, '-s', serial, 'push', "#{destination}/.", device)
                        elsif File.exist?(destination)
                            run!(adb, '-s', serial, 'push', destination, device)
                        end
                        request['args']['to'] = device
                        transfer = { type: :download, host: destination, device: device }
                    end
                    file = request.dig('args', 'file')
                    if request['op'] == 'open' && file.is_a?(String) && File.file?(file)
                        count += 1
                        name = File.basename(file)
                        abort 'unsupported fixture filename' unless name.match?(/\A[A-Za-z0-9._-]+\z/)
                        directory = "#{remote}/fixture-#{count}"
                        run!(adb, '-s', serial, 'shell', 'mkdir', '-p', directory)
                        target = "#{directory}/#{name}"
                        run!(adb, '-s', serial, 'push', file, target)
                        stem = name.sub(/\.jsonl(?:\.gz)?\z/, '').sub(/\.json(?:\.gz)?\z/, '')
                        ["#{stem}.meta.json", "#{stem}.sha256", "#{name}.gzi"].each do |sidecar|
                            source = File.join(File.dirname(file), sidecar)
                            run!(adb, '-s', serial, 'push', source, "#{directory}/#{sidecar}") if File.file?(source)
                        end
                        request['args']['file'] = target
                    end
                    pending << transfer
                    input.puts(JSON.generate(request))
                    input.flush
                end
                input.close
                output_thread.value
                error_thread.value
                abort 'Android runner failed' unless child.value.success?
            end
        ensure
            owned_reverses.each { |endpoint| system(adb, '-s', serial, 'reverse', '--remove', endpoint, out: File::NULL, err: File::NULL) }
            system(adb, '-s', serial, 'shell', 'rm', '-rf', remote, out: File::NULL, err: File::NULL)
        end
    end
end
