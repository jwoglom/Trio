# Browser Build Monitor (prototype)

Trio watches the GitHub Actions workflow that builds it (`build_trio.yml` on the user's fork) and
keeps that workflow running: it re-enables the workflow when GitHub disables it, starts a build when
the last good one is over 7 days old, re-runs builds that GitHub could not find a macOS runner for,
and tells the user when the build has needed attention for 5 days.

This is a prototype for discussion. It touches no dosing, pump, CGM or Core Data code.

## Turning it on

Nothing to set up. Every browser build puts the monitor's settings in the app:

| Situation | What goes into the app | What Trio does |
|---|---|---|
| default, `GH_PAT` secret set (every working browser build) | repository, branch, workflow name, **`GH_PAT`** | everything below |
| default, no `GH_PAT` | repository, branch, workflow name | reads the public repository's runs; notifies on a disabled workflow, failing builds, or no build for 35 days |
| repository variable `BROWSER_BUILD_MONITOR` = `watch` | repository, branch, workflow name | as above, without the token |
| repository variable `BROWSER_BUILD_MONITOR` = `off` | nothing | nothing |

Builds made in Xcode on a Mac get none of this, so they have no monitor.

## Why the token is GH_PAT

The design asked for a token made by the build workflow, scoped to only enabling, starting and
reading this workflow, with no extra setup for the user. GitHub does not allow that:

- `GITHUB_TOKEN` stops working when the job ends (at most 24 hours), and GitHub App installation
  tokens last one hour. Neither can be kept in an app for 90 days.
- Fine-grained personal access tokens can only be made by a person in GitHub's settings. There is no
  API to create one, so the workflow cannot mint a narrow token.
- GitHub has no permission for "enable a workflow only if it is disabled" in any case. The narrowest
  token that could do the job is Actions: Read and write on one repository.

The only lasting credential the workflow has is the user's `GH_PAT`, which every browser build
already needs. James chose to put it in the app (2026-12-18) so users need no extra setup.

What the monitor needs from it: Actions read/write on the fork (enable workflow, dispatch, re-run
failed jobs, cancel, read runs, jobs, annotations and logs). Both kinds of `GH_PAT` the browser build
accepts work: a classic token with `repo` and `workflow`, or a fine-grained one with Actions access.

Still not possible, whatever the token:

1. **"Enable actions on forked repository"** (the banner a new fork shows on its Actions tab). GitHub
   has no documented API for that banner. The prototype calls
   `PUT .../workflows/build_trio.yml/enable`, which is documented for `disabled_manually` and
   `disabled_inactivity`; whether it also clears `disabled_fork` is **untested**. (A classic `GH_PAT`
   with `repo` could also call the repository-level `PUT /repos/{o}/{r}/actions/permissions`; the
   prototype does not.) If it fails, the user is told.
2. **A token whose expiry matches the build's 90 days.** The app holds whatever `GH_PAT` the build
   had. Trio reads GitHub's `GitHub-Authentication-Token-Expiration` header and shows the expiry
   when there is one (browser build guides suggest a token with no expiry). When the token stops
   working, reads fail and after 5 days the user is told to update `GH_PAT` and build again.

## Security risks, plainly

- **The token can be extracted from the app.** It sits in `BuildDetails.plist` inside the IPA,
  XOR-ed and base64-encoded so it does not show up in secret scanners or `strings`. That is not
  protection. Anyone who has the IPA can recover it in minutes. Keychain does not help: the token has
  to be in the IPA to reach the phone in the first place.
- **Who has the IPA:** the user; TestFlight testers they share the build with (for example family);
  Apple; anyone who gets the app off an unlocked phone. **Not** the public, because the workflow now
  deletes the IPA from the uploaded build artifacts when it carries a token. Without that step,
  anyone signed in to GitHub could download the IPA from a public fork's run and take the token.
- **Blast radius if it leaks is large.** A classic `GH_PAT` with `repo` and `workflow` acts as the
  user on **every repository they can reach**, public and private:
  - push code to the user's Trio fork, including its workflow files. The next build signs that code
    and puts it on the user's phone through TestFlight. **This is a path to changing the app that
    doses insulin.**
  - read the Match-Secrets repository (encrypted signing certificates; with `MATCH_PASSWORD`, which is
    not in the app, they decrypt), and read or change any other repository of theirs.
  - change repository settings, delete branches, start any workflow, burn Actions minutes.
  A fine-grained `GH_PAT` limited to the user's repositories narrows the "every repository" part but
  still allows pushing code if it has Contents write, which the browser build needs for syncing.
- **Owner-account abuse.** Everything done with the token shows as done by the user.
- **Never logged.** The token is passed to the build in a file, not an environment variable, so it
  cannot appear in xcodebuild's build-setting dump inside the uploaded `buildlog`. The workflow step
  never prints it. The app never logs it, sends it only to `api.github.com`, and strips it from the
  redirect GitHub uses for log downloads.
- **Disclosure and switching off.** The Browser Build screen says the token is in the app, what it
  can do, and that it can be extracted. A user can switch automatic builds off in the app (the token
  is then never sent), or set `BROWSER_BUILD_MONITOR` to `watch` or `off` and build again to remove
  it from the app.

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

## Decided

- 2026-12-18 (James): the token is the browser build's `GH_PAT`, made by nobody new; no GitHub App;
  no extra setup for users. Builds without a `GH_PAT` still embed the repository so the app can check.
- 2026-12-18 (James): a TestFlight upload every 7 days is fine even when nothing changed.

## Open questions for James

1. Should the 7-day rebuild be on by default for everyone, or only fix what stops the existing
   monthly schedule (disabled workflow, runner shortages)?
2. Is 08:00 ET to 18:00 PT the right definition of US business hours, and is an 8-hour spread right?
3. Does the fork banner state (`disabled_fork`) need solving? A classic `GH_PAT` could flip the
   repository-level Actions switch; the prototype does not try.
4. Given what a leaked `GH_PAT` can do (push code that gets built into the app), should the app
   warn users who share their TestFlight build with others?

## What was compiled and tested

The branch builds with Xcode 27 for the iOS simulator, and the whole `Trio Tests` scheme passes
(1469 tests, including the 46 new ones in `BrowserBuildMonitorTests.swift`). That ran on a GitHub
macOS runner in jwoglom/trio, using Trio's own unit test job on a separate test-only branch,
`browser-build-monitor-tests`, which is not meant for merging. SwiftFormat changed no files.

The GH_PAT version (2026-12-18 changes) passed the same 1469 tests on 2026-12-21 with Xcode 27.2.
Xcode 27.0 hangs while building on the current GitHub runner image, so the test branch uses 27.2.

The first build crashed the Swift compiler during code generation. The crash went away once the
monitor stopped passing its stored `any RandomNumberGenerator` straight into the generic `inout`
jitter functions (it now wraps it in `BrowserBuildRandomSource`). That this was the cause is an
inference from the two runs, not something the compiler said.

## Agentic test (2026-12-21)

The trio-test-harness simulator run on jwoglom/Trio PR 19 (watch-only, pointed at jwoglom/trio) found the
Browser Build section, status screen, build list, watch-only note and Check now all working, and the
"Browser Build needs attention" notification delivered. Tapping it opened the home screen instead of the
status screen. Two things in Trio, read from the code, would cause that when the tap launches the app:

- The notification delegate is set only after Core Data loads, and iOS drops a launching tap that has no
  delegate by the end of `didFinishLaunching`. `EarlyNotificationResponses` now holds such taps until
  `BaseUserNotificationsManager` takes over.
- Even a screen requested before the main view exists was cleared: `Main.StateModel` treated the nil that
  `$modal` publishes on subscribe as a dismissal and reset `mainModalScreen`. It now skips that first value.

Whether the harness's tap launched the app or reached a running one isn't known, so this is the likely
cause, not a proven one. A second agentic run, or killing Trio in the simulator and tapping the
notification, would confirm it. A tap on a running app took the same path as before.

## Not tested

- No call has been made to GitHub with a real token. Enabling a `disabled_fork` workflow, the format
  of the token-expiry header, and the exact runner-shortage messages are from GitHub's docs and
  community reports, not observed.
- No browser build has been run with the workflow change, so the plist merge in
  `capture-build-details.sh` and xcodebuild picking up the file are untested on macOS.
- The notification, its tap routing and the status screen have not been seen on a device or simulator.
- iOS background timing: how often checks actually happen on a phone is unknown.
