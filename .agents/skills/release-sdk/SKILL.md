---
name: release-sdk
description: Release a version of the Nucleus SDK, preview what the next version would contain, or recover a release that failed. Use when the user asks to publish, ship or release the SDK, asks what is unreleased, or when an SDK delivery run failed.
---

# Release the SDK

A push to `main` qualifies the SDK and publishes nothing. A release is
public and permanent: a version never moves and is never deleted. Start one
only when the user asks for it. When they ask what is unreleased, stop after
the preview.

[Delivery](../../../docs/collider/ci-architecture.md#delivery) and the
[publication contract](../../../docs/distribution/swift-sdk-distribution.md#publication-contract)
own the rules. This is the procedure.

## Preview

Run these in an up-to-date checkout of `main`. `FILE` is a temporary path.

For Android, add `--android` to `ci undelivered` and `ci publication`,
and pass `-f android=true` to the workflow dispatch below. Keep that
choice on retries and all releases after the first Android SDK. The
newest desktop-qualified revision must also have its Android qualification.

1. `collider ci undelivered --fetch FILE` names the revision a release would
   take: the newest on `main` that qualified for desktop. An absent
   `version` means it is already released.
2. When that revision is older than the change the user wants out, read its
   hosted run. Wait for a run in progress, and fix a failed one first. A
   Markdown-only push has no run, so the revision before it is right.
3. `collider ci changes FILE` lists what the release breaks and its commits
   since the last version. Before 0.1 the next version is `0.0.P+1`,
   whatever it breaks. From 0.1 on any break makes it `0.N+1.0`, and none
   makes it `0.N.P+1`. Nobody chooses the number.

Tell the user the revision, the number and the breaks. Before 0.1 a break
holds nothing up. From 0.1 on one nobody intended is a reason to stop.
Starting 0.1 is the user's decision and a change to the publisher.

## Release

```sh
gh workflow run deliver.yml --ref main
gh run list --workflow deliver.yml --limit 1
gh run watch RUN --exit-status
```

The run tests the package in a fresh application on Linux and macOS, then
publishes one version, reads it back and tags the revision `sdk-VERSION`.

## Confirm

- `collider ci versions` lists the version with its promotion.
- `gh release view VERSION --repo nucleus-os/nucleus-sdk` shows one release,
  neither a draft nor a pre-release, with every platform's downloads.
- The [Samples run](https://github.com/nucleus-os/nucleus-sdk/actions/workflows/samples.yml)
  named for the version passes. It starts from the version's tag and judges
  the samples apart from the release.

Report the version, its release page and the samples' result.

## Recover

Read the failed job's log before anything else. A delivery holds no state,
so after the cause is fixed, start a new one with the same command. It
completes what the last one left.

| What failed | What to do |
| --- | --- |
| `select` finds nothing to release | The newest qualified revision has a version, or no recent one qualified. |
| `candidate` | Nothing is public. Fix the SDK on `main` and release once it qualifies. |
| `publish-sdk` or `sdk-publication` | Start a new delivery. Never rerun the old run: its publisher refuses. |
| `tag` alone | Rerun that job with `gh run rerun RUN --failed`. |

`publish-sdk` fails at its push when the package's own workflow file,
`sdk/package/.github/workflows/samples.yml`, changed: the publisher's token
cannot write workflows. An owner pushes that file to the SDK repository's
`main` first.

Never push a version, tag or release to `nucleus-os/nucleus-sdk` by hand, and
never delete one. Fix a bad version by releasing the next.
