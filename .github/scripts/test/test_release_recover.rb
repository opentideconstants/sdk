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
        attr_accessor :compare_status, :existing_ref

        def initialize
            @writes = []
            @compare_status = 'ahead'
            @existing_ref = nil
            @runs = {
                300 => {sha: NEW, build: 'success', publish: 'success'},
                200 => {sha: DRY, build: 'success', publish: 'skipped'},
                150 => {sha: OLD, build: 'failure', publish: 'skipped'},
                100 => {sha: OLD, build: 'success', publish: 'failure'}
            }
            @versions = {OLD => '0.1.3', DRY => '0.1.3', NEW => '0.1.4', 'd' * 40 => '0.1.3'}
        end

        def run(id)
            fixture = @runs.fetch(id)
            {'id' => id, 'path' => '.github/workflows/release.yml', 'status' => 'completed', 'head_sha' => fixture[:sha],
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
            in ['GET', %r{/git/ref/heads/}]
                existing_ref ? {'object' => {'sha' => existing_ref}} : (allow_failure ? nil : raise('ref missing'))
            in ['POST', %r{/git/refs\z}]
                @writes << [:ref, JSON.parse(body)]
                {}
            in ['POST', %r{/release\.yml/dispatches\z}]
                @writes << [:dispatch, JSON.parse(body)]
                @runs[400] = {sha: JSON.parse(body).dig('inputs', 'packages_run_id') == '100' ? OLD : NEW, build: 'success', publish: 'skipped'}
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

    def test_real_recover_reuses_the_packages_on_the_original_commit_through_release_version
        url = ReleaseAuto.recover(100, false)
        assert_equal "https://github.com/#{REPO}/actions/runs/400", url
        assert_equal [[:ref, {'ref' => 'refs/heads/release/0.1.3', 'sha' => OLD}],
                      [:dispatch, {'ref' => 'release/0.1.3', 'return_run_details' => true,
                                   'inputs' => {'version' => '0.1.3', 'dry_run' => 'false', 'packages_run_id' => '100'}}]],
                     @github.writes
    end

    def test_dry_run_recover_uses_a_dry_run_branch
        ReleaseAuto.recover(100, true)
        assert_equal 'refs/heads/release/dry-run-777', @github.writes.first.last.fetch('ref')
        assert_equal 'true', @github.writes.last.last.dig('inputs', 'dry_run')
    end

    def test_real_recover_refuses_a_commit_that_is_not_on_main
        @github.compare_status = 'diverged'
        error = assert_raises(SystemExit) { capture_io { ReleaseAuto.recover(100, false) } }
        refute error.success?
        assert_empty @github.writes
    end

    def test_recover_reuses_an_existing_ref_at_the_same_commit
        @github.existing_ref = OLD
        ReleaseAuto.recover(100, false)
        assert_equal [:dispatch], @github.writes.map(&:first)
    end

    def test_recover_refuses_an_existing_ref_at_another_commit
        @github.existing_ref = 'd' * 40
        assert_raises(SystemExit) { capture_io { ReleaseAuto.recover(100, false) } }
        assert_empty @github.writes
    end

    def test_recover_refuses_a_run_whose_build_failed
        assert_raises(SystemExit) { capture_io { ReleaseAuto.recover(150, false) } }
        assert_empty @github.writes
    end
end
