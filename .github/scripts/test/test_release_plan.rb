# frozen_string_literal: true

# Tests release_plan.rb against real Git repositories in a temporary directory.
# Run: ruby .github/scripts/test/test_release_plan.rb
require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../release_plan'

class ReleasePlanTest < Minitest::Test
    PYPROJECT = <<~TOML
        [build-system]
        requires = ["setuptools==84.2.1"]

        [project]
        name = "opentideconstants"
        requires-python = ">=3.10"
        dependencies = []

        [project.optional-dependencies]
        tz = ["tzdata"]

        [dependency-groups]
        dev = ["pytest==8.0.0"]
    TOML
    GEMSPEC = <<~RUBY
        Gem::Specification.new do |s|
            s.name = "opentideconstants"
            s.add_development_dependency "minitest", "5.0.0"
        end
    RUBY
    GRADLE = <<~KTS
        dependencies {
            implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
            testImplementation("org.ow2.asm:asm:9.9")
        }
    KTS
    # GitHub's answer for a commit, as [verified, author login, committer login].
    OWNER = ->(_sha) { [true, 'jpr5', 'jpr5'] }
    STRANGER = ->(_sha) { [true, 'contributor', 'contributor'] }

    def setup
        @root = Dir.mktmpdir('release-plan-')
        run_git('init', '-q', '-b', 'main')
        run_git('config', 'user.email', 'test@example.invalid')
        run_git('config', 'user.name', 'Test')
        run_git('config', 'commit.gpgsign', 'false')
        run_git('config', 'tag.gpgsign', 'false')
        write('VERSION', "0.1.2\n")
        write('python/src/opentideconstants/_client.py', "__version__ = \"0.1.2\"\n")
        write('python/tests/test_x.py', "pass\n")
        write('js/package.json', JSON.generate('name' => 'x', 'version' => '0.1.2', 'devDependencies' => {'a' => '1'}))
        write('.github/CODEOWNERS', "* @jpr5\n")
        write('python/pyproject.toml', PYPROJECT)
        write('ruby/opentideconstants.gemspec', GEMSPEC)
        write('kotlin/build.gradle.kts', GRADLE)
        commit('Release 0.1.2')
        run_git('tag', 'v0.1.2')
    end

    def teardown
        FileUtils.rm_rf(@root)
    end

    def run_git(*args)
        output, error, status = Open3.capture3('git', '-C', @root, *args)
        raise "git #{args.join(' ')}: #{error}" unless status.success?
        output
    end

    def write(relative, text)
        path = File.join(@root, relative)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, text)
    end

    def commit(message)
        run_git('add', '-A')
        run_git('commit', '-q', '-m', message)
    end

    def test_nothing_shipped_changed_is_a_no_op
        write('python/tests/test_x.py', "pass  # changed\n")
        write('.github/workflows/x.yml', "on: push\n")
        commit('Tests and CI only')
        result = ReleasePlan.plan(@root)
        assert_equal 'none', result.fetch('action')
        assert_equal '', result.fetch('version')
        assert_empty result.fetch('changes')
    end

    def test_force_plans_a_patch_with_no_shipped_change
        assert_equal ['bump', '0.1.3'], ReleasePlan.plan(@root, force: true).values_at('action', 'version')
    end

    def test_shipped_code_change_releases_the_next_patch
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit('Add a module')
        result = ReleasePlan.plan(@root)
        assert_equal ['bump', '0.1.3', 'patch'], result.values_at('action', 'version', 'level')
        assert_equal ['python/src/opentideconstants/new.py'], result.fetch('changes')
    end

    def test_owner_trailer_requests_a_minor_bump_and_the_highest_request_wins
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit("Add a module\n\nRelease-Bump: minor\n")
        write('python/src/opentideconstants/new.py', "x = 2\n")
        commit("Change it\n\nRelease-Bump: patch\n")
        assert_equal ['0.2.0', 'minor'], ReleasePlan.plan(@root, lookup: OWNER).values_at('version', 'level')
    end

    def test_trailer_from_a_contributor_is_ignored_and_logged
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit("Add a module\n\nRelease-Bump: major\n")
        result = ReleasePlan.plan(@root, lookup: STRANGER)
        assert_equal ['0.1.3', 'patch'], result.values_at('version', 'level')
        assert_match(/\Aignored Release-Bump in [0-9a-f]{12}: verified=true author="contributor"/, result.fetch('bump_notes').first)
    end

    def test_owners_come_from_the_last_tag_not_from_head
        write('.github/CODEOWNERS', "* @jpr5 @contributor\n")
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit("Make myself an owner\n\nRelease-Bump: major\n")
        result = ReleasePlan.plan(@root, lookup: STRANGER)
        assert_equal 'patch', result.fetch('level')
        assert_match(/code owners \(jpr5\) count/, result.fetch('bump_notes').first)
    end

    def test_a_tag_without_codeowners_has_no_owners
        run_git('rm', '-q', '.github/CODEOWNERS')
        commit('Drop owners')
        run_git('tag', 'v0.1.3')
        write('VERSION', "0.1.3\n")
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit("Change\n\nRelease-Bump: minor\n")
        assert_equal [], ReleasePlan.code_owners(@root, 'v0.1.3')
    end

    def test_trailer_from_an_unverified_owner_commit_is_ignored
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit("Add a module\n\nRelease-Bump: major\n")
        assert_equal 'patch', ReleasePlan.plan(@root, lookup: ->(_sha) { [false, 'jpr5', 'jpr5'] }).fetch('level')
    end

    def test_owner_authored_commit_committed_by_someone_else_is_ignored
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit("Add a module\n\nRelease-Bump: major\n")
        assert_equal 'patch', ReleasePlan.plan(@root, lookup: ->(_sha) { [true, 'jpr5', 'web-flow'] }).fetch('level')
    end

    def test_trailer_in_a_merge_commit_is_ignored_even_from_the_owner
        run_git('checkout', '-q', '-b', 'feature')
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit('Add a module')
        run_git('checkout', '-q', 'main')
        run_git('merge', '-q', '--no-ff', 'feature', '-m', "Merge pull request #9 from o/feature\n\nRelease-Bump: major")
        result = ReleasePlan.plan(@root, lookup: OWNER)
        assert_equal 'patch', result.fetch('level')
        assert_match(/merge commit/, result.fetch('bump_notes').first)
    end

    def test_dispatch_input_requests_a_minor_bump
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit('Add a module')
        assert_equal ['0.2.0', 'minor'], ReleasePlan.plan(@root, requested: 'minor', lookup: STRANGER).values_at('version', 'level')
    end

    def test_python_dev_dependency_change_is_not_shipped
        write('python/pyproject.toml', PYPROJECT.sub('pytest==8.0.0', 'pytest==9.0.0').sub('setuptools==84.2.1', 'setuptools==85'))
        commit('Bump dev and build dependencies')
        assert_equal 'none', ReleasePlan.plan(@root).fetch('action')
    end

    def test_python_runtime_dependency_change_is_shipped
        write('python/pyproject.toml', PYPROJECT.sub('dependencies = []', "dependencies = [\n    \"pkg[extra]>=1\",\n]"))
        commit('Add a runtime dependency')
        assert_equal ['python/pyproject.toml'], ReleasePlan.plan(@root).fetch('changes')
    end

    def test_python_extra_change_is_shipped
        write('python/pyproject.toml', PYPROJECT.sub('tz = ["tzdata"]', 'tz = ["tzdata>=2025"]'))
        commit('Pin an extra')
        assert_equal ['python/pyproject.toml'], ReleasePlan.plan(@root).fetch('changes')
    end

    def test_ruby_development_dependency_change_is_not_shipped
        write('ruby/opentideconstants.gemspec', GEMSPEC.sub('5.0.0', '6.0.0'))
        commit('Bump minitest')
        assert_equal 'none', ReleasePlan.plan(@root).fetch('action')
    end

    def test_kotlin_test_dependency_change_is_not_shipped_but_runtime_is
        write('kotlin/build.gradle.kts', GRADLE.sub('asm:9.9', 'asm:9.10'))
        commit('Bump a test dependency')
        assert_equal 'none', ReleasePlan.plan(@root).fetch('action')
        write('kotlin/build.gradle.kts', GRADLE.sub('1.11.0', '1.12.0'))
        commit('Bump coroutines')
        assert_equal ['kotlin/build.gradle.kts'], ReleasePlan.plan(@root).fetch('changes')
    end

    def test_dev_dependency_change_in_package_json_is_not_shipped
        write('js/package.json', JSON.generate('name' => 'x', 'version' => '0.1.2', 'devDependencies' => {'a' => '2'}))
        commit('Bump a dev dependency')
        assert_equal 'none', ReleasePlan.plan(@root).fetch('action')
    end

    def test_runtime_dependency_change_in_package_json_is_shipped
        write('js/package.json', JSON.generate('name' => 'x', 'version' => '0.1.2', 'devDependencies' => {'a' => '1'},
            'dependencies' => {'b' => '1'}))
        commit('Add a runtime dependency')
        result = ReleasePlan.plan(@root)
        assert_equal 'bump', result.fetch('action')
        assert_equal ['js/package.json'], result.fetch('changes')
    end

    def test_version_already_above_the_tag_is_released_without_a_bump
        write('VERSION', "0.1.3\n")
        commit('Release 0.1.3')
        assert_equal ['release', '0.1.3'], ReleasePlan.plan(@root).values_at('action', 'version')
    end

    def test_version_below_the_tag_is_an_error
        write('VERSION', "0.1.1\n")
        commit('Wrong version')
        assert_raises(ReleasePlan::Error) { ReleasePlan.plan(@root) }
    end

    def test_highest_semver_tag_is_the_last_release
        run_git('tag', 'v0.1.10')
        run_git('tag', 'v0.1.9')
        run_git('tag', 'vnext')
        assert_equal 'v0.1.10', ReleasePlan.last_tag(@root, 'HEAD')
    end

    def test_next_version
        assert_equal '0.1.3', ReleasePlan.next_version('0.1.2', 'patch')
        assert_equal '0.2.0', ReleasePlan.next_version('0.1.2', 'minor')
        assert_equal '1.0.0', ReleasePlan.next_version('0.1.2', 'major')
    end

    def test_changelog_lines_use_pull_request_titles_of_shipped_merges
        run_git('checkout', '-q', '-b', 'feature')
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit('Add a module')
        run_git('checkout', '-q', 'main')
        run_git('merge', '-q', '--no-ff', 'feature', '-m', "Merge pull request #7 from o/feature\n\nFaster station search")
        write('python/tests/test_x.py', "pass  # changed\n")
        commit('Tests only')
        assert_equal ['- Faster station search (#7)'], ReleasePlan.changelog_lines(@root, 'v0.1.2', 'HEAD')
    end

    def test_changelog_lines_escape_pull_request_titles
        run_git('checkout', '-q', '-b', 'feature')
        write('python/src/opentideconstants/new.py', "x = 1\n")
        commit('Add a module')
        run_git('checkout', '-q', 'main')
        run_git('merge', '-q', '--no-ff', 'feature', '-m',
            "Merge pull request #8 from o/feature\n\n[Click](https://evil.example) <img src=x> **now** `x`")
        assert_equal ['- \[Click\](https://evil.example) \<img src=x\> \*\*now\*\* \`x\` (#8)'],
            ReleasePlan.changelog_lines(@root, 'v0.1.2', 'HEAD')
    end

    def test_bump_refuses_a_missing_version_file
        error = assert_raises(ReleasePlan::Error) { ReleasePlan.bump(@root, '0.1.2', '0.1.3', []) }
        assert_equal 'Package.swift is missing', error.message
    end

    def test_bump_refuses_a_version_file_without_the_old_version
        ReleasePlan::VERSION_FILES.each { |relative| write(relative, "0.1.2\n") unless File.exist?(File.join(@root, relative)) }
        write('c/include/opentideconstants.h', "#define OTC_VERSION \"0.1.2\"\n#define OTC_VERSION_MAJOR 0\n" \
            "#define OTC_VERSION_MINOR 1\n#define OTC_VERSION_PATCH 2\n")
        write('js/src/constants.ts', "export const VERSION = \"0.1.1\";\n")
        error = assert_raises(ReleasePlan::Error) { ReleasePlan.bump(@root, '0.1.2', '0.1.3', []) }
        assert_equal 'js/src/constants.ts does not contain 0.1.2', error.message
    end

    def test_bump_refuses_a_file_that_already_holds_the_new_version
        ReleasePlan::VERSION_FILES.each { |relative| write(relative, "0.1.2\n") unless File.exist?(File.join(@root, relative)) }
        write('c/include/opentideconstants.h', "#define OTC_VERSION \"0.1.2\"\n#define OTC_VERSION_MAJOR 0\n" \
            "#define OTC_VERSION_MINOR 1\n#define OTC_VERSION_PATCH 2\n")
        write('conformance/tests/test_group_j.py', "current = '0.1.2'\nother = '0.2.0'\n")
        error = assert_raises(ReleasePlan::Error) { ReleasePlan.bump(@root, '0.1.2', '0.2.0', []) }
        assert_equal 'conformance/tests/test_group_j.py already contains 0.2.0; the bump would make it ambiguous', error.message
        assert_equal "0.1.2\n", File.read(File.join(@root, 'VERSION')), 'a refused bump writes nothing'
        # 10.2.0 or 0.2.01 is another version, not this one.
        ReleasePlan::CHANGELOGS.each { |relative| write(relative, "# Changelog\n\n## 0.1.2\n") }
        write('conformance/tests/test_group_j.py', "current = '0.1.2'\nother = '10.2.0'\n")
        refute_empty ReleasePlan.bump(@root, '0.1.2', '0.2.0', [])
    end

    def test_bump_refuses_a_lower_version
        assert_raises(ReleasePlan::Error) { ReleasePlan.bump(@root, '0.1.2', '0.1.1', []) }
    end
end
