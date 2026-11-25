require "digest"

# Build the isolated runner first, then supply its classes and runtime dependencies.
# The SDK jar is always selected separately so the hello identifies the loaded SDK.
begin
    installed = ARGV == ["--installed"]
    android = ARGV == ["--android"]
    raise ArgumentError, "run.rb accepts only --installed or --android" unless ARGV.empty? || installed || android
    exec('ruby', File.join(__dir__, 'android_runner.rb')) if android

    root = File.expand_path("../../..", __dir__)
    version = File.read(File.join(root, "VERSION")).strip
    raise ArgumentError, "root VERSION is empty" if version.empty?

    if installed
        sdk_path = File.join(root, "kotlin/build/test-repository/org/opentideconstants/opentideconstants", version, "opentideconstants-#{version}.jar")
        sdk = File.realpath(sdk_path)
        gradle = File.join(root, "kotlin/gradlew")
        project = File.join(root, "kotlin")
        gradle_env = ENV["OTC_GRADLE_JAVA_HOME"] ? {"JAVA_HOME" => ENV.fetch("OTC_GRADLE_JAVA_HOME")} : {}
        built = system(gradle_env, gradle, "-p", project, "--offline", "--dependency-verification", "strict", "--no-daemon",
            "--max-workers=2", "-PotcInstalledRunner=true", ":kotlin-conformance:writeInstalledRunnerClasspath", out: $stderr, err: $stderr)
        raise "installed runner build failed" unless built
        classpath = File.read(File.join(project, "build/installed-runner-classpath.txt"))
    else
        sdk = File.realpath(ENV.fetch("OTC_KOTLIN_SDK_JAR", File.join(root, "kotlin/build/libs/opentideconstants-#{version}.jar")))
        classpath = ENV.fetch("OTC_KOTLIN_RUNNER_CLASSPATH")
    end
    raise ArgumentError, "OTC_KOTLIN_RUNNER_CLASSPATH is empty" if classpath.empty?

    java = ENV["JAVA_HOME"] ? File.join(ENV.fetch("JAVA_HOME"), "bin/java") : "java"
    exec(java, "-Xmx256m", "-Dfile.encoding=UTF-8",
        "-Dotc.sdk.version=#{version}", "-Dotc.sdk.sha256=#{Digest::SHA256.file(sdk).hexdigest}",
        "-cp", ([sdk] + classpath.split(File::PATH_SEPARATOR)).join(File::PATH_SEPARATOR),
        "org.opentideconstants.conformance.RunnerKt")
rescue StandardError => error
    warn "cannot launch the Kotlin SDK runner: #{error.class}: #{error.message}"
    exit 3
end
