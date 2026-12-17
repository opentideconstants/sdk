# frozen_string_literal: true

# GitHub steps of an automatic SDK release. prepare-release.yml runs these with GITHUB_TOKEN
# after release_plan.rb has bumped the working tree.
#
# main requires a pull request, signed commits and six CI checks, so a version bump reaches
# main like any other change:
#   commit  BRANCH BASE_SHA MESSAGE
#           Creates BRANCH at BASE_SHA and commits the working-tree changes to it through the
#           GraphQL createCommitOnBranch mutation, so GitHub signs the commit. Checks that the
#           new commit has exactly the local tree. Prints the commit SHA.
#   pr      BRANCH TITLE BODY_FILE
#           Opens a pull request from BRANCH into the default branch. Prints its number.
#   checks  BRANCH SHA MINUTES
#           The pull request workflows of a pull request that GITHUB_TOKEN opened wait for
#           approval. This approves the pull request runs on SHA from BRANCH of this repository
#           (never a fork, never another branch) and waits until every required check on SHA has
#           succeeded, for at most MINUTES.
#   finish  PR SHA DRY_RUN
#           Waits until GitHub reports the pull request mergeable with every rule met: "clean",
#           or "unstable" (only a check that main does not require is pending or failed).
#           DRY_RUN=true closes it unmerged and prints SHA. DRY_RUN=false merges it with a merge
#           commit, checks that the merge commit is the default branch tip with SHA's tree,
#           deletes BRANCH and prints the merge commit SHA.
#   dispatch REF SHA VERSION DRY_RUN
#           Dispatches prepare-release.yml on REF with VERSION and DRY_RUN, and checks that
#           the new run is on SHA.
#   cleanup BRANCH [PR]
#           After a failed or cancelled run: closes PR if it is still open and deletes BRANCH, so
#           the next scheduled run can start again.
#   find    VERSION [--include-dry-runs]
#           Prints the ID of the latest finished release.yml run that built VERSION (its build
#           job succeeded) and was a real run, or nothing. --include-dry-runs also accepts dry runs.
#   recover RUN_ID DRY_RUN REF
#           Finishes a partly published release: dispatches release.yml on REF (a real run: the
#           default branch, so the workflow file always comes from it) with commit=<the commit
#           RUN_ID built> and packages_run_id=RUN_ID, so the same bytes are reused; each publish
#           job then skips a registry that already has those bytes and publishes the rest.
#   sweep   DAYS
#           Deletes release/dry-run-* branches whose tip is older than DAYS days.
require 'base64'
require 'json'
require 'open3'
require 'tempfile'
require 'time'
require_relative 'read_run'
require_relative 'release_guard'

module ReleaseAuto
    # The checks that branch protection on main requires.
    REQUIRED_CHECKS = ['Python CI', 'Ruby CI', 'TypeScript CI', 'Cross-SDK CI', 'C CI', 'Kotlin CI'].freeze
    DRY_RUN_PREFIX = 'release/dry-run-'
    POLL = 60

    module_function

    TITLE_ATTEMPTS = 12
    TITLE_DELAY = 5

    def repo = ENV.fetch('GITHUB_REPOSITORY')

    def api(*args, body: nil, allow_failure: false)
        input = body ? ['--input', '-'] : []
        output, error, status = Open3.capture3('gh', 'api', *args, *input, stdin_data: body.to_s)
        unless status.success?
            return nil if allow_failure
            abort "gh api #{args.first(3).join(' ')} failed: #{error.strip}"
        end
        output.strip.empty? ? nil : JSON.parse(output)
    end

    def git(*args)
        output, error, status = Open3.capture3('git', *args)
        abort "git #{args.join(' ')} failed: #{error.strip}" unless status.success?
        output
    end

    def default_branch = api("repos/#{repo}").fetch('default_branch')

    def commit(branch, base, message)
        abort "invalid base #{base}" unless base.match?(/\A[0-9a-f]{40}\z/)
        abort "#{branch} already exists; finish or delete it first" if api("repos/#{repo}/git/ref/heads/#{branch}", allow_failure: true)
        paths = git('diff', '--name-only', '-z', base, '--').split("\0")
        abort 'no changed files to commit' if paths.empty?
        untracked = git('ls-files', '--others', '--exclude-standard', '-z').split("\0")
        abort "untracked files would be left out: #{untracked.join(' ')}" unless untracked.empty?
        additions = paths.map do |path|
            abort "#{path} was deleted; a bump only changes files" unless File.file?(path)
            {'path' => path, 'contents' => Base64.strict_encode64(File.binread(path))}
        end
        api('--method', 'POST', "repos/#{repo}/git/refs",
            body: JSON.generate('ref' => "refs/heads/#{branch}", 'sha' => base))
        headline, body = message.split("\n\n", 2)
        query = <<~GRAPHQL
            mutation($input: CreateCommitOnBranchInput!) {
              createCommitOnBranch(input: $input) { commit { oid } }
            }
        GRAPHQL
        input = {'branch' => {'repositoryNameWithOwner' => repo, 'branchName' => branch},
                 'expectedHeadOid' => base, 'message' => {'headline' => headline, 'body' => body.to_s},
                 'fileChanges' => {'additions' => additions}}
        result = api('graphql', body: JSON.generate('query' => query, 'variables' => {'input' => input}))
        abort "createCommitOnBranch failed: #{JSON.generate(result['errors'])}" if result['errors']
        sha = result.dig('data', 'createCommitOnBranch', 'commit', 'oid')
        abort 'createCommitOnBranch returned no commit' unless sha.is_a?(String) && sha.match?(/\A[0-9a-f]{40}\z/)
        git('add', '-A')
        local_tree = git('write-tree').strip
        remote = api("repos/#{repo}/git/commits/#{sha}")
        remote_tree = remote.fetch('tree').fetch('sha')
        abort "commit #{sha} has tree #{remote_tree}, the bumped tree is #{local_tree}" unless remote_tree == local_tree
        abort "commit #{sha} is not signed by GitHub" unless remote.dig('verification', 'verified') == true
        parents = remote.fetch('parents').map { |parent| parent.fetch('sha') }
        abort "commit #{sha} has parents #{parents}, expected #{base}" unless parents == [base]
        sha
    end

    def open_pr(branch, title, body_file)
        pull = api('--method', 'POST', "repos/#{repo}/pulls", body: JSON.generate(
            'title' => title, 'head' => branch, 'base' => default_branch, 'body' => File.read(body_file)))
        number = pull.fetch('number')
        warn "pull request: #{pull.fetch('html_url')}"
        number
    end

    def approvable?(run, branch, sha)
        run.fetch('conclusion') == 'action_required' && run.fetch('head_sha') == sha &&
            run.dig('head_repository', 'full_name') == repo && run.fetch('head_branch') == branch
    end

    def checks(branch, sha, minutes)
        deadline = Time.now + Integer(minutes, 10) * 60
        approved = []
        loop do
            # GitHub creates the pull request runs of a pull request that GITHUB_TOKEN opened, but
            # holds them for approval (conclusion action_required). Until they run, the pull
            # request stays blocked. Approve this pull request's own runs, then wait for them.
            runs = api("repos/#{repo}/actions/runs?head_sha=#{sha}&event=pull_request&per_page=100").fetch('workflow_runs')
            runs.each do |run|
                next if approved.include?(run.fetch('id')) || run.fetch('conclusion') != 'action_required'
                unless approvable?(run, branch, sha)
                    warn "::warning::not approving run #{run.fetch('id')}: #{run.dig('head_repository', 'full_name')}:#{run.fetch('head_branch')} is not #{repo}:#{branch}"
                    approved << run.fetch('id')
                    next
                end
                api('--method', 'POST', "repos/#{repo}/actions/runs/#{run.fetch('id')}/approve")
                approved << run.fetch('id')
                warn "approved #{File.basename(run.fetch('path'))}: #{run.fetch('html_url')}"
            end
            checks = api("repos/#{repo}/commits/#{sha}/check-runs?per_page=100&filter=latest").fetch('check_runs')
            states = REQUIRED_CHECKS.to_h do |name|
                run = checks.find { |candidate| candidate.fetch('name') == name }
                [name, run ? (run.fetch('conclusion') || run.fetch('status')) : 'absent']
            end
            warn states.map { |name, state| "#{name}=#{state}" }.join(' ')
            failed = states.reject { |_, state| %w[success absent queued in_progress pending waiting requested].include?(state) }
            abort "required checks failed: #{failed.keys.join(', ')}" unless failed.empty?
            return if states.values.all?('success')
            abort "required checks did not finish within #{minutes} minutes" if Time.now > deadline
            sleep POLL
        end
    end

    def mergeable(number)
        20.times do
            pull = api("repos/#{repo}/pulls/#{number}")
            state = pull.fetch('mergeable_state')
            return pull unless state == 'unknown'
            sleep 15
        end
        abort "pull request #{number} mergeability stayed unknown"
    end

    def finish(number, sha, dry_run)
        pull = mergeable(number)
        abort "pull request #{number} head is #{pull.dig('head', 'sha')}, not #{sha}" unless pull.dig('head', 'sha') == sha
        state = pull.fetch('mergeable_state')
        abort "pull request #{number} is not mergeable with every rule met: #{state}" unless %w[clean unstable].include?(state)
        warn "pull request #{number}: mergeable_state=#{state} (every required check and rule met)"
        branch = pull.dig('head', 'ref')
        if dry_run
            api('--method', 'POST', "repos/#{repo}/issues/#{number}/comments",
                body: JSON.generate('body' => 'Dry run: every required check passed and the pull request was mergeable. ' \
                                              'Closed unmerged; the release dry run continues on this branch.'))
            api('--method', 'PATCH', "repos/#{repo}/pulls/#{number}", body: JSON.generate('state' => 'closed'))
            return sha
        end
        result = api('--method', 'PUT', "repos/#{repo}/pulls/#{number}/merge",
            body: JSON.generate('merge_method' => 'merge', 'sha' => sha))
        merged = result&.fetch('sha', nil)
        abort "pull request #{number} did not merge" unless result&.fetch('merged', false) && merged.is_a?(String)
        base = pull.dig('base', 'ref')
        tip = api("repos/#{repo}/git/ref/heads/#{base}").fetch('object').fetch('sha')
        abort "#{base} is at #{tip}, not the merge commit #{merged}" unless tip == merged
        merge_tree = api("repos/#{repo}/git/commits/#{merged}").fetch('tree').fetch('sha')
        head_tree = api("repos/#{repo}/git/commits/#{sha}").fetch('tree').fetch('sha')
        abort "merge commit #{merged} tree #{merge_tree} differs from the release commit tree #{head_tree}" unless merge_tree == head_tree
        api('--method', 'DELETE', "repos/#{repo}/git/refs/heads/#{branch}", allow_failure: true)
        merged
    end

    def dispatch(ref, sha, version, dry_run)
        body = JSON.generate('ref' => ref, 'inputs' => {'version' => version, 'dry_run' => dry_run.to_s},
            'return_run_details' => true)
        result = api('--method', 'POST', "repos/#{repo}/actions/workflows/prepare-release.yml/dispatches", body: body)
        id = result&.fetch('workflow_run_id', nil)
        abort 'dispatch of prepare-release.yml returned no run ID' unless id.is_a?(Integer)
        run, error = ReadRun.call(repo, id)
        abort "cannot read run #{id}: #{error}" unless run
        unless run.fetch('head_sha') == sha
            api('--method', 'POST', "repos/#{repo}/actions/runs/#{id}/cancel", allow_failure: true)
            abort "prepare-release run #{id} is on #{run.fetch('head_sha')}, not #{sha}; cancelled it"
        end
        run.fetch('html_url')
    end

    def cleanup(branch, number)
        abort "refusing to clean up #{branch}" unless branch.start_with?('release/')
        if number
            pull = api("repos/#{repo}/pulls/#{number}")
            abort "pull request #{number} is not from #{branch}" unless pull.dig('head', 'ref') == branch
            if pull.fetch('state') == 'open'
                api('--method', 'POST', "repos/#{repo}/issues/#{number}/comments",
                    body: JSON.generate('body' => "The automatic release run failed or was cancelled: #{ENV.fetch('GITHUB_SERVER_URL')}/" \
                                                  "#{repo}/actions/runs/#{ENV.fetch('GITHUB_RUN_ID')}. Closed unmerged."))
                api('--method', 'PATCH', "repos/#{repo}/pulls/#{number}", body: JSON.generate('state' => 'closed'))
                warn "closed pull request #{number}"
            end
            return if pull.fetch('merged')
        end
        api('--method', 'DELETE', "repos/#{repo}/git/refs/heads/#{branch}", allow_failure: true)
        warn "deleted #{branch}"
    end

    def version_at(sha)
        content = api("repos/#{repo}/contents/VERSION?ref=#{sha}")
        Base64.decode64(content.fetch('content')).strip
    end

    def build_succeeded?(run_id)
        jobs = api("repos/#{repo}/actions/runs/#{run_id}/jobs?per_page=100").fetch('jobs')
        jobs.any? { |job| job.fetch('name') == 'Build every package once' && job.fetch('conclusion') == 'success' }
    end

    # A real run has publish jobs that ran; a dry run skips every one of them.
    def real_run?(run_id)
        jobs = api("repos/#{repo}/actions/runs/#{run_id}/jobs?per_page=100").fetch('jobs')
        jobs.any? { |job| job.fetch('name').start_with?('Publish to ') && job.fetch('conclusion') != 'skipped' }
    end

    def find(version, include_dry_runs)
        runs = api("repos/#{repo}/actions/workflows/release.yml/runs?event=workflow_dispatch&status=completed&per_page=50")
               .fetch('workflow_runs')
        default = default_branch
        runs.sort_by { |run| -run.fetch('id') }.each do |run|
            id = run.fetch('id')
            # A real release reuses only packages built on the default branch at their own commit.
            next unless include_dry_runs || ReleaseGuard.source_problem(run, run.fetch('head_sha'), default).nil?
            # A run that itself reused packages is never a source; its source still is.
            titled = ReleaseGuard.titled_subject(run)
            next if titled && titled != run.fetch('head_sha')
            next unless build_succeeded?(id)
            next unless include_dry_runs || real_run?(id)
            next unless version_at(run.fetch('head_sha')) == version
            return id
        end
        nil
    end

    def recover(run_id, dry_run, ref)
        run, error = ReadRun.call(repo, run_id)
        abort "cannot read run #{run_id}: #{error}" unless run
        abort "run #{run_id} is #{run.fetch('path')}, not release.yml" unless run.fetch('path') == '.github/workflows/release.yml'
        abort "run #{run_id} is not finished" unless run.fetch('status') == 'completed'
        abort "run #{run_id} has no successful build to reuse" unless build_succeeded?(run_id)
        subject = run.fetch('head_sha')
        version = version_at(subject)
        default = default_branch
        abort "a real release runs only from #{default}, not #{ref}" unless dry_run || ref == default
        problem = ReleaseGuard.source_problem(run, subject, default)
        abort problem if problem && !dry_run
        status = api("repos/#{repo}/compare/#{subject}...#{default}").fetch('status')
        abort "#{subject} is not on #{default} (compare status #{status})" unless dry_run || %w[identical ahead].include?(status)
        warn "recovering #{version} from run #{run_id}: release.yml on #{ref} with commit=#{subject}, packages_run_id=#{run_id}"
        body = JSON.generate('ref' => ref, 'return_run_details' => true,
            'inputs' => {'version' => version, 'dry_run' => dry_run.to_s, 'commit' => subject, 'packages_run_id' => run_id.to_s})
        result = api('--method', 'POST', "repos/#{repo}/actions/workflows/release.yml/dispatches", body: body)
        id = result&.fetch('workflow_run_id', nil)
        abort 'dispatch of release.yml returned no run ID' unless id.is_a?(Integer)
        # GitHub sets the run-name (which names the released commit) a few seconds after the run
        # is created; until then display_title is the workflow name.
        started = nil
        TITLE_ATTEMPTS.times do |attempt|
            sleep TITLE_DELAY if attempt.positive?
            started, error = ReadRun.call(repo, id)
            abort "cannot read run #{id}: #{error}" unless started
            break if started.fetch('display_title').to_s.match?(ReleaseGuard::TITLE_SUBJECT)
        end
        titled = ReleaseGuard.titled_subject(started)
        abort "release run #{id} releases #{titled.inspect}, not #{subject}" unless titled == subject
        started.fetch('html_url')
    end

    def sweep(days)
        cutoff = Time.now - Integer(days, 10) * 86_400
        refs = api("repos/#{repo}/git/matching-refs/heads/#{DRY_RUN_PREFIX}") || []
        refs.each do |ref|
            sha = ref.fetch('object').fetch('sha')
            date = Time.iso8601(api("repos/#{repo}/git/commits/#{sha}").fetch('committer').fetch('date'))
            next if date > cutoff
            api('--method', 'DELETE', "repos/#{repo}/git/#{ref.fetch('ref')}")
            warn "deleted #{ref.fetch('ref')} (#{sha})"
        end
    end
end

if $PROGRAM_NAME == __FILE__
    command = ARGV.shift
    flag = lambda do |value|
        abort "DRY_RUN must be true or false, not #{value.inspect}" unless %w[true false].include?(value)
        value == 'true'
    end
    case [command, ARGV.length]
    in ['commit', 3] then puts ReleaseAuto.commit(*ARGV)
    in ['pr', 3] then puts ReleaseAuto.open_pr(*ARGV)
    in ['checks', 3] then ReleaseAuto.checks(*ARGV)
    in ['find', 1] then puts ReleaseAuto.find(ARGV[0], false)
    in ['find', 2] if ARGV[1] == '--include-dry-runs' then puts ReleaseAuto.find(ARGV[0], true)
    in ['recover', 3] then puts ReleaseAuto.recover(Integer(ARGV[0], 10), flag.call(ARGV[1]), ARGV[2])
    in ['finish', 3] then puts ReleaseAuto.finish(Integer(ARGV[0], 10), ARGV[1], flag.call(ARGV[2]))
    in ['dispatch', 4] then puts ReleaseAuto.dispatch(ARGV[0], ARGV[1], ARGV[2], flag.call(ARGV[3]))
    in ['cleanup', 1] then ReleaseAuto.cleanup(ARGV[0], nil)
    in ['cleanup', 2] then ReleaseAuto.cleanup(ARGV[0], Integer(ARGV[1], 10))
    in ['sweep', 1] then ReleaseAuto.sweep(ARGV[0])
    else abort 'usage: release_auto.rb commit|pr|checks|finish|dispatch|find|recover|cleanup|sweep ARGS (see the header)'
    end
end
