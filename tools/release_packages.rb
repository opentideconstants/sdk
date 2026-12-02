#!/usr/bin/env ruby
# Release package manifest, byte verification, registry readback and the Maven Central bundle.
# Used by .github/workflows/release.yml. Every check fails loudly; nothing here holds a credential
# except maven-upload, which reads the Central Portal user token from the environment.
require 'base64'
require 'digest'
require 'fileutils'
require 'json'
require 'net/http'
require 'open3'
require 'securerandom'
require 'tmpdir'
require 'uri'

module ReleasePackages
    NAME = 'opentideconstants'.freeze
    MAVEN_GROUP_PATH = 'org/opentideconstants/opentideconstants'.freeze
    REGISTRIES = %w[npm pypi rubygems maven].freeze
    MANIFEST = 'release-manifest.json'.freeze
    SUMS = 'SHA256SUMS'.freeze
    VERSION_PATTERN = /\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\z/
    # Sonatype asks direct clients for a tool-specific User-Agent (central.sonatype.org/faq/429-tooling-provider/).
    USER_AGENT = 'opentideconstants-release (+https://github.com/opentideconstants/sdk)'.freeze

    # Maven Central answered 429 and no independent source settled the question: nothing may be concluded.
    class RateLimited < StandardError; end

    module_function

    def fail!(message)
        warn "::error::#{message}"
        exit 1
    end

    def check_version!(version)
        fail!("version #{version.inspect} is not MAJOR.MINOR.PATCH") unless version.match?(VERSION_PATTERN)
    end

    def package_files(dir)
        REGISTRIES.flat_map do |registry|
            Dir.glob(File.join(dir, registry, '*')).select { |path| File.file?(path) }.sort.map do |path|
                fail!("#{path}: symlinks are not release packages") if File.symlink?(path)
                path.delete_prefix("#{dir}/")
            end
        end
    end

    def expected_names(version)
        {
            'npm' => ["#{NAME}-#{version}.tgz"],
            'pypi' => ["#{NAME}-#{version}-py3-none-any.whl", "#{NAME}-#{version}.tar.gz"],
            'rubygems' => ["#{NAME}-#{version}.gem"],
            'maven' => %W[#{NAME}-#{version}.jar #{NAME}-#{version}-sources.jar #{NAME}-#{version}-javadoc.jar
                          #{NAME}-#{version}.pom #{NAME}-#{version}.module]
        }
    end

    def files_for(dir, version, registry)
        expected_names(version).fetch(registry).map { |name| File.join(dir, registry, name) }
    end

    # manifest DIR VERSION SUBJECT: record the exact bytes built from the gated commit.
    def manifest(dir, version, subject)
        check_version!(version)
        fail!("subject #{subject.inspect} is not a Git SHA") unless subject.match?(/\A[0-9a-f]{40}\z/)
        present = package_files(dir)
        wanted = expected_names(version).flat_map { |registry, names| names.map { |name| "#{registry}/#{name}" } }.sort
        fail!("built packages differ from the expected set\n  built: #{present.sort}\n  wanted: #{wanted}") unless present.sort == wanted
        files = present.to_h do |relative|
            path = File.join(dir, relative)
            [relative, { 'sha256' => Digest::SHA256.file(path).hexdigest, 'size' => File.size(path) }]
        end
        tree, _, status = Open3.capture3('git', 'rev-parse', "#{subject}^{tree}")
        fail!('cannot bind the source tree') unless status.success?
        document = { 'version' => version, 'subject' => subject, 'tree' => tree.strip, 'files' => files }
        File.write(File.join(dir, MANIFEST), JSON.pretty_generate(document) + "\n")
        File.write(File.join(dir, SUMS), files.map { |relative, entry| "#{entry.fetch('sha256')}  #{relative}\n" }.join)
        puts File.read(File.join(dir, SUMS))
    end

    # verify DIR VERSION SUBJECT: the downloaded files are exactly the manifest's bytes.
    def verify(dir, version, subject)
        check_version!(version)
        document = JSON.parse(File.read(File.join(dir, MANIFEST)))
        fail!("manifest version #{document['version'].inspect} differs from #{version}") unless document['version'] == version
        fail!("manifest subject #{document['subject'].inspect} differs from #{subject}") unless document['subject'] == subject
        recorded = document.fetch('files')
        present = package_files(dir)
        fail!("package set differs from the manifest: #{present.sort} vs #{recorded.keys.sort}") unless present.sort == recorded.keys.sort
        recorded.each do |relative, entry|
            actual = Digest::SHA256.file(File.join(dir, relative)).hexdigest
            fail!("SHA-256 mismatch for #{relative}: manifest #{entry.fetch('sha256')}, file #{actual}") unless actual == entry.fetch('sha256')
            puts "OK #{actual}  #{relative}"
        end
        sums = File.read(File.join(dir, SUMS)).lines.to_h { |line| line.chomp.split('  ', 2).reverse }
        fail!('SHA256SUMS disagrees with the manifest') unless sums == recorded.transform_values { |entry| entry.fetch('sha256') }
    end

    # Registries rate-limit shared CI addresses (Maven Central answers 429): retry 429 and 5xx with backoff,
    # waiting at least as long as Retry-After asks. With rate_limited_ok, a 429 that outlasts the retries
    # is returned to the caller instead of failing the run.
    def get(url, attempts: 8, rate_limited_ok: false)
        uri = URI(url)
        attempts.times do |attempt|
            response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 20, read_timeout: 60) do |http|
                request = Net::HTTP::Get.new(uri)
                request['User-Agent'] = USER_AGENT
                request['Cache-Control'] = 'no-cache'
                http.request(request)
            end
            return response unless response.code == '429' || response.code.start_with?('5')
            return response if rate_limited_ok && response.code == '429' && attempt == attempts - 1
            break if attempt == attempts - 1
            retry_after = (Integer(response['Retry-After'] || 0, exception: false) || 0).clamp(0, 300)
            delay = [retry_after, (5 * 2**attempt).clamp(1, 120)].max
            puts "GET #{url}: HTTP #{response.code}; retrying in #{delay}s"
            sleep delay
        end
        fail!("GET #{url}: still rate-limited or failing after #{attempts} attempts")
    end

    def get_json(url)
        response = get(url)
        return nil if response.code == '404'
        fail!("GET #{url}: HTTP #{response.code}") unless response.code == '200'
        JSON.parse(response.body)
    end

    # The Central search index (separate from the repo1 CDN that blocks CI IPs): true only when it lists no such version.
    # The index can trail a fresh publication; the Portal still refuses to publish an existing version again.
    def maven_search_lists_none?(version)
        group, artifact = MAVEN_GROUP_PATH.tr('/', '.').match(/\A(.+)\.([^.]+)\z/).captures
        query = URI.encode_www_form(q: "g:#{group} AND a:#{artifact} AND v:#{version}", core: 'gav', rows: 1, wt: 'json')
        document = get_json("https://central.sonatype.com/solrsearch/select?#{query}")
        document&.dig('response', 'numFound') == 0
    end

    # Returns nil when the version is absent; otherwise { local path => [expected, actual] } per file.
    def registry_state(dir, version, registry)
        paths = files_for(dir, version, registry)
        case registry
        when 'pypi'
            document = get_json("https://pypi.org/pypi/#{NAME}/#{version}/json")
            return nil unless document
            remote = document.fetch('urls').to_h { |entry| [entry.fetch('filename'), entry.fetch('digests').fetch('sha256')] }
            extra = remote.keys - paths.map { |path| File.basename(path) }
            fail!("PyPI #{version} carries files this release did not build: #{extra}") unless extra.empty?
            paths.to_h { |path| [path, [Digest::SHA256.file(path).hexdigest, remote[File.basename(path)]]] }
        when 'npm'
            document = get_json("https://registry.npmjs.org/#{NAME}/#{version}")
            return nil unless document
            path = paths.first
            bytes = File.binread(path)
            local = "sha512-#{Base64.strict_encode64(Digest::SHA512.digest(bytes))} sha1-#{Digest::SHA1.hexdigest(bytes)}"
            dist = document.fetch('dist')
            { path => [local, "#{dist['integrity']} sha1-#{dist['shasum']}"] }
        when 'rubygems'
            document = get_json("https://rubygems.org/api/v2/rubygems/#{NAME}/versions/#{version}.json")
            return nil unless document
            { paths.first => [Digest::SHA256.file(paths.first).hexdigest, document['sha']] }
        when 'maven'
            # Maven Central blocks some shared CI egress IPs outright: every path answers 429 ("Your ip has
            # exceeded rate limits") for longer than any retry, whatever the User-Agent or method. So retry
            # briefly, then let an independent source decide. A 429 alone never reads as "not published".
            # The block covers the whole IP, so the first file that stays 429 settles it for the rest.
            responses = {}
            paths.each do |path|
                responses[path] = get("https://repo1.maven.org/maven2/#{MAVEN_GROUP_PATH}/#{version}/#{File.basename(path)}", attempts: 4, rate_limited_ok: true)
                break if responses[path].code == '429'
            end
            if responses.values.any? { |response| response.code == '429' }
                if responses.values.none? { |response| response.code == '200' } && maven_search_lists_none?(version)
                    puts "::notice::Maven Central answers HTTP 429 to this runner; the Central search index lists no #{NAME} #{version}"
                    return nil
                end
                raise RateLimited, "Maven Central answers HTTP 429 to this runner and the search index does not confirm #{version} is absent"
            end
            states = responses.to_h do |path, response|
                remote = case response.code
                         when '200' then Digest::SHA256.hexdigest(response.body)
                         when '404' then nil
                         else fail!("Maven Central #{File.basename(path)}: HTTP #{response.code}")
                         end
                [path, [Digest::SHA256.file(path).hexdigest, remote]]
            end
            return nil if states.values.all? { |_, remote| remote.nil? }
            states
        else
            fail!("unknown registry #{registry.inspect}")
        end
    end

    def report(registry, states)
        states.each do |path, (local, remote)|
            mark = local == remote ? 'MATCH' : 'MISMATCH'
            puts "#{mark} #{registry} #{File.basename(path)}\n  local:  #{local}\n  remote: #{remote.inspect}"
        end
        states.values.all? { |local, remote| local == remote }
    end

    def output(key, value)
        return unless ENV['GITHUB_OUTPUT']
        File.open(ENV.fetch('GITHUB_OUTPUT'), 'a') { |file| file.puts("#{key}=#{value}") }
    end

    # probe REGISTRY DIR VERSION [--report-only]: is this version already published, with these bytes?
    # Sets the step output published=true|false. A published version with other bytes fails,
    # unless --report-only (dry run, where rebuilt bytes may legitimately differ).
    def probe(registry, dir, version, report_only)
        states = begin
            registry_state(dir, version, registry)
        rescue RateLimited => e
            fail!(e.message)
        end
        if states.nil?
            puts "#{registry}: #{NAME} #{version} is not published"
            output('published', 'false')
            return
        end
        report(registry, states)
        present = states.reject { |_, (_, remote)| remote.nil? }
        if present.any? { |_, (local, remote)| local != remote }
            message = "#{registry}: #{NAME} #{version} is already published with different bytes"
            report_only ? puts("::warning::#{message} (dry run: reported only)") : fail!(message)
        end
        complete = present.size == states.size
        output('published', complete.to_s)
        # A partial upload (a PyPI retry) publishes only the missing files; readback checks every file.
        puts(complete ? "#{registry}: #{version} is already published; a real run skips the upload" : "#{registry}: #{version} is partly published")
    end

    # readback REGISTRY DIR VERSION [MINUTES]: wait until the registry serves this version, then require equal bytes.
    def readback(registry, dir, version, minutes)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + minutes * 60
        loop do
            # Readback needs the bytes themselves: a rate-limited runner keeps waiting, and fails at the deadline.
            states = begin
                registry_state(dir, version, registry)
            rescue RateLimited => e
                puts e.message
                nil
            end
            complete = states && states.values.none? { |_, remote| remote.nil? }
            if complete
                fail!("#{registry}: published bytes differ from the release manifest") unless report(registry, states)
                return puts("#{registry}: readback verified")
            end
            fail!("#{registry}: #{version} not visible after #{minutes} minutes") if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            puts "#{registry}: waiting for #{version} to become visible"
            sleep 20
        end
    end

    # maven-bundle DIR VERSION OUT.zip [--sign]: a Central Portal bundle with md5/sha1 checksums,
    # and with detached signatures from the imported GPG key when --sign is given.
    def maven_bundle(dir, version, out, sign)
        Dir.mktmpdir do |stage|
            target = File.join(stage, MAVEN_GROUP_PATH, version)
            FileUtils.mkdir_p(target)
            files_for(dir, version, 'maven').each do |path|
                destination = File.join(target, File.basename(path))
                FileUtils.cp(path, destination)
                bytes = File.binread(destination)
                File.write("#{destination}.md5", Digest::MD5.hexdigest(bytes))
                File.write("#{destination}.sha1", Digest::SHA1.hexdigest(bytes))
                next unless sign
                command = %w[gpg --batch --yes --pinentry-mode loopback --passphrase-fd 0 --armor --detach-sign]
                command += ['--local-user', ENV['SIGNING_KEY_ID']] unless ENV.fetch('SIGNING_KEY_ID', '').empty?
                _, error, status = Open3.capture3(*command, '--output', "#{destination}.asc", destination,
                    stdin_data: ENV.fetch('SIGNING_KEY_PASSWORD', ''))
                fail!("gpg could not sign #{File.basename(destination)}: #{error}") unless status.success?
                _, error, status = Open3.capture3('gpg', '--batch', '--verify', "#{destination}.asc", destination)
                fail!("signature does not verify for #{File.basename(destination)}: #{error}") unless status.success?
            end
            FileUtils.rm_f(out)
            _, error, status = Open3.capture3('zip', '-X', '-r', File.expand_path(out), 'org', chdir: stage)
            fail!("zip failed: #{error}") unless status.success?
            listing, = Open3.capture3('unzip', '-Z1', File.expand_path(out))
            puts listing
        end
    end

    def portal(path, body: nil, content_type: nil)
        user = ENV.fetch('MAVEN_CENTRAL_USERNAME', '')
        password = ENV.fetch('MAVEN_CENTRAL_PASSWORD', '')
        fail!('MAVEN_CENTRAL_USERNAME and MAVEN_CENTRAL_PASSWORD are required') if user.empty? || password.empty?
        uri = URI("https://central.sonatype.com/api/v1/publisher/#{path}")
        Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 30, read_timeout: 300) do |http|
            request = Net::HTTP::Post.new(uri)
            request['Authorization'] = "Bearer #{Base64.strict_encode64("#{user}:#{password}")}"
            if body
                request['Content-Type'] = content_type
                request.body = body
            end
            http.request(request)
        end
    end

    # maven-upload ZIP VERSION PUBLISHING_TYPE: upload, then wait for PUBLISHED (AUTOMATIC) or VALIDATED (USER_MANAGED).
    def maven_upload(zip, version, publishing_type)
        fail!("publishing type #{publishing_type.inspect}") unless %w[AUTOMATIC USER_MANAGED].include?(publishing_type)
        boundary = "otc-#{SecureRandom.hex(16)}"
        body = +"--#{boundary}\r\nContent-Disposition: form-data; name=\"bundle\"; filename=\"#{File.basename(zip)}\"\r\n" \
                "Content-Type: application/octet-stream\r\n\r\n"
        body << File.binread(zip) << "\r\n--#{boundary}--\r\n"
        name = URI.encode_www_form_component("org.opentideconstants:opentideconstants:#{version}")
        response = portal("upload?publishingType=#{publishing_type}&name=#{name}", body: body,
            content_type: "multipart/form-data; boundary=#{boundary}")
        fail!("Central Portal upload: HTTP #{response.code}: #{response.body}") unless response.code.start_with?('2')
        deployment = response.body.strip
        puts "Central Portal deployment #{deployment} (#{publishing_type})"
        output('deployment', deployment)
        goal = publishing_type == 'AUTOMATIC' ? 'PUBLISHED' : 'VALIDATED'
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 60 * 60
        loop do
            response = portal("status?id=#{URI.encode_www_form_component(deployment)}")
            fail!("Central Portal status: HTTP #{response.code}: #{response.body}") unless response.code == '200'
            status = JSON.parse(response.body)
            state = status.fetch('deploymentState')
            puts "deployment #{deployment}: #{state}"
            fail!("Central Portal deployment failed: #{JSON.generate(status['errors'])}") if state == 'FAILED'
            return if state == goal
            fail!("deployment #{deployment} still #{state} after 60 minutes") if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            sleep 20
        end
    end

    def main(argv)
        command = argv.shift
        report_only = argv.delete('--report-only')
        sign = argv.delete('--sign')
        case command
        when 'manifest' then manifest(*argv.first(3))
        when 'verify' then verify(*argv.first(3))
        when 'probe' then probe(argv[0], argv[1], argv[2], report_only)
        when 'readback' then readback(argv[0], argv[1], argv[2], Integer(argv[3] || '15'))
        when 'maven-bundle' then maven_bundle(argv[0], argv[1], argv[2], sign)
        when 'maven-upload' then maven_upload(argv[0], argv[1], argv[2])
        else fail!("usage: #{$PROGRAM_NAME} manifest|verify|probe|readback|maven-bundle|maven-upload ...")
        end
    end
end

ReleasePackages.main(ARGV.dup) if $PROGRAM_NAME == __FILE__
