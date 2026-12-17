# frozen_string_literal: true

# Tests release_guard.rb: which runs may publish, and with which reused packages.
# Run: ruby .github/scripts/test/test_release_guard.rb
require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../release_guard'

class ReleaseGuardTest < Minitest::Test
    MAIN_TIP = 'f' * 40
    OLD = 'a' * 40

    def setup
        @saved = ENV['GITHUB_REPOSITORY']
        ENV['GITHUB_REPOSITORY'] = 'opentideconstants/sdk'
        @status = 'ahead'
        @source = {'path' => '.github/workflows/release.yml', 'repository' => {'full_name' => 'opentideconstants/sdk'},
                   'head_sha' => OLD, 'display_title' => 'Five-library release gate'}
        @build = 'success'
    end

    def teardown
        ENV['GITHUB_REPOSITORY'] = @saved
    end

    def check(ref: 'refs/heads/main', run_sha: MAIN_TIP, subject: MAIN_TIP, packages_run_id: '', packages: nil, original: nil)
        ReleaseGuard.check(ref: ref, run_sha: run_sha, subject: subject, default_branch: 'main', packages_run_id: packages_run_id,
            compare: ->(_base, _head) { @status }, run: ->(_id) { @source },
            jobs: ->(_id) { {'jobs' => [{'name' => 'Build every package once', 'conclusion' => @build}]} },
            packages: packages, original: original)
    end

    def test_main_tip_may_publish
        assert_nil check
    end

    def test_release_and_other_branches_may_not_publish
        assert_match(/only from main, not refs\/heads\/release\/9\.9\.9/, check(ref: 'refs/heads/release/9.9.9'))
        assert_match(/only from main/, check(ref: 'refs/heads/feature'))
        assert_match(/only from main/, check(ref: 'refs/tags/v0.1.3'))
    end

    def test_an_older_main_commit_may_publish_reused_packages
        assert_nil check(subject: OLD, packages_run_id: '100')
    end

    def test_another_commit_without_reused_packages_is_refused
        assert_match(/only for reusing/, check(subject: OLD))
    end

    def test_a_commit_off_main_is_refused
        @status = 'diverged'
        assert_match(/not on main \(compare status diverged\)/, check(subject: OLD, packages_run_id: '100'))
    end

    def test_packages_of_another_commit_are_refused
        @source['head_sha'] = 'b' * 40
        assert_match(/built b{40}, not a{40}/, check(subject: OLD, packages_run_id: '100'))
    end

    def test_a_resume_run_counts_as_its_subject_through_its_run_name
        @source['head_sha'] = 'c' * 40
        @source['display_title'] = "Release 0.1.3 of #{OLD}"
        assert_nil check(subject: OLD, packages_run_id: '100')
    end

    def test_a_failed_build_or_another_workflow_is_refused
        @build = 'failure'
        assert_match(/no successful build/, check(subject: OLD, packages_run_id: '100'))
        @build = 'success'
        @source['path'] = '.github/workflows/other.yml'
        assert_match(/not release\.yml/, check(subject: OLD, packages_run_id: '100'))
    end

    def test_reused_packages_must_match_the_original_bytes
        Dir.mktmpdir do |dir|
            mine = File.join(dir, 'packages')
            theirs = File.join(dir, 'original')
            [mine, theirs].each do |path|
                FileUtils.mkdir_p(path)
                File.write(File.join(path, 'SHA256SUMS'), "abc  npm/x.tgz\n")
                File.write(File.join(path, 'release-manifest.json'), "{}\n")
            end
            assert_nil check(subject: OLD, packages_run_id: '100', packages: mine, original: theirs)
            File.write(File.join(mine, 'SHA256SUMS'), "abd  npm/x.tgz\n")
            assert_match(/SHA256SUMS differs from run 100/, check(subject: OLD, packages_run_id: '100', packages: mine, original: theirs))
        end
    end
end
