# release-actions

[![OpenSSF Scorecard](https://img.shields.io/ossf-scorecard/github.com/kubemoot/release-actions?label=openssf%20scorecard)](https://scorecard.dev/viewer/?uri=github.com/kubemoot/release-actions)

The release pipeline pieces that every Kubemoot repository shares, kept in one place:

| Path | What it is |
| --- | --- |
| `release-candidate-version/` | Composite action: computes the next release candidate `X.Y.Z-rc.N` for a tag prefix from the conventional commits since the last final `<prefix>X.Y.Z` tag, and decides whether to build it |
| `setup/` | Composite action: exports `RELEASE_LIB` for a job that does not compute a version (Publish Release, script tests), and `BUILD_IMAGE_DIR` |
| `release-lib.sh` | Bash helpers for release candidates, publishing releases, and release signing (`rl_*` functions), sourced by both actions and by the repositories' release scripts |
| `build-image/` | Scripts that build an image in the cluster and push it to the registry: `build-image-buildpacks.sh` (Paketo buildpacks), `build-image-buildah.sh` (a Dockerfile with Buildah), `build-image-arm64.sh` and `push-arch-image.sh` (the arm64 half and the multi-arch index), `install-pack.sh`, the shared `build-image-lib.sh`, and the builder, run and Buildah images pinned by tag and digest in `buildpacks/images.yaml` and `buildah/images.yaml` |
| `record-status/` | Composite action: sets the `release/dry-run` commit status on each candidate commit a Publish Release dry run covers (success when every job of the run passed or was skipped, failure otherwise, the run URL as target_url); a last job that `needs` every dry-run job calls it with `statuses: write` on that job only |
| `require-release-evidence/` | Composite action, the read-only gate of Publish Release: refuses unless the commit about to be published carries a success status for `staging`, `release/dry-run` and `release/walkthrough` (and any context a caller adds, such as `release/rehearsal`). It reads one commit-status document, records nothing and runs nothing; a dry run only reports. Call it with `statuses: read` before the publish steps |
| `public-safety/` | Composite action: fails when a tracked file holds a name that belongs to one install or a secret, and when gitleaks (pinned version and sha256) finds a secret in the history. Allowlist: `.public-safety-allow` (`PATH\|PATTERN\|REASON`). Called from a repository's Staging workflow; checkout with `fetch-depth: 0` first |
| `no-silent-removal/` | Composite action (inputs `base`, default the pull request base sha; `inventory`; `inventory-command`) with its script `no-silent-removal.sh` and test `tests/test-no-silent-removal.sh`: fails a pull request that removes a test (Go, TypeScript and JavaScript, Java, Python, shell `check "name"` cases; a move or rename keeps the name) or, when an inventory is given, a line of the committed surface inventory, without a recorded decision: a commit subject `type!:` or `type(scope)!:`, a message line starting `BREAKING CHANGE` or `Removes:`, or for a test a commit message that names it. The inventory must equal the output of `inventory-command`. Checkout with `fetch-depth: 0` first; with no base it passes with a note. Exit 0 clean, 1 findings, 2 could not run. This repository runs it on its own pull requests with `.github/surface-inventory.txt` (every action input and output, from `.github/scripts/surface-inventory.sh`) |
| `check-shipped-urls/` | Composite action: collects every `https://kubemoot.org` URL in a repository's tracked files (and extra paths) into a file; fails on an empty result, a missing extra path, or a git or grep failure. The docs Publish Release dry run checks the collected URLs offline against the site it is about to publish |
| `check-workflow-policy/` | Composite action (input `dirs`, default `.github`) with its script `check-workflow-policy.sh` and test `tests/test-check-workflow-policy.sh`: fails when a workflow does not set top-level `permissions`, a `uses:` is not pinned to a full commit sha, or a workflow runs on `pull_request_target` (the OpenSSF Scorecard Token-Permissions, Pinned-Dependencies and Dangerous-Workflow rules). Repositories call the action pinned by commit sha and never copy the script; this repository runs the script in `make verify` |
| `tests/test-release-lib.sh` | Tests for `release-lib.sh` |
| `tests/test-build-image-*.sh` | Tests for the build-image scripts |
| `.github/workflows/all-checks.yaml` | Reusable workflow: the one required check for a pull request; waits for every other check on the commit and passes only when all passed or were skipped; it polls until every check and status has settled, then fails on any that is not success, skipped or neutral, and on two workflows producing the same check name; check runs of manual `workflow_dispatch` runs are ignored, so a manual test build cannot fail a pull request (it reads the Actions runs list, which needs a public repository: a private repository would need `actions: read` granted by the caller). Callers must grant `statuses: read` next to `checks: read` in their `pull-request.yaml` permissions |
| `.github/workflows/dependabot-auto-merge.yaml` | Reusable workflow with one job per bot. Renovate pull requests (`renovate[bot]`): turns on GitHub auto-merge for a patch update (label `update-patch`) or a security fix (label `security`); never for minor, major or other updates, never for a pull request that touches `.github/workflows` or `.github/actions`, and never while the organization variable `RELEASE_SITTING` is non-empty. Dependabot security-update pull requests: auto-merge when every update is semver-patch or semver-minor in gomod, npm, gradle or pip, outside a release sitting. Auto-merge waits for the repository's required checks. The caller triggers on `opened`, `synchronize`, `reopened` and `labeled` and grants `contents: write` and `pull-requests: write` on the calling job only |
| `tests/test-dependabot-auto-merge.sh`, `tests/test-renovate-auto-merge.sh` | Tests for the two decision steps and the workflow's safety properties |
| `.github/workflows/dependency-rollup.yaml`, `.github/scripts/dependency-rollup.sh` | Weekly (Monday) and on demand: lists the kubemoot organization's open Dependabot security alerts by repository, severity, package and age, with each repository's Renovate Dependency Dashboard, as the job summary; fails on a high or critical alert open more than 7 days, and on any repository it cannot read. Mints a short-lived token from the release GitHub App (`vulnerability-alerts: read` only), so the App needs the "Dependabot alerts: read" permission. Test: `tests/test-dependency-rollup.sh` |

## Develop

`make verify` runs what CI runs (shellcheck and every test script; it needs `shellcheck`, `yq` and `jq` on the PATH). Enable the pre-push hook that runs it once per clone: `pre-commit install --hook-type pre-push` (install [pre-commit](https://pre-commit.com) with `pipx install pre-commit`).

## Use

Pin the full commit sha of a release, with its tag in a comment, so Renovate can bump it:

```yaml
      - uses: actions/checkout@v5
        with:
          fetch-depth: 0 # the version reads the commit history and tags

      - id: version
        uses: kubemoot/release-actions/release-candidate-version@<sha> # vX.Y.Z
        with:
          tag_prefix: "v"            # required
          change_path: ""            # count only commits under this path
          force: "false"             # "true" builds without new commits, as the next free rc.N
          allow_major: "false"       # "true" lets a breaking change leave 0.x
```

Outputs: `version` (`X.Y.Z-rc.N`), `version_tag` (`<prefix>X.Y.Z-rc.N`), and
`release_created` (`"true"` when the candidate should be built).

A candidate never reuses an rc.N that a tag already holds, and sorts above every earlier
candidate of its X.Y.Z (`rl_free_rc`). With `force: "true"` on an unchanged commit, for
example to rebuild a site for content from another repository, the run gets the next free
rc.N, or the next patch's rc.0 when the commit's version is published. Give the release
workflow a `concurrency` group so two runs of one prefix never overlap.

Both actions export `RELEASE_LIB`, the path of `release-lib.sh`, to the job's later
steps. A step or script sources the helpers from there instead of keeping a copy:

```yaml
      - uses: kubemoot/release-actions/setup@<sha> # vX.Y.Z

      - run: |
          source "${RELEASE_LIB}"
          rl_promote_single v MyProject promotion
```

A script run from such a step does the same: `source "${RELEASE_LIB:?}"`.

Versions live only in git tags: a `Chart.yaml` in git holds `0.0.0`, and the build
stamps the version it computed into its own copy before packaging, never committing it:

```yaml
      - run: |
          source "${RELEASE_LIB}"
          rl_stamp_chart charts/my-chart "${{ steps.version.outputs.version }}"
          helm package charts/my-chart
```

`rl_stamp_chart CHART_DIR VERSION [APP_VERSION]` sets `version` and `appVersion`
(default `VERSION`) and refuses anything but `X.Y.Z` or `X.Y.Z-rc.N`. Image tags that
default to `.Chart.AppVersion` need no stamping of their own.

An image of another repository is written in a values file with the tag `0.0.0`
(`image: "code-sandbox:0.0.0"`) and stamped the same way:

- `rl_stamp_remote_images VALUES REMOTE` gives each `NAME:0.0.0` image the version of
  the latest final `NAME-vX.Y.Z` tag of the repository at `REMOTE`, so a chart pins only
  released images (a release candidate build of a crew chart).
- `rl_stamp_remote_candidate_images VALUES REMOTE` gives each one the newest candidate of
  `NAME` at `REMOTE` (`rl_latest_remote_candidate`): the highest `NAME-vX.Y.Z-rc.N`, or
  the final `NAME-vX.Y.Z` once it exists, comparing `X.Y.Z` first (`sort -V` alone ranks
  `0.21.0-rc.1` above `0.21.0`). A candidate chart that only a test cluster pulls uses it.
- `rl_map_rc_images VALUES REMOTE REGISTRY` rewrites each `NAME:X.Y.Z-rc.N` pin to
  `NAME:X.Y.Z` for a published chart, and refuses the whole file unless the tag
  `NAME-vX.Y.Z` exists at `REMOTE` and the digests of `REGISTRY/NAME:X.Y.Z-rc.N` and
  `REGISTRY/NAME:X.Y.Z` are equal (`rl_rc_pin_final` checks one pin). The digest comes
  from `$RL_DIGEST_CMD` (default `crane digest --insecure`); run it on an in-cluster
  runner that reaches the registry, never from a dev host.
- `rl_stamp_images_like VALUES REFERENCE` gives each one the tag `REFERENCE` (another
  values file) has for it, so a published chart pins exactly what its candidate ran.
- `rl_stamp_local_images VALUES COMMIT rc|final` gives each one the version of the
  latest `NAME-vX.Y.Z-rc.N` (or final `NAME-vX.Y.Z`) tag of this repository reachable
  from `COMMIT`, for a chart that pins images the same repository builds (Kubemoot's
  operator chart and its components).

A chart that a repository builds itself (Kubemoot's operator and vllm charts) takes its
version from the conventional commits like any other component:

- `rl_next_chart_version PREFIX COMMIT ALLOW_MAJOR FIRST [PATH...]` prints the next
  `X.Y.Z-rc.N`. `X.Y.Z` is one bump past the last final `PREFIX X.Y.Z` tag reachable from
  `COMMIT`: the largest bump of the commits since it that touch the `PATH`s (feat is
  minor, `!` or a `BREAKING CHANGE` footer is major, everything else is a patch, and a
  rebuild with no such commit is a patch), held at major 0 by `rl_hold_zero_major`
  unless `ALLOW_MAJOR` is `true`. `N` is one past the highest existing candidate of that
  `X.Y.Z`, `0` for a new target, so a target counts its candidates up until it is
  published and the next bump is then computed from the commits after it. With no final
  tag yet, the target is the `X.Y.Z` of the latest candidate reachable from `COMMIT`,
  else that of `FIRST`, or an error when `FIRST` is empty.
- `rl_commit_bump RANGE [PATH...]` and `rl_bump_version X.Y.Z BUMP` are the pieces.

All of them resolve every image before changing the file and fail on an image they
cannot resolve; `rl_stamp_image`, `rl_image_placeholders`, `rl_image_tag`,
`rl_latest_remote_final`, `rl_latest_remote_candidate`, `rl_rc_image_pins`, and
`rl_latest_version` are the pieces they use.

## Guard against silent removal

Call `no-silent-removal/` from the pull request workflow of a repository, after a checkout with
`fetch-depth: 0` (the base commit and the merge base must be present):

```yaml
      - uses: actions/checkout@<sha> # vX.Y.Z
        with:
          fetch-depth: 0
      - uses: kubemoot/release-actions/no-silent-removal@<sha> # vX.Y.Z
        with:
          inventory: architecture/surface/inventory.txt   # optional, relative to the repository root
          inventory-command: bash architecture/fitness/lib/surface-inventory.sh   # optional
```

A finding names the removed test or surface item and what would allow it. To remove one on
purpose, say so in a commit: a `type!:` subject, a `BREAKING CHANGE` line or a `Removes:` line
(a test is also allowed by a commit message that names it; a surface item is not). Disabling a test in place counts as removing it and needs the same recorded decision: an added
`t.Skip(` (Go, attributed to the enclosing `Test` func), `.skip(` or `.fixme(` on `it`, `test` or
`describe`, `xit(`, `xtest(`, `xdescribe(`, Java `@Disabled`, Python `@pytest.mark.skip` or
`@unittest.skip`. A skip that is only edited or reindented, and un-skipping, pass.

Known limit: the removed and the added test names form one set across the whole diff, so a
removed table row named "empty" is hidden by any added "empty" elsewhere (the same rule as
kubemoot's own fitness function). A test that returns only as a comment still counts as removed.
To change the
surface, regenerate the inventory file with the command and commit it in the same pull request.

## Build an image

The `setup` action also exports `BUILD_IMAGE_DIR`, the path of `build-image/`. A job on a
self-hosted runner in the cluster (with `kubectl` and RBAC to run pods in its namespace)
builds an image in a short-lived pod and pushes it to the registry:

```yaml
      - uses: kubemoot/release-actions/setup@<sha> # vX.Y.Z

      - env:
          REGISTRY: registry.example.org
          REGISTRY_HOST_IP: 192.0.2.10   # the in-cluster address the registry name points at
        run: |
          "${BUILD_IMAGE_DIR}/build-image-buildpacks.sh" \
            --pod "buildpacks-app-${GITHUB_SHA:0:8}-${GITHUB_RUN_NUMBER}" \
            --sha "${GITHUB_SHA}" --ref "${GITHUB_REF}" \
            --builder builder --run-image run-base \
            --buildpack paketo-buildpacks/nodejs \
            --env BP_NODE_RUN_SCRIPTS=build \
            app-dir "${REGISTRY}/project/app"
```

- `build-image-buildpacks.sh` runs the lifecycle `creator` from a pinned Paketo builder.
  The pod runs as a non-root user with every capability dropped, which Pod Security
  "restricted" admits. `--builder` and `--run-image` name entries of
  `buildpacks/images.yaml`; `--buildpack` (repeatable) replaces the builder's detection
  order with the named buildpacks; `--env KEY=VALUE` sets a build-time variable.
- `build-image-buildah.sh` builds a Dockerfile with Buildah in a user-namespaced pod
  (`hostUsers: false`), which Pod Security "baseline" admits. The nodes must allow user
  namespaces and install the Localhost seccomp profile `SECCOMP_PROFILE`. `--file`,
  `--label` and `--extra-tag` (main only) are its options.

Both push `:<sha>-amd64` and `:latest-amd64` from `refs/heads/main` (the amd64 half of a
multi-arch image) and only `:branch-<sha>` from any other ref, so a branch build never
moves a tag main uses. `--single-arch` pushes `:<sha>` and `:latest` directly, for an image
that stays amd64 only. The push credentials are the
docker config secret `PUSH_SECRET` (default `harbor-push`) in `NAMESPACE` (default
`arc-runners`). The header of each script lists all of its options and variables.

### The arm64 half

The in-cluster builders and runners are amd64, so the arm64 half is built on a GitHub-hosted
arm64 runner (`ubuntu-24.04-arm`, free for public repositories) and handed to the in-cluster
runner as a workflow artifact. Harbor never receives a push from outside and Cloudflare is
never on the path; the hosted job holds no registry credential and no secret.

- `install-pack.sh` installs the pinned arm64 `pack`, checked against its sha256.
- `build-image-arm64.sh` runs on the hosted runner (it refuses any other architecture) with
  the same `--builder`, `--run-image`, `--buildpack` and `--env` as
  `build-image-buildpacks.sh`, reads the same `buildpacks/images.yaml`, runs
  `pack build --platform linux/arm64` against the local Docker daemon, and writes
  `OUTPUT_DIR/image.tar`, a `docker save` archive of the one arm64 image, which it checks is
  linux/arm64. `--dockerfile` builds a Dockerfile with `docker build` instead.
- `push-arch-image.sh` runs on the in-cluster runner after the amd64 build. It checks that
  the archive is arm64 and that `<repository>:<sha>-amd64` exists and is amd64, pushes the
  archive to `:<sha>-arm64`, writes the index of the two halves by digest, checks that it
  lists exactly linux/amd64 and linux/arm64, and only then points `:<sha>` and `:latest` at
  it. A missing or mislabeled half fails the build: there is no amd64-only fallback. It takes
  `--archive-sha256`, the sha256 the hosted job computed over the archive, and fails on a mismatch
  before it reads or writes the registry.
- `install-crane.sh` installs the pinned crane (the index job's registry client).

The steps are shared as three composite actions and two reusable workflows, so a repository holds
only the calls: `arm64-tools` (the build helpers and pack), `arm64-handoff` (hash and upload the
archive; outputs `sha256`), `push-arm64-image` (download, verify, push, index), and the workflows
`build-arm64-image.yaml` (the hosted job; `prepare` is a script of the calling repository that
stages the application directory) and `index-arm64-image.yaml` (the in-cluster job; it needs the
caller's amd64 build). No run script holds a `${{ }}` expression: values arrive through env.
`check-branch-pins.sh` fails in CI when a `kubemoot/release-actions` pin comment names a branch.

## Signing

A publish script signs what it releases with the `rl_sign_*` helpers: keyless cosign,
by digest, under the GitHub OIDC identity of the running workflow (the job needs
`id-token: write`), so no key is stored anywhere.

- `rl_sign_preflight OUT_DIR` runs before anything is published: cosign must run, the
  job must be able to mint the OIDC token, and a real run logs cosign in to
  `RELEASE_REGISTRY` with `GHCR_USERNAME` and `GHCR_TOKEN`. A dry run only prints the
  identity the signatures would carry.
- `rl_sign_artifact REPOSITORY DIGEST [earlier]` signs `REPOSITORY@DIGEST` recursively
  (`cosign sign --recursive`: a multi-arch index and every platform manifest it lists each
  carry a signature), unless this workflow signed it already, and records it in
  `OUT_DIR/subjects.tsv`; `rl_index_children` reads an index's child digests from its manifest
  and `rl_sign_record REPOSITORY DIGEST` records each child, one attestation per line; `earlier` leaves
  out an artifact an earlier release published and attested. A failure stops the
  release before any tag.
- `rl_chart_repo TGZ` is the release registry repository of a packaged chart.
- `rl_sign_subjects_json` prints the recorded references as the `[{name, digest}]`
  matrix of the workflow's `actions/attest` job, which records SLSA build provenance.

Verify a signature:

```bash
cosign verify <repository>@<digest> \
  --certificate-identity https://github.com/<owner>/<repo>/.github/workflows/publish-release.yaml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

## Release notes

`rl_notes_document` writes the release body: the highlights file, the filtered list of
commits, and an "All commits" compare link.

- **Filter** (`rl_release_notes`): breaking changes (a `!` or a `BREAKING CHANGE:` footer,
  whoever wrote them), `feat` (New), `fix` (Fixed) and `perf` (Faster) are listed, plus
  `docs` when `RL_NOTES_DOCS=true`. Other types, the scopes `test`, `tests`, `ci`, `build`,
  `deps`, `deps-dev`, `lint`, `sonar`, `sonarqube`, `tooling`, `chore`, `staging` and
  `quality`, "address review findings/comments/feedback", "satisfy the lint/linter/sonar/
  sonarqube/codeql", `[skip ci]` and bot commits are left out. A `deps` commit that mentions
  security, a CVE, a vulnerability or a GHSA stays.
- **Keep a commit anyway:** add the trailer `Release-Notes: keep` to its message. It appears
  under New (`feat`), Faster (`perf`) or Fixed (anything else).
- **Highlights:** when `RL_HIGHLIGHTS_FILE` names a file (`.github/release-highlights.md`,
  or `.github/release-highlights/<crew>.md` for a crew), its text leads the notes. The first
  line must be `<!-- release: X.Y.Z -->`, the exact version being published, so a patch
  release never repeats the highlights before it. Then an intro line and the groups
  `### Breaking changes`, `### New`, `### Fixed` and `### Faster`. A missing, malformed or
  mismatched marker, or another heading, fails with an ERROR, so the dry run shows it. A
  blank or absent file is ignored.

## Versions

Every push to main that passes CI is tagged `vX.Y.Z` and gets a GitHub Release. The
version comes from this repository's own `release-candidate-version` action: `feat`
bumps the minor version, any other commit the patch, and a breaking change the major,
except that on 0.x it bumps the minor until a maintainer runs the Release workflow with
`allow_major`.

## Tests

```bash
bash tests/test-release-lib.sh
bash tests/test-build-image-buildpacks.sh
bash tests/test-build-image-buildah.sh
bash tests/test-build-image-arm64.sh
bash tests/test-push-arch-image.sh
bash tests/test-install-pack.sh
```

CI runs them, plus shellcheck and both actions, on every pull request and push.

## License

Apache License 2.0, see [LICENSE](LICENSE).
