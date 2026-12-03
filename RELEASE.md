# Releasing the SDK

One release publishes the Python, TypeScript, Ruby and Kotlin packages to PyPI,
npm, RubyGems and Maven Central. It then tags `vX.Y.Z` for Swift and creates the
GitHub release. Package provenance for npm is in [js/RELEASE.md](js/RELEASE.md).

## Procedure

1. Merge the release commit to `main`. `VERSION` must hold the new version.
2. Dispatch **Prepare and start a release** (`prepare-release.yml`) on `main`.
   Set `version` to the value in `VERSION`. Clear `dry_run` for a real release.

   ```text
   gh workflow run prepare-release.yml --ref main -f version=X.Y.Z -f dry_run=false
   ```

3. Wait. The workflow dispatches each producer that the release gate requires
   (`parity.yml`, `python.yml`, `ruby.yml`, `typescript.yml`, `c.yml` and
   `cross.yml`) on the same commit, with `mode=full`. Parity takes about 70 to 90
   minutes. When all producers succeed, the workflow dispatches `release.yml` on
   the same commit. The job summary links the release run.
4. Approve once. After the gate passes and the packages are checked, the release
   run asks for review of the `pypi` and `release` environments. Select both in
   the one review dialog and approve.

The tag and the GitHub release follow without a second approval. That job runs
only after every publish job succeeds. It uses the `release-tag` environment,
which has no reviewer and allows only `main`.

## What stops a release

- `version` is not `MAJOR.MINOR.PATCH`, or differs from `VERSION`.
- A real release (`dry_run=false`) dispatched from a branch other than `main`.
- `main` moves to a new commit before a dispatch. Every dispatched run must be
  on the commit that the prepare run started from.
- A producer fails, is cancelled or is skipped, or the wait times out.
- The release gate in `release.yml` refuses. It accepts only `workflow_dispatch`
  producer runs on the release commit, and only on `main`.

When the prepare run stops before it dispatches the release, it cancels every
producer run it started that is still running. This includes a producer on the
wrong commit. The release is not dispatched. Cancelling the prepare run while it
waits also cancels its producers.

## Dry run

Run the same command with `dry_run=true` (the default). The release run builds
and checks every package, but publishes nothing and creates no tag. From a
branch other than `main`, the gate refuses as expected; the build and package
checks still run.

## Manual path

You can still do each step yourself. Dispatch the six producers on the release
commit with `-f mode=full`. When they succeed, dispatch `release.yml` with
`version=X.Y.Z`.

## Recovering a partly published release

See the comment at the top of `release.yml`. Dispatch `release.yml` again on the
same commit with the same version and `packages_run_id` set to the original run.
