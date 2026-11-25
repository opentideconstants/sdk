package org.opentideconstants

import java.io.File
import org.codehaus.mojo.animal_sniffer.SignatureChecker
import org.codehaus.mojo.animal_sniffer.logging.PrintWriterLogger

fun main(args: Array<String>) {
    require(args.size == 2) { "Expected Android signature and SDK JAR" }
    val ignored = setOf("org.opentideconstants.*", "kotlin.*", "kotlinx.*", "org.jetbrains.annotations.*")
    val checker = File(args[0]).inputStream().use { signature ->
        SignatureChecker(signature, ignored, PrintWriterLogger(System.err))
    }
    checker.setSourcePath(emptyList())
    checker.process(File(args[1]))
    check(!checker.isSignatureBroken) { "SDK uses APIs missing from Android API 26" }
    println("PASS SDK JAR references match the Android API 26 signature")
}
