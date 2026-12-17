# frozen_string_literal: true

# Guards a real (publishing) release. release.yml runs it in the gate, and in every publishing
# job before that job requests an OIDC token or reads a secret.
#
# A real release runs only from the default branch, so the workflow file always comes from it;
# the pypi, release and release-tag environments allow only that branch. The released commit
# (the subject) is the run's commit, or the `commit` input when an earlier run's packages are
# reused to finish a partly published release. The subject must be on the default branch, and
# reused packages must be byte for byte the ones the earlier run recorded for that subject.
#
# Usage: ruby .github/scripts/release_guard.rb [PACKAGES_DIR ORIGINAL_DIR]
#   Reads GITHUB_REF, GITHUB_SHA, GITHUB_REPOSITORY, DEFAULT_BRANCH, RELEASE_SUBJECT,
#   PACKAGES_RUN_ID (may be empty) and GH_TOKEN. With the two directories it also compares this
#   run's packages with those of run PACKAGES_RUN_ID. Exits 1 with the reason when refused.
require 'json'
require 'open3'

module ReleaseGuard
    SHA = /\A[0-9a-f]{40}\z/
    # release.yml's run-name ends with the subject; older runs have no run-name.
    TITLE_SUBJECT = /\bof ([0-9a-f]{40})\z/
    BUILD_JOB = 'Build every package once'

    module_function

    # The commit whose packages a release.yml run built.
    def subject_of(run)
        run.fetch('display_title').to_s[TITLE_SUBJECT, 1] || run.fetch('head_sha')
    end

    # Each reader returns parsed JSON: compare (base, head) -> status, run(id), jobs(id).
    # Returns nil when the release may go on, or the reason it may not.
    def check(ref:, run_sha:, subject:, default_branch:, packages_run_id:, compare:, run:, jobs:, packages: nil, original: nil)
        return "a real release runs only from #{default_branch}, not #{ref}" unless ref == "refs/heads/#{default_branch}"
        return "commit '#{subject}' is not a full commit SHA" unless SHA.match?(subject)
        if subject != run_sha && packages_run_id.to_s.empty?
            return "commit #{subject} differs from this run's commit; it is only for reusing an earlier run's packages (packages_run_id)"
        end
        status = compare.call(subject, default_branch)
        unless %w[identical ahead].include?(status)
            return "commit #{subject} is not on #{default_branch} (compare status #{status})"
        end
        return nil if packages_run_id.to_s.empty?
        return 'packages_run_id must be all digits' unless packages_run_id.to_s.match?(/\A[0-9]+\z/)
        source = run.call(packages_run_id)
        unless source.fetch('path') == '.github/workflows/release.yml' && source.dig('repository', 'full_name') == ENV.fetch('GITHUB_REPOSITORY')
            return "run #{packages_run_id} is not release.yml of this repository"
        end
        return "run #{packages_run_id} built #{subject_of(source)}, not #{subject}" unless subject_of(source) == subject
        build = jobs.call(packages_run_id).fetch('jobs').find { |job| job.fetch('name') == BUILD_JOB }
        return "run #{packages_run_id} has no successful build" unless build && build.fetch('conclusion') == 'success'
        return nil unless packages
        %w[SHA256SUMS release-manifest.json].each do |name|
            mine = File.join(packages, name)
            theirs = File.join(original, name)
            return "#{name} is missing" unless File.file?(mine) && File.file?(theirs)
            return "#{name} differs from run #{packages_run_id}" unless File.binread(mine) == File.binread(theirs)
        end
        nil
    end

    def gh(path, jq: nil)
        args = ['gh', 'api', path]
        args += ['--jq', jq] if jq
        output, error, status = Open3.capture3(*args)
        abort "::error::gh api #{path} failed: #{error.strip}" unless status.success?
        jq ? output.strip : JSON.parse(output)
    end
end

if $PROGRAM_NAME == __FILE__
    abort 'usage: release_guard.rb [PACKAGES_DIR ORIGINAL_DIR]' unless [0, 2].include?(ARGV.length)
    repo = ENV.fetch('GITHUB_REPOSITORY')
    reason = ReleaseGuard.check(ref: ENV.fetch('GITHUB_REF'), run_sha: ENV.fetch('GITHUB_SHA'),
        subject: ENV.fetch('RELEASE_SUBJECT'), default_branch: ENV.fetch('DEFAULT_BRANCH'),
        packages_run_id: ENV.fetch('PACKAGES_RUN_ID', ''),
        compare: ->(base, head) { ReleaseGuard.gh("repos/#{repo}/compare/#{base}...#{head}", jq: '.status') },
        run: ->(id) { ReleaseGuard.gh("repos/#{repo}/actions/runs/#{id}") },
        jobs: ->(id) { ReleaseGuard.gh("repos/#{repo}/actions/runs/#{id}/jobs?per_page=100") },
        packages: ARGV[0], original: ARGV[1])
    abort "::error::#{reason}" if reason
    puts "release guard: #{ENV.fetch('GITHUB_REF')} may publish #{ENV.fetch('RELEASE_SUBJECT')}" \
         "#{ENV.fetch('PACKAGES_RUN_ID', '').empty? ? '' : " with the packages of run #{ENV.fetch('PACKAGES_RUN_ID')}"}"
end
