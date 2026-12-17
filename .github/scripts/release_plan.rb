# frozen_string_literal: true

# Decides whether an automatic SDK release is due, and which version it gets.
# prepare-release.yml runs it on its weekly schedule and on a dispatch with no version.
#
# A release is due when shipped package code, or a runtime dependency declaration, has
# changed since the last release tag (the highest vMAJOR.MINOR.PATCH tag that HEAD contains).
# Tests, documentation, CI and conformance files do not ship, so they do not start a release.
#
# Version rule: the next patch version of the last tag. Only two things can ask for more:
# the dispatch input (--bump minor|major), or a trailer line "Release-Bump: minor|major" in a
# commit since the tag that GitHub reports as verified and whose author and committer are
# both code owners in .github/CODEOWNERS as of the last release tag. Merge commits never
# count: their message carries a pull request title that anyone can write. Every other
# trailer is ignored, and logged.
# The highest accepted request wins. If VERSION is already above the last tag (a release
# commit merged, but not yet released), that version is released as it is, with no bump.
#
# Usage:
#   ruby .github/scripts/release_plan.rb plan [--force] [--bump patch|minor|major]
#       Writes action, last_tag, current and version to GITHUB_OUTPUT when it is set.
#       action is none, release (VERSION is already ahead) or bump.
#       --force plans a bump even when nothing shipped changed (dry runs only).
#       Trailers are checked with `gh api` against GITHUB_REPOSITORY.
#   ruby .github/scripts/release_plan.rb changes TAG HEAD
#       Prints the shipped changes between TAG and HEAD as a Markdown list.
#   ruby .github/scripts/release_plan.rb bump OLD NEW
#       Rewrites every version declaration from OLD to NEW and adds the changelog entries.
#       Prints the changed files, one per line.
require 'json'
require 'open3'

module ReleasePlan
    SEMVER = /\A(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z/
    LEVELS = %w[patch minor major].freeze
    TRAILER = /^Release-Bump:[ \t]*(patch|minor|major)[ \t]*$/i

    # Paths whose bytes reach users through a package or the Swift tag.
    SHIPPED_PREFIXES = %w[
        python/src/ ruby/lib/ ruby/sig/ js/src/ js/bin/ kotlin/src/main/ swift/Sources/
        c/src/ c/include/ c/vendor/
    ].freeze
    SHIPPED_FILES = %w[
        VERSION Package.swift Package.resolved
        python/setup.py python/MANIFEST.in python/supported-formats.json
        ruby/supported-formats.json
        js/supported-formats.json
        kotlin/settings.gradle.kts kotlin/gradle.properties
        c/CMakeLists.txt c/opentideconstants.pc.in c/opentideconstantsConfig.cmake.in c/supported-formats.json
    ].freeze
    # Package manifests that also declare development dependencies. Each counts as shipped only
    # when its runtime part changes; the lambda reduces the file text to that part.
    PACKAGE_JSON = 'js/package.json'
    PACKAGE_JSON_NON_RUNTIME = %w[devDependencies scripts].freeze
    MANIFESTS = {
        # npm installs none of devDependencies or scripts for a user.
        PACKAGE_JSON => ->(text) { JSON.parse(text).reject { |key, _| PACKAGE_JSON_NON_RUNTIME.include?(key) } },
        # pip installs [project] dependencies, extras and requires-python; nothing else in the
        # file is a dependency of the installed package.
        'python/pyproject.toml' => ->(text) { ReleasePlan.pyproject_runtime(text) },
        # gem install never installs development dependencies.
        'ruby/opentideconstants.gemspec' => ->(text) { text.lines.grep_v(/\badd_development_dependency\b/).join },
        # Test configurations (testImplementation, testRuntimeOnly, ...) are not in the POM.
        'kotlin/build.gradle.kts' => ->(text) { text.lines.grep_v(/^\s*(?:test|androidTest)[A-Za-z]*\s*\(/).join }
    }.freeze
    CODEOWNERS = '.github/CODEOWNERS'

    # Every file that declares the SDK version, from the 0.1.2 release commit (61a6dfd).
    # Each must hold the old version before a bump, and none may hold it after.
    VERSION_FILES = %w[
        VERSION Package.swift README.md
        c/include/opentideconstants.h c/supported-formats.json
        conformance/README.md conformance/runners/otc-swift/Sources/Runner/main.swift conformance/tests/test_group_j.py
        js/README.md js/RELEASE.md js/package-lock.json js/package.json js/src/constants.ts js/supported-formats.json
        kotlin/README.md
        kotlin/src/main/kotlin/org/opentideconstants/Cache.kt kotlin/src/main/kotlin/org/opentideconstants/Http.kt
        kotlin/src/main/kotlin/org/opentideconstants/Index.kt kotlin/src/main/kotlin/org/opentideconstants/OpenTideConstants.kt
        kotlin/src/main/resources/org/opentideconstants/supported-formats.json
        python/README.md python/src/opentideconstants/_client.py python/supported-formats.json
        ruby/README.md ruby/lib/opentideconstants/version.rb ruby/supported-formats.json
        swift/README.md swift/Sources/OpenTideConstants/Cache.swift swift/Sources/OpenTideConstants/Client.swift
        swift/Sources/OpenTideConstants/HTTP.swift swift/Sources/OpenTideConstants/Reader.swift
        swift/Sources/OpenTideConstants/Resources/supported-formats.json
    ].freeze
    CHANGELOGS = %w[python/CHANGELOG.md js/CHANGELOG.md ruby/CHANGELOG.md].freeze
    HEADER = 'c/include/opentideconstants.h'

    class Error < StandardError; end

    module_function

    def git(root, *args)
        output, error, status = Open3.capture3('git', '-C', root, *args)
        raise Error, "git #{args.join(' ')} failed: #{error.strip}" unless status.success?
        output
    end

    def parse(version)
        match = SEMVER.match(version.to_s)
        raise Error, "'#{version}' is not MAJOR.MINOR.PATCH" unless match
        match.captures.map { |part| Integer(part, 10) }
    end

    def last_tag(root, head)
        tags = git(root, 'tag', '--merged', head, '--list', 'v*').split("\n").map(&:strip)
        tags = tags.select { |tag| SEMVER.match?(tag.delete_prefix('v')) }
        raise Error, "no vMAJOR.MINOR.PATCH tag is reachable from #{head}" if tags.empty?
        tags.max_by { |tag| parse(tag.delete_prefix('v')) }
    end

    def shipped?(path)
        SHIPPED_FILES.include?(path) || SHIPPED_PREFIXES.any? { |prefix| path.start_with?(prefix) }
    end

    # The value of KEY in a TOML table body: a string, or an array that may span lines.
    # Brackets inside quoted strings (extras such as "pkg[x]") do not end an array.
    def toml_value(body, key)
        start = body =~ /^#{Regexp.escape(key)}\s*=\s*/
        return nil unless start
        rest = body[(start + Regexp.last_match(0).length)..]
        return rest.lines.first.strip unless rest.start_with?('[')
        depth = 0
        quote = nil
        rest.each_char.with_index do |char, index|
            if quote
                quote = nil if char == quote
            elsif char == '"' || char == "'"
                quote = char
            elsif char == '['
                depth += 1
            elsif char == ']'
                depth -= 1
                return rest[0..index].gsub(/\s+/, '') if depth.zero?
            end
        end
        raise Error, "unterminated TOML array for #{key}"
    end

    def toml_tables(text)
        tables = Hash.new { |hash, key| hash[key] = +'' }
        name = ''
        text.each_line do |line|
            if (header = line[/^\s*\[([^\[\]]+)\]\s*(?:#.*)?$/, 1])
                name = header.strip
            else
                tables[name] << line unless line.strip.start_with?('#')
            end
        end
        tables
    end

    def pyproject_runtime(text)
        tables = toml_tables(text)
        project = tables['project']
        {'dependencies' => toml_value(project, 'dependencies'), 'requires-python' => toml_value(project, 'requires-python'),
         'optional-dependencies' => tables['project.optional-dependencies'].lines.map { |line| line.gsub(/\s+/, '') }.reject(&:empty?)}
    end

    def runtime_part(root, path, revision)
        output, _, status = Open3.capture3('git', '-C', root, 'show', "#{revision}:#{path}")
        status.success? ? MANIFESTS.fetch(path).call(output) : nil
    end

    def shipped_paths(root, base, head, paths)
        changed = paths.select { |path| shipped?(path) }
        changed += paths.select { |path| MANIFESTS.key?(path) && runtime_part(root, path, base) != runtime_part(root, path, head) }
        changed.sort
    end

    # Shipped paths that differ between the tag and head.
    def shipped_changes(root, tag, head)
        paths = git(root, 'diff', '--name-only', '--no-renames', '-z', tag, head, '--').split("\0")
        shipped_paths(root, tag, head, paths)
    end

    # The code owners as of the last release tag: a change since the tag cannot name its own
    # author an owner. A tag without the file has no owners, so no trailer counts.
    def code_owners(root, tag)
        output, _, status = Open3.capture3('git', '-C', root, 'show', "#{tag}:#{CODEOWNERS}")
        return [] unless status.success?
        output.lines.reject { |line| line.strip.start_with?('#') }
            .flat_map { |line| line.scan(%r{(?<![\w/])@([A-Za-z0-9-]+)(?![\w/])}).flatten }.uniq
    end

    # GitHub's view of a commit: [verified, author login, committer login].
    def github_commit(sha)
        output, error, status = Open3.capture3('gh', 'api', "repos/#{ENV.fetch('GITHUB_REPOSITORY')}/commits/#{sha}")
        raise Error, "cannot read commit #{sha}: #{error.strip}" unless status.success?
        data = JSON.parse(output)
        [data.dig('commit', 'verification', 'verified') == true, data.dig('author', 'login'), data.dig('committer', 'login')]
    end

    # Returns [level, notes]. requested is the dispatch input; trailers count only from
    # verified, non-merge commits whose author and committer are code owners.
    def bump_level(root, tag, head, requested: 'patch', owners: code_owners(root, tag), lookup: method(:github_commit))
        raise Error, "unknown bump level '#{requested}'" unless LEVELS.include?(requested)
        levels = [requested]
        notes = []
        log = git(root, 'log', '--format=%H%x00%P%x00%B%x1e', "#{tag}..#{head}")
        log.split("\x1e").map(&:strip).reject(&:empty?).each do |entry|
            sha, parents, body = entry.split("\0", 3)
            requests = body.to_s.scan(TRAILER).flatten.map(&:downcase)
            next if requests.empty?
            short = sha[0, 12]
            if parents.split.length > 1
                notes << "ignored Release-Bump in merge commit #{short}: a merge message carries a pull request title"
                next
            end
            verified, author, committer = lookup.call(sha)
            unless verified && owners.include?(author) && owners.include?(committer)
                notes << "ignored Release-Bump in #{short}: verified=#{verified} author=#{author.inspect} committer=#{committer.inspect}; " \
                         "only verified commits by code owners (#{owners.join(', ')}) count"
                next
            end
            notes << "accepted Release-Bump: #{requests.join(', ')} from #{short} (#{author})"
            levels.concat(requests)
        end
        [levels.max_by { |level| LEVELS.index(level) }, notes]
    end

    def next_version(version, level)
        major, minor, patch = parse(version)
        case level
        when 'major' then "#{major + 1}.0.0"
        when 'minor' then "#{major}.#{minor + 1}.0"
        when 'patch' then "#{major}.#{minor}.#{patch + 1}"
        else raise Error, "unknown bump level '#{level}'"
        end
    end

    def plan(root, head: 'HEAD', force: false, requested: 'patch', lookup: method(:github_commit))
        tag = last_tag(root, head)
        released = tag.delete_prefix('v')
        current = git(root, 'show', "#{head}:VERSION").strip
        order = parse(current) <=> parse(released)
        raise Error, "VERSION #{current} is below the last tag #{tag}" if order.negative?
        changes = shipped_changes(root, tag, head)
        result = {'last_tag' => tag, 'current' => current, 'changes' => changes}
        if order.positive?
            return result.merge('action' => 'release', 'version' => current, 'level' => 'none')
        end
        return result.merge('action' => 'none', 'version' => '', 'level' => 'none') if changes.empty? && !force
        level, notes = bump_level(root, tag, head, requested: requested, lookup: lookup)
        result.merge('action' => 'bump', 'version' => next_version(current, level), 'level' => level, 'bump_notes' => notes)
    end

    # The first line of each first-parent commit since the tag that changed a shipped path.
    # A pull request merge commit gives its pull request title, with its number.
    def changelog_lines(root, tag, head)
        commits = git(root, 'rev-list', '--first-parent', '--reverse', "#{tag}..#{head}").split("\n")
        commits.filter_map do |commit|
            parents = git(root, 'rev-list', '--parents', '-n', '1', commit).split.drop(1)
            base = parents.first || tag
            paths = git(root, 'diff', '--name-only', '--no-renames', '-z', base, commit, '--').split("\0")
            next if shipped_paths(root, base, commit, paths).empty?
            subject, body = git(root, 'log', '-1', '--format=%s%x00%b', commit).split("\0", 2)
            pull = subject[/\AMerge pull request #(\d+) /, 1]
            title = pull ? body.to_s.lines.map(&:strip).find { |line| !line.empty? } || subject : subject
            pull ? "- #{escape_markdown(title)} (##{pull})" : "- #{escape_markdown(title)}"
        end
    end

    # A pull request title is written by whoever opened the pull request. In a changelog it is
    # one line of plain text: no links, images, HTML, headings or emphasis.
    def escape_markdown(text)
        text.to_s.gsub(/[[:cntrl:]]+/, ' ').strip.gsub(/[\\`*_\[\]<>|~#&]/) { |char| "\\#{char}" }
    end

    def bump(root, old, new, lines)
        parse(old)
        new_parts = parse(new)
        raise Error, "#{new} is not above #{old}" unless (new_parts <=> parse(old)).positive?
        # Check and rewrite every file in memory first; write only when all of them pass.
        rewritten = {}
        VERSION_FILES.each do |relative|
            path = File.join(root, relative)
            raise Error, "#{relative} is missing" unless File.file?(path)
            text = File.read(path, encoding: 'UTF-8')
            raise Error, "#{relative} does not contain #{old}" unless text.include?(old)
            # A file that already holds the new version (a test's "other version", say) would end
            # up with two meanings for one string after the rewrite. Refuse instead.
            if text.match?(/(?<![\d.])#{Regexp.escape(new)}(?![\d.])/)
                raise Error, "#{relative} already contains #{new}; the bump would make it ambiguous"
            end
            text = text.gsub(old, new)
            if relative == HEADER
                %w[MAJOR MINOR PATCH].zip(new_parts).each do |component, value|
                    pattern = /^(\s*#\s*define\s+OTC_VERSION_#{component}\s+)\d+[ \t]*$/
                    raise Error, "#{relative}: no single OTC_VERSION_#{component}" unless text.scan(pattern).length == 1
                    text = text.sub(pattern) { "#{Regexp.last_match(1)}#{value}" }
                end
            end
            raise Error, "#{relative} still contains #{old}" if text.include?(old)
            rewritten[relative] = text
        end
        entry = lines.empty? ? ['- Maintenance release; no library changes.'] : lines
        CHANGELOGS.each do |relative|
            text = File.read(File.join(root, relative), encoding: 'UTF-8')
            raise Error, "#{relative}: expected a '# Changelog' heading" unless text.start_with?("# Changelog\n\n")
            raise Error, "#{relative} already has a #{new} entry" if text.include?("\n## #{new}\n")
            rewritten[relative] = text.sub("# Changelog\n\n", "# Changelog\n\n## #{new}\n\n#{entry.join("\n")}\n\n")
        end
        rewritten.each { |relative, text| File.write(File.join(root, relative), text) }
        rewritten.keys
    end
end

if $PROGRAM_NAME == __FILE__
    root = File.expand_path('../..', __dir__)
    command = ARGV.shift
    begin
        case command
        when 'plan'
            force = ARGV.delete('--force') ? true : false
            requested = 'patch'
            if (index = ARGV.index('--bump'))
                requested = ARGV.delete_at(index + 1).to_s
                ARGV.delete_at(index)
            end
            abort 'usage: release_plan.rb plan [--force] [--bump patch|minor|major]' unless ARGV.empty?
            result = ReleasePlan.plan(root, force: force, requested: requested)
            result.fetch('bump_notes', []).each { |note| warn(note.start_with?('ignored') ? "::warning::#{note}" : note) }
            puts JSON.pretty_generate(result)
            if (output = ENV['GITHUB_OUTPUT'])
                File.open(output, 'a') do |file|
                    %w[action last_tag current version level].each { |key| file.puts("#{key}=#{result.fetch(key)}") }
                end
            end
            if (summary = ENV['GITHUB_STEP_SUMMARY'])
                File.open(summary, 'a') do |file|
                    verdict = case result.fetch('action')
                    when 'none' then "Nothing to release: no shipped change since #{result.fetch('last_tag')}."
                    when 'release' then "Release #{result.fetch('version')}: VERSION is already above #{result.fetch('last_tag')}."
                    else "Release #{result.fetch('version')} (#{result.fetch('level')} bump from #{result.fetch('last_tag')})."
                    end
                    file.puts("### SDK release plan\n\n#{verdict}\n")
                    result.fetch('changes').each { |path| file.puts("- `#{path}`") }
                end
            end
        when 'changes'
            abort 'usage: release_plan.rb changes TAG HEAD' unless ARGV.length == 2
            ReleasePlan.shipped_changes(root, *ARGV).each { |path| puts "- `#{path}`" }
        when 'bump'
            abort 'usage: release_plan.rb bump OLD NEW' unless ARGV.length == 2
            old, new = ARGV
            tag = ReleasePlan.last_tag(root, 'HEAD')
            lines = ReleasePlan.changelog_lines(root, tag, 'HEAD')
            puts ReleasePlan.bump(root, old, new, lines)
        else
            abort 'usage: release_plan.rb plan [--force] | changes TAG HEAD | bump OLD NEW'
        end
    rescue ReleasePlan::Error => error
        abort "release plan: #{error.message}"
    end
end
