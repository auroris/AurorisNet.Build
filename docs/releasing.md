# Releasing

Every release is started by hand. Dependabot opens pull requests for package updates, and
`ci.yml` merges those that pass, except major version updates. What is merged waits on
`main` until the next release.

## Release a repository

1. Run the tests that CI leaves out, such as browser, live-database or other Umbraco
   releases, when the release changes code they cover. The developing guide lists them.
2. Open **Actions → Release → Run workflow** on `main`.
3. Read the GitHub release when the run ends. It lists the subject of each commit since the
   last release, below the text from `notes`.

| Input | Use |
|---|---|
| `version` | The version to publish, such as `1.2.3` or `1.2.3-rc.1`. Leave empty to raise the newest tag. A repository's first release needs one. Packages with Umbraco-aligned or FFmpeg versions have no such input. |
| `bump` | `patch` or `minor`, when `version` is empty. |
| `test` | Run the tests before publishing. On by default. |
| `dry-run` | Build, test and pack, and keep the packages as an artifact of the run for seven days. Nothing is tagged or published. |
| `notes` | Markdown shown above the list of commits. |

When a step fails after the tag was made, choose **Re-run failed jobs** within seven days,
or run the workflow again with the same version on the same commit. Both skip what is
published already. Enter that version even when the first run left it empty, because an
empty `version` raises the newest tag again.

`AurorisNet.ImageGallery.FFmpeg` can also start from its `upstream.yml`, by hand. That looks
for a newer stable FFmpeg release, checks its signature, moves the pin on `main` and starts
`release.yml`.

## Order between repositories

A package can only be published after the packages it depends on are on nuget.org. After
each release, let Dependabot bring it to the next repository, or raise the version there by
hand. Dependabot looks once a week and offers this family's packages without the week's
wait it gives others.

1. IdentityServer, InteractiveReports, Pressroom and ImageGallery.FFmpeg.
2. Umbraco.Utils, which needs IdentityServer. AppBlocks, which needs InteractiveReports and
   Pressroom. ImageGallery, which needs ImageGallery.FFmpeg.
3. AppHost, which needs AppBlocks and Umbraco.Utils.

For Umbraco 17 and 18, the old repositories take the place of Umbraco.Utils. Of those, only
Umbraco.IdentityServer.SSO and Umbraco.IdentityServer.Directory need IdentityServer.

## Umbraco versions

| Repository | Umbraco |
|---|---|
| [AurorisNet.Umbraco.Utils](https://github.com/auroris/AurorisNet.Umbraco.Utils) | 19 and later. Holds the small Umbraco packages and publishes them together under one version. |
| ApplicationVirtualPathFix, BreakGlass, CultureFallback, DisableTelemetry, Drawio, IdentityServer.Directory, IdentityServer.SSO and PageMedia, each in its own `AurorisNet.Umbraco.*` repository | 17 and 18, as each README says. |
| AurorisNet.Umbraco.AppBlocks and AurorisNet.Umbraco.AppHost | 19 and later on `main`. The branch `umbraco-18` takes security fixes for 18. |

`actions/version` publishes from `main` alone. Before the first release from `umbraco-18`,
allow that branch there. Enter the `version` by hand, because the newest tag belongs to
`main`.

A site does not need a new version of these packages to install an Umbraco patch. Name the
patch in the site's project, for every `Umbraco.Cms*` package it uses.

To add an Umbraco 17 or 18 release to one of the old repositories, run this from its
checkout, then the tests, and commit when they pass:

```powershell
../AurorisNet.Build/scripts/Add-UmbracoRelease.ps1 -Releases 18.4.1
```

## Version numbers

**Semantic versions.** Most packages are numbered `MAJOR.MINOR.PATCH`, and all packages of a
repository share the number. Raise `minor` for a new feature or a minor release of a
dependency, and `patch` otherwise. While the newest tag is a prerelease such as
`v0.1.0-alpha.1`, an empty `version` continues the series with `0.1.0-alpha.2`.

**Umbraco-aligned versions.** The old repositories of ApplicationVirtualPathFix,
CultureFallback and DisableTelemetry name the newest Umbraco release they were tested on,
followed by a count, such as `18.3.2.1`. The number is no upper limit. One release publishes
a package for each supported Umbraco major version, so a site can float on `18.*` or `17.*`.

**FFmpeg versions.** `AurorisNet.ImageGallery.FFmpeg` has the version of the FFmpeg release it
was built from. FFmpeg 9.1 becomes `9.1.0`.

## nuget.org trusted publishing

`release.yml` holds no API key. nuget.org exchanges the run's GitHub token for a key that
lasts one hour, when a trusted publishing policy matches the run. Each repository needs one
policy on nuget.org, under **Trusted Publishing**, created by the `AurorisNet` account:

| Setting | Value |
|---|---|
| Repository owner | `auroris` |
| Repository | The repository's name, such as `AurorisNet.Umbraco.Utils` |
| Workflow file | `release.yml` |
| Environment | Empty |

List every package id of the repository in the one policy, because nuget.org uses a single
matching policy for a run. A package that moves to another repository needs its id in that
repository's policy. After a repository is renamed, edit its policy, or the login step fails
with `No matching trust policy`.

The policy matches the workflow file of the job that asks for the key, so keep the name
`release.yml`. The publish steps are a composite action for this reason: they run inside the
repository's own workflow.

## The jobs of a release

The job that builds, tests and packs runs code from NuGet and npm, so it can only read the
repository. It ends with `actions/hand-over`, which keeps the files and returns their
checksums. The `publish` job checks out nothing. `actions/publish` compares the files with the
checksums, attests them, reserves the tag, pushes to nuget.org and creates the GitHub release.

To check where a file from a GitHub release was built:

```powershell
gh attestation verify AurorisNet.Umbraco.BreakGlass.1.2.3.nupkg --repo auroris/AurorisNet.Umbraco.BreakGlass
```

The copy on nuget.org has another hash, because nuget.org signs it, so the check fails there.

## Signing Windows binaries

ImageGallery and Pressroom sign their binaries with `actions/sign` and the Azure Artifact
Signing certificate, in a job of its own with `id-token: write`. Azure exchanges the run's
GitHub token for a session, so no secret is stored. One Entra app registration signs for
every repository. It has the role **Artifact Signing Certificate Profile Signer** on the
certificate profile, and a federated credential for each repository that signs:

| Setting | Value |
|---|---|
| Scenario | Other issuer |
| Issuer | `https://token.actions.githubusercontent.com` |
| Subject identifier | The repository's subject prefix, followed by `:ref:refs/heads/main` |
| Audience | `api://AzureADTokenExchange` |

This prints the prefix. Renaming a repository can change it, and a subject that differs from
the token's fails the sign-in with `AADSTS700213`:

```powershell
gh api repos/auroris/AurorisNet.ImageGallery/actions/oidc/customization/sub --jq .sub_claim_prefix
```

Each repository that signs has these under **Settings → Secrets and variables → Actions →
Variables**:

| Variable | Value |
|---|---|
| `SIGNING_CLIENT_ID` | The application (client) ID of the app registration. Without it the files are released unsigned, with a warning. |
| `SIGNING_TENANT_ID` | Its directory (tenant) ID |
| `SIGNING_ENDPOINT` | The endpoint of the region where the signing account was created, such as `https://eus.codesigning.azure.net/`. Another region's fails with a 403 response. |
| `SIGNING_ACCOUNT` | The name of the Artifact Signing account |
| `SIGNING_CERTIFICATE_PROFILE` | The name of the certificate profile |

## Protecting this repository

The package repositories call the actions here at `main`, with the rights to publish, so a
push to `main` changes how all of them release. Protect `main` with a ruleset under
**Settings → Rules → Rulesets** that restricts deletions, blocks force pushes and requires a
pull request with both **Test the scripts** checks. In each package repository, a ruleset for
`v*` tags that restricts updates and deletions keeps a published version on its commit.

Dependabot's pull requests here wait for a person. Read the action's release notes, then
merge.
