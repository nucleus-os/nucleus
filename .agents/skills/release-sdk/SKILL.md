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

Run these in an up-to-date checkout of `main` on Linux. `FILE` is a
temporary path.

1. `collider ci undelivered` names the revision a release would take: the
   newest on `main` that qualified every platform. A `version` in the result
   already exposes it. `waiting` names a newer revision and how each platform
   it lacks stands there.
2. When that revision is older than the change the user wants out, read the
   newer one's hosted run. Wait for a run in progress. Fix a platform that
   `failed` first. For one that is `untested`, no machine was there: rerun the
   run's failed jobs, or offer to leave that platform out. A
   Markdown-only push has no run, so the revision before it is right.
3. At a checkout of that revision, `collider ci assemble FILE` joins its
   packages.
4. `collider ci changes FILE` lists what the release breaks and its commits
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

The run joins the qualified packages, resolves the result, then publishes
one version, reads it back and tags the revision `sdk-VERSION`. It needs
only Linux machines: CI already built and ran an application against each
platform's package on the push that qualified it.

Leaving a platform out is the user's decision. It is only for one that no
machine was there to test, never for one that failed:

```sh
gh workflow run deliver.yml --ref main -f without=macos -f reason="GitHub had no Mac"
```

Both preview commands take `--without macos` too, and `assemble` also needs
`--reason`. Applications that build for the platform stay on the version
before. Once it qualifies, the plain command publishes a version that adds
it, and needs the user's word like any other.

## Confirm

- `collider ci versions` lists the version with its promotion.
- `gh release view VERSION --repo nucleus-os/nucleus-sdk` shows one release,
  neither a draft nor a pre-release, with the downloads of every platform it
  carries.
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
| `select` finds nothing to release | The newest version has the newest qualified packages, or no recent revision qualified every platform. |
| `select` refuses `without` | The platform qualified, so release it too, or its checks failed, so fix them. |
| `assemble` | Nothing is public. Read which package, page or resolution failed, fix it on `main` and release once that qualifies. The push's `join` job shows the same failure. |
| `publish-sdk` or `sdk-publication` | Start a new delivery. Never rerun the old run: its publisher refuses. |
| `tag` alone | Rerun that job with `gh run rerun RUN --failed`. |

`publish-sdk` fails at its push when the package's own workflow file,
`sdk/package/.github/workflows/samples.yml`, changed: the publisher's token
cannot write workflows. An owner pushes that file to the SDK repository's
`main` first.

Never push a version, tag or release to `nucleus-os/nucleus-sdk` by hand, and
never delete one. Fix a bad version by releasing the next.
