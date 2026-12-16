# Browser Build Monitor (prototype)

Trio watches the GitHub Actions workflow that builds it (`build_trio.yml` on the user's fork) and,
if the person building opted in with a token, keeps that workflow running: it re-enables the
workflow when GitHub disables it, starts a build when the last good one is over 7 days old,
re-runs builds that GitHub could not find a macOS runner for, and tells the user when the build has
needed attention for 5 days.

This is a prototype for discussion. It touches no dosing, pump, CGM or Core Data code.

## Turning it on

Repository variable `BROWSER_BUILD_MONITOR` (Settings > Secrets and variables > Actions > Variables):

| Value | What goes into the app | What Trio does |
|---|---|---|
| unset | nothing | nothing (the default) |
| `watch` | repository, branch, workflow name | reads the public repository's runs; notifies on a disabled workflow or no build for 35 days |
| `maintain` | the above plus the secret `TRIO_BUILD_MONITOR_TOKEN` | everything below |

`maintain` without the secret falls back to `watch` with a warning in the run.

The token should be a **fine-grained personal access token**, resource owner = the user, repository
access = **only the Trio fork**, repository permissions = **Actions: Read and write** (Metadata: Read
is added automatically). Nothing else.

## What a token can and cannot be limited to

GitHub has no permission for "enable a workflow only if it is disabled". The narrowest token that
can do what the monitor needs is Actions: Read and write on one repository. With it, anyone who
holds the token can, **on that repository only**:

- enable or disable any workflow
- start any workflow that has `workflow_dispatch`, on any branch (including `create_certs.yml`)
- re-run, cancel and delete workflow runs, and delete their logs
- read logs, and download and delete artifacts
- read and change Actions caches

It can **not**: read or change secrets or variables, push code, edit workflow files, change repository
settings, or reach any other repository. (Repository secrets need "Secrets"; workflow files need
"Workflows" plus "Contents"; repository-level Actions settings need "Administration".)

Two things James asked for are **not** possible with that token:

1. **"Enable actions on forked repository"** (the banner a new fork shows on its Actions tab). GitHub
   has no documented API for that banner. The repository-level switch
   (`PUT /repos/{o}/{r}/actions/permissions`) needs **Administration: write**, which can also change
   repository settings such as its name, visibility and branch protection. The prototype does not ask for it. It
   tries `PUT .../workflows/build_trio.yml/enable`, which is documented for `disabled_manually` and
   `disabled_inactivity`; whether it also clears `disabled_fork` is **untested**. If it fails, the
   user is told.
2. **A token whose expiry matches the build's 90 days.** Fine-grained tokens can only be made by a
   person in GitHub's settings (no API), with an expiry of 1 to 366 days or none (an organization can
   cap it). `GITHUB_TOKEN` dies with the job and GitHub App installation tokens last one hour, so the
   build cannot mint a fresh 90-day token itself. The user makes one token once; each build embeds
   it. Trio reads GitHub's `GitHub-Authentication-Token-Expiration` header and shows the expiry. When
   it expires, reads fail and after 5 days the user is told.

## Security risks, plainly

- **The token can be extracted from the app.** It sits in `BuildDetails.plist` inside the IPA,
  XOR-ed and base64-encoded so it does not show up in secret scanners or `strings`. That is not
  protection. Anyone who has the IPA can recover it in minutes. Keychain does not help: the token has
  to be in the IPA to reach the phone in the first place.
- **Who has the IPA:** the user; TestFlight testers they share the build with (for example family);
  Apple. **Not** the public, because the workflow now deletes the IPA from the uploaded build
  artifacts when it carries a token. Without that step, anyone signed in to GitHub could download the
  IPA from a public fork's run and take the token.
- **Blast radius if it leaks:** the Actions powers above on the user's Trio fork. The worst realistic
  abuse is burning the user's free Actions minutes, disabling their build workflow, deleting run
  history, or starting `create_certs.yml` and similar workflows repeatedly. A leaked token cannot read
  the Apple or match secrets or change code. Starting `build_trio.yml` builds the user's own code with
  the user's own secrets and uploads it to the user's own TestFlight, so it cannot inject code.
- **Owner-account abuse.** The token acts as the user. Runs it starts show as started by them, and
  minutes are counted against their account (GitHub's standard runners are free on public repositories).
- **Never logged.** The token is passed to the build in a file, not an environment variable, so it
  cannot appear in xcodebuild's build-setting dump inside the uploaded `buildlog`. The workflow
  step never prints it. The app never logs it, sends it only to `api.github.com`, and strips it from
  the redirect GitHub uses for log downloads.
- **Opt-in and disclosure.** Off by default. The status screen states what the token can do and that
  it can be extracted. A user can switch automatic builds off in the app and keep only the watching.

## What the app does

Code: `Trio/Sources/Services/BrowserBuildMonitor/`, screen: `Trio/Sources/Modules/BrowserBuildStatus/`.

- **When it checks.** At launch, on every return to the foreground, and from a 15-minute timer while
  the process is alive (Trio is usually kept alive by its CGM connection). Each of these only does
  work when a check is due. iOS gives no guarantee about any of them, and `BGTaskScheduler` would not
  give one either, so the prototype does not add a background task.
- **How often.** Every 7 days at most when all is well; daily while builds are failing; about 2 hours
  after starting a build; hourly while a build is running; at the planned time of a pending action.
- **Classifying a run.** `success` is a build. A scheduled run that cancelled itself with "Cancel run
  when there is nothing to build" is not a failure. A failed run counts as **no macOS runner** when
  GitHub's annotations say so ("not acquired by Runner", "No runner matching", "lost communication
  with the server"...) or when every failed job never reached a runner; billing messages ("spending
  limit", "account payments have failed") count as real failures. Everything else that failed is a
  real failure.
- **Starting builds.** When the last good build is over 7 days old, the monitor plans a
  `workflow_dispatch` at a random time in the next off-hours window. After real failures it backs off
  (1, 2, 4... days, at most 7) so a broken build is not retried every day.
- **No runner.** It re-runs the failed jobs of that run (up to 5 attempts in total), then starts a
  fresh run. A run that waited over 6 hours for a runner is cancelled and re-run later.
- **US business hours** are Monday to Friday, 08:00 New York to 18:00 Los Angeles (08:00 to 21:00
  Eastern), following daylight saving time. Everything the monitor starts is placed uniformly at
  random within the first 8 hours of the next off-hours stretch that is at least an hour long, and
  never in its last 30 minutes. If the phone slept through that window, a new time is picked.
- **"Browser Build needs attention".** Posted once per problem, cleared when the problem goes away:
  builds failing for real for 5 days or more (counted from the first failing run after the last good
  one; runner shortages neither extend nor break the streak), the workflow disabled and not fixable,
  GitHub refusing the token (401/403/404) for 5 days, or no good build for 14 days (35 in watch
  mode). Tapping it opens the Browser Build screen, also reachable from Settings > Features.

## Open questions for James

1. Should the token be a fine-grained PAT the user makes (this prototype), or should we ship a GitHub
   App (installation tokens can be scoped to Actions on one repository, but need a server to mint
   them, which puts the Foundation in the middle)?
2. Is it acceptable that TestFlight testers the user shares with can extract the token?
3. A build every 7 days means a TestFlight upload every 7 days, even with no code change. Should the
   monitor dispatch only when the build is within, say, 30 days of expiring?
4. Should the monitor dispatch at all when the scheduled run already builds monthly, or only fix
   what stops that schedule (disabled workflow, runner shortages)?
5. Is 08:00 ET to 18:00 PT the right definition of US business hours, and is an 8-hour spread right?
6. Does the fork banner state (`disabled_fork`) need solving? If yes, it needs Administration: write
   or a manual step.

## What was compiled and tested

The branch builds with Xcode 27 for the iOS simulator, and the whole `Trio Tests` scheme passes
(1469 tests, including the 46 new ones in `BrowserBuildMonitorTests.swift`). That ran on a GitHub
macOS runner in jwoglom/trio, using Trio's own unit test job on a separate test-only branch,
`browser-build-monitor-tests`, which is not meant for merging. SwiftFormat changed no files.

The first build crashed the Swift compiler during code generation. The crash went away once the
monitor stopped passing its stored `any RandomNumberGenerator` straight into the generic `inout`
jitter functions (it now wraps it in `BrowserBuildRandomSource`). That this was the cause is an
inference from the two runs, not something the compiler said.

## Not tested

- No call has been made to GitHub with a real token. Enabling a `disabled_fork` workflow, the format
  of the token-expiry header, and the exact runner-shortage messages are from GitHub's docs and
  community reports, not observed.
- No browser build has been run with the workflow change, so the plist merge in
  `capture-build-details.sh` and xcodebuild picking up the file are untested on macOS.
- The notification, its tap routing and the status screen have not been seen on a device or simulator.
- iOS background timing: how often checks actually happen on a phone is unknown.
