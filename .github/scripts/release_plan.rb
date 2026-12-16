# frozen_string_literal: true

# Decides whether an automatic SDK release is due, and which version it gets.
# prepare-release.yml runs it on its weekly schedule and on a dispatch with no version.
#
# A release is due when shipped package code, or a runtime dependency declaration, has
# changed since the last release tag (the highest vMAJOR.MINOR.PATCH tag that HEAD contains).
# Tests, documentation, CI and conformance files do not ship, so they do not start a release.
#
# Version rule: the next patch version of the last tag. A commit since the tag can ask for
# more with a trailer line "Release-Bump: minor" or "Release-Bump: major"; the highest
# request wins. If VERSION is already above the last tag (a release commit merged, but not
# yet released), that version is released as it is, with no bump.
#
# Usage:
#   ruby .github/scripts/release_plan.rb plan [--force]
#       Writes action, last_tag, current and version to GITHUB_OUTPUT when it is set.
#       action is none, release (VERSION is already ahead) or bump.
#       --force plans a bump even when nothing shipped changed (dry runs only).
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
        python/pyproject.toml python/setup.py python/MANIFEST.in python/supported-formats.json
        ruby/opentideconstants.gemspec ruby/supported-formats.json
        js/supported-formats.json
        kotlin/build.gradle.kts kotlin/settings.gradle.kts kotlin/gradle.properties
        c/CMakeLists.txt c/opentideconstants.pc.in c/opentideconstantsConfig.cmake.in c/supported-formats.json
    ].freeze
    # npm installs none of these fields for a user; every other field of package.json ships.
    PACKAGE_JSON = 'js/package.json'
    PACKAGE_JSON_NON_RUNTIME = %w[devDependencies scripts].freeze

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

    def runtime_package_json(root, revision)
        output, _, status = Open3.capture3('git', '-C', root, 'show', "#{revision}:#{PACKAGE_JSON}")
        return nil unless status.success?
        JSON.parse(output).reject { |key, _| PACKAGE_JSON_NON_RUNTIME.include?(key) }
    end

    # Shipped paths that differ between the tag and head.
    def shipped_changes(root, tag, head)
        paths = git(root, 'diff', '--name-only', '--no-renames', '-z', tag, head, '--').split("\0")
        changes = paths.select { |path| shipped?(path) }
        if paths.include?(PACKAGE_JSON) && runtime_package_json(root, tag) != runtime_package_json(root, head)
            changes << PACKAGE_JSON
        end
        changes.sort
    end

    def bump_level(root, tag, head)
        bodies = git(root, 'log', '--format=%B%x00', "#{tag}..#{head}")
        requested = bodies.scan(TRAILER).flatten.map(&:downcase)
        requested.max_by { |level| LEVELS.index(level) } || 'patch'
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

    def plan(root, head: 'HEAD', force: false)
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
        level = bump_level(root, tag, head)
        result.merge('action' => 'bump', 'version' => next_version(current, level), 'level' => level)
    end

    # The first line of each first-parent commit since the tag that changed a shipped path.
    # A pull request merge commit gives its pull request title, with its number.
    def changelog_lines(root, tag, head)
        commits = git(root, 'rev-list', '--first-parent', '--reverse', "#{tag}..#{head}").split("\n")
        commits.filter_map do |commit|
            parents = git(root, 'rev-list', '--parents', '-n', '1', commit).split.drop(1)
            base = parents.first || tag
            paths = git(root, 'diff', '--name-only', '--no-renames', '-z', base, commit, '--').split("\0")
            next unless paths.any? { |path| shipped?(path) } ||
                (paths.include?(PACKAGE_JSON) && runtime_package_json(root, base) != runtime_package_json(root, commit))
            subject, body = git(root, 'log', '-1', '--format=%s%x00%b', commit).split("\0", 2)
            pull = subject[/\AMerge pull request #(\d+) /, 1]
            title = pull ? body.to_s.lines.map(&:strip).find { |line| !line.empty? } || subject : subject
            pull ? "- #{title} (##{pull})" : "- #{title}"
        end
    end

    def bump(root, old, new, lines)
        parse(old)
        new_parts = parse(new)
        raise Error, "#{new} is not above #{old}" unless (new_parts <=> parse(old)).positive?
        changed = []
        VERSION_FILES.each do |relative|
            path = File.join(root, relative)
            raise Error, "#{relative} is missing" unless File.file?(path)
            text = File.read(path, encoding: 'UTF-8')
            raise Error, "#{relative} does not contain #{old}" unless text.include?(old)
            text = text.gsub(old, new)
            if relative == HEADER
                %w[MAJOR MINOR PATCH].zip(new_parts).each do |component, value|
                    pattern = /^(\s*#\s*define\s+OTC_VERSION_#{component}\s+)\d+[ \t]*$/
                    raise Error, "#{relative}: no single OTC_VERSION_#{component}" unless text.scan(pattern).length == 1
                    text = text.sub(pattern) { "#{Regexp.last_match(1)}#{value}" }
                end
            end
            raise Error, "#{relative} still contains #{old}" if text.include?(old)
            File.write(path, text)
            changed << relative
        end
        entry = lines.empty? ? ['- Maintenance release; no library changes.'] : lines
        CHANGELOGS.each do |relative|
            path = File.join(root, relative)
            text = File.read(path, encoding: 'UTF-8')
            raise Error, "#{relative}: expected a '# Changelog' heading" unless text.start_with?("# Changelog\n\n")
            raise Error, "#{relative} already has a #{new} entry" if text.include?("\n## #{new}\n")
            File.write(path, text.sub("# Changelog\n\n", "# Changelog\n\n## #{new}\n\n#{entry.join("\n")}\n\n"))
            changed << relative
        end
        changed
    end
end

if $PROGRAM_NAME == __FILE__
    root = File.expand_path('../..', __dir__)
    command = ARGV.shift
    begin
        case command
        when 'plan'
            force = ARGV.delete('--force') ? true : false
            abort 'usage: release_plan.rb plan [--force]' unless ARGV.empty?
            result = ReleasePlan.plan(root, force: force)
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
