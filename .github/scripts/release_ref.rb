# frozen_string_literal: true

# Decides whether a real (publishing) release may run from this ref.
# A real release runs from the default branch. It may also run from release/VERSION when that
# ref's commit is already on the default branch: this finishes a partly published release on
# its original commit, after the default branch has moved on (release_auto.rb recover).
# Usage: ruby .github/scripts/release_ref.rb VERSION
#   Reads GITHUB_REF, GITHUB_SHA, GITHUB_REPOSITORY and DEFAULT_BRANCH. Exits 1 with a reason
#   when the ref may not publish.
require 'json'
require 'open3'

module ReleaseRef
    module_function

    # compare: ->(base, head) { status of the GitHub compare base...head }.
    def check(version:, ref:, sha:, default_branch:, compare:)
        return nil if ref == "refs/heads/#{default_branch}"
        unless ref == "refs/heads/release/#{version}"
            return "a real release runs only from #{default_branch} or release/#{version}, not #{ref}"
        end
        status = compare.call(sha, default_branch)
        # identical: the commit is the branch tip; ahead: the branch has moved on past it.
        return nil if %w[identical ahead].include?(status)
        "release/#{version} is at #{sha}, which is not on #{default_branch} (compare status #{status})"
    end

    def github_compare(repo)
        lambda do |base, head|
            output, error, status = Open3.capture3('gh', 'api', "repos/#{repo}/compare/#{base}...#{head}", '--jq', '.status')
            abort "cannot compare #{base} with #{head}: #{error.strip}" unless status.success?
            output.strip
        end
    end
end

if $PROGRAM_NAME == __FILE__
    abort 'usage: release_ref.rb VERSION' unless ARGV.length == 1
    reason = ReleaseRef.check(version: ARGV[0], ref: ENV.fetch('GITHUB_REF'), sha: ENV.fetch('GITHUB_SHA'),
        default_branch: ENV.fetch('DEFAULT_BRANCH'), compare: ReleaseRef.github_compare(ENV.fetch('GITHUB_REPOSITORY')))
    abort "::error::#{reason}" if reason
    puts "#{ENV.fetch('GITHUB_REF')} at #{ENV.fetch('GITHUB_SHA')} may publish #{ARGV[0]}"
end
