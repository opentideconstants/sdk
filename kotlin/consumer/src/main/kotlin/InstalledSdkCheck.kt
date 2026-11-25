import java.io.File
import java.time.Instant
import kotlin.math.abs
import kotlinx.coroutines.runBlocking
import org.opentideconstants.Mode
import org.opentideconstants.OpenTideConstants

fun main(args: Array<String>) = runBlocking {
    require(args.size == 2)
    val loadedJar = File(OpenTideConstants::class.java.protectionDomain.codeSource.location.toURI())
    val publishedJar = File(args[1])
    check(loadedJar.isFile && publishedJar.isFile && loadedJar.readBytes().contentEquals(publishedJar.readBytes())) {
        "consumer did not resolve the published SDK artifact"
    }
    OpenTideConstants.open(file = args[0], mode = Mode.STREAM).use { client ->
        val station = client.release.requireStation("OTC-P-0001")
        val result = client.release.heights(station,
            Instant.parse("2010-03-01T00:00:00Z"), Instant.parse("2010-03-02T00:00:00Z"))
        check(result.items.size == 144)
        check(abs(result.items.first().heightM - -0.9865769953158794) < 0.000001)
    }
    println("PASS installed Maven artifact matches published JAR and predicts shared fixture")
}
