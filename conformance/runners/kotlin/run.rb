require "digest"

# Build the isolated runner first, then supply its classes and runtime dependencies.
# The SDK jar is always selected separately so the hello identifies the loaded SDK.
begin
    raise ArgumentError, "run.rb takes no arguments" unless ARGV.empty?

    root = File.expand_path("../../..", __dir__)
    version = File.read(File.join(root, "VERSION")).strip
    raise ArgumentError, "root VERSION is empty" if version.empty?

    sdk = File.realpath(ENV.fetch("OTC_KOTLIN_SDK_JAR", File.join(root, "kotlin/build/libs/opentideconstants-#{version}.jar")))
    classpath = ENV.fetch("OTC_KOTLIN_RUNNER_CLASSPATH")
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
