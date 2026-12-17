# frozen_string_literal: true

# Tests the partial-publish resume logic of release_auto.rb (find, recover) against a fixture
# GitHub API: which earlier release.yml run is reused, on which ref, with which inputs.
# Run: ruby .github/scripts/test/test_release_recover.rb
require 'base64'
require 'json'
require 'minitest/autorun'
require_relative '../release_auto'

class ReleaseRecoverTest < Minitest::Test
    REPO = 'opentideconstants/sdk'
    OLD = 'a' * 40   # built 0.1.3, a real run whose npm publish failed
    DRY = 'b' * 40   # built 0.1.3, a dry run
    NEW = 'c' * 40   # built 0.1.4

    # A fixture GitHub: answers the calls release_auto.rb makes and records the writes.
    class FakeGitHub
        attr_reader :writes
        attr_accessor :compare_status

        def initialize
            @writes = []
            @compare_status = 'ahead'
            @runs = {
                300 => {sha: NEW, build: 'success', publish: 'success'},
                200 => {sha: DRY, build: 'success', publish: 'skipped'},
                150 => {sha: OLD, build: 'failure', publish: 'skipped'},
                # A branch run titled with a main commit (anyone who can dispatch can do this).
                120 => {sha: OLD, head: 'd' * 40, branch: 'feature', titles: ["Release 0.1.3 of #{OLD}"], build: 'success', publish: 'failure'},
                100 => {sha: OLD, build: 'success', publish: 'failure'}
            }
            @versions = {OLD => '0.1.3', DRY => '0.1.3', NEW => '0.1.4', 'd' * 40 => '0.1.3'}
        end

        def run(id)
            fixture = @runs.fetch(id)
            {'id' => id, 'path' => '.github/workflows/release.yml', 'status' => 'completed', 'head_sha' => fixture[:head] || fixture[:sha],
             'head_branch' => fixture[:branch] || 'main', 'event' => 'workflow_dispatch', 'repository' => {'full_name' => REPO},
             'display_title' => (fixture[:titles] && fixture[:titles].length > 1 ? fixture[:titles].shift : fixture[:titles]&.first) || 'Five-library release gate',
             'html_url' => "https://github.com/#{REPO}/actions/runs/#{id}"}
        end

        def call(*args, body: nil, allow_failure: false)
            method = args.include?('POST') ? 'POST' : 'GET'
            path = args.last
            case [method, path]
            in ['GET', %r{/actions/workflows/release\.yml/runs\?}]
                {'workflow_runs' => @runs.keys.map { |id| run(id) }}
            in ['GET', %r{/actions/runs/(\d+)/jobs}]
                fixture = @runs.fetch(Integer(Regexp.last_match(1)))
                {'jobs' => [{'name' => 'Build every package once', 'conclusion' => fixture[:build]},
                            {'name' => 'Publish to npm (trusted publishing)', 'conclusion' => fixture[:publish]}]}
            in ['GET', %r{/contents/VERSION\?ref=(\h+)}]
                {'content' => Base64.encode64("#{@versions.fetch(Regexp.last_match(1))}\n")}
            in ['GET', "repos/#{REPO}"]
                {'default_branch' => 'main'}
            in ['GET', %r{/compare/}]
                {'status' => compare_status}
            in ['POST', %r{/release\.yml/dispatches\z}]
                @writes << [:dispatch, JSON.parse(body)]
                commit = JSON.parse(body).dig('inputs', 'commit')
                # GitHub shows the workflow name until it has evaluated the run-name.
                @runs[400] = {sha: commit, head: 'e' * 40, titles: ['Five-library release gate', "Release x of #{commit}"], build: 'success', publish: 'skipped'}
                {'workflow_run_id' => 400}
            end
        end
    end

    def setup
        @saved = ENV.to_h.slice('GITHUB_REPOSITORY', 'GITHUB_RUN_ID')
        ENV['GITHUB_REPOSITORY'] = REPO
        ENV['GITHUB_RUN_ID'] = '777'
        @github = FakeGitHub.new
        github = @github
        ReleaseAuto.define_singleton_method(:api) { |*args, **options| github.call(*args, **options) }
        ReleaseAuto.send(:remove_const, :TITLE_DELAY)
        ReleaseAuto.const_set(:TITLE_DELAY, 0)
        ReadRun.define_singleton_method(:call) { |_repo, id, **| [github.run(Integer(id)), nil] }
    end

    def teardown
        @saved.each { |key, value| ENV[key] = value }
        ReleaseAuto.singleton_class.send(:remove_method, :api)
        ReadRun.singleton_class.send(:remove_method, :call)
    end

    def test_find_picks_the_real_run_with_a_successful_build_of_that_version
        assert_equal 100, ReleaseAuto.find('0.1.3', false)
    end

    def test_find_skips_dry_runs_unless_asked
        assert_equal 200, ReleaseAuto.find('0.1.3', true)
    end

    def test_find_returns_nothing_when_no_run_built_the_version
        assert_nil ReleaseAuto.find('0.2.0', false)
    end

    def test_real_recover_dispatches_on_main_with_the_original_commit_and_packages
        url = ReleaseAuto.recover(100, false, 'main')
        assert_equal "https://github.com/#{REPO}/actions/runs/400", url
        assert_equal [[:dispatch, {'ref' => 'main', 'return_run_details' => true,
                                   'inputs' => {'version' => '0.1.3', 'dry_run' => 'false', 'commit' => OLD, 'packages_run_id' => '100'}}]],
                     @github.writes
    end

    def test_real_recover_never_runs_from_another_branch
        assert_raises(SystemExit) { capture_io { ReleaseAuto.recover(100, false, 'release/0.1.3') } }
        assert_empty @github.writes
    end

    def test_dry_run_recover_runs_on_the_given_branch
        ReleaseAuto.recover(100, true, 'autopilot/b8-sdk-release')
        assert_equal 'autopilot/b8-sdk-release', @github.writes.last.last.fetch('ref')
        assert_equal 'true', @github.writes.last.last.dig('inputs', 'dry_run')
    end

    def test_real_recover_refuses_a_commit_that_is_not_on_main
        @github.compare_status = 'diverged'
        error = assert_raises(SystemExit) { capture_io { ReleaseAuto.recover(100, false, 'main') } }
        refute error.success?
        assert_empty @github.writes
    end

    def test_find_never_picks_a_resume_run_and_its_source_stays_the_original
        ReleaseAuto.recover(100, false, 'main')
        assert_equal 100, ReleaseAuto.find('0.1.3', false)
    end

    def test_real_recover_refuses_a_branch_run_titled_with_a_main_commit
        error = assert_raises(SystemExit) { capture_io { ReleaseAuto.recover(120, false, 'main') } }
        refute error.success?
        assert_empty @github.writes
    end

    def test_recover_refuses_a_run_whose_build_failed
        assert_raises(SystemExit) { capture_io { ReleaseAuto.recover(150, false, 'main') } }
        assert_empty @github.writes
    end
end
