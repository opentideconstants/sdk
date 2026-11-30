#!/usr/bin/env node
import { runStations } from "../dist/cli/stations.js";
import { OpenTideConstantsError } from "../dist/index.js";

const args = process.argv.slice(2);
try {
    process.stdout.write(await runStations(args));
} catch (error) {
    const code = error instanceof OpenTideConstantsError ? error.code : "internal";
    const message = error instanceof Error ? error.message : String(error);
    if (args.slice(0, args.includes("--") ? args.indexOf("--") : args.length).includes("--json")) {
        process.stderr.write(JSON.stringify({ error: { code, message } }) + "\n");
    } else {
        process.stderr.write(`otc: ${code}: ${message}\n`);
    }
    process.exitCode = 1;
}
