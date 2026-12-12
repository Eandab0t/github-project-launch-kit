# Focused tests for the launch-kit checks. No test framework, no dependencies.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1

$ErrorActionPreference = "Stop"

# Dot-source the script: defines the check functions, skips the main run.
. (Join-Path $PSScriptRoot "..\launch-kit.ps1")

$script:pass = 0
$script:fail = 0

function Assert([string]$Name, [bool]$Condition) {
    if ($Condition) { $script:pass++; Write-Host "ok   - $Name" }
    else            { $script:fail++; Write-Host "FAIL - $Name" }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("launch-kit-tests-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tmp | Out-Null

try {
    # --- 1. git repository detection -------------------------------------------
    $plain = Join-Path $tmp "plain"; New-Item -ItemType Directory $plain | Out-Null
    Assert "plain folder is not a git repo" (-not (Test-GitRepo $plain))
    $repo = Join-Path $tmp "repo"; New-Item -ItemType Directory (Join-Path $repo ".git") -Force | Out-Null
    Assert "folder with .git is a git repo" (Test-GitRepo $repo)

    # --- 2. project file detection ---------------------------------------------
    $empty = Join-Path $tmp "empty"; New-Item -ItemType Directory $empty | Out-Null
    $f = Get-ProjectFiles $empty
    Assert "empty folder: README missing"     (-not $f.Readme)
    Assert "empty folder: LICENSE missing"    (-not $f.License)
    Assert "empty folder: .gitignore missing" (-not $f.Gitignore)
    Assert "empty folder: no metadata"        (-not $f.Metadata)

    $full = Join-Path $tmp "full"; New-Item -ItemType Directory $full | Out-Null
    Set-Content (Join-Path $full "README.md")   "hi"
    Set-Content (Join-Path $full "LICENSE")     "MIT"
    Set-Content (Join-Path $full ".gitignore")  "node_modules"
    Set-Content (Join-Path $full "package.json") "{}"
    $f = Get-ProjectFiles $full
    Assert "README found"                        ($f.Readme -eq "README.md")
    Assert "LICENSE found"                       ($f.License -eq "LICENSE")
    Assert ".gitignore found"                    ($f.Gitignore -eq ".gitignore")
    Assert "package.json detected as metadata"   ($f.Metadata -eq "package.json")

    # --- 3. .env exposure note --------------------------------------------------
    $envDir = Join-Path $tmp "envd"; New-Item -ItemType Directory $envDir | Out-Null
    Set-Content (Join-Path $envDir ".env") "SECRET=1"
    Assert ".env without .gitignore flagged"   ((Get-EnvNote $envDir @{ Gitignore = "" }) -ne "")
    Set-Content (Join-Path $envDir ".gitignore") ".env`n"
    Assert ".env covered by .gitignore passes" ((Get-EnvNote $envDir @{ Gitignore = ".gitignore" }) -eq "")

    # --- 4. secret detection ----------------------------------------------------
    # Fake credentials, assembled at run time so this file never contains a
    # pattern-matching literal (keeps secret scanners quiet about the tests).
    $sec = Join-Path $tmp "sec"; New-Item -ItemType Directory $sec | Out-Null
    $awsKey     = 'AKIA' + 'ABCDEFGHIJKLMNOP'
    $awsSecret  = 'wJalrXUtnFEMI/' + 'K7MDENG/bPxRfiCY'
    $privateKey = '-----BEGIN ' + 'RSA PRIVATE KEY-----'
    $ghToken    = 'ghp_' + 'abcdefghijklmnopqrstuvwxyz123456'
    Set-Content (Join-Path $sec "config.txt")     "aws key $awsKey here"
    $credLine = 'aws_secret_access_' + "key = $awsSecret"
    Set-Content (Join-Path $sec "aws-secret.txt") $credLine
    Set-Content (Join-Path $sec "id_rsa")         "${privateKey}`nabc"
    Set-Content (Join-Path $sec "notes.md")       "my token is $ghToken"
    Set-Content (Join-Path $sec "clean.txt")      "just regular text, nothing to see"
    Set-Content (Join-Path $sec "placeholder.txt") 'API_KEY = "YOUR_EXAMPLE_KEY_HERE"'
    $stripeKey = 'sk_' + 'live_' + '51H8xQ2eZvKYlo2C'
    $npmToken  = 'npm_' + 'abcdefghijklmnopqrstuvwxyz0123456789'
    Set-Content (Join-Path $sec "stripe.txt")   "charge with $stripeKey"
    Set-Content (Join-Path $sec "npmrc.txt")    "//registry.npmjs.org/:_authToken=$npmToken"
    Set-Content (Join-Path $sec "npm-word.txt") "run npm_install_please now"
    Set-Content (Join-Path $sec "ref.txt")      'api_key=$MY_API_TOKEN'
    $hits = @(Find-Secrets $sec)
    Assert "AWS access key detected"       (@($hits | Where-Object { $_ -match "AWS access key" }).Count -gt 0)
    Assert "credential assignment detected" (@($hits | Where-Object { $_ -match "credential assignment" -and $_ -match "aws-secret.txt" }).Count -gt 0)
    Assert "private key detected"          (@($hits | Where-Object { $_ -match "private key block" }).Count -gt 0)
    Assert "GitHub token detected"         (@($hits | Where-Object { $_ -match "GitHub token" }).Count -gt 0)
    Assert "clean file not flagged"        (@($hits | Where-Object { $_ -match "clean\.txt" }).Count -eq 0)
    Assert "placeholder value not flagged" (@($hits | Where-Object { $_ -match "placeholder\.txt" }).Count -eq 0)
    Assert "Stripe live key detected" (@($hits | Where-Object { $_ -match "Stripe live key" -and $_ -match "stripe\.txt" }).Count -gt 0)
    Assert "npm token detected" (@($hits | Where-Object { $_ -match "npm token" -and $_ -match "npmrc\.txt" }).Count -gt 0)
    Assert "npm-like word not flagged" (@($hits | Where-Object { $_ -match "npm-word\.txt" }).Count -eq 0)
    Assert "variable value not flagged" (@($hits | Where-Object { $_ -match "ref\.txt" }).Count -eq 0)

    # --- 5. personal path detection ---------------------------------------------
    $pp = Join-Path $tmp "pp"; New-Item -ItemType Directory $pp | Out-Null
    $winUser  = 'C:' + '\Users\ean\Documents\report.docx'
    $unixHome = '/ho' + 'me/alice/build.log'
    Set-Content (Join-Path $pp "a.txt") "see $winUser"
    Set-Content (Join-Path $pp "b.txt") "logs at $unixHome"
    Set-Content (Join-Path $pp "c.txt") "portable relative path ./data"
    $phits = @(Find-PersonalPaths $pp)
    Assert "Windows user path detected"  (@($phits | Where-Object { $_ -match "a\.txt" -and $_ -match "Windows user path" }).Count -gt 0)
    Assert "Unix home path detected"     (@($phits | Where-Object { $_ -match "b\.txt" -and $_ -match "Unix home path" }).Count -gt 0)
    Assert "relative path not flagged"   (@($phits | Where-Object { $_ -match "c\.txt" }).Count -eq 0)

    # --- 6. GitHub slug parsing -------------------------------------------------
    Assert "https URL parsed"    ((ConvertTo-GithubSlug "https://github.com/ean/api.git") -eq "ean/api")
    Assert "ssh URL parsed"      ((ConvertTo-GithubSlug "git@github.com:ean/api.git") -eq "ean/api")
    Assert "trailing slash ok"   ((ConvertTo-GithubSlug "https://github.com/ean/api/") -eq "ean/api")
    Assert "non-github ignored"  ((ConvertTo-GithubSlug "https://gitlab.com/ean/api.git") -eq "")
    Assert "empty URL ignored"   ((ConvertTo-GithubSlug "") -eq "")

    # --- 7. launch checklist ----------------------------------------------------
    $items = @(New-Checklist -IsRepo $false -Files @{ Readme=""; License=""; Gitignore=""; Metadata="" } `
                             -Secrets @("x") -Paths @() -EnvNote "" -PendingGuards @())
    Assert "checklist: git init suggested"    (@($items | Where-Object { $_ -match "git init" }).Count -eq 1)
    Assert "checklist: license suggested"     (@($items | Where-Object { $_ -match "LICENSE" }).Count -eq 1)
    Assert "checklist: gitignore suggested"   (@($items | Where-Object { $_ -match "\.gitignore" }).Count -eq 1)
    Assert "checklist: secret item present"   (@($items | Where-Object { $_ -match "secret" }).Count -ge 1)
    $items2 = @(New-Checklist -IsRepo $true -Files @{ Readme="README.md"; License="LICENSE"; Gitignore=".gitignore"; Metadata="package.json" } `
                              -Secrets @() -Paths @() -EnvNote "" -PendingGuards @())
    Assert "checklist: complete repo gets a single all-clear line" ($items2.Count -eq 1)

    # --- 8. integration: the real script, dry run -------------------------------
    if (Test-CommandAvailable "git") {
        & (Join-Path $PSScriptRoot "..\launch-kit.ps1") -Path $full *> $null
        Assert "dry-run on non-repo folder exits 1" ($LASTEXITCODE -eq 1)
        & (Join-Path $PSScriptRoot "..\launch-kit.ps1") -Path $repo *> $null
        Assert "dry-run on repo fixture exits 0" ($LASTEXITCODE -eq 0)
        Assert "dry-run wrote no checklist file" (-not (Test-Path (Join-Path $repo "LAUNCH-CHECKLIST.md")))
    }
    # --- 9. documentation: missing documented resources -------------------------
    $doc = Join-Path $tmp "doc"
    New-Item -ItemType Directory (Join-Path $doc "scripts") -Force | Out-Null
    New-Item -ItemType Directory (Join-Path $doc "docs") -Force | Out-Null
    Set-Content (Join-Path $doc "README.md") @(
        "# Demo",
        "",
        "Run ``scripts/setup.sh`` first.",
        "",
        "The API answers ``application/json``; config lives in ``.env.example``.",
        "",
        "Build output goes to ``dist/app.js``.",
        "",
        "Download with ``wget https://example.com/yolo.cfg``.",
        "",
        "Read ``docs/guide.md`` later."
    )
    Set-Content (Join-Path $doc ".env.example") "PORT=1"
    $di = @(Get-DocDrift $doc (Get-ProjectFiles $doc))
    Assert "doc: missing documented file found"    (@($di | Where-Object { $_.Message -match 'scripts/setup\.sh' }).Count -eq 1)
    Assert "doc: missing doc-relative file found" (@($di | Where-Object { $_.Message -match 'docs/guide\.md' }).Count -eq 1)
    Assert "doc: existing dotfile not flagged"    (@($di | Where-Object { $_.Message -match 'env\.example' }).Count -eq 0)
    Assert "doc: build output not flagged"        (@($di | Where-Object { $_.Message -match 'app\.js' }).Count -eq 0)
    Assert "doc: MIME type not flagged"           (@($di | Where-Object { $_.Message -match 'application/' }).Count -eq 0)
    Assert "doc: downloaded file not flagged"     (@($di | Where-Object { $_.Message -match 'yolo' }).Count -eq 0)

    Set-Content (Join-Path $doc "scripts/setup.sh") "echo hi"
    Set-Content (Join-Path $doc "docs/guide.md") "# Guide"
    Assert "doc: clean once the documented files exist" (@(Get-DocDrift $doc (Get-ProjectFiles $doc)).Count -eq 0)

    # --- 10. documentation: manifest drift --------------------------------------
    $drift = Join-Path $tmp "drift"
    New-Item -ItemType Directory $drift | Out-Null
    Set-Content (Join-Path $drift "README.md") @(
        "# Drift",
        "",
        "Install with ``npm install``.",
        "",
        '```bash',
        "npm run build:cli",
        "npm run build",
        "yarn global add left-pad",
        '```',
        "",
        "This requires Node.js 14 to run."
    )
    Set-Content (Join-Path $drift "package.json") @(
        '{',
        '  "name": "drift",',
        '  "engines": { "node": ">=18" },',
        '  "scripts": {',
        '    "build": "tsc",',
        '    "test": "node t.js"',
        '  }',
        '}'
    )
    Set-Content (Join-Path $drift "yarn.lock") ""
    $dd = @(Get-DocDrift $drift (Get-ProjectFiles $drift))
    Assert "doc: documented script missing from package.json" (@($dd | Where-Object { $_.Kind -eq 'missing-script' -and $_.Message -match 'build:cli' }).Count -eq 1)
    Assert "doc: only the missing script is flagged"         (@($dd | Where-Object { $_.Kind -eq 'missing-script' }).Count -eq 1)
    Assert "doc: yarn global add not treated as a script"    (@($dd | Where-Object { $_.Message -match 'global' }).Count -eq 0)
    Assert "doc: lockfile vs documented manager"             (@($dd | Where-Object { $_.Kind -eq 'manager-mismatch' }).Count -eq 1)
    Assert "doc: documented runtime contradicts engines"     (@($dd | Where-Object { $_.Kind -eq 'version-mismatch' -and $_.Message -match 'Node.js 14' }).Count -eq 1)

    # --- 11. documentation: consistent project is clean --------------------------
    $cleanDoc = Join-Path $tmp "clean-doc"
    New-Item -ItemType Directory $cleanDoc | Out-Null
    Set-Content (Join-Path $cleanDoc "README.md") @("# Clean", "", "Run ``npm run build`` with Node.js 18.")
    Set-Content (Join-Path $cleanDoc "package.json") @('{', '  "engines": { "node": ">=18" },', '  "scripts": { "build": "tsc" }', '}')
    Set-Content (Join-Path $cleanDoc "package-lock.json") ""
    Assert "doc: consistent project has no drift" (@(Get-DocDrift $cleanDoc (Get-ProjectFiles $cleanDoc)).Count -eq 0)


    # --- 12. documentation: referenced file exists but is not tracked ------------
    if (Test-CommandAvailable "git") {
        $gt = Join-Path $tmp "doc-untracked"
        New-Item -ItemType Directory (Join-Path $gt "scripts") -Force | Out-Null
        Set-Content (Join-Path $gt "README.md") @("# D", "", "Run ``scripts/setup.sh`` first.")
        Set-Content (Join-Path $gt "scripts/setup.sh") "echo hi"
        & git -C $gt init -q *> $null
        & git -C $gt add README.md *> $null
        $gu = @(Get-DocDrift $gt (Get-ProjectFiles $gt))
        Assert "doc: existing but untracked file flagged" (@($gu | Where-Object { $_.Kind -eq 'untracked-resource' }).Count -eq 1)
        & git -C $gt add scripts/setup.sh *> $null
        Assert "doc: tracked file not flagged" (@(Get-DocDrift $gt (Get-ProjectFiles $gt) | Where-Object { $_.Kind -eq 'untracked-resource' }).Count -eq 0)
    }
    $np = Join-Path $tmp "doc-nogit"
    New-Item -ItemType Directory (Join-Path $np "scripts") -Force | Out-Null
    Set-Content (Join-Path $np "README.md") @("# D", "", "Run ``scripts/setup.sh`` first.")
    Set-Content (Join-Path $np "scripts/setup.sh") "x"
    Assert "doc: untracked check off outside git" (@(Get-DocDrift $np (Get-ProjectFiles $np) | Where-Object { $_.Kind -eq 'untracked-resource' }).Count -eq 0)

    # --- 13. documentation: narrowed-rule coverage ------------------------------
    $rules = Join-Path $tmp "rules"
    New-Item -ItemType Directory $rules -Force | Out-Null
    Set-Content (Join-Path $rules "README.md") @(
        "# Rules",
        "",
        "A bare mention of ``settings.local.json`` is fine.",
        "A map or bundle ``assets/app.js.map`` and ``assets/lib.min.js`` is not source.",
        "Link text like ``config/example.json`` in [a link](https://example.com) is not a promise.",
        "Delete ``old/legacy.json`` when you are done.",
        "The config extension is ``.orbit.yml``."
    )
    $ruleDoc = @(Get-DocDrift $rules (Get-ProjectFiles $rules))
    Assert "doc: bare filename not flagged"     (@($ruleDoc | Where-Object { $_.Message -match 'settings\.local\.json' }).Count -eq 0)
    Assert "doc: source map ignored"            (@($ruleDoc | Where-Object { $_.Message -match 'app\.js\.map' }).Count -eq 0)
    Assert "doc: minified bundle ignored"       (@($ruleDoc | Where-Object { $_.Message -match 'lib\.min\.js' }).Count -eq 0)
    Assert "doc: markdown link text ignored"    (@($ruleDoc | Where-Object { $_.Message -match 'config/example\.json' }).Count -eq 0)
    Assert "doc: delete verb not flagged"       (@($ruleDoc | Where-Object { $_.Message -match 'legacy\.json' }).Count -eq 0)
    Assert "doc: extension mention not flagged" (@($ruleDoc | Where-Object { $_.Message -match 'orbit\.yml' }).Count -eq 0)

    $trimDoc = Join-Path $rules "trim"
    New-Item -ItemType Directory (Join-Path $trimDoc "scripts") -Force | Out-Null
    Set-Content (Join-Path $trimDoc "README.md") @("# T", "", "Run ``./scripts/setup.sh.`` first.")
    Assert "doc: leading ./ and trailing dot trimmed" (@(Get-DocDrift $trimDoc (Get-ProjectFiles $trimDoc) | Where-Object { $_.Message -match 'scripts/setup\.sh' }).Count -eq 1)

    $multi = Join-Path $rules "multi"
    New-Item -ItemType Directory $multi -Force | Out-Null
    Set-Content (Join-Path $multi "README.md") @("# M", "", "``npm install``")
    Set-Content (Join-Path $multi "yarn.lock") ""
    Set-Content (Join-Path $multi "pnpm-lock.yaml") ""
    Assert "doc: more than one Node lockfile flagged" (@(Get-DocDrift $multi (Get-ProjectFiles $multi) | Where-Object { $_.Message -match 'more than one Node lockfile' }).Count -eq 1)

    $nvmrc = Join-Path $rules "nvmrc"
    New-Item -ItemType Directory $nvmrc -Force | Out-Null
    Set-Content (Join-Path $nvmrc "README.md") @("# N", "", "Requires Node.js 18.")
    Set-Content (Join-Path $nvmrc ".nvmrc") "16"
    Assert "doc: nvmrc pin vs documented runtime" (@(Get-DocDrift $nvmrc (Get-ProjectFiles $nvmrc) | Where-Object { $_.Message -match '\.nvmrc pins' }).Count -eq 1)

    $py = Join-Path $rules "py"
    New-Item -ItemType Directory $py -Force | Out-Null
    Set-Content (Join-Path $py "README.md") @("# P", "", "This project requires Python 3.8.")
    Set-Content (Join-Path $py "pyproject.toml") @("[project]", 'requires-python = ">=3.11"')
    Assert "doc: pyproject pin vs documented runtime" (@(Get-DocDrift $py (Get-ProjectFiles $py) | Where-Object { $_.Message -match 'requires-python pins' }).Count -eq 1)

    $oneline = Join-Path $rules "oneline"
    New-Item -ItemType Directory $oneline -Force | Out-Null
    Set-Content (Join-Path $oneline "README.md") @("# O", "", "``npm run build:cli``")
    Set-Content (Join-Path $oneline "package.json") @('{', '  "scripts": { "build": "tsc" }', '}')
    Assert "doc: one-line scripts object read" (@(Get-DocDrift $oneline (Get-ProjectFiles $oneline) | Where-Object { $_.Message -match 'build:cli' }).Count -eq 1)

    $phrase = Join-Path $rules "phrase"
    New-Item -ItemType Directory $phrase -Force | Out-Null
    Set-Content (Join-Path $phrase "README.md") @("# R", "", "The minimum Node.js version is 14.")
    Set-Content (Join-Path $phrase "package.json") @('{', '  "engines": { "node": ">=18" }', '}')
    Assert "doc: minimum-version phrasing matched" (@(Get-DocDrift $phrase (Get-ProjectFiles $phrase) | Where-Object { $_.Message -match 'requires Node\.js 14' }).Count -eq 1)

    $must = Join-Path $rules "must"
    New-Item -ItemType Directory $must -Force | Out-Null
    Set-Content (Join-Path $must "README.md") @("# S", "", "You must use Node 12 here.")
    Set-Content (Join-Path $must "package.json") @('{', '  "engines": { "node": ">=18" }', '}')
    Assert "doc: must-use phrasing matched" (@(Get-DocDrift $must (Get-ProjectFiles $must) | Where-Object { $_.Message -match 'requires Node\.js 12' }).Count -eq 1)
    # --- 14. documentation: bash/PowerShell parity fixtures ---------------------
    # Both ports run this same fixture set against one golden file, so a rule
    # that drifts in one language only fails here. Regenerate after an intended
    # rule change with: $env:UPDATE_PARITY=1; .\tests\run-tests.ps1
    $parityDir = Join-Path $PSScriptRoot "fixtures\doc-parity"
    $parityWork = Join-Path $tmp "parity"
    if (Test-Path -LiteralPath $parityWork) { Remove-Item $parityWork -Recurse -Force }
    New-Item -ItemType Directory $parityWork | Out-Null
    $parityLines = New-Object System.Collections.ArrayList
    foreach ($paritySrc in (Get-ChildItem -LiteralPath $parityDir -Directory | Sort-Object Name)) {
        $parityReadme = Join-Path $paritySrc.FullName "README.md"
        if (-not (Test-Path -LiteralPath $parityReadme)) { continue }
        Copy-Item -LiteralPath $paritySrc.FullName -Destination $parityWork -Recurse -Force
        $parityCase = Join-Path $parityWork $paritySrc.Name
        foreach ($i in @(Get-DocDrift $parityCase (Get-ProjectFiles $parityCase))) {
            [void]$parityLines.Add(("{0} :: {1}|{2}|{3}" -f $paritySrc.Name, $i.Kind, $i.Source, $i.Message))
        }
    }
    $parityActual = @($parityLines | Sort-Object)
    $parityPath = Join-Path $parityDir "expected.txt"
    if ($env:UPDATE_PARITY -eq '1') {
        [IO.File]::WriteAllText($parityPath, (($parityActual -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    }
    $parityExpected = @(Get-Content -LiteralPath $parityPath |
                        ForEach-Object { $_.TrimEnd() } |
                        Where-Object { $_ -and -not $_.StartsWith('#') } |
                        Sort-Object)
    Assert "parity: golden fixture file has findings" (@($parityExpected).Count -ge 6)
    Assert "parity: PowerShell findings match the shared golden fixture file" (($parityExpected -join "`n") -eq ($parityActual -join "`n"))

    # --- 15. strict mode and JSON ------------------------------------------------
    $strictClean = Join-Path $tmp "strict-clean"
    New-Item -ItemType Directory $strictClean | Out-Null
    Set-Content (Join-Path $strictClean "README.md") @("# Clean", "", "No setup drift here.")
    Set-Content (Join-Path $strictClean "LICENSE") "MIT"
    Set-Content (Join-Path $strictClean ".gitignore") "node_modules"
    Set-Content (Join-Path $strictClean "package.json") "{}"
    & git -C $strictClean init -q *> $null
    & git -C $strictClean add README.md LICENSE .gitignore package.json *> $null
    & (Join-Path $PSScriptRoot "..\launch-kit.ps1") -Strict -Path $strictClean *> $null
    Assert "strict: clean local checks exit 0" ($LASTEXITCODE -eq 0)

    $strictBad = Join-Path $tmp "strict-bad"
    New-Item -ItemType Directory $strictBad | Out-Null
    Set-Content (Join-Path $strictBad "README.md") "# Bad"
    & git -C $strictBad init -q *> $null
    & git -C $strictBad add README.md *> $null
    & (Join-Path $PSScriptRoot "..\launch-kit.ps1") -Strict -Path $strictBad *> $null
    Assert "strict: actionable local findings exit 2" ($LASTEXITCODE -eq 2)
    & (Join-Path $PSScriptRoot "..\launch-kit.ps1") -Strict -Path $plain *> $null
    Assert "strict: non-repo keeps exit 1" ($LASTEXITCODE -eq 1)

    $jsonOut = (& (Join-Path $PSScriptRoot "..\launch-kit.ps1") -Json -Path $strictBad | Out-String)
    Assert "json: tool and version" ($jsonOut -match '"tool":\s+"github-project-launch-kit"' -and $jsonOut -match '"version":\s+"1\.0\.0"')
    Assert "json: project finding" ($jsonOut -match '"category":\s+"project-files"')
    $jsonNonRepo = (& (Join-Path $PSScriptRoot "..\launch-kit.ps1") -Json -Path $plain | Out-String)
    Assert "json: repository error" ($jsonNonRepo -match '"category":\s+"repository"')
    Assert "json: security exit code" ($jsonNonRepo -match '"exitCode":\s+1')
    $jsonSecret = (& (Join-Path $PSScriptRoot "..\launch-kit.ps1") -Json -Path $sec | Out-String)
    Assert "json: secret finding is redacted name/path" ($jsonSecret -match '"category":\s+"secrets"')
    Assert "json: secret value never printed" ($jsonSecret -notmatch [regex]::Escape($awsKey))
    $jsonStrict = (& (Join-Path $PSScriptRoot "..\launch-kit.ps1") -Json -Strict -Path $strictBad | Out-String)
    Assert "json: strict flag reported" ($jsonStrict -match '"strict":\s+true')
    Assert "json: strict exit code reported" ($jsonStrict -match '"exitCode":\s+2')

    # --- 16. case mismatches, executable bits, untracked sensitive files --------
    $caseRepo = Join-Path $tmp "case"
    New-Item -ItemType Directory (Join-Path $caseRepo "docs") -Force | Out-Null
    New-Item -ItemType Directory (Join-Path $caseRepo "scripts") -Force | Out-Null
    Set-Content (Join-Path $caseRepo "README.md") @("# C", "", "See ``Docs/Guide.md``.", "", "    ./scripts/run.sh", "", "Run ``scripts/run.sh`` first.")
    Set-Content (Join-Path $caseRepo "docs/guide.md") "g"
    Set-Content (Join-Path $caseRepo "scripts/run.sh") "echo hi"
    & git -C $caseRepo init -q *> $null
    & git -C $caseRepo add README.md docs/guide.md scripts/run.sh *> $null
    $caseOut = @(Get-DocDrift $caseRepo (Get-ProjectFiles $caseRepo))
    Assert "doc: capitalization mismatch reported" (@($caseOut | Where-Object { $_.Kind -eq 'case-mismatch' }).Count -eq 1)
    Assert "doc: case mismatch is not also missing" (@($caseOut | Where-Object { $_.Kind -eq 'missing-resource' }).Count -eq 0)
    Assert "doc: directly invoked non-executable script reported" (@($caseOut | Where-Object { $_.Kind -eq 'executable-bit' }).Count -eq 1)
    & git -C $caseRepo update-index --chmod=+x scripts/run.sh *> $null
    Assert "doc: executable script accepted" (@(Get-DocDrift $caseRepo (Get-ProjectFiles $caseRepo) | Where-Object { $_.Kind -eq 'executable-bit' }).Count -eq 0)
    & git -C $caseRepo update-index --chmod=-x scripts/run.sh *> $null
    Set-Content (Join-Path $caseRepo "README.md") @("# C", "", "See ``docs/guide.md``.", "", "    bash scripts/run.sh")
    & git -C $caseRepo add README.md *> $null
    $interpOut = @(Get-DocDrift $caseRepo (Get-ProjectFiles $caseRepo))
    Assert "doc: exact case accepted" (@($interpOut | Where-Object { $_.Kind -eq 'case-mismatch' }).Count -eq 0)
    Assert "doc: interpreter invocation accepted" (@($interpOut | Where-Object { $_.Kind -eq 'executable-bit' }).Count -eq 0)

    # Advisory credential names are warnings the kit gives, not files it
    # promises. A missing documented file -- including a missing .pem -- must
    # still be reported.
    $adviceRepo = Join-Path $tmp "advice"
    New-Item -ItemType Directory (Join-Path $adviceRepo "docs") -Force | Out-Null
    New-Item -ItemType Directory (Join-Path $adviceRepo "certs") -Force | Out-Null
    Set-Content (Join-Path $adviceRepo "README.md") @("# A", "", "Never commit ``.docker/config.json``, ``.npmrc`` or ``.netrc``.", "", "See ``docs/guide.md``, ``docs/missing.md`` and ``certs/site.pem``.")
    Set-Content (Join-Path $adviceRepo "docs/guide.md") "g"
    $adviceOut = @(Get-DocDrift $adviceRepo (Get-ProjectFiles $adviceRepo))
    Assert "doc: advisory credential name is not a missing file" (@($adviceOut | Where-Object { $_.Message -like '*does not exist: .docker/config.json' }).Count -eq 0)
    Assert "doc: missing documented file still reported" (@($adviceOut | Where-Object { $_.Message -like '*does not exist: docs/missing.md' }).Count -eq 1)
    Assert "doc: missing documented .pem still reported" (@($adviceOut | Where-Object { $_.Message -like '*does not exist: certs/site.pem' }).Count -eq 1)

    $sensitiveRepo = Join-Path $tmp "sensitive"
    New-Item -ItemType Directory $sensitiveRepo | Out-Null
    Set-Content (Join-Path $sensitiveRepo "README.md") "# S"
    Set-Content (Join-Path $sensitiveRepo ".env.local") "X=1"
    Set-Content (Join-Path $sensitiveRepo ".env.example") "X=1"
    & git -C $sensitiveRepo init -q *> $null
    & git -C $sensitiveRepo add README.md .env.example *> $null
    $sensOut = @(Find-LocalSensitive $sensitiveRepo)
    Assert "secrets: untracked .env.local warned" (@($sensOut | Where-Object { $_ -eq '.env.local' }).Count -eq 1)
    Assert "secrets: example env not warned" (@($sensOut | Where-Object { $_ -eq '.env.example' }).Count -eq 0)
    Set-Content (Join-Path $sensitiveRepo ".gitignore") ".env*"
    & git -C $sensitiveRepo add .gitignore *> $null
    Assert "secrets: ignored local file not warned" (@(Find-LocalSensitive $sensitiveRepo).Count -eq 0)

    # Credential stores, which are what actually leaks a working token.
    $credRepo = Join-Path $tmp "credrepo"
    New-Item -ItemType Directory (Join-Path $credRepo ".aws") -Force | Out-Null
    New-Item -ItemType Directory (Join-Path $credRepo ".docker") -Force | Out-Null
    New-Item -ItemType Directory (Join-Path $credRepo "nested/.aws") -Force | Out-Null
    Set-Content (Join-Path $credRepo "README.md") "# C"
    Set-Content (Join-Path $credRepo ".git-credentials") "https://user:pass@github.com"
    Set-Content (Join-Path $credRepo ".netrc") "machine api.github.com login me password x"
    Set-Content (Join-Path $credRepo ".aws/credentials") "[default] aws_access_key_id = X"
    Set-Content (Join-Path $credRepo ".aws/config") "[default] region = eu"
    Set-Content (Join-Path $credRepo ".docker/config.json") '{"auths":{}}'
    Set-Content (Join-Path $credRepo "nested/.aws/credentials") "nested"
    Set-Content (Join-Path $credRepo "bundle.p12") "x"
    Set-Content (Join-Path $credRepo "bundle.pfx") "x"
    Set-Content (Join-Path $credRepo "config.json") "{}"
    Set-Content (Join-Path $credRepo ".env.example") "X=1"
    & git -c core.autocrlf=false -C $credRepo init -q *> $null
    & git -c core.autocrlf=false -C $credRepo add README.md .aws/config config.json .env.example *> $null
    $credOut = @(Find-LocalSensitive $credRepo)
    Assert "secrets: .git-credentials flagged" (@($credOut | Where-Object { $_ -eq ".git-credentials" }).Count -eq 1)
    Assert "secrets: .netrc flagged" (@($credOut | Where-Object { $_ -eq ".netrc" }).Count -eq 1)
    Assert "secrets: .aws/credentials flagged" (@($credOut | Where-Object { $_ -eq ".aws/credentials" }).Count -eq 1)
    Assert "secrets: nested .aws/credentials flagged" (@($credOut | Where-Object { $_ -eq "nested/.aws/credentials" }).Count -eq 1)
    Assert "secrets: .docker/config.json flagged" (@($credOut | Where-Object { $_ -eq ".docker/config.json" }).Count -eq 1)
    Assert "secrets: p12 bundle flagged" (@($credOut | Where-Object { $_ -like "*bundle.p12" }).Count -eq 1)
    Assert "secrets: pfx bundle flagged" (@($credOut | Where-Object { $_ -like "*bundle.pfx" }).Count -eq 1)
    Assert "secrets: .aws/config not flagged" (@($credOut | Where-Object { $_ -eq ".aws/config" }).Count -eq 0)
    Assert "secrets: root config.json not flagged" (@($credOut | Where-Object { $_ -eq "config.json" }).Count -eq 0)
    Assert "secrets: example env not flagged" (@($credOut | Where-Object { $_ -like "*.env.example" }).Count -eq 0)

    # --- 17. JSON parity with the Bash port -------------------------------------
    # "bash" on Windows can be the WSL launcher with no distro installed: it exists,
    # so Test-CommandAvailable passes, but it prints its own help text instead of
    # running the script and the JSON parity checks choke on it. Only run them when
    # bash actually executes.
    $bashUsable = $false
    if (Test-CommandAvailable "bash") {
        $prev = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        & bash -c "exit 0" *> $null
        $bashUsable = ($LASTEXITCODE -eq 0)
        $ErrorActionPreference = $prev
    }
    if ($bashUsable) {
        $feature = Join-Path $tmp "feature-parity"
        New-Item -ItemType Directory (Join-Path $feature "docs") -Force | Out-Null
        New-Item -ItemType Directory (Join-Path $feature "scripts") -Force | Out-Null
        Set-Content (Join-Path $feature "README.md") @("# F", "", "See ``Docs/Guide.md``.", "", "    ./scripts/run.sh")
        Set-Content (Join-Path $feature "docs/guide.md") "g"
        Set-Content (Join-Path $feature "scripts/run.sh") "echo hi"
        Set-Content (Join-Path $feature ".env.local") "X=1"
        & git -C $feature init -q *> $null
        & git -C $feature add README.md docs/guide.md scripts/run.sh *> $null
        $bashJson = (& bash (Join-Path $PSScriptRoot "..\launch-kit.sh") --json --path $feature | Out-String) | ConvertFrom-Json
        $psJson = (& (Join-Path $PSScriptRoot "..\launch-kit.ps1") -Json -Path $feature | Out-String) | ConvertFrom-Json
        $bashFindings = @($bashJson.findings | ForEach-Object { "$($_.category)|$($_.severity)|$($_.message)|$($_.source)|$($_.kind)" })
        $psFindings = @($psJson.findings | ForEach-Object { "$($_.category)|$($_.severity)|$($_.message)|$($_.source)|$($_.kind)" })
        Assert "json parity: findings match Bash" (($bashFindings -join "`n") -eq ($psFindings -join "`n"))
        Assert "json parity: checklist matches Bash" ((@($bashJson.checklist) -join "`n") -eq (@($psJson.checklist) -join "`n"))
        Assert "json parity: exit code matches Bash" ($bashJson.exitCode -eq $psJson.exitCode)
        # The path consumers open files with must not drift on one side only.
        Assert "json parity: root matches Bash" ($bashJson.root -eq $psJson.root)
        if ($env:OS -eq "Windows_NT") {
            Assert "json parity: root is a native drive path" ($bashJson.root -match '^[A-Za-z]:\\')
        }
    }
    # --- 18. GitHub guards through a stand-in gh -------------------------------
    # The only code that can change a user's repo settings. `gh` is shadowed by a
    # function, so no call can reach the real CLI; it records argv and any --input
    # body, then answers from $global:ghFake. The canonical payloads below are
    # gh-guard's: change them only when gh-guard changes, not when this tool does.
    $canonGuardBranch = '{"name":"protect-default-branch","target":"branch","enforcement":"active","conditions":{"ref_name":{"include":["~DEFAULT_BRANCH"],"exclude":[]}},"bypass_actors":[],"rules":[{"type":"deletion"},{"type":"non_fast_forward"}]}'
    $canonGuardSecret = '{"security_and_analysis":{"secret_scanning_push_protection":{"status":"enabled"}}}'
    Assert "guards: payload is the canonical gh-guard ruleset" ($script:BranchJson -eq $canonGuardBranch)
    Assert "guards: secret payload is the canonical gh-guard body" ($script:SecretJson -eq $canonGuardSecret)

    $script:ghLogPath = Join-Path $tmp "gh-calls.txt"
    function global:gh {
        param([Parameter(ValueFromRemainingArguments = $true)][string[]]$GhArgs)
        Add-Content -LiteralPath $script:ghLogPath -Value ($GhArgs -join " ")
        $url = ""; $method = ""; $i = 0
        while ($i -lt $GhArgs.Count) {
            $a = $GhArgs[$i]
            if ($a -eq "--input" -and ($i + 1) -lt $GhArgs.Count) {
                $body = (Get-Content -LiteralPath $GhArgs[$i + 1] -Raw).TrimEnd()
                Add-Content -LiteralPath $script:ghLogPath -Value ("BODY " + $body)
            }
            if ($a -eq "-X" -and ($i + 1) -lt $GhArgs.Count) { $method = $GhArgs[$i + 1] }
            if ($a -like "repos/*") { $url = $a }
            $i++
        }
        $global:LASTEXITCODE = 0
        if ($url -like "*/rulesets") {
            if ($method -eq "POST") { if (-not $global:ghFake.Post) { $global:LASTEXITCODE = 1 }; return }
            if ($global:ghFake.RulesetsErr) { $global:LASTEXITCODE = 1; return }
            if ($global:ghFake.Rulesets) { $global:ghFake.Rulesets -split "`n" }
            return
        }
        if ($url -like "*/vulnerability-alerts") {
            if ($method -eq "PUT") { if (-not $global:ghFake.DepPut) { $global:LASTEXITCODE = 1 }; return }
            if (-not $global:ghFake.Dep) { $global:LASTEXITCODE = 1 }
            return
        }
        if ($method -eq "PATCH") {
            # The script parses the JSON reply itself (no --jq on this call).
            $state = if ($global:ghFake.Patch -eq "enabled") { "enabled" } else { "disabled" }
            '{"security_and_analysis":{"secret_scanning_push_protection":{"status":"' + $state + '"}}}'
            return
        }
        $global:ghFake.Status
    }
    function Reset-GhFake {
        Remove-Item -LiteralPath $script:ghLogPath -ErrorAction SilentlyContinue
        $global:ghFake = @{ Rulesets = ""; RulesetsErr = $false; Dep = $false; DepPut = $true; Post = $true; Patch = "enabled"; Status = "disabled" }
    }
    function Get-GhCalls {
        if (-not (Test-Path -LiteralPath $script:ghLogPath)) { return @() }
        return @(Get-Content -LiteralPath $script:ghLogPath | Where-Object { $_ -notlike "BODY *" })
    }
    function Get-GhBodies {
        if (-not (Test-Path -LiteralPath $script:ghLogPath)) { return @() }
        return @(Get-Content -LiteralPath $script:ghLogPath | Where-Object { $_ -like "BODY *" } | ForEach-Object { $_.Substring(5) })
    }

    Assert "guards: the stand-in gh shadows the real CLI" ((Get-Command gh -ErrorAction SilentlyContinue).CommandType -eq "Function")

    # Dry run: read-only queries only, even when everything is already enabled.
    Reset-GhFake
    $global:ghFake.Rulesets = "protect-default-branch"; $global:ghFake.Dep = $true; $global:ghFake.Status = "enabled"
    $g = Invoke-GuardChecks "owner/repo" $false
    Assert "guards(dry): enabled ruleset reported"    ($g["Branch"] -eq "ok")
    Assert "guards(dry): enabled dependabot reported" ($g["Dependabot"] -eq "ok")
    Assert "guards(dry): enabled secret push reported" ($g["SecretPush"] -eq "ok")
    Assert "guards(dry): three read-only calls"       ((Get-GhCalls).Count -eq 3)
    Assert "guards(dry): no mutating call"            (@(Get-GhCalls | Where-Object { $_ -like "*-X*" }).Count -eq 0)
    Assert "guards(dry): no payload written"          ((Get-GhBodies).Count -eq 0)

    Reset-GhFake
    $g = Invoke-GuardChecks "owner/repo" $false
    Assert "guards(dry): missing ruleset is pending" ($g["Branch"] -eq "pending")
    Assert "guards(dry): off dependabot is pending"  ($g["Dependabot"] -eq "pending")
    Assert "guards(dry): off secret push is pending" ($g["SecretPush"] -eq "pending")

    Reset-GhFake
    $global:ghFake.RulesetsErr = $true
    $g = Invoke-GuardChecks "owner/repo" $false
    Assert "guards(dry): unreachable repo falls back to explain"  ($g["Branch"] -eq "explain")
    Assert "guards(dry): one query when the repo is unreachable" ((Get-GhCalls).Count -eq 1)

    # Apply: the exact payloads gh-guard sends, and only the expected calls.
    # Main() writes these payload files before the guards run; mirror that here.
    $script:fRuleset = Join-Path $tmp "guard-ruleset.json"
    $script:fSecret  = Join-Path $tmp "guard-secret.json"
    [IO.File]::WriteAllText($script:fRuleset, $script:BranchJson, $script:Utf8)
    [IO.File]::WriteAllText($script:fSecret,  $script:SecretJson,  $script:Utf8)
    Reset-GhFake
    $g = Invoke-GuardChecks "owner/repo" $true
    Assert "guards(apply): ruleset enabled"     ($g["Branch"] -eq "ok")
    Assert "guards(apply): dependabot enabled"  ($g["Dependabot"] -eq "ok")
    Assert "guards(apply): secret push enabled" ($g["SecretPush"] -eq "ok")
    $bodies = @(Get-GhBodies)
    $calls = @(Get-GhCalls)
    Assert "guards(apply): payload is the gh-guard ruleset"     ($bodies.Count -ge 1 -and $bodies[0] -eq $canonGuardBranch)
    Assert "guards(apply): payload is the gh-guard secret body" ($bodies.Count -ge 2 -and $bodies[1] -eq $canonGuardSecret)
    Assert "guards(apply): posts to the rulesets endpoint"      (@($calls | Where-Object { $_ -like "*-X POST repos/owner/repo/rulesets --input *" }).Count -eq 1)
    Assert "guards(apply): puts vulnerability alerts"           (@($calls | Where-Object { $_ -like "*-X PUT repos/owner/repo/vulnerability-alerts*" }).Count -eq 1)
    Assert "guards(apply): patches the repo for secret push"    (@($calls | Where-Object { $_ -like "*-X PATCH repos/owner/repo --input *" }).Count -eq 1)

    # Apply on a hardened repo: the existing ruleset is reused, never re-posted.
    Reset-GhFake
    $global:ghFake.Rulesets = "protect-default-branch"; $global:ghFake.Dep = $true; $global:ghFake.Status = "enabled"
    $g = Invoke-GuardChecks "owner/repo" $true
    Assert "guards(apply): existing ruleset is kept" ($g["Branch"] -eq "ok")
    Assert "guards(apply): existing ruleset not re-posted" (@(Get-GhCalls | Where-Object { $_ -like "*POST*" }).Count -eq 0)
    Assert "guards(apply): three calls when the ruleset exists" ((Get-GhCalls).Count -eq 3)
    $bodies = @(Get-GhBodies)
    Assert "guards(apply): only the secret payload is sent" ($bodies.Count -eq 1 -and $bodies[0] -eq $canonGuardSecret)

    # Apply where GitHub refuses: the states must say so instead of claiming success.
    Reset-GhFake
    $global:ghFake.Post = $false; $global:ghFake.DepPut = $false; $global:ghFake.Patch = "disabled"
    $g = Invoke-GuardChecks "owner/repo" $true
    Assert "guards(apply): refused ruleset is plan-limited"   ($g["Branch"] -eq "plan-limited")
    Assert "guards(apply): refused dependabot is unavailable" ($g["Dependabot"] -eq "unavailable")
    Assert "guards(apply): refused secret push is manual"     ($g["SecretPush"] -eq "manual")

    # No slug, and no gh at all: nothing is queried or changed.
    Reset-GhFake
    $g = Invoke-GuardChecks "" $true
    Assert "guards: no GitHub remote stays explain" ($g["Branch"] -eq "explain")
    Assert "guards: no calls without a remote"      ((Get-GhCalls).Count -eq 0)

    Reset-GhFake
    Remove-Item -LiteralPath Function:\gh
    $emptyBin = Join-Path $tmp "emptybin"
    New-Item -ItemType Directory $emptyBin -Force | Out-Null
    $savedPath = $env:PATH
    $env:PATH = $emptyBin
    $g = Invoke-GuardChecks "owner/repo" $true
    $env:PATH = $savedPath
    Assert "guards: missing gh stays explain" ($g["Branch"] -eq "explain")
    Assert "guards: missing gh makes no call" ((Get-GhCalls).Count -eq 0)
    $global:LASTEXITCODE = 0

    # --- 19. the -Apply promises -----------------------------------------------
    # Run end to end, but on repos without an origin remote, so no gh call happens.
    $kit = Join-Path $PSScriptRoot "..\launch-kit.ps1"
    $psApply = Join-Path $tmp "applyrepo"
    New-Item -ItemType Directory $psApply -Force | Out-Null
    Set-Content (Join-Path $psApply "README.md") "# A"
    & git -c core.autocrlf=false -C $psApply init -q *> $null
    & git -c core.autocrlf=false -C $psApply add README.md *> $null
    $applyOut = ((& $kit -Apply -Path $psApply) *>&1 | Out-String)
    Assert "apply: exit 0 on a repo with warnings" ($LASTEXITCODE -eq 0)
    Assert "apply: reports the checklist it wrote" ($applyOut -match "wrote LAUNCH-CHECKLIST\.md")
    $checklist = Join-Path $psApply "LAUNCH-CHECKLIST.md"
    Assert "apply: wrote LAUNCH-CHECKLIST.md" (Test-Path -LiteralPath $checklist)
    Assert "apply: checklist has the header" ((Get-Content -LiteralPath $checklist -Raw) -match "# Launch checklist")

    # Never over an existing checklist, even one the user wrote by hand.
    Set-Content -LiteralPath $checklist -Value "hand written"
    $applyAgain = ((& $kit -Apply -Path $psApply) *>&1 | Out-String)
    Assert "apply: second run exits 0" ($LASTEXITCODE -eq 0)
    Assert "apply: says the existing checklist was left alone" ($applyAgain -match "already exists - left untouched")
    Assert "apply: existing checklist is untouched" ((Get-Content -LiteralPath $checklist -Raw).Trim() -eq "hand written")

    # -Apply -Json: still writes the file, prints only the JSON object.
    $psApplyJson = Join-Path $tmp "applyjson"
    New-Item -ItemType Directory $psApplyJson -Force | Out-Null
    Set-Content (Join-Path $psApplyJson "README.md") "# J"
    & git -c core.autocrlf=false -C $psApplyJson init -q *> $null
    & git -c core.autocrlf=false -C $psApplyJson add README.md *> $null
    $applyJsonRaw = ((& $kit -Apply -Json -Path $psApplyJson) *>&1 | Out-String)
    Assert "apply+json: exit 0" ($LASTEXITCODE -eq 0)
    $applyJson = $applyJsonRaw | ConvertFrom-Json
    Assert "apply+json: output is only the JSON object" ($applyJsonRaw.TrimStart().StartsWith("{"))
    Assert "apply+json: reports apply mode" ($applyJson.mode -eq "apply")
    Assert "apply+json: carries the checklist" (@($applyJson.checklist).Count -gt 0)
    Assert "apply+json: still wrote the checklist file" (Test-Path -LiteralPath (Join-Path $psApplyJson "LAUNCH-CHECKLIST.md"))
    Assert "apply+json: no text report leaked in" ($applyJsonRaw -notmatch "wrote LAUNCH-CHECKLIST")

    # -Strict -Apply: the strict exit code and the write happen together.
    $psApplyStrict = Join-Path $tmp "applystrict"
    New-Item -ItemType Directory $psApplyStrict -Force | Out-Null
    Set-Content (Join-Path $psApplyStrict "README.md") "# S"
    & git -c core.autocrlf=false -C $psApplyStrict init -q *> $null
    & git -c core.autocrlf=false -C $psApplyStrict add README.md *> $null
    & $kit -Strict -Apply -Path $psApplyStrict *> $null
    Assert "strict+apply: exit 2 with local findings" ($LASTEXITCODE -eq 2)
    Assert "strict+apply: wrote the checklist anyway" (Test-Path -LiteralPath (Join-Path $psApplyStrict "LAUNCH-CHECKLIST.md"))
    $strictApplyRaw = ((& $kit -Strict -Apply -Json -Path $psApplyStrict) *>&1 | Out-String)
    $strictApply = $strictApplyRaw | ConvertFrom-Json
    Assert "strict+apply+json: exit status is 2" ($LASTEXITCODE -eq 2)
    Assert "strict+apply+json: exitCode 2 reported" ($strictApply.exitCode -eq 2)
    Assert "strict+apply+json: strict flag reported" ($strictApply.strict -eq $true)
}
finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
if ($script:fail -gt 0) { Write-Host "$($script:fail) test(s) failed"; exit 1 }
Write-Host "all $script:pass tests passed"
