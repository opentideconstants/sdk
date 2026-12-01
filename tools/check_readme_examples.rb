#!/usr/bin/env ruby
# Check the package READMEs against the live data service.
#
# 1. No README states one blanket licence for the data. Each package README
#    has a licence notice that links the site's licence page. No shipped
#    Python, Ruby or TypeScript library source states one either.
# 2. Every release datestamp that a README names exists on the data service.
# 3. Every TypeScript, Python and Ruby code example, and every `otc` command
#    example, runs to completion against the SDK built and installed from
#    this source copy.
#
# Usage: ruby tools/check_readme_examples.rb [--root PATH] [--work DIR]
#            [--python PYTHON] [--static-only]
require 'fileutils'
require 'net/http'
require 'open3'
require 'optparse'
require 'shellwords'
require 'timeout'
require 'tmpdir'
require 'uri'

root = File.expand_path('..', __dir__)
work = nil
python = ENV.fetch('PYTHON', 'python3')
static_only = false
OptionParser.new do |parser|
    parser.on('--root PATH', 'Check this source copy') { |path| root = File.expand_path(path) }
    parser.on('--work DIR', 'Build, install and run here (default: a new temporary folder)') { |dir| work = File.expand_path(dir) }
    parser.on('--python PYTHON', 'Python 3.10 or later for the virtual environment') { |exe| python = exe }
    parser.on('--static-only', 'Check licence text and release ids only') { static_only = true }
end.parse!
abort 'unexpected arguments' unless ARGV.empty?

BASE_URL = ENV.fetch('OPENTIDECONSTANTS_BASE_URL', 'https://data.opentideconstants.org/').sub(%r{/*\z}, '/')
LICENCE_URL = 'https://opentideconstants.org/about/#licence'
EXAMPLE_TIMEOUT = 600
READMES = {
    'README.md' => nil,
    'js/README.md' => :js,
    'python/README.md' => :python,
    'ruby/README.md' => :ruby
}.freeze

$failures = []
def pass(name)
    puts "PASS #{name}"
end

def fail!(name, detail)
    $failures << name
    puts "FAIL #{name}"
    detail.to_s.each_line.first(40).each { |line| puts "    #{line.rstrip}" }
end

def run!(name, *command, chdir:, env: {}, timeout: EXAMPLE_TIMEOUT)
    output = +''
    status = nil
    timed_out = false
    Open3.popen2e(env, *command, chdir: chdir, pgroup: true) do |stdin, out, thread|
        stdin.close
        begin
            Timeout.timeout(timeout) { output << out.read }
        rescue Timeout::Error
            Process.kill('-KILL', thread.pid) rescue nil
            timed_out = true
            output << "\ntimed out after #{timeout} s"
        end
        status = thread.value
    end
    [!timed_out && status&.success? == true, output]
end

texts = READMES.keys.to_h { |path| [path, File.read(File.join(root, path), encoding: 'UTF-8')] }

# 1. Licence statements.
blanket = /\b(?:the\s+)?data(?:\s+licen[cs]e)?(?:\s+is|\s+are|\s*:)\s+(?:licensed\s+(?:under\s+)?)?CC[\s-]BY\b/i
texts.each do |path, text|
    hits = text.lines.each_with_index.select { |line, _| line.match?(blanket) }
    if hits.empty?
        pass "#{path}: no blanket data licence"
    else
        fail! "#{path}: no blanket data licence", hits.map { |line, i| "line #{i + 1}: #{line.strip}" }.join("\n")
    end
    missing = []
    missing << "a link to #{LICENCE_URL}" unless text.include?(LICENCE_URL)
    missing << 'a statement that each constant set has its own licence' unless text.match?(/each constant set (?:carries|has) its own licen[cs]e/i)
    missing << 'a non-commercial notice' unless text.match?(/non-commercial/i)
    missing << 'the separate code licence (MIT)' unless text.match?(/\bMIT\b/)
    installs = { js: ['npm install opentideconstants'], python: ['pip install opentideconstants'],
                 ruby: ['gem install opentideconstants'] }
    wanted = READMES[path] ? installs[READMES[path]] : installs.values.flatten
    wanted.each { |line| missing << "the install line `#{line}`" unless text.include?(line) }
    missing << 'no "not released" status' if text.match?(/not released|0\.0\.0` placeholders/i)
    if missing.empty?
        pass "#{path}: licence notice"
    else
        fail! "#{path}: licence notice", "missing #{missing.join(', ')}"
    end
end

# Docstrings and comments in the shipped library sources (for example help() in Python).
sources = Dir.glob(%w[python/src/**/*.py ruby/lib/**/*.rb js/src/**/*.ts], base: root).sort
source_hits = sources.flat_map do |relative|
    File.read(File.join(root, relative), encoding: 'UTF-8').lines.each_with_index
        .select { |line, _| line.match?(blanket) }.map { |line, i| "#{relative}:#{i + 1}: #{line.strip}" }
end
if source_hits.empty?
    pass "library sources: no blanket data licence (#{sources.size} files)"
else
    fail! 'library sources: no blanket data licence', source_hits.join("\n")
end

# 2. Release datestamps named in the READMEs.
def head_status(url)
    uri = URI(url)
    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 20, read_timeout: 60) do |http|
        http.head(uri.request_uri).code.to_i
    end
rescue StandardError => error
    "#{error.class}: #{error.message}"
end

stamps = Hash.new { |hash, key| hash[key] = [] }
texts.each do |path, text|
    text.lines.each_with_index do |line, i|
        line.scan(/(?<![\d-])(20\d{6})(?![\d-])/).flatten.each { |stamp| stamps[stamp] << "#{path}:#{i + 1}" }
    end
end
stamps.sort.each do |stamp, places|
    url = "#{BASE_URL}OTC_#{stamp}.json"
    code = head_status(url)
    if code == 200
        pass "release #{stamp} exists (#{places.size} mentions)"
    else
        fail! "release #{stamp} exists", "HEAD #{url} -> #{code}\nnamed at #{places.join(', ')}"
    end
end

if static_only
    puts
    puts $failures.empty? ? 'OK' : "#{$failures.size} check(s) failed"
    exit($failures.empty? ? 0 : 1)
end

# 3. Build and install each SDK from this source copy, then run its examples.
work ||= Dir.mktmpdir('otc-readme-')
FileUtils.mkdir_p(work)
# One cache per SDK, so records one SDK fetched cannot speed up or hide another SDK's examples.
cache = File.join(work, 'cache')
FileUtils.mkdir_p(cache)
puts "work folder: #{work}"
env_for = ->(sdk) { { 'OPENTIDECONSTANTS_CACHE_DIR' => File.join(cache, sdk), 'OPENTIDECONSTANTS_OFFLINE' => nil } }

src = File.join(work, 'src')
FileUtils.rm_rf(src)
FileUtils.mkdir_p(src)
%w[js python ruby].each do |dir|
    FileUtils.mkdir_p(File.join(src, dir))
    Dir.children(File.join(root, dir)).each do |child|
        next if %w[node_modules dist build].include?(child) || child.end_with?('.egg-info')
        FileUtils.cp_r(File.join(root, dir, child), File.join(src, dir))
    end
end
FileUtils.cp(File.join(root, 'LICENSE'), src)

installed = {}

venv = File.join(work, 'venv')
ok, out = run!('python install', python, '-m', 'venv', '--clear', venv, chdir: work)
ok, out = run!('python install', File.join(venv, 'bin', 'python'), '-m', 'pip', 'install', '--quiet', File.join(src, 'python'), chdir: work) if ok
if ok
    pass 'python: pip install from source'
    installed[:python] = File.join(venv, 'bin', 'python')
else
    fail! 'python: pip install from source', out
end

js_app = File.join(work, 'js-app')
ok, out = run!('js build', 'npm', 'ci', '--no-audit', '--no-fund', chdir: File.join(src, 'js'))
ok, out = run!('js pack', 'npm', 'pack', '--pack-destination', work, chdir: File.join(src, 'js')) if ok
tgz = Dir.glob(File.join(work, 'opentideconstants-*.tgz')).max_by { |path| File.mtime(path) }
if ok && tgz
    FileUtils.rm_rf(js_app)
    FileUtils.mkdir_p(js_app)
    File.write(File.join(js_app, 'package.json'), %({"name":"readme-check","private":true,"type":"module"}\n))
    ok, out = run!('js install', 'npm', 'install', '--no-audit', '--no-fund', tgz, chdir: js_app)
end
if ok && tgz
    pass 'js: npm pack and install from source'
    installed[:js] = js_app
else
    fail! 'js: npm pack and install from source', out
end

gems = File.join(work, 'gems')
gem_file = File.join(work, 'opentideconstants.gem')
ok, out = run!('ruby build', 'gem', 'build', 'opentideconstants.gemspec', '--output', gem_file, chdir: File.join(src, 'ruby'))
ok, out = run!('ruby install', 'gem', 'install', '--local', '--no-document', '--install-dir', gems, gem_file, chdir: work) if ok
if ok
    pass 'ruby: gem build and install from source'
    installed[:ruby] = gems
else
    fail! 'ruby: gem build and install from source', out
end

# A release bundle in data/ for the examples that open a local file.
bundle = File.join(work, 'bundle')
FileUtils.mkdir_p(bundle)
%w[jsonl.gz jsonl.gz.gzi index-v1.json.gz station-index.json.gz meta.json sha256].each do |suffix|
    stamp = '20261130'
    name = "OTC_#{stamp}.#{suffix}"
    target = File.join(bundle, name)
    next if File.size?(target)
    uri = URI("#{BASE_URL}#{name}")
    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', read_timeout: 300) do |http|
        http.request_get(uri.request_uri) do |response|
            raise "GET #{uri} -> #{response.code}" unless response.code == '200'
            File.open("#{target}.part", 'wb') { |file| response.read_body { |chunk| file.write(chunk) } }
        end
    end
    File.rename("#{target}.part", target)
end

def blocks(text, languages)
    text.scan(/^```([A-Za-z]*)[^\n]*\n(.*?)^```/m).select { |lang, _| languages.include?(lang) }.map(&:last)
end

# An example that downloads its own bundle gets an empty folder; the others get data/ with the release bundle.
def example_dir(work, label, code)
    dir = File.join(work, 'examples', label)
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    FileUtils.ln_s(File.join(work, 'bundle'), File.join(dir, 'data')) unless code.include?('download(')
    dir
end

if installed[:js]
    blocks(texts['js/README.md'], %w[js ts javascript typescript]).each_with_index do |code, i|
        label = "js-#{i + 1}"
        dir = example_dir(work, label, code)
        FileUtils.ln_s(File.join(installed[:js], 'node_modules'), File.join(dir, 'node_modules'))
        # A fragment that uses an open client runs inside one; a fragment without its import gets it.
        unless code.include?('OpenTideConstants.open')
            code = "const otc = await OpenTideConstants.open();\ntry {\n#{code}} finally {\n    otc.close();\n}\n"
        end
        code = "import { OpenTideConstants } from \"opentideconstants\";\n#{code}" unless code.match?(/^import /)
        File.write(File.join(dir, 'example.mjs'), code)
        ok, out = run!(label, 'node', 'example.mjs', chdir: dir, env: env_for.call('js'))
        ok ? pass("js/README.md example #{i + 1}") : fail!("js/README.md example #{i + 1}", out)
    end
    otc = File.join(installed[:js], 'node_modules', '.bin', 'otc')
    blocks(texts['js/README.md'], %w[sh]).each_with_index do |code, i|
        commands = code.gsub(/\\\n\s*/, ' ').lines.map(&:strip).select { |line| line.start_with?('otc ') }
        next if commands.empty?
        dir = File.join(work, 'examples', "js-sh-#{i + 1}")
        FileUtils.rm_rf(dir)
        FileUtils.mkdir_p(dir)
        commands.each do |command|
            argv = command.shellsplit.drop(1)
            name = "js/README.md command: #{command}"
            if argv.first == 'serve'
                argv = argv.map { |arg| arg == '8787' ? '0' : arg }
                output = +''
                ok = false
                Open3.popen2e(env_for.call('js'), otc, *argv, chdir: dir, pgroup: true) do |stdin, out, thread|
                    stdin.close
                    begin
                        Timeout.timeout(120) do
                            while (line = out.gets)
                                output << line
                                break ok = true if line.include?('http://127.0.0.1:')
                            end
                        end
                    rescue Timeout::Error
                        output << "\ntimed out waiting for the listening URL"
                    end
                    Process.kill('-TERM', thread.pid) rescue nil
                    thread.value
                end
                ok ? pass(name) : fail!(name, output)
            else
                ok, out = run!(name, otc, *argv, chdir: dir, env: env_for.call('js'))
                ok ? pass(name) : fail!(name, out)
            end
        end
    end
end

if installed[:python]
    blocks(texts['python/README.md'], %w[python py]).each_with_index do |code, i|
        label = "python-#{i + 1}"
        dir = example_dir(work, label, code)
        code = "from opentideconstants import OpenTideConstants\n#{code}" unless code.include?('import')
        File.write(File.join(dir, 'example.py'), code)
        ok, out = run!(label, installed[:python], '-I', 'example.py', chdir: dir, env: env_for.call('python'))
        ok ? pass("python/README.md example #{i + 1}") : fail!("python/README.md example #{i + 1}", out)
    end
end

if installed[:ruby]
    env = env_for.call('ruby').merge('GEM_HOME' => installed[:ruby], 'GEM_PATH' => installed[:ruby], 'RUBYOPT' => nil, 'BUNDLE_GEMFILE' => nil)
    blocks(texts['ruby/README.md'], %w[ruby rb]).each_with_index do |code, i|
        label = "ruby-#{i + 1}"
        dir = example_dir(work, label, code)
        code = "require \"opentideconstants\"\n#{code}" unless code.include?('require "opentideconstants"')
        File.write(File.join(dir, 'example.rb'), code)
        ok, out = run!(label, 'ruby', 'example.rb', chdir: dir, env: env)
        ok ? pass("ruby/README.md example #{i + 1}") : fail!("ruby/README.md example #{i + 1}", out)
    end
end

puts
puts $failures.empty? ? 'OK' : "#{$failures.size} check(s) failed"
exit($failures.empty? ? 0 : 1)
