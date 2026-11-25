#!/usr/bin/env ruby
require "json"
require "optparse"

# Names are derived from canonical inputs. Existing Swift signatures remain source
# data for the shared native type translation; no Kotlin declarations are authored.
class NativeNames
    KOTLIN_RESERVED = %w[as break class continue do else false for fun if in interface is null object package return super this throw true try typealias typeof val var when while].freeze
    SWIFT_RESERVED = %w[associatedtype class deinit enum extension fileprivate func import init inout internal let operator private protocol public rethrows static struct subscript typealias var break case continue default defer do else fallthrough for guard if in repeat return switch where while as catch false is nil super self Self throw throws true try].freeze
    SUSPEND = %w[open releases latest check_for_update update download prune].freeze
    START_MARKER = "<!-- BEGIN GENERATED NATIVE NAMES -->".freeze
    END_MARKER = "<!-- END GENERATED NATIVE NAMES -->".freeze

    def initialize(source)
        @source = source
    end

    def camel(name)
        parts = name.split(/[^A-Za-z0-9]+/)
        parts.first.to_s + parts.drop(1).map { |part| part.sub(/\A./, &:upcase) }.join
    end

    def pascal(name)
        camel(name).sub(/\A./, &:upcase)
    end

    def native_name(name, language, path, exceptions)
        derived = camel(name)
        reserved = language == "kotlin" ? KOTLIN_RESERVED : SWIFT_RESERVED
        return derived unless reserved.include?(derived)

        escaped = "`#{derived}`"
        exceptions << { "path" => path, "language" => language, "canonical" => name,
            "native" => escaped, "reason" => "reserved word" }
        escaped
    end

    def kotlin_type(swift)
        return "Unit" if swift == "()"
        return "Iterator<Station>" if swift == "() throws -> Station?"
        return "((String) -> Unit)?" if swift == "((String) -> Void)?"
        return "#{kotlin_type(swift[0...-1])}?" if swift.end_with?("?")
        if swift.start_with?("[") && swift.end_with?("]")
            inner = swift[1...-1]
            key, value = inner.split(/\s+:\s+/, 2)
            return value ? "Map<#{kotlin_type(key)}, #{kotlin_type(value)}>" : "List<#{kotlin_type(inner)}>"
        end
        { "Int64" => "Long", "Bool" => "Boolean", "Date" => "Instant",
          "JSONValue" => "JsonValue", "OpenTideConstantsError" => "OpenTideConstantsException" }.fetch(swift, swift)
    end

    def canonical_type(type, row)
        return "Unit" if type.nil?
        return "#{canonical_type(type[0...-5], row)}?" if type.end_with?("|null")
        return "List<#{canonical_type(type[0...-2], row)}>" if type.end_with?("[]")
        return pascal(row.fetch("enum")) if type == "enum" || type == "enum[]"
        return pascal(type.delete_prefix("enum:")) if type.start_with?("enum:")
        return "Map<String, JsonValue>" if type.start_with?("map<")
        return "List<Long>" if type == "[integer, integer]"
        { "string" => "String", "path" => "String", "url" => "String", "datestamp" => "String",
          "datestamp_or_latest" => "String", "boolean" => "Boolean", "integer" => "Long",
          "number" => "Double", "seconds" => "Double", "instant" => "Instant", "time" => "Instant",
          "datetime" => "Instant", "Time" => "Instant", "object" => "JsonValue", "any" => "JsonValue",
          "Error" => "OpenTideConstantsException", "Client" => "OpenTideConstants",
          "Station|string" => "Station", "DatumInfo|DatumInfo[]" => "DatumsResult",
          "logger" => "((String) -> Unit)" }.fetch(type, type)
    end

    def default_value(row, type)
        if row.key?("swift_default")
            value = row["swift_default"]
            return nil if value.nil?
            return "null" if value == "nil"
            return "listOf(#{pascal(row.fetch('enum'))}.#{value[2...-1].upcase})" if value.start_with?("[.")
            return "#{pascal(row.fetch('enum'))}.#{value[1..-1].upcase}" if value.start_with?(".")
            return value == "86400" && type == "Double" ? "86400.0" : value
        end
        return nil unless row.key?("default")
        return "null" if row["default"].nil?
        JSON.generate(row["default"])
    end

    def generate
        result = Marshal.load(Marshal.dump(@source))
        exceptions = []
        result.fetch("objects").each do |owner, object|
            reject_extra_columns(object, "objects.#{owner}", %w[kotlin swift])
            object["kotlin"] = owner == "Client" ? "OpenTideConstants" : owner
            object["swift"] = owner == "Client" ? "OpenTideConstants" : owner
            object.fetch("members").each do |row|
                path = "objects.#{owner}.#{row.fetch('name')}"
                map_row(row, path, exceptions)
                row["kotlin_suspend"] = !!row["kotlin"] && owner == "Client" && SUSPEND.include?(row["name"]) if row["kind"] == "method"
                row.fetch("args", []).each { |arg| map_row(arg, "#{path}.args.#{arg.fetch('name')}", exceptions) }
            end
        end
        result.fetch("filters").each do |row|
            path = "filters.#{row.fetch('name')}"
            row["swift"] = native_name(row.fetch("name"), "swift", path, exceptions)
            # Existing native filter signatures accept raw strings, including unknown values.
            row["swift_type"] = row["type"] == "boolean" ? "Bool" : "String?"
            row["swift_default"] = row["default"].nil? ? "nil" : JSON.generate(row["default"])
            map_row(row, path, exceptions)
        end
        result.fetch("errors").each do |row|
            reject_extra_columns(row, "errors.#{row.fetch('code')}", %w[kotlin kotlin_fields swift])
            row["kotlin"] = row["class"]&.sub(/Error\z/, "Exception")
            row["swift"] = row["class"] ? native_name(row.fetch("code"), "swift", "errors.#{row.fetch('code')}", exceptions) : nil
            row["kotlin_fields"] = row.fetch("fields").to_h { |name| [name, native_name(name, "kotlin", "errors.#{row.fetch('code')}.#{name}", exceptions)] }
        end
        naming = result.fetch("naming")
        reject_extra_columns(naming, "naming", %w[kotlin kotlin_enums kotlin_json_value_string swift swift_enum_types swift_enum_cases swift_enums])
        naming["kotlin"] = "Package org.opentideconstants; Client is OpenTideConstants; other objects PascalCase. Members, arguments, options, filters and fields lowerCamelCase; predicates are properties. Canonical JSON keys remain snake_case. Read-only List<T>/Map<K,V>; Instant floors to whole seconds; Swift Int64 maps to Long; raw JSON is JsonValue. Error suffix becomes Exception. Only Client open/releases/latest/checkForUpdate/update/download/prune suspend; queries, iterators, predictions, verify/cachedReleases/close remain synchronous. Android iff java.vm.name == Dalvik; Android cache is java.io.tmpdir/opentideconstants/v1; other JVMs retain desktop defaults and explicit/environment precedence."
        %w[kotlin swift].each do |language|
            naming["#{language}_enums"] = result.fetch("enums").to_h do |name, values|
                type = language == "swift" ? naming.fetch("swift_enum_types", {}).fetch(name, pascal(name)) : pascal(name)
                type = "QcFlagName" if language == "kotlin" && name == "qc_flag"
                cases = values.to_h do |value|
                    native = language == "kotlin" ? value.gsub(/[^A-Za-z0-9]+/, "_").upcase : native_name(value.downcase, language, "enums.#{name}.#{value}", exceptions)
                    [value, native]
                end
                [name, { "type" => type, "values" => cases, "unknown" => language == "kotlin" ? "OTHER" : "other" }]
            end
        end
        naming["native_name_exceptions"] = exceptions
        result
    end

    def map_row(row, path, exceptions)
        allowed = %w[kotlin kotlin_type kotlin_default kotlin_one_info_type]
        allowed << "kotlin_suspend" if row["kind"] == "method"
        allowed += %w[swift swift_type swift_default swift_returns swift_async swift_declarations swift_forwarded_to_client]
        reject_extra_columns(row, path, allowed)
        if row.key?("languages") && !row.fetch("languages").include?("swift") && !row.fetch("languages").include?("kotlin")
            row["kotlin"] = row["kotlin_type"] = row["kotlin_default"] = nil
            row.delete("swift")
            return
        end
        row["swift"] = native_name(row.fetch("name"), "swift", path, exceptions)
        row["kotlin"] = native_name(row.fetch("name"), "kotlin", path, exceptions)
        swift_type = row["swift_type"] || row["swift_returns"]
        type = swift_type ? kotlin_type(swift_type) : canonical_type(row["type"] || row["returns"], row)
        type = "ZonedDateTime?" if row["name"] == "local_datetime" && row["returns"] == "datetime|null"
        type += "?" if row["nullable"] && !type.end_with?("?")
        row["kotlin_type"] = type
        row["kotlin_default"] = default_value(row, type)
    end

    def reject_extra_columns(row, path, allowed)
        extra = row.keys.grep(/\A(?:kotlin|swift)(?:_|\z)/) - allowed
        raise ArgumentError, "extra hand mapping at #{path}: #{extra.join(', ')}" unless extra.empty?
    end

    def differences
        expected = generate
        differences_at(@source, expected)
    end

    def differences_at(actual, expected, path = "api")
        return [] if actual == expected
        if actual.is_a?(Hash) && expected.is_a?(Hash)
            return (actual.keys | expected.keys).flat_map do |key|
                child_path = "#{path}.#{key}"
                actual.key?(key) && expected.key?(key) ? differences_at(actual[key], expected[key], child_path) : [child_path]
            end
        end
        if actual.is_a?(Array) && expected.is_a?(Array) && actual.length == expected.length
            return actual.each_index.flat_map { |index| differences_at(actual[index], expected[index], "#{path}[#{index}]") }
        end
        [path]
    end

    def platform_default_problems(shape, document)
        api_ref = "api.json#/objects/Client/members/0/args/2"
        shape_ref = "native-shape.json#/concepts/0/platform_default_contract"
        row_id = "cache-dir-platform-defaults-v1"
        problems = []
        open = @source.fetch("objects").fetch("Client").fetch("members").fetch(0)
        cache = open.fetch("args").fetch(2)
        rule = cache.fetch("platform_defaults")
        problems << "platform-defaults.api_ref does not resolve to Client.open cache_dir" unless open["name"] == "open" && cache["name"] == "cache_dir"
        problems << "platform-defaults approved Android predicate changed" unless rule.dig("android", "predicate") == { "property" => "java.vm.name", "equals" => "Dalvik" }
        problems << "platform-defaults approved Android cache default changed" unless rule.dig("android", "default") == "${java.io.tmpdir}/opentideconstants/v1"
        problems << "platform-defaults approved cache precedence changed" unless rule["precedence"] == ["explicit cache_dir", "OPENTIDECONSTANTS_CACHE_DIR", "platform cache directory"]
        problems << "platform-defaults approved desktop default changed" unless rule.dig("desktop_jvm", "default") == "common desktop platform cache directory"
        problems << "platform-defaults approved source row_id changed" unless rule["id"] == row_id
        concept = shape.fetch("concepts").fetch(0)
        link = concept.fetch("platform_default_contract")
        unless concept["name"] == "platform_defaults" && concept["shape"] == { "type_ref" => "EffectiveOptions", "nullable" => false } &&
                link["api_ref"] == api_ref && link["row_id"] == row_id &&
                shape.dig("type_definitions", "EffectiveOptions", "members") == ["Client.open"]
            problems << "platform-defaults B02 link is inconsistent with the shared cache_dir row"
        end
        header = { "suite_version" => @source.fetch("suite_version"), "group" => "platform-defaults",
            "description" => "Generated shared B02 contract vectors; no JVM/ART runtime execution credit.",
            "api_ref" => api_ref, "native_shape_ref" => shape_ref, "row_id" => row_id }
        return problems + ["platform-defaults must be a closed JSON object"] unless document.is_a?(Hash)
        problems << "platform-defaults has missing or extra document fields" unless document.keys.sort == (header.keys + ["cases"]).sort
        header.each { |key, value| problems << "platform-defaults.#{key} does not match the shared source" unless document[key] == value }
        cases = document["cases"]
        return problems + ["platform-defaults.cases must contain exactly four vectors"] unless cases.is_a?(Array) && cases.length == 4
        specifications = [
            ["hotspot", ["kotlin"], "OpenJDK 64-Bit Server VM", "/contract/temporary", nil, {}],
            ["art", ["kotlin-android"], "Dalvik", "/contract/app-cache", nil, {}],
            ["explicit-precedence", ["kotlin", "kotlin-android"], "Dalvik", "/contract/app-cache", "/contract/explicit-cache", { "OPENTIDECONSTANTS_CACHE_DIR" => "/contract/environment-cache" }],
            ["environment-precedence", ["kotlin", "kotlin-android"], "Dalvik", "/contract/app-cache", nil, { "OPENTIDECONSTANTS_CACHE_DIR" => "/contract/environment-cache" }]
        ]
        specifications.each_with_index do |(suffix, runtimes, vm, temporary, explicit, environment), index|
            id = "platform-defaults/#{suffix}"
            row = cases[index]
            unless row.is_a?(Hash) && row.keys.sort == %w[id intended_runtimes input expected].sort
                problems << "#{id} has missing or extra vector fields"
                next
            end
            problems << "#{id}.id is missing, extra, reordered or duplicated" unless row["id"] == id
            problems << "#{id}.intended_runtimes is inconsistent" unless row["intended_runtimes"] == runtimes
            input = { "properties" => { "java.vm.name" => vm, "java.io.tmpdir" => temporary },
                "desktop_cache_dir" => "/contract/desktop-cache", "explicit_cache_dir" => explicit, "environment" => environment }
            problems << "#{id}.input differs from the approved fixed vector" unless row["input"] == input
            expected = row["expected"]
            unless expected.is_a?(Hash) && expected.keys.sort == %w[android cache_dir]
                problems << "#{id}.expected has missing or extra fields"
                next
            end
            # Evaluate the approved rule independently of the generated expectations.
            android = input.fetch("properties").fetch("java.vm.name") == "Dalvik"
            platform = android ? File.join(input.fetch("properties").fetch("java.io.tmpdir"), "opentideconstants", "v1") : input.fetch("desktop_cache_dir")
            selected = input["explicit_cache_dir"] || input.fetch("environment")["OPENTIDECONSTANTS_CACHE_DIR"] || platform
            problems << "#{id}.expected.android contradicts the approved predicate" unless expected["android"] == android
            problems << "#{id}.expected.cache_dir contradicts the approved precedence/default" unless expected["cache_dir"] == selected
        end
        problems
    rescue KeyError, IndexError, NoMethodError, TypeError => error
        problems + ["platform-defaults unresolved API/B02 source: #{error.message}"]
    end

    def readme_table
        generated = generate
        rows = []
        generated.fetch("objects").each do |owner, object|
            rows << [owner, object.fetch("kotlin")]
            object.fetch("members").each do |row|
                rows << ["#{owner}.#{row.fetch('name')}", row.fetch("kotlin") || "(not applicable)"]
                row.fetch("args", []).each { |arg| rows << ["#{owner}.#{row.fetch('name')}.#{arg.fetch('name')}", arg.fetch("kotlin")] }
            end
        end
        datums = generated.fetch("objects").fetch("Release").fetch("members").find { |member| member["name"] == "datums" }
        rows << ["DatumsResult.One.info", datums.fetch("kotlin_one_info_type")]
        generated.fetch("filters").each { |row| rows << ["filters.#{row.fetch('name')}", row.fetch("kotlin")] }
        generated.fetch("errors").each do |row|
            fallback = row["languages"] == ["c"] ? "(not applicable)" : "(returns null)"
            rows << ["errors.#{row.fetch('code')}", row["kotlin"] || fallback]
        end
        generated.dig("naming", "kotlin_enums").each do |name, enum|
            rows << ["enums.#{name}", enum.fetch("type")]
            enum.fetch("values").each { |value, native| rows << ["enums.#{name}.#{value}", native] }
            rows << ["enums.#{name}.(unknown)", enum.fetch("unknown")]
        end
        ([START_MARKER, "| Canonical name | Kotlin name |", "| --- | --- |"] +
            rows.map { |canonical, native| "| #{canonical} | #{native} |" } + [END_MARKER, ""]).join("\n")
    end
end

if $PROGRAM_NAME == __FILE__
    options = { api: File.expand_path("../api.json", __dir__) }
    parser = OptionParser.new do |opts|
        opts.on("--check") { options[:check] = true }
        opts.on("--api PATH") { |path| options[:api] = path }
        opts.on("--readme PATH") { |path| options[:readme] = path }
    end
    begin
        parser.parse!
        raise ArgumentError, "unexpected arguments: #{ARGV.join(' ')}" unless ARGV.empty?
        generator = NativeNames.new(JSON.parse(File.read(options[:api])))
        differences = generator.differences
        if options[:check]
            differences.each { |path| warn "stale native mapping: #{path}" }
            exit 1 unless differences.empty?
            canonical = File.join(File.dirname(options[:api]), "canonical")
            shape = JSON.parse(File.read(File.join(canonical, "native-shape.json")))
            document = JSON.parse(File.read(File.join(canonical, "platform-default-cases.json")))
            platform_problems = generator.platform_default_problems(shape, document)
            platform_problems.each { |problem| warn problem }
            exit 1 unless platform_problems.empty?
        else
            File.write(options[:api], JSON.pretty_generate(generator.generate, indent: " ").gsub(/\[\n\s*\]/, "[]").gsub(/\{\n\s*\}/, "{}") + "\n")
        end
        if options[:readme]
            path = options[:readme]
            content = File.read(path)
            block = generator.readme_table.rstrip
            pattern = /#{Regexp.escape(NativeNames::START_MARKER)}.*?#{Regexp.escape(NativeNames::END_MARKER)}/m
            count = content.scan(pattern).length
            raise ArgumentError, "README needs exactly one generated native-name marker pair" unless count == 1
            updated = content.sub(pattern, block)
            if options[:check]
                abort "stale generated native-name README table: #{path}" unless content == updated
            else
                File.write(path, updated)
            end
        end
        puts "native names #{options[:check] ? 'check PASS' : 'generated'}"
    rescue ArgumentError, JSON::ParserError, KeyError, Errno::ENOENT => error
        warn error.message
        exit 1
    end
end
