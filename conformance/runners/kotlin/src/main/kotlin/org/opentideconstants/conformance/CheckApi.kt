package org.opentideconstants.conformance

import com.google.gson.JsonObject
import java.io.File
import java.lang.invoke.MethodHandles
import java.lang.invoke.MethodType
import java.lang.reflect.Modifier
import java.net.URLClassLoader
import java.util.jar.JarFile
import kotlin.metadata.*
import kotlin.metadata.jvm.*
import kotlin.system.exitProcess

private data class Parameter(val name: String, val type: String, val default: Boolean = false)
private data class Member(
    val name: String,
    val type: String,
    val parameters: List<Parameter>? = null,
    val suspend: Boolean = false,
    val mutable: Boolean = false,
    val visibility: Visibility = Visibility.PUBLIC
) {
    val key: String get() = name + (parameters?.joinToString(prefix = "(", postfix = ")") { it.name } ?: "")
}
private data class Shape(
    val members: MutableList<Member> = mutableListOf(),
    val constructors: MutableList<List<Parameter>> = mutableListOf(),
    val supers: Set<String> = setOf("Any"),
    val kind: ClassKind = ClassKind.CLASS,
    val sealed: Boolean = false,
    val entries: Set<String> = emptySet(),
    val visibility: Visibility = Visibility.PUBLIC
)

private fun JsonObject.text(key: String): String? = get(key)?.takeUnless { it.isJsonNull }?.asString
private fun JsonObject.flag(key: String): Boolean = get(key)?.takeUnless { it.isJsonNull }?.asBoolean ?: false
private fun JsonObject.rows(key: String): List<JsonObject> = getAsJsonArray(key)?.map { it.asJsonObject } ?: emptyList()
private fun JsonObject.table(key: String): Map<String, JsonObject> = getAsJsonObject(key)?.entrySet()?.associate { it.key to it.value.asJsonObject } ?: emptyMap()
private fun nativeName(row: JsonObject, location: String): String =
    requireNotNull(row.text("kotlin")) { "$location: missing required kotlin name" }.also {
        require(it.matches(Regex("[A-Za-z_][A-Za-z_0-9]*"))) { "$location: unsupported Kotlin name $it" }
    }
private fun applicable(row: JsonObject): Boolean {
    if (row.has("kotlin") && row.get("kotlin").isJsonNull) return false
    val languages = row.getAsJsonArray("languages") ?: return true
    return languages.any { it.asString == "swift" || it.asString == "kotlin" }
}
private fun compact(type: String): String = type.filterNot(Char::isWhitespace)

/** Independent manifest projection. This tool never reads SDK sources or generator output. */
private fun expected(api: JsonObject): Map<String, Shape> {
    val result = linkedMapOf<String, Shape>()
    val objects = api.table("objects")
    require(objects.isNotEmpty()) { "manifest has no objects" }
    fun put(name: String, shape: Shape): Shape {
        require(result.put(name, shape) == null) { "duplicate manifest type $name" }
        return shape
    }
    val forwarded = objects["Release"]?.rows("members")?.filter {
        it.flag("forwarded_to_client") || it.flag("swift_forwarded_to_client")
    } ?: emptyList()
    for ((canonical, row) in objects) {
        val owner = nativeName(row, canonical)
        val shape = put(owner, Shape(supers = if (canonical == "Client") setOf("AutoCloseable") else setOf("Any")))
        val members = row.rows("members") + if (canonical == "Client") forwarded else emptyList()
        for (member in members.filter(::applicable)) {
            val name = nativeName(member, "$canonical.${member.text("name")}")
            val type = compact(requireNotNull(member.text("kotlin_type")) { "$owner.$name: missing kotlin_type" })
            val target = if (member.flag("static")) result.getOrPut("$owner.Companion") { Shape(kind = ClassKind.COMPANION_OBJECT) } else shape
            if (member.text("kind") != "method") {
                target.members.add(Member(name, type))
                continue
            }
            val arguments = member.rows("args").filter(::applicable) +
                if (member.flag("filters")) api.rows("filters").filter(::applicable) else emptyList()
            val parameters = arguments.map { argument ->
                val label = nativeName(argument, "$owner.$name parameter")
                Parameter(label, compact(requireNotNull(argument.text("kotlin_type")) { "$owner.$name.$label: missing kotlin_type" }), !argument.flag("required"))
            }
            target.members.add(Member(name, type, parameters, member.flag("kotlin_suspend")))
            val stationIndex = arguments.indexOfFirst { it.text("type") == "Station|string" }
            if (stationIndex >= 0) {
                require(arguments.count { it.text("type") == "Station|string" } == 1) { "$owner.$name: unsupported multiple Station|string parameters" }
                target.members.add(Member(name, type, parameters.mapIndexed { index, parameter ->
                    if (index == stationIndex) parameter.copy(name = "stationId", type = "String") else parameter
                }, member.flag("kotlin_suspend")))
            }
        }
    }
    val enumMappings = api.getAsJsonObject("naming")?.table("kotlin_enums") ?: emptyMap()
    for ((canonical, values) in api.getAsJsonObject("enums")?.entrySet() ?: emptySet()) {
        val mapping = requireNotNull(enumMappings[canonical]) { "enum $canonical: missing kotlin_enums mapping" }
        val owner = requireNotNull(mapping.text("type")) { "enum $canonical: missing native type" }
        val cases = mapping.getAsJsonObject("values") ?: error("enum $canonical: missing cases")
        val entries = values.asJsonArray.map { value ->
            requireNotNull(cases.get(value.asString)?.asString) { "enum $canonical: missing case ${value.asString}" }
        }.toSet() + requireNotNull(mapping.text("unknown")) { "enum $canonical: missing unknown case" }
        put(owner, Shape(kind = ClassKind.ENUM_CLASS, supers = setOf("Enum<$owner>"), entries = entries)).members.add(Member("value", "String"))
    }
    val errorBase = api.getAsJsonObject("error_base_class")?.text("kotlin")
    if (errorBase != null) {
        put(errorBase, Shape(supers = setOf("Exception"))).members.addAll(listOf(Member("code", "String"), Member("fields", "Map<String,Any?>")))
        for (error in api.rows("errors").filter(::applicable)) {
            if (error.text("class") != null) put(nativeName(error, "error ${error.text("code")}"), Shape(supers = setOf(errorBase)))
        }
    }
    val constants = constantRows(api)
    if (constants.isNotEmpty()) {
        val top = put("<package>", Shape())
        for (row in constants) {
            top.members.add(Member(nativeName(row, "constant"), compact(requireNotNull(row.text("kotlin_type")) { "constant: missing kotlin_type" })))
        }
    }
    val usedTypes = result.values.flatMap { it.members }.flatMap { listOf(it.type) + (it.parameters?.map(Parameter::type) ?: emptyList()) }
    if (usedTypes.any { Regex("\\bJsonValue\\b").containsMatchIn(it) }) {
        require(api.getAsJsonObject("naming")?.text("kotlin_json_value_string") != null) { "missing Kotlin JsonValue accessor contract" }
        put("JsonValue", Shape(sealed = true)).members.add(Member("string", "String?", listOf(Parameter("key", "String"))))
    }
    if (usedTypes.any { Regex("\\bDatumsResult\\b").containsMatchIn(it) }) {
        put("DatumsResult", Shape(sealed = true))
        put("DatumsResult.One", Shape(supers = setOf("DatumsResult"))).apply {
            val datums = requireNotNull(objects["Release"]?.rows("members")?.singleOrNull { it.text("name") == "datums" })
            members.add(Member("info", compact(requireNotNull(datums.text("kotlin_one_info_type")))))
        }
        put("DatumsResult.All", Shape(supers = setOf("DatumsResult"))).apply {
            members.add(Member("infos", "List<DatumInfo>"))
        }
    }
    result.forEach { (owner, shape) ->
        require(shape.members.map(Member::key).distinct().size == shape.members.size) { "$owner: duplicate projected member" }
    }
    return result
}

private fun typeName(type: KmType): String {
    val alias = (type.abbreviatedType?.classifier as? KmClassifier.TypeAlias)?.name
    val standardAlias = mapOf("kotlin/AutoCloseable" to "java/lang/AutoCloseable", "kotlin/Exception" to "java/lang/Exception")
    require(type.flexibleTypeUpperBound == null && (type.abbreviatedType == null ||
        standardAlias[alias] == (type.classifier as? KmClassifier.Class)?.name)) { "unsupported abbreviated/platform type ${type.classifier}" }
    val classifier = type.classifier as? KmClassifier.Class ?: error("unsupported type classifier ${type.classifier}")
    val name = classifier.name
        .removePrefix("org/opentideconstants/")
        .removePrefix("kotlin/collections/")
        .removePrefix("kotlin/")
        .removePrefix("java/lang/")
        .removePrefix("java/time/")
    val arguments = type.arguments.map { projection ->
        val child = projection.type ?: error("unsupported star projection")
        require(projection.variance == KmVariance.INVARIANT) { "unsupported type variance" }
        typeName(child)
    }
    val function = Regex("Function(\\d+)").matchEntire(name)
    val rendered = if (function != null) {
        require(arguments.size == function.groupValues[1].toInt() + 1) { "unsupported function type" }
        val body = arguments.dropLast(1).joinToString(prefix = "(", postfix = ")") + "->" + arguments.last()
        if (type.isNullable) "($body)" else body
    } else name + if (arguments.isEmpty()) "" else arguments.joinToString(prefix = "<", postfix = ">", separator = ",")
    return rendered + if (type.isNullable) "?" else ""
}
private fun parameters(values: List<KmValueParameter>): List<Parameter> = values.map {
    require(it.varargElementType == null) { "unsupported vararg ${it.name}" }
    Parameter(it.name, compact(typeName(it.type)), it.declaresDefaultValue)
}
private fun visible(visibility: Visibility): Boolean = visibility == Visibility.PUBLIC || visibility == Visibility.PROTECTED

private class Artifact(private val file: File, private val directory: Boolean) : AutoCloseable {
    private val loader: URLClassLoader
    val names: List<String>
    init {
        require(if (directory) file.isDirectory else file.isFile && file.extension == "jar") { "missing/unsupported compiled artifact" }
        names = if (directory) file.walkTopDown().filter { it.isFile && it.extension == "class" }.map { it.relativeTo(file).invariantSeparatorsPath.removeSuffix(".class").replace('/', '.') }.toList()
        else JarFile(file).use { jar -> jar.entries().asSequence().filter { !it.isDirectory && it.name.endsWith(".class") }.map { it.name.removeSuffix(".class").replace('/', '.') }.toList() }
        require(names.isNotEmpty()) { "compiled artifact has zero classes" }
        require(names.distinct().size == names.size) { "duplicate compiled class entries" }
        loader = URLClassLoader(arrayOf(file.toURI().toURL()), Metadata::class.java.classLoader)
    }
    fun load(name: String): Class<*> = Class.forName(name, false, loader).also {
        require(it.protectionDomain.codeSource?.location?.toURI() == file.toURI()) { "class resolved outside explicit artifact: $name" }
    }
    override fun close() = loader.close()
}

/** Match each required declaration to an invocable JVM member before accepting its shape. */
private fun requireMethod(java: Class<*>, member: String, kind: String, signature: JvmMethodSignature?, visibility: Visibility, static: Boolean) {
    val required = requireNotNull(signature) { "${java.name}.$member: missing JVM $kind signature" }
    val method = requireNotNull(java.declaredMethods.singleOrNull {
        it.name == required.name && methodDescriptor(it.parameterTypes.toList(), it.returnType) == required.descriptor
    }) { "${java.name}.$member: missing JVM $kind $required" }
    require(if (visibility == Visibility.PUBLIC) Modifier.isPublic(method.modifiers) else Modifier.isProtected(method.modifiers)) {
        "${java.name}.$member: JVM $kind visibility disagrees with metadata"
    }
    require(Modifier.isStatic(method.modifiers) == static) {
        "${java.name}.$member: JVM $kind invocation kind disagrees with declaration"
    }
}

private data class Compiled(val java: Class<*>, val metadata: KotlinClassMetadata)
private fun actual(artifact: Artifact): Map<String, Shape> {
    val compiled = artifact.names.sorted().mapNotNull { name ->
        val java = artifact.load(name)
        val annotation = java.getAnnotation(Metadata::class.java)
        if (annotation == null) {
            require(!Modifier.isPublic(java.modifiers)) { "$name: unsupported public class without Kotlin metadata" }
            null
        } else Compiled(java, KotlinClassMetadata.readStrict(annotation))
    }
    val classes = compiled.mapNotNull { value -> (value.metadata as? KotlinClassMetadata.Class)?.let { value.java.name to it.kmClass } }.toMap()
    fun exposed(java: Class<*>, km: KmClass): Boolean {
        if (!visible(km.visibility)) return false
        require(km.visibility != Visibility.PUBLIC || Modifier.isPublic(java.modifiers)) {
            "${java.name}: public Kotlin class requires public JVM accessibility"
        }
        val outer = java.enclosingClass ?: return true
        val outerKm = classes[outer.name] ?: return false
        return exposed(outer, outerKm)
    }
    val result = linkedMapOf<String, Shape>()
    fun collect(java: Class<*>, container: KmDeclarationContainer, shape: Shape) {
        val signatures = mutableSetOf<String>()
        val fields = mutableSetOf<String>()
        for (alias in container.typeAliases) {
            require(!visible(alias.visibility)) { "${java.name}: extra public type alias ${alias.name}" }
        }
        for (function in container.functions) {
            function.signature?.let { signatures.add(it.name + it.descriptor) }
            if (!visible(function.visibility)) continue
            requireMethod(java, function.name, "function", function.signature, function.visibility, container !is KmClass)
            if (java.name == "org.opentideconstants.Release" && function.name == "stations" && function.valueParameters.any { it.declaresDefaultValue }) {
                val native = requireNotNull(function.signature)
                val descriptor = native.descriptor
                val masks = "I".repeat((function.valueParameters.size + 31) / 32)
                val bridge = JvmMethodSignature(native.name + "\$default", "(L${java.name.replace('.', '/')};" +
                    descriptor.substring(1, descriptor.indexOf(')')) + masks + "Ljava/lang/Object;" + descriptor.substring(descriptor.indexOf(')')))
                requireMethod(java, function.name, "default bridge", bridge, Visibility.PUBLIC, true)
            }
            require(function.receiverParameterType == null && function.typeParameters.isEmpty()) { "${java.name}.${function.name}: unsupported extension/generic function" }
            shape.members.add(Member(function.name, compact(typeName(function.returnType)), parameters(function.valueParameters), function.isSuspend, visibility = function.visibility))
        }
        for (property in container.properties) {
            property.getterSignature?.let { signatures.add(it.name + it.descriptor) }
            property.setterSignature?.let { signatures.add(it.name + it.descriptor) }
            property.fieldSignature?.let { fields.add(it.name + it.descriptor) }
            property.syntheticMethodForAnnotations?.let { signatures.add(it.name + it.descriptor) }
            if (!visible(property.visibility)) continue
            require(property.receiverParameterType == null && property.typeParameters.isEmpty()) { "${java.name}.${property.name}: unsupported extension/generic property" }
            require(visible(property.getter.visibility)) { "${java.name}.${property.name}: public getter required" }
            if (property.getterSignature != null) {
                requireMethod(java, property.name, "getter", property.getterSignature, property.getter.visibility, container !is KmClass)
            } else {
                // Const and field-backed declarations need no getter, but must expose their actual field.
                val signature = property.fieldSignature
                val field = java.declaredFields.singleOrNull {
                    signature != null && it.name == signature.name && descriptor(it.type) == signature.descriptor
                }
                require(field != null &&
                    (if (property.visibility == Visibility.PUBLIC) Modifier.isPublic(field.modifiers) else Modifier.isProtected(field.modifiers)) &&
                    Modifier.isStatic(field.modifiers) == (container !is KmClass)) {
                    "${java.name}.${property.name}: missing JVM getter signature or accessible backing field"
                }
            }
            shape.members.add(Member(property.name, compact(typeName(property.returnType)), mutable = property.isVar && property.setter?.let { visible(it.visibility) } == true, visibility = property.visibility))
        }
        val enumMethods = if (shape.kind == ClassKind.ENUM_CLASS) setOf(
            JvmMethodSignature("values", "()[L${java.name.replace('.', '/')};"),
            JvmMethodSignature("valueOf", "(Ljava/lang/String;)L${java.name.replace('.', '/')};"),
            JvmMethodSignature("getEntries", "()Lkotlin/enums/EnumEntries;")
        ) else emptySet()
        for (signature in enumMethods) {
            requireMethod(java, signature.name, "enum accessor", signature, Visibility.PUBLIC, true)
        }
        // JVM-only extras must be accounted for exactly, rather than allowing every synthetic/public member.
        for (method in java.declaredMethods.filter { Modifier.isPublic(it.modifiers) || Modifier.isProtected(it.modifiers) }) {
            val signature = method.name + methodDescriptor(method.parameterTypes.toList(), method.returnType)
            val enumGenerated = enumMethods.any { signature == it.name + it.descriptor }
            val defaultFunction = method.isSynthetic && container.functions.any { function ->
                val native = function.signature ?: return@any false
                if (function.valueParameters.none { it.declaresDefaultValue }) return@any false
                val descriptor = native.descriptor
                val receiver = if (Modifier.isStatic(java.getDeclaredMethods().firstOrNull { it.name == native.name && methodDescriptor(it.parameterTypes.toList(), it.returnType) == descriptor }?.modifiers ?: 0)) "" else "L${java.name.replace('.', '/')};"
                val masks = "I".repeat((function.valueParameters.size + 31) / 32)
                signature == native.name + "\$default(" + receiver + descriptor.substring(1, descriptor.indexOf(')')) + masks + "Ljava/lang/Object;" + descriptor.substring(descriptor.indexOf(')'))
            }
            require(signature in signatures || enumGenerated || defaultFunction) { "${java.name}.${method.name}: extra public JVM method $signature" }
        }
        for (field in java.declaredFields.filter { Modifier.isPublic(it.modifiers) || Modifier.isProtected(it.modifiers) }) {
            val signature = field.name + descriptor(field.type)
            val companion = field.name == "Companion" && field.type.name == java.name + "\$Companion" && classes[field.type.name]?.kind == ClassKind.COMPANION_OBJECT
            val enumCase = shape.kind == ClassKind.ENUM_CLASS && field.isEnumConstant && field.name in shape.entries
            require(signature in fields || companion || enumCase) { "${java.name}.${field.name}: extra public JVM field" }
        }
    }
    for ((java, metadata) in compiled) {
        when (metadata) {
            is KotlinClassMetadata.Class -> {
                val km = metadata.kmClass
                if (!exposed(java, km)) continue
                if (java.name == "org.opentideconstants.OpenTideConstants") {
                    val field = java.declaredFields.singleOrNull { it.name == "Companion" }
                    require(field != null && field.type.name == java.name + "\$Companion" &&
                        Modifier.isPublic(field.modifiers) && Modifier.isStatic(field.modifiers) && Modifier.isFinal(field.modifiers)) {
                        "${java.name}.Companion: public static final companion receiver required"
                    }
                }
                require(km.typeParameters.isEmpty()) { "${java.name}: unsupported generic class" }
                val name = km.name.removePrefix("org/opentideconstants/")
                require(java.name.startsWith("org.opentideconstants.")) { "extra public class ${java.name}" }
                val shape = Shape(supers = km.supertypes.map { compact(typeName(it)) }.toSet(), kind = km.kind, sealed = km.modality == Modality.SEALED, entries = km.kmEnumEntries.map { it.name }.toSet(), visibility = km.visibility)
                for (constructor in km.constructors.filter { visible(it.visibility) }) shape.constructors.add(parameters(constructor.valueParameters))
                collect(java, km, shape)
                require(result.put(name, shape) == null) { "duplicate class $name" }
            }
            is KotlinClassMetadata.FileFacade -> {
                require(java.name.startsWith("org.opentideconstants.")) { "extra public package ${java.name}" }
                collect(java, metadata.kmPackage, result.getOrPut("<package>") { Shape() })
            }
            is KotlinClassMetadata.SyntheticClass -> {
                val coroutineLambda = !Modifier.isPublic(java.modifiers) && !Modifier.isProtected(java.modifiers) &&
                    java.superclass?.name == "kotlin.coroutines.jvm.internal.SuspendLambda"
                val enclosing = java.enclosingMethod
                val continuation = !Modifier.isPublic(java.modifiers) && !Modifier.isProtected(java.modifiers) &&
                    Modifier.isFinal(java.modifiers) && java.superclass?.name == "kotlin.coroutines.jvm.internal.ContinuationImpl" &&
                    enclosing != null && classes[enclosing.declaringClass.name]?.functions?.any { function ->
                        val signature = function.signature
                        function.isSuspend && signature != null && signature.name == enclosing.name &&
                            signature.descriptor == methodDescriptor(enclosing.parameterTypes.toList(), enclosing.returnType)
                    } == true
                require(java.isSynthetic || coroutineLambda || continuation) { "${java.name}: unsupported synthetic metadata" }
            }
            else -> error("${java.name}: unsupported Kotlin metadata kind")
        }
    }
    require(result.isNotEmpty()) { "compiled artifact has no public Kotlin declarations" }
    return result
}

/** Resolve public JVM symbols without invoking them or initializing SDK classes. */
private fun resolveDeclaredLinks(artifact: Artifact, want: Map<String, Shape>) {
    val lookup = MethodHandles.publicLookup()
    for (name in artifact.names.sorted()) {
        val java = artifact.load(name)
        val metadata = java.getAnnotation(Metadata::class.java)?.let(KotlinClassMetadata::readStrict) ?: continue
        val kmClass = (metadata as? KotlinClassMetadata.Class)?.kmClass
        val container = when (metadata) {
            is KotlinClassMetadata.Class -> metadata.kmClass
            is KotlinClassMetadata.FileFacade -> metadata.kmPackage
            else -> continue
        }
        val owner = if (kmClass == null) "<package>" else kmClass.name.removePrefix("org/opentideconstants/")
        if (owner !in want || (kmClass != null && kmClass.visibility != Visibility.PUBLIC)) continue
        val static = kmClass == null
        fun method(signature: JvmMethodSignature, isStatic: Boolean) {
            val type = MethodType.fromMethodDescriptorString(signature.descriptor, java.classLoader)
            if (isStatic) lookup.findStatic(java, signature.name, type)
            else lookup.findVirtual(java, signature.name, type)
        }
        for (function in container.functions.filter { it.visibility == Visibility.PUBLIC }) {
            val signature = requireNotNull(function.signature) { "${java.name}.${function.name}: missing JVM signature" }
            method(signature, static)
            if (function.valueParameters.any { it.declaresDefaultValue }) {
                val descriptor = signature.descriptor
                val receiver = if (static) "" else "L${java.name.replace('.', '/')};"
                val masks = "I".repeat((function.valueParameters.size + 31) / 32)
                val bridge = "($receiver" + descriptor.substring(1, descriptor.indexOf(')')) + masks +
                    "Ljava/lang/Object;" + descriptor.substring(descriptor.indexOf(')'))
                method(JvmMethodSignature(signature.name + "\$default", bridge), true)
            }
        }
        for (property in container.properties.filter { it.visibility == Visibility.PUBLIC }) {
            val getter = property.getterSignature
            if (getter != null && property.getter.visibility == Visibility.PUBLIC) {
                method(getter, static)
            } else if (getter == null) {
                val field = requireNotNull(property.fieldSignature) { "${java.name}.${property.name}: missing field" }
                val type = MethodType.fromMethodDescriptorString("()${field.descriptor}", java.classLoader).returnType()
                if (static) lookup.findStaticGetter(java, field.name, type) else lookup.findGetter(java, field.name, type)
            }
            if (property.isVar && property.setter?.visibility == Visibility.PUBLIC) {
                method(requireNotNull(property.setterSignature), static)
            }
        }
        if (kmClass != null) {
            if (kmClass.kind == ClassKind.ENUM_CLASS) {
                for (entry in kmClass.kmEnumEntries) lookup.findStaticGetter(java, entry.name, java)
            }
            val companion = kmClass.companionObject
            if (companion != null) {
                val companionClass = artifact.load(java.name + "\$" + companion)
                lookup.findStaticGetter(java, companion, companionClass)
            }
            if (want.getValue(owner).constructors.isNotEmpty()) {
                require(Modifier.isPublic(java.modifiers) && !Modifier.isAbstract(java.modifiers)) {
                    "${java.name}: constructible type must be public and non-abstract"
                }
                for (constructor in kmClass.constructors.filter { it.visibility == Visibility.PUBLIC }) {
                    val signature = requireNotNull(constructor.signature) { "${java.name}: missing constructor signature" }
                    lookup.findConstructor(java, MethodType.fromMethodDescriptorString(signature.descriptor, java.classLoader))
                }
            }
        }
    }
}

private fun constantRows(api: JsonObject): List<JsonObject> =
    api.getAsJsonObject("constants")?.entrySet()?.filter { it.key != "c_only" }
        ?.map { it.value.asJsonObject }?.filter(::applicable) ?: emptyList()

/** Compare values read from the explicit compiled artifact, never SDK source text. */
private fun constantProblems(api: JsonObject, artifact: Artifact): List<String> {
    val problems = mutableListOf<String>()
    val declarations = artifact.names.flatMap { name ->
        val java = artifact.load(name)
        val metadata = java.getAnnotation(Metadata::class.java)?.let(KotlinClassMetadata::readStrict)
        val facade = metadata as? KotlinClassMetadata.FileFacade ?: return@flatMap emptyList()
        facade.kmPackage.properties.filter { visible(it.visibility) }.map { Triple(java, it.name, it) }
    }
    for (row in constantRows(api)) {
        val name = nativeName(row, "constant")
        val owner = requireNotNull(row.text("kotlin_owner")) { "$name: missing kotlin_owner" }
        val file = requireNotNull(row.text("kotlin_file")) { "$name: missing kotlin_file" }
        require(owner == "org.opentideconstants" && file.matches(Regex("[A-Za-z_][A-Za-z_0-9]*[.]kt"))) { "$name: unsupported constant owner/file" }
        val candidates = declarations.filter { it.second == name }
        if (candidates.size != 1) continue // The public shape comparison reports missing/duplicate declarations.
        val (java, _, property) = candidates.single()
        val expectedFacade = "$owner.${file.removeSuffix(".kt")}Kt"
        if (java.name != expectedFacade) problems.add("$name owner/file: expected $expectedFacade, actual ${java.name}")
        val constant = requireNotNull(row.get("kotlin_const")) { "$name: missing kotlin_const" }.asBoolean
        if (property.isConst != constant) problems.add("$name const: expected $constant, actual ${property.isConst}")
        if (property.isVar) problems.add("$name: expected read-only val")
        val expectedValue: Any = when (requireNotNull(row.text("kotlin_type"))) {
            "String" -> row.get("value").also { require(it.isJsonPrimitive && it.asJsonPrimitive.isString) }.asString
            "List<Int>" -> row.getAsJsonArray("value").map {
                require(it.isJsonPrimitive && it.asJsonPrimitive.isNumber) { "$name: expected integer value" }
                requireNotNull(it.asString.toIntOrNull()) { "$name: expected Int value" }
            }
            else -> error("$name: unsupported constant type")
        }
        val value: Any? = if (property.isConst) {
            val signature = requireNotNull(property.fieldSignature) { "$name: missing constant field signature" }
            val field = java.getDeclaredField(signature.name)
            require(Modifier.isPublic(field.modifiers) && Modifier.isStatic(field.modifiers) && Modifier.isFinal(field.modifiers)) { "$name: public static final field required" }
            field.get(null)
        } else {
            val signature = requireNotNull(property.getterSignature) { "$name: missing constant getter signature" }
            val getter = java.declaredMethods.single { it.name == signature.name && methodDescriptor(it.parameterTypes.toList(), it.returnType) == signature.descriptor }
            require(Modifier.isPublic(getter.modifiers) && Modifier.isStatic(getter.modifiers)) { "$name: public static getter required" }
            getter.invoke(null)
        }
        if (value != expectedValue) problems.add("$name value: expected $expectedValue, actual $value")
    }
    return problems
}

/** Compare executable enum wire values with the independent canonical manifest. */
private fun enumProblems(api: JsonObject, artifact: Artifact): List<String> {
    val problems = mutableListOf<String>()
    val mappings = api.getAsJsonObject("naming")?.table("kotlin_enums") ?: emptyMap()
    for ((canonical, values) in api.getAsJsonObject("enums")?.entrySet() ?: emptySet()) {
        val mapping = requireNotNull(mappings[canonical]) { "enum $canonical: missing kotlin_enums mapping" }
        val owner = requireNotNull(mapping.text("type")) { "enum $canonical: missing native type" }
        val cases = mapping.getAsJsonObject("values") ?: error("enum $canonical: missing cases")
        val expectedValues = values.asJsonArray.associate { value ->
            requireNotNull(cases.get(value.asString)?.asString) { "enum $canonical: missing case ${value.asString}" } to value.asString
        }.toMutableMap()
        // OTHER represents unknown wire values, including enums without a canonical "other" case.
        expectedValues.putIfAbsent(requireNotNull(mapping.text("unknown")) { "enum $canonical: missing unknown case" }, "other")
        val java = artifact.load("org.opentideconstants.$owner")
        val entries = requireNotNull(java.enumConstants) { "$owner: JVM enum required" }
        val metadata = KotlinClassMetadata.readStrict(requireNotNull(java.getAnnotation(Metadata::class.java))) as KotlinClassMetadata.Class
        val property = metadata.kmClass.properties.single { it.name == "value" }
        val signature = requireNotNull(property.getterSignature) { "$owner.value: missing JVM getter signature" }
        val getter = java.declaredMethods.single { it.name == signature.name && methodDescriptor(it.parameterTypes.toList(), it.returnType) == signature.descriptor }
        for ((name, expectedValue) in expectedValues) {
            val entry = requireNotNull(entries.singleOrNull { (it as Enum<*>).name == name }) { "$owner.$name: missing JVM enum entry" }
            val value = getter.invoke(entry)
            if (value != expectedValue) problems.add("$owner.$name.value: expected $expectedValue, actual $value")
        }
    }
    return problems
}

private fun descriptor(type: Class<*>): String = when (type) {
    java.lang.Void.TYPE -> "V"
    java.lang.Boolean.TYPE -> "Z"
    java.lang.Byte.TYPE -> "B"
    java.lang.Character.TYPE -> "C"
    java.lang.Short.TYPE -> "S"
    java.lang.Integer.TYPE -> "I"
    java.lang.Long.TYPE -> "J"
    java.lang.Float.TYPE -> "F"
    java.lang.Double.TYPE -> "D"
    else -> if (type.isArray) type.name.replace('.', '/') else "L${type.name.replace('.', '/')};"
}
private fun methodDescriptor(parameters: List<Class<*>>, returns: Class<*>): String = parameters.joinToString(prefix = "(", postfix = ")", separator = "", transform = ::descriptor) + descriptor(returns)

private fun compare(want: Map<String, Shape>, got: Map<String, Shape>): List<String> {
    val problems = mutableListOf<String>()
    fun difference(where: String, expected: Any?, actual: Any?) {
        if (expected != actual) problems.add("$where: expected $expected, actual $actual")
    }
    for (name in (want.keys - got.keys).sorted()) problems.add("missing public type $name")
    for (name in (got.keys - want.keys).sorted()) problems.add("extra public type $name")
    for ((owner, expected) in want) {
        val found = got[owner] ?: continue
        difference("$owner kind", expected.kind, found.kind)
        difference("$owner visibility", expected.visibility, found.visibility)
        difference("$owner sealed", expected.sealed, found.sealed)
        difference("$owner direct supertypes", expected.supers, found.supers)
        difference("$owner enum entries", expected.entries, found.entries)
        difference("$owner public constructors", expected.constructors.toSet(), found.constructors.toSet())
        for (member in expected.members) {
            val candidates = found.members.filter { it.key == member.key }
            if (candidates.size != 1) {
                problems.add("$owner.${member.key}: expected one declaration, actual ${candidates.size}")
                continue
            }
            val actual = candidates.single()
            difference("$owner.${member.key} visibility", member.visibility, actual.visibility)
            difference("$owner.${member.key} type/nullability", member.type, actual.type)
            difference("$owner.${member.key} suspend", member.suspend, actual.suspend)
            difference("$owner.${member.key} mutable", member.mutable, actual.mutable)
            member.parameters?.zip(actual.parameters ?: emptyList())?.forEach { (parameter, native) ->
                difference("$owner.${member.name}.${parameter.name} type/nullability", parameter.type, native.type)
                difference("$owner.${member.name}.${parameter.name} default presence", parameter.default, native.default)
            }
        }
        for (member in found.members.filter { native -> expected.members.none { it.key == native.key } }) problems.add("extra public member $owner.${member.key}")
    }
    return problems
}

fun main(args: Array<String>) {
    try {
        require(args.size == 4 && args[0] == "--api" && args[2] in setOf("--classes", "--jar")) {
            "usage: CheckApiKt --api PATH (--classes DIR | --jar FILE)"
        }
        val api = ToolJson.parse(File(args[1]).readText()).asJsonObject
        val want = expected(api)
        val problems = Artifact(File(args[3]).canonicalFile, args[2] == "--classes").use { artifact ->
            resolveDeclaredLinks(artifact, want)
            compare(want, actual(artifact)) + constantProblems(api, artifact) + enumProblems(api, artifact)
        }
        problems.forEach { System.err.println(it) }
        println("Kotlin compiled API: ${want.size} expected owners, ${want.values.sumOf { it.members.size }} members, ${problems.size} problems")
        if (problems.isNotEmpty()) exitProcess(1)
    } catch (error: Exception) {
        System.err.println("Kotlin compiled API rejected: ${error.message}")
        exitProcess(1)
    } catch (error: LinkageError) {
        System.err.println("Kotlin compiled API rejected: ${error.javaClass.simpleName}: ${error.message}")
        exitProcess(1)
    }
}
