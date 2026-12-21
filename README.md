# GitHub Project Launch Kit

A small CLI that prepares a folder or repo for GitHub: checks, warnings and a
launch checklist. No AI, no telemetry, no plugins, no config files.
Dry-run by default. Version **1.0.0**.

## Install

Download `github-project-launch-kit-1.0.0.zip` or `.tar.gz` from the release,
extract it, and run the script from that folder. On Linux/macOS/Git Bash:

```bash
chmod +x launch-kit.sh
./launch-kit.sh --path /path/to/project
```

Or clone the repository and run the same scripts directly. Nothing is
installed system-wide and there is no package-manager dependency.

## Run it

**Windows (PowerShell):**
```powershell
.\launch-kit.ps1                          # dry-run checks on the current folder
.\launch-kit.ps1 -Path C:\code\myrepo     # check another folder
.\launch-kit.ps1 -Apply                   # enable GitHub guards + write LAUNCH-CHECKLIST.md
.\launch-kit.ps1 -Strict                  # exit 2 if local warnings remain
.\launch-kit.ps1 -Json                    # machine-readable output
```

**Linux / macOS / Git Bash:**
```bash
./launch-kit.sh                           # dry-run checks on the current folder
./launch-kit.sh --path /srv/code/myrepo   # check another folder
./launch-kit.sh --apply                   # enable GitHub guards + write LAUNCH-CHECKLIST.md
./launch-kit.sh --strict                  # exit 2 if local warnings remain
./launch-kit.sh --json                    # machine-readable output
```

`--dry-run` / `-DryRun` are also accepted explicitly, but dry-run is already
the default. `--strict` and `--json` are independent and can be combined.

## What it checks

| Section | Detail |
|---|---|
| Repository | Is the folder a Git repository? |
| Project files | README, LICENSE (or COPYING), .gitignore, project metadata (package.json, pyproject.toml, go.mod, Cargo.toml, *.csproj, ...) |
| Documentation | README references to files that do not exist, exist only in the working tree (not tracked by git), or differ in capitalization from the tracked path; documented npm scripts, package managers or runtimes that contradict the manifest; directly invoked `.sh` scripts without Git's executable bit. Credential stores the secrets check already warns about (`.npmrc`, `.netrc`, `.aws/credentials`, `.docker/config.json`) are read as advice, not as references to files the project should ship |
| Secrets & personal paths | Private key blocks, AWS keys, GitHub/Slack/OpenAI/Google/Stripe/npm tokens, credential-style assignments, exposed `.env`, untracked-and-unignored sensitive files (`.env.local`, keys, `.p12`/`.pfx`, `.npmrc`, `.netrc`, `.git-credentials`, `.aws/credentials`, `.docker/config.json`), personal absolute paths (`C:\Users\...`, `E:\...`, `/home/...`, `/Users/...`) |
| GitHub protections | Branch rules, Dependabot alerts, secret push protection — via the `gh` CLI |
| Launch checklist | Printed every run; written to `LAUNCH-CHECKLIST.md` with `-Apply` |

In a git repo only **tracked** files are scanned (that is what would get
published); in a plain folder everything except `.git`, `node_modules`,
build/venv directories and obvious binaries is scanned.

The documentation check is deliberately narrow, because a naive one is mostly
noise. It reads the root README only, and only reports a documented path
(one containing `/`) that does not exist at the README's directory or the repo
root; bare filenames are left alone, since prose that names a file is far more
often illustration than a promise. Generated and build output (`dist/`,
`coverage/`, `.min.js`), download/create/delete commands, placeholders, URLs,
MIME types and npm module names are ignored. In a git repo a referenced
file that exists but is not tracked is reported too, because it disappears
when the project is transferred; a tracked path whose capitalization differs
from the documentation is reported because it breaks on case-sensitive
filesystems. A `.sh` script is checked for Git's executable bit only when the
documentation starts a command with it directly; `bash script.sh`,
`sh script.sh` and prose mentions are left alone. Outside a repo those Git
checks are skipped. The manifest side reports a documented
`npm run <script>` that `package.json` does not define, a single Node lockfile
that the docs contradict, more than one Node lockfile, and a documented
`requires Node.js/Python X` that disagrees with the pinned version.

## Dry-run by default

Nothing is changed unless you pass `-Apply` / `--apply`. And even then the
tool only:

- enables the same three guards as `gh-guard` (identical ruleset name and
  payloads, so the two tools skip each other's rules — safe to re-run either),
- writes `LAUNCH-CHECKLIST.md` (never overwrites an existing one).

It never deletes files, never force-pushes, never changes remotes and never
publishes anything.

## Strict mode

`--strict` / `-Strict` turns the local checks into a release gate. It exits
`2` when any actionable local warning remains: missing project files, doc
drift, case or executable-bit problems, personal paths, an unignored `.env`,
or an untracked sensitive file. Existing security exit `1` still wins when the
folder is not a Git repository or a likely secret is found.

GitHub guard status is not part of strict mode: it depends on `gh`, network and
repository plan, so it stays advisory and is still listed in the checklist.

## GitHub protections

| Guard | Effect |
|---|---|
| `protect-default-branch` ruleset | Force-push and default-branch deletion blocked for everyone, including you |
| Dependabot alerts | Email alerts for vulnerable dependencies |
| Secret push protection | Pushes containing API keys/tokens are rejected |

Same plan limitation as gh-guard: branch rules on **private** repos need
GitHub Pro; on the free plan they apply to public repos. The tool reports
`plan-limited` instead of failing.

Without the `gh` CLI, or without a GitHub `origin` remote, the tool prints
the manual Settings toggles instead of doing nothing silently.

## Output

Small sections, `+` / `!` / `x` symbols for success / warning / error.
Colors are used only when the terminal supports them and `NO_COLOR` is unset.

```
GitHub Project Launch Kit
version: 1.0.0
folder : C:\code\myrepo
mode   : dry run (nothing will be changed)

== Repository ==
[+] Git repository detected

== Project files ==
[+] README: README.md
[!] LICENSE not found
...
```

### JSON

`--json` / `-Json` prints one JSON object and suppresses the text report. It
never contains secret values, only the finding name and file/line where
available. Both ports emit the same structure:

```json
{
  "tool": "github-project-launch-kit",
  "version": "1.0.0",
  "root": "/path/to/project",
  "mode": "dry-run",
  "strict": false,
  "isGitRepo": true,
  "guards": { "branch": "ok", "dependabot": "ok", "secretPush": "ok" },
  "findings": [
    { "category": "documentation", "severity": "warning", "message": "...", "source": "README.md:3", "kind": "missing-resource" }
  ],
  "checklist": ["..."],
  "exitCode": 0
}
```

`root` is the checked folder in the platform's native form: a drive path such
as `C:\\code\\repo` under Git Bash or Cygwin, where the shell itself uses
`/c/code/repo`, and a POSIX path elsewhere. The text report keeps the shell's
own path. WSL ships `wslpath` rather than `cygpath`, so there `root` stays in
the `/mnt/c/...` form.

`findings[].category` is one of `repository`, `project-files`, `documentation`,
`secrets`, `environment` or `personal-paths`. `severity` is `error` or
`warning`. `kind` is the documentation finding kind, or an empty string.
`guards` reports `ok`, `pending`, `plan-limited`, `unavailable`, `manual` or
`explain`.

## Exit codes

- `0` — ready (warnings allowed unless strict mode is on)
- `1` — not a Git repository, likely secrets were found, or a usage error
- `2` — strict mode and actionable local findings remain

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1
bash tests/run-tests.sh
```

Hand-rolled asserts over temp-dir fixtures — no test framework, no
dependencies, mirroring the zero-dependency style of `..\gh-guard`. The GitHub
guard path runs against a stand-in `gh` that records its arguments, so neither
suite needs network access or a `gh` login, and no test can touch a real repo.

Both suites also run `tests/fixtures/doc-parity/` against one shared golden
file, `tests/fixtures/doc-parity/expected.txt`, so a rule that drifts in only
one language fails there. After an intended rule change, regenerate it with
`UPDATE_PARITY=1 bash tests/run-tests.sh`; the PowerShell suite honours the
same `UPDATE_PARITY=1` environment variable.

Precision on real repos is measured by a corpus harness, not by the suites:

```sh
tests/corpus/run.sh              # measure against the adjudicated findings
tests/corpus/run.sh --list       # print findings, for adjudication
tests/corpus/run.sh --no-fetch   # use the clone cache only, offline
```

`tests/corpus/repos.txt` pins 27 abandoned repos by commit; they are cloned
once into the gitignored `tests/corpus/.cache`. `tests/corpus/expected.csv`
holds the hand-read verdict for every finding those commits produced, so a
rule change that adds a finding fails as unadjudicated, one that unmasks a
known false positive fails as a regression, and one that stops reporting a
true positive fails as a lost detection.

`tests/corpus/check.sh` is the offline half the suites run, and what it checks
depends on one thing -- whether the clones are there:

- **No cache** (a fresh clone, a GitHub runner): it enforces the 27 pinned
  commits, that every `expected.csv` row names a pinned repo and a verdict, and
  that every rule id either port can emit appears in `tests/corpus/kinds.txt`.
  The scan is skipped with a printed `SKIP cached scan` reason and nothing is
  fetched.
- **Cache present**: it also runs `run.sh --no-fetch` and holds the result to
  the repo's claims -- the observed rule kinds must be exactly the adjudicated
  ones, every finding must be accounted for by a row, and no kind may be
  observed that `kinds.txt` calls not-on-corpus. A rule change that starts or
  stops producing findings on the pinned repos then fails the check instead of
  passing quietly.

Adding a rule id without saying what the corpus does with it fails the Bash
suite on every runner.

The PowerShell suite also runs the Bash port's JSON output against the same
fixture and compares findings, checklist and exit code. GitHub Actions runs
the Bash suite on Ubuntu and Windows, the same suite on macOS under `/bin/bash`
(the Bash 3.2 Apple ships), and the PowerShell suite on Windows; see
`.github/workflows/ci.yml`. That workflow also scans this repository with the
kit itself (`tests/self-scan.sh`) and fails on any finding the scan rates
`error`, whatever detector produced it. Warnings stay advisory there: they are
the machine-specific paths the README shows as examples and the fixture paths
the suites create.

## Release artifacts

```bash
bash release.sh
```

This writes `dist/github-project-launch-kit-1.0.0.tar.gz` and `.zip` (when a
zip tool is available), plus `.sha256` checksums. The archives contain the two
implementations, this README and the MIT `LICENSE`. `release.sh` refuses to
build when `LICENSE` is missing.

The archives are tested as archives, not as source:

```bash
bash release.sh
bash tests/release-test.sh
```

That extracts both of them into a temporary folder and runs the documented
examples from the extracted copies, so it catches a stale or incomplete
archive that the source suites cannot see. Both archives are checked against
their published `.sha256` sidecars before anything is extracted, then for the
same files, the dry run on the current folder (exit `1` outside a repo), and
`--path` on a clean repository (exit `0`) through both ports. The tar.gz then
covers the full gate: exit `0`/`2`/`1` for six fixtures through both ports,
the `--json`/`-Json` structure (parsed by `tests/json-check.awk`, no `jq` or
python needed), LF versus CRLF findings, `--apply` writing only
`LAUNCH-CHECKLIST.md`, and that every dry run leaves the target folder byte
for byte unchanged. The zip has to extract byte-identical files and reach the
exit `2` gate itself.

Every fixture path contains a space. `KEEP=1` keeps the work directory for
inspection; the PowerShell half and the zip are skipped with a printed reason
when `pwsh`/`powershell` or `unzip` is missing. It fails rather than skips when
`dist/` has no tar.gz, so run `release.sh` first. Each fixture run starts the
real script, so on a machine with slow process creation the whole test takes a
few minutes; it is a release gate, not part of the fast suite.

## Requirements

- `git`
- `gh` CLI (optional, only for GitHub protections): https://cli.github.com
- PowerShell 5.1+ on Windows, or bash 3.2+ on Linux, macOS or Git Bash

Bash and PowerShell are tested locally on Windows (Git Bash and Windows
PowerShell 5.1). CI runs the Bash suite on Ubuntu and Windows, the same suite
under `/bin/bash` on macOS (the Bash 3.2 macOS ships), and the PowerShell suite
on Windows. The release archives are built and verified only after those three
suite jobs pass; the job that builds them runs `release.sh` and
`tests/release-test.sh` on the archives themselves.

## License

MIT, see `LICENSE`.

## Related

`..\gh-guard` applies the same three GitHub guards to any repo you own.
This tool checks a folder *before* launch; gh-guard hardens repos *after*.

## Deskwell storefront

A [Gumroad product page](https://eandab0t.gumroad.com/l/woafqo) is being prepared and is not currently available for purchase or download.

[Browse Deskwell's software catalog](https://eandab0t.gumroad.com).
