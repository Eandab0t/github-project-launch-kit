#Requires -Version 5.1
<#
.SYNOPSIS
  launch-kit - prepare a folder for its GitHub launch. No AI, no magic.

.DESCRIPTION
  Read-only checks by default (dry run):
    1. Is this folder a Git repository?
    2. README / LICENSE / .gitignore / project metadata present?
       3. Does the README reference files that do not exist, differ in case
      from the tracked path, or document scripts / managers / runtimes that
      contradict the manifest or lack their executable bit?
   4. Likely secrets and personal absolute paths in tracked files?
   5. GitHub protections (branch rules, Dependabot, secret push protection):
       enabled via the gh CLI with -Apply, or explained for manual setup.
   6. Prints a launch checklist; -Apply also writes LAUNCH-CHECKLIST.md.

  Dry-run by default. With -Apply the tool only enables the same three guards
  as gh-guard (identical ruleset name, so both tools skip each other's rules)
  and writes LAUNCH-CHECKLIST.md. It never deletes files, never force-pushes,
  never changes remotes and never publishes anything.

.EXAMPLE
  .\launch-kit.ps1                    # dry-run checks on the current folder
  .\launch-kit.ps1 -Path C:\code\api  # check another folder
  .\launch-kit.ps1 -Apply             # apply GitHub guards + write checklist

.NOTES
  Requires git. gh CLI is optional and only used for GitHub protections.
  Exit code 1 when the folder is not a git repo or likely secrets were found;
  2 with -Strict when local warnings remain; 0 otherwise.
  -Json prints one JSON object instead of the text report.
#>
param(
    [string]$Path = ".",
    [switch]$Apply,
    [switch]$DryRun,  # dry-run is already the default; accepted for explicitness
    [switch]$Strict,
    [switch]$Json
)

$ErrorActionPreference = "Stop"
$script:Version = "1.0.0"
$script:JsonOut = [bool]$Json

# --- constants ----------------------------------------------------------------

# Guard payloads: byte-identical to gh-guard's, so the two tools stay in sync.
$script:BranchJson = '{"name":"protect-default-branch","target":"branch","enforcement":"active","conditions":{"ref_name":{"include":["~DEFAULT_BRANCH"],"exclude":[]}},"bypass_actors":[],"rules":[{"type":"deletion"},{"type":"non_fast_forward"}]}'
$script:SecretJson = '{"security_and_analysis":{"secret_scanning_push_protection":{"status":"enabled"}}}'

$script:Utf8 = [Text.UTF8Encoding]::new($false)

$script:MetadataFiles = @(
    'package.json','pyproject.toml','setup.py','setup.cfg','requirements.txt',
    'Cargo.toml','go.mod','pom.xml','build.gradle','build.gradle.kts',
    'Gemfile','composer.json','mix.exs','deno.json','*.csproj'
)

$script:SecretPatterns = @(
    @{ Name = 'private key block';     Regex = '-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----' },
    @{ Name = 'AWS access key';        Regex = 'AKIA[0-9A-Z]{16}' },
    @{ Name = 'GitHub token';          Regex = 'gh[pousr]_[A-Za-z0-9]{20,}' },
    @{ Name = 'Google API key';        Regex = 'AIza[0-9A-Za-z_\-]{35}' },
    @{ Name = 'Slack token';           Regex = 'xox[baprs]-[A-Za-z0-9\-]{10,}' },
    @{ Name = 'OpenAI-style key';      Regex = 'sk\-[A-Za-z0-9_\-]{20,}' },
    @{ Name = 'Stripe live key';       Regex = 'sk_live_[0-9A-Za-z]{16,}' },
    @{ Name = 'npm token';             Regex = 'npm_[A-Za-z0-9]{36}' },
    @{ Name = 'credential assignment'; Regex = '(?i)(api[_-]?key|api[_-]?secret|secret[_-]?key|secret[_-]?access[_-]?key|access[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret)\b\s*[=:]\s*["'']?[^\s"'']{8,}' }
)

$script:PersonalPathPatterns = @(
    @{ Name = 'Windows user path';     Regex = '[A-Za-z]:\\Users\\' },
    @{ Name = 'Unix home path';        Regex = '/(Users|home)/[A-Za-z0-9._\-]+/' },
    @{ Name = 'absolute Windows path'; Regex = '[A-Za-z]:\\[^\s]' }
)

# Values like "YOUR_API_KEY_HERE", "$env:TOKEN" or "_authToken=$TOKEN" are
# references, not secrets: the value is a variable, so there is nothing in the
# file to rotate. Only a literal can be a credential.
$script:PlaceholderRegex = '(?i)your[_-]?(key|token|secret|password|api)|example|placeholder|change[_-]?me|<[^>]+>|\$\{[^}]*\}|\$env:|\$[a-z_][a-z0-9_]*|%[a-z_][a-z0-9_]*%|process\.env'

$script:BinaryExtRegex = '\.(png|jpe?g|gif|ico|pdf|zip|gz|tgz|7z|rar|exe|dll|so|dylib|bin|woff2?|ttf|eot|otf|mp3|mp4|mov|avi|jar|class|pyc|pdb|node|sqlite3?|db)$'

$script:fRuleset = $null
$script:fSecret  = $null

# --- output -------------------------------------------------------------------

$script:UseColor = $false
try {
    $script:UseColor = [bool]($Host.UI.SupportsForegroundColor) -and
                       -not [Console]::IsOutputRedirected -and
                       -not $env:NO_COLOR
} catch { }

function Out-Finding([string]$Symbol, [string]$Color, [string]$Text) {
    if ($script:JsonOut) { return }
    if ($script:UseColor) {
        Write-Host "[$Symbol] " -ForegroundColor $Color -NoNewline
        Write-Host $Text
    }
    else { Write-Host "[$Symbol] $Text" }
}
function Ok([string]$Text)   { Out-Finding '+' 'Green'  $Text }
function Warn([string]$Text) { Out-Finding '!' 'Yellow' $Text }
function Err([string]$Text)  { Out-Finding 'x' 'Red'    $Text }
function Section([string]$Name) {
    if ($script:JsonOut) { return }
    Write-Host ""
    if ($script:UseColor) { Write-Host "== $Name ==" -ForegroundColor Cyan }
    else { Write-Host "== $Name ==" }
}

# --- checks -------------------------------------------------------------------

function Test-CommandAvailable([string]$Name) {
    try { $null = Get-Command $Name -ErrorAction Stop; return $true } catch { return $false }
}

function Invoke-Native([string]$File, [string[]]$ToolArgs) {
    # Native tools report failure on stderr; with $ErrorActionPreference=Stop
    # PowerShell turns redirected stderr into terminating errors. Relax it here
    # and decide by exit code instead.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $out = & $File @ToolArgs 2>$null
        return @{ Ok = ($LASTEXITCODE -eq 0); Output = (@($out) -join "`n") }
    }
    finally { $ErrorActionPreference = $prev }
}

function Test-GitRepo([string]$Dir) {
    # .git may be a directory or a file (worktrees/submodules)
    return (Test-Path -LiteralPath (Join-Path $Dir ".git"))
}

function Get-ProjectFiles([string]$Dir) {
    # -Force: on Unix PowerShell treats dot-prefixed files as hidden, so without
    # it .gitignore/.env/.npmrc are invisible to every check below.
    $files = @(Get-ChildItem -LiteralPath $Dir -File -Force -ErrorAction SilentlyContinue)
    $readme  = $files | Where-Object { $_.Name -match '^readme' } | Select-Object -First 1
    $license = $files | Where-Object { $_.Name -match '^(license|licence|copying)' } | Select-Object -First 1
    $ign     = $files | Where-Object { $_.Name -eq '.gitignore' } | Select-Object -First 1
    $meta    = $null
    foreach ($m in $script:MetadataFiles) {
        $meta = $files | Where-Object { $_.Name -like $m } | Select-Object -First 1
        if ($meta) { break }
    }
    return @{
        Readme    = $(if ($readme)  { $readme.Name  } else { "" })
        License   = $(if ($license) { $license.Name } else { "" })
        Gitignore = $(if ($ign)     { $ign.Name     } else { "" })
        Metadata  = $(if ($meta)    { $meta.Name    } else { "" })
    }
}

function Get-EnvNote([string]$Dir, [hashtable]$Files) {
    if (-not (Test-Path -LiteralPath (Join-Path $Dir ".env") -PathType Leaf)) { return "" }
    if (-not $Files.Gitignore) { return ".env exists but there is no .gitignore" }
    $lines = @(Get-Content -LiteralPath (Join-Path $Dir $Files.Gitignore) -ErrorAction SilentlyContinue)
    if (@($lines) -match '\.env') { return "" }
    return ".env exists but is not covered by .gitignore"
}

function Find-LocalSensitive([string]$Dir) {
    if (-not (Test-GitRepo $Dir) -or -not (Test-CommandAvailable "git")) { return @() }
    $r = Invoke-Native "git" @("-C", $Dir, "ls-files", "--others", "--exclude-standard")
    if (-not $r.Ok) { return @() }
    $hits = @()
    foreach ($p in ($r.Output -split "`r?`n")) {
        if (-not $p) { continue }
        $name = Split-Path $p -Leaf
        $rel = $p.Replace('\', '/')
        if ($name -eq '.env') { continue }
        if ($name -match '^\.env\.(example|sample|template)$') { continue }
        # Credential stores live in a known folder, at the root or nested.
        if ($name -match '^\.env\.' -or $name -match '\.(pem|p12|pfx|key)$' -or
            $name -in @('id_rsa','id_ed25519','.npmrc','.pypirc','.netrc','.git-credentials') -or
            $rel -match '(^|/)\.aws/credentials$' -or
            $rel -match '(^|/)\.docker/config\.json$') {
            $hits += $rel
        }
    }
    return $hits
}

function Get-ScanTargets([string]$Dir) {
    # Tracked files in a git repo (what would actually get published);
    # otherwise a plain folder walk for pre-repo folders and empty repos.
    if ((Test-GitRepo $Dir) -and (Test-CommandAvailable "git")) {
        $r = Invoke-Native "git" @("-C", $Dir, "ls-files")
        $paths = @($r.Output -split "`r?`n" | Where-Object { $_ } | ForEach-Object { Join-Path $Dir $_ })
        if ($paths.Count -gt 0) { return $paths }
    }
    $skip = '\\(\.git|node_modules|\.venv|venv|dist|build|target|vendor|__pycache__)(\\|$)'
    return @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch $skip } |
        Select-Object -First 3000 -ExpandProperty FullName)
}

function Get-RelPath([string]$Base, [string]$Full) {
    try {
        $b = [IO.Path]::GetFullPath($Base)
        $f = [IO.Path]::GetFullPath($Full)
        if ($f.StartsWith($b, [StringComparison]::OrdinalIgnoreCase)) {
            return $f.Substring($b.Length).TrimStart('\', '/')
        }
    } catch { }
    return $Full
}

    # Documentation drift is deliberately narrow: root README only, path-shaped
    # tokens only, and no generated files, placeholders, URLs or module names.
    # A doc-relative path or a bare filename that exists elsewhere in the repo
    # is not drift.

    $script:DocExtRegex    = '(?i)\.(json|ya?ml|toml|ini|cfg|env|md|txt|py|js|ts|jsx|tsx|sh|ps1|sql|csv|pem|key|conf|lock|html|xml|vue)$'
    $script:DocSkipRegex   = '(?i)(^|/)(node_modules|dist|build|out|target|coverage|\.venv|venv|vendor|__pycache__|\.next)(/|$)'
    $script:DocCreateRegex = '(?i)(\bwget\b|\bcurl\b|\btouch\b|\bmkdir\b|\bcp\b|\bmv\b|\bcopy\b|\bmove\b|\bgenerates?\b|\bgenerated\b|\bproduces?\b|\bcreates?\b|\bdeletes?\b|\bremoves?\b|\bextensions?\b|\bwrote\b|\bwriting\b|\bdownloads?\b|\bscaffold\b|--out|-o\s|--output|output-path)'
    $script:NpmBuiltins    = @('install','i','add','remove','rm','uninstall','update','upgrade','global','link','unlink','publish','pack','init','create','exec','dlx','ci','audit','config','cache','why','outdated','run','test','start','stop','restart','version','help')

    function Get-DocCandidates([string]$Text) {
        $out = New-Object System.Collections.ArrayList
        $lines = @($Text -split "`r?`n")
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $line = $lines[$i]
            foreach ($m in [regex]::Matches($line, '`([^`\r\n]{1,160})`')) {
                [void]$out.Add([pscustomobject]@{ Token = $m.Groups[1].Value; Line = ($i + 1); Text = $line })
            }
            $trim = $line.Trim()
            if ($trim -and $trim -notmatch '\s') {
                [void]$out.Add([pscustomobject]@{ Token = $trim; Line = ($i + 1); Text = $line })
            }
        }
        return $out
    }

    function Get-DocCommands([string]$Text) {
        $out = New-Object System.Collections.ArrayList
        $lines = @($Text -split "`r?`n")
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $line = $lines[$i]
            [void]$out.Add([pscustomobject]@{ Line = ($i + 1); Text = $line.Trim() })
            foreach ($m in [regex]::Matches($line, '`([^`\r\n]{1,160})`')) {
                [void]$out.Add([pscustomobject]@{ Line = ($i + 1); Text = $m.Groups[1].Value.Trim() })
            }
        }
        return $out
    }

    function Get-DocPathToken([string]$Token, [string]$Line) {
        $t = $Token.Trim()
        $t = $t.TrimEnd('.', ',', ';', ':', ')', ']', '}')
        if (-not $t -or $t.Length -gt 120) { return "" }
        if ($t -match '[\s<>*$|^(){}@=#]') { return "" }
        if ($t -match '^(/|\\|~|-|https?:|git@|[A-Za-z]:)') { return "" }
        if ($t -match '://') { return "" }
        $last = $t.Substring($t.LastIndexOf('/') + 1)
        if ($last -notmatch $script:DocExtRegex) { return "" }
        if ($last -match '\.min\.js$|\.map$') { return "" }
        if (("/" + $t + "/") -match $script:DocSkipRegex) { return "" }
        if ($Line -match $script:DocCreateRegex) { return "" }
        if ($Line.IndexOf('](') -ge 0 -and $Line.IndexOf($t) -lt $Line.IndexOf('](')) { return "" }
        if ($t -notmatch '/') { return "" }
        return $t
    }

    function Test-DocAdvisoryPath([string]$Token) {
        # Credential stores the secrets check warns about: naming them in a
        # README is advice, not a promise that the project ships them. File
        # types such as *.pem are absent on purpose -- a documented
        # "certs/site.pem" is a real reference and must still be checked.
        $t = $Token.ToLowerInvariant()
        if ($t -in @('.npmrc', '.pypirc', '.netrc', '.git-credentials', 'id_rsa', 'id_ed25519')) { return $true }
        if ($t -eq '.env' -or $t.StartsWith('.env.')) { return $true }
        if ($t -match '(^|/)\.aws/credentials$') { return $true }
        if ($t -match '(^|/)\.docker/config\.json$') { return $true }
        return $false
    }

    function Find-DocMissing([string]$Root, [string]$DocPath, [string]$Text) {
        $docDir = Split-Path -Parent $DocPath
        $docRel = Get-RelPath $Root $DocPath
        $findings = New-Object System.Collections.ArrayList
        $seen = New-Object System.Collections.Hashtable
        $trackedLower = @{}
        $trackedMode = @{}
        $inWorkTree = $false
        $probe = $Root
        while ($probe) {
            if (Test-Path -LiteralPath (Join-Path $probe '.git')) { $inWorkTree = $true; break }
            $parent = Split-Path -Parent $probe
            if (-not $parent -or $parent -eq $probe) { break }
            $probe = $parent
        }
        if ($inWorkTree) {
            foreach ($entry in @(& git -C $Root ls-files -s 2>$null)) {
                if ($entry -match '^(\d{6})\s+[0-9a-f]+\s+\d+\t(.+)$') {
                    $mode = $Matches[1]
                    $path = $Matches[2].Replace('\', '/')
                    $trackedLower[$path.ToLowerInvariant()] = $path
                    $trackedMode[$path.ToLowerInvariant()] = $mode
                }
            }
        }
        foreach ($c in (Get-DocCandidates $Text)) {
            $t = Get-DocPathToken $c.Token $c.Text
            if (-not $t) { continue }
            if (Test-DocAdvisoryPath $t) { continue }
            $first = -not $seen.ContainsKey($t)
            $seen[$t] = $true
            $rel = ""
            $caseFix = $false
            if (Test-Path -LiteralPath (Join-Path $docDir $t)) {
                $rel = (Get-RelPath $Root (Join-Path $docDir $t)).Replace('\', '/')
            }
            elseif (Test-Path -LiteralPath (Join-Path $Root $t)) {
                $rel = (Get-RelPath $Root (Join-Path $Root $t)).Replace('\', '/')
            }
            elseif ($inWorkTree) {
                $actual = $trackedLower[$t.ToLowerInvariant()]
                if ($actual) { $rel = $actual; $caseFix = $true }
            }
            while ($rel.StartsWith('./')) { $rel = $rel.Substring(2) }
            if ($inWorkTree -and $rel) {
                $key = $rel.ToLowerInvariant()
                $actual = $trackedLower[$key]
                $exact = ($actual -and ($actual -ceq $rel))
                if ($caseFix -or (-not $exact -and $actual)) {
                    if ($first) {
                        [void]$findings.Add([pscustomobject]@{
                            Kind    = 'case-mismatch'
                            Source  = ("{0}:{1}" -f $docRel, $c.Line)
                            Message = ("documented path {0} differs in case from tracked path {1}" -f $t, $actual)
                        })
                    }
                    $rel = $actual
                }
                elseif (-not $exact) {
                    if ($first) {
                        [void]$findings.Add([pscustomobject]@{
                            Kind    = 'untracked-resource'
                            Source  = ("{0}:{1}" -f $docRel, $c.Line)
                            Message = ("documentation references a file that exists but is not tracked by git: {0}" -f $t)
                        })
                    }
                    $rel = ""
                }
            }
            elseif ($first -and -not $rel) {
                [void]$findings.Add([pscustomobject]@{
                    Kind    = 'missing-resource'
                    Source  = ("{0}:{1}" -f $docRel, $c.Line)
                    Message = ("documentation references a file that does not exist: {0}" -f $t)
                })
            }
            if ($rel -notmatch '\.(sh|bash)$') { continue }
            if ($trackedMode[$rel.ToLowerInvariant()] -ne '100644') { continue }
            $trim = $c.Text.Trim()
            if ($trim.StartsWith('$ ')) { $trim = $trim.Substring(2).Trim() }
            $execT = $t -replace '^\./', ''
            $direct = ($trim -eq "./$execT") -or
                      ($trim.StartsWith("./$execT ", [StringComparison]::OrdinalIgnoreCase))
            if (-not $direct) { continue }
            [void]$findings.Add([pscustomobject]@{
                Kind    = 'executable-bit'
                Source  = ("{0}:{1}" -f $docRel, $c.Line)
                Message = ("documented script is invoked directly but is not executable in git: {0}" -f $t)
            })
        }
        return $findings
    }

    function Test-VersionDrift([string]$Label, [string]$Claim, [string]$Pin) {
        $c = [regex]::Match($Claim, '\d+(?:\.\d+)*').Value
        $p = [regex]::Match($Pin, '\d+(?:\.\d+)*').Value
        if (-not $c -or -not $p) { return $false }
        if ($Label -eq 'Node.js') { return (($c -split '\.')[0] -ne ($p -split '\.')[0]) }
        return ((($c -split '\.')[0..1] -join '.') -ne (($p -split '\.')[0..1] -join '.'))
    }

    function Get-DocDrift([string]$Root, [hashtable]$Files) {
        $issues = @()
        if (-not $Files.Readme) { return $issues }
        $docPath = Join-Path $Root $Files.Readme
        $text = ""
        try { $text = Get-Content -LiteralPath $docPath -Raw -ErrorAction Stop } catch { return $issues }
        if (-not $text) { return $issues }
        $docRel = Get-RelPath $Root $docPath

        foreach ($f in (Find-DocMissing $Root $docPath $text)) { $issues += $f }

        $pkg = $null
        $pkgPath = Join-Path $Root 'package.json'
        if (Test-Path -LiteralPath $pkgPath) {
            try { $pkg = Get-Content -LiteralPath $pkgPath -Raw | ConvertFrom-Json } catch { $pkg = $null }
        }
        $scripts = @()
        if ($pkg -and $pkg.scripts) { $scripts = @($pkg.scripts.PSObject.Properties.Name) }

        # 1. A documented npm/yarn script the manifest does not define.
        $commands = @(Get-DocCommands $text)
        if ($scripts.Count -gt 0) {
            foreach ($c in $commands) {
                $m = [regex]::Match($c.Text, '^(npm run|yarn|pnpm|bun run)\s+([A-Za-z0-9:._-]+)\s*$')
                if (-not $m.Success) { continue }
                $name = $m.Groups[2].Value
                if ($script:NpmBuiltins -contains $name) { continue }
                if ($scripts -contains $name) { continue }
                $issues += [pscustomobject]@{
                    Kind    = 'missing-script'
                    Source  = ("{0}:{1}" -f $docRel, $c.Line)
                    Message = ("documented command {0} {1} has no matching package.json script" -f $m.Groups[1].Value, $name)
                }
            }
        }

        # 2. One Node lockfile but the docs install with another manager.
        $lockManagers = [ordered]@{ 'package-lock.json' = 'npm'; 'yarn.lock' = 'yarn'; 'pnpm-lock.yaml' = 'pnpm'; 'bun.lockb' = 'bun' }
        $locked = @()
        foreach ($k in $lockManagers.Keys) {
            if (Test-Path -LiteralPath (Join-Path $Root $k)) { $locked += $lockManagers[$k] }
        }
        $locked = @($locked | Select-Object -Unique)
        if ($locked.Count -gt 1) {
            $issues += [pscustomobject]@{
                Kind    = 'multi-lockfile'
                Source  = 'lockfiles'
                Message = ("more than one Node lockfile is present: " + ($locked -join ', '))
            }
        }
        $docManagers = @()
        foreach ($c in $commands) {
            switch -Regex ($c.Text) {
                '^npm\s+(install|i|ci)(\s|$)' { $docManagers += 'npm' }
                '^yarn(\s+install)?$'          { $docManagers += 'yarn' }
                '^pnpm\s+install$'             { $docManagers += 'pnpm' }
                '^bun\s+install$'              { $docManagers += 'bun' }
            }
        }
        $docManagers = @($docManagers | Select-Object -Unique)
        if ($locked.Count -eq 1 -and $docManagers.Count -eq 1 -and $docManagers[0] -ne $locked[0]) {
            $issues += [pscustomobject]@{
                Kind    = 'manager-mismatch'
                Source  = $docRel
                Message = ("{0} is the locked package manager, but the documentation installs with {1}" -f $locked[0], $docManagers[0])
            }
        }

        # 3. A documented runtime requirement that contradicts a manifest pin.
        $pin = ""; $pinLabel = ""; $pinSource = ""
        if ($pkg -and $pkg.engines -and $pkg.engines.node) {
            $pin = [string]$pkg.engines.node; $pinLabel = 'Node.js'; $pinSource = 'package.json engines'
        }
        elseif (Test-Path -LiteralPath (Join-Path $Root '.nvmrc')) {
            $pin = (Get-Content -LiteralPath (Join-Path $Root '.nvmrc') -Raw).Trim()
            if ($pin) { $pinLabel = 'Node.js'; $pinSource = '.nvmrc' }
        }
        if (-not $pin) {
            $pyproject = Join-Path $Root 'pyproject.toml'
            if (Test-Path -LiteralPath $pyproject) {
                $m = [regex]::Match((Get-Content -LiteralPath $pyproject -Raw), '(?m)^\s*requires-python\s*=\s*["'']([^"'']+)')
                if ($m.Success) { $pin = $m.Groups[1].Value; $pinLabel = 'Python'; $pinSource = 'pyproject.toml requires-python' }
            }
        }
        if ($pin) {
            $claimRe = '(?i)(?:requires?|needs?|minimum(?: of)?|at least|must (?:use|run|have))\s+(?:a\s+)?(Node(?:\.js)?|Python)\s*(?:version\s*(?:is|of)?\s*)?\s*(?:>=|v)?\s*(\d{1,3}(?:\.\d+){0,2})'
            foreach ($m in [regex]::Matches($text, $claimRe)) {
                $label = if ($m.Groups[1].Value -match '(?i)^Node') { 'Node.js' } else { 'Python' }
                if ($label -ne $pinLabel) { continue }
                if (-not (Test-VersionDrift $label $m.Groups[2].Value $pin)) { continue }
                $issues += [pscustomobject]@{
                    Kind    = 'version-mismatch'
                    Source  = $docRel
                    Message = ("documentation requires {0} {1}, but {2} pins {3}" -f $label, $m.Groups[2].Value, $pinSource, $pin)
                }
            }
        }

        $unique = @()
        $seen = New-Object System.Collections.Hashtable
        foreach ($i in $issues) {
            $key = $i.Kind + '|' + $i.Source + '|' + $i.Message
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $unique += $i
        }
        return $unique
    }

function Find-Matches([string]$Dir, [string]$Kind) {
    $patterns = $(if ($Kind -eq "secrets") { $script:SecretPatterns } else { $script:PersonalPathPatterns })
    $hits = @()
    $count = 0
    foreach ($file in (Get-ScanTargets $Dir)) {
        $count++
        if ($count -gt 3000) { break }
        if ($file -match $script:BinaryExtRegex) { continue }
        $item = Get-Item -LiteralPath $file -ErrorAction SilentlyContinue
        if (-not $item -or $item.Length -gt 1MB) { continue }
        $lines = $null
        try { $lines = @(Get-Content -LiteralPath $file -ErrorAction Stop) } catch { continue }
        for ($i = 0; $i -lt $lines.Count; $i++) {
            foreach ($p in $patterns) {
                if ($lines[$i] -match $p.Regex) {
                    if ("$($Matches[0])" -notmatch $script:PlaceholderRegex) {
                        $hits += ("{0} -> {1}:{2}" -f $p.Name, (Get-RelPath $Dir $file), ($i + 1))
                    }
                    break
                }
            }
        }
    }
    return $hits
}

function Find-Secrets([string]$Dir)        { Find-Matches $Dir "secrets" }
function Find-PersonalPaths([string]$Dir)  { Find-Matches $Dir "paths" }

function ConvertTo-GithubSlug([string]$Url) {
    # https://github.com/OWNER/REPO(.git) | git@github.com:OWNER/REPO(.git) -> OWNER/REPO
    $Url = "$Url".Trim()
    if ($Url -match 'github\.com[/:]([^/]+)/([^/]+?)(?:\.git)?/?$') {
        return "$($Matches[1])/$($Matches[2])"
    }
    return ""
}

# --- GitHub protections (mirrors gh-guard) ------------------------------------

function Invoke-GuardChecks([string]$Slug, [bool]$Apply) {
    # States: ok | pending | plan-limited | unavailable | manual | explain
    $g = [ordered]@{ Branch = "explain"; Dependabot = "explain"; SecretPush = "explain" }
    if (-not $Slug) { return $g }
    if (-not (Test-CommandAvailable "gh")) { return $g }
    $r = Invoke-Native "gh" @("api", "repos/$Slug/rulesets", "--jq", ".[].name")
    if (-not $r.Ok) { return $g }
    $names = @($r.Output -split "`r?`n" | Where-Object { $_ })
    if (-not $Apply) {
        # Dry run: read-only queries, nothing is changed.
        $g["Branch"] = if ($names -contains "protect-default-branch") { "ok" } else { "pending" }
        $r = Invoke-Native "gh" @("api", "repos/$Slug/vulnerability-alerts")
        $g["Dependabot"] = if ($r.Ok) { "ok" } else { "pending" }
        $r = Invoke-Native "gh" @("api", "repos/$Slug", "--jq", ".security_and_analysis.secret_scanning_push_protection.status")
        $g["SecretPush"] = if ($r.Ok -and $r.Output.Trim() -eq "enabled") { "ok" } else { "pending" }
        return $g
    }
    # Apply mode: same three calls as gh-guard, idempotent, nothing deleted.
    if ($names -contains "protect-default-branch") { $g["Branch"] = "ok" }
    else {
        $r = Invoke-Native "gh" @("api", "-X", "POST", "repos/$Slug/rulesets", "--input", $script:fRuleset)
        $g["Branch"] = if ($r.Ok) { "ok" } else { "plan-limited" }
    }
    $r = Invoke-Native "gh" @("api", "-X", "PUT", "repos/$Slug/vulnerability-alerts", "--silent")
    $g["Dependabot"] = if ($r.Ok) { "ok" } else { "unavailable" }
    $r = Invoke-Native "gh" @("api", "-X", "PATCH", "repos/$Slug", "--input", $script:fSecret)
    $state = ""
    if ($r.Ok) {
        try { $state = ($r.Output | ConvertFrom-Json).security_and_analysis.secret_scanning_push_protection.status } catch { }
    }
    $g["SecretPush"] = if ($state -eq "enabled") { "ok" } else { "manual" }
    return $g
}

function Show-Guard([string]$Label, [string]$State, [string]$OkText) {
    switch ($State) {
        "ok"           { Ok   (("{0,-19}: " -f $Label) + $OkText) }
        "pending"      { Warn (("{0,-19}: " -f $Label) + "would enable (use -Apply)") }
        "plan-limited" { Warn (("{0,-19}: " -f $Label) + "plan-limited (private needs GitHub Pro)") }
        "unavailable"  { Warn (("{0,-19}: " -f $Label) + "unavailable") }
        "manual"       { Warn (("{0,-19}: " -f $Label) + "needs one click (Settings > Advanced Security)") }
    }
}

function Show-Guards([object]$Guards, [bool]$Apply) {
    if ($script:JsonOut) { return }
    if ($Guards["Branch"] -eq "explain") {
        Warn "gh not usable here (missing, no GitHub remote, or repo unreachable) - enable manually in repo Settings:"
        Write-Host "    Branches > Rules > Rulesets: block force-push and default-branch deletion"
        Write-Host "    Advanced Security: Dependabot alerts + secret scanning push protection"
        return
    }
    $okText = "already enabled"
    if ($Apply) { $okText = "enabled" }
    Show-Guard "branch rules"      $Guards["Branch"]     $okText
    Show-Guard "dependabot alerts" $Guards["Dependabot"] $okText
    Show-Guard "secret push block" $Guards["SecretPush"] $okText
}

function Get-PendingGuardItems([object]$Guards) {
    $items = @()
    if ($Guards["Branch"] -eq "pending")      { $items += "Enable branch rules (block force-push + default-branch deletion)" }
    if ($Guards["Branch"] -eq "plan-limited") { $items += "Branch rules: private repo needs GitHub Pro, or add branch protection manually" }
    if ($Guards["Branch"] -eq "explain")      { $items += "Enable branch protection + Dependabot + secret push protection in repo Settings (install the gh CLI to automate)" }
    if ($Guards["Dependabot"] -in "pending", "unavailable") { $items += "Turn on Dependabot alerts (Settings > Advanced Security)" }
    if ($Guards["SecretPush"] -in "pending", "manual")      { $items += "Turn on secret scanning push protection (Settings > Advanced Security)" }
    return $items
}

# --- launch checklist ---------------------------------------------------------

function New-Checklist([bool]$IsRepo, [hashtable]$Files, [array]$Secrets, [array]$Paths,
                       [string]$EnvNote, [array]$PendingGuards) {
    $items = @()
    if (-not $IsRepo)         { $items += "Run git init in this folder" }
    if (-not $Files.Readme)   { $items += "Write a README.md (what it is, how to run it)" }
    if (-not $Files.License)  { $items += "Add a LICENSE (https://choosealicense.com)" }
    if (-not $Files.Gitignore){ $items += "Create a .gitignore" }
    if (-not $Files.Metadata) { $items += "Add project metadata (package.json, pyproject.toml, go.mod, ...)" }
    if (@($Secrets).Count -gt 0) { $items += "Remove or move the $($Secrets.Count) likely secret(s) out of tracked files; rotate any key that was ever pushed" }
    if ($EnvNote)             { $items += "Ignore .env before the first push" }
    if (@($Paths).Count -gt 0) { $items += "Replace $($Paths.Count) personal/machine-specific path(s) with portable ones" }
    foreach ($g in $PendingGuards) { $items += $g }
    if ($items.Count -eq 0)   { $items += "All clear - give the repo a final read-through, then publish when ready" }
    return $items
}

function Show-Checklist([string[]]$Items) {
    if ($script:JsonOut) { return }
    foreach ($i in $Items) { Write-Host "  - [ ] $i" }
}

function Write-ChecklistFile([string]$Root, [string[]]$Items) {
    $p = Join-Path $Root "LAUNCH-CHECKLIST.md"
    if (Test-Path -LiteralPath $p) { Warn "LAUNCH-CHECKLIST.md already exists - left untouched"; return }
    $sb = "# Launch checklist`r`n`r`nGenerated by GitHub Project Launch Kit on $(Get-Date -Format 'yyyy-MM-dd').`r`n`r`n"
    foreach ($i in $Items) { $sb += "- [ ] $i`r`n" }
    [IO.File]::WriteAllText($p, $sb, $script:Utf8)
    Ok "wrote LAUNCH-CHECKLIST.md"
}

function Write-JsonResult([string]$Root, [bool]$IsRepo, [int]$Code, [hashtable]$Files,
                         [array]$DocIssues, [array]$Secrets, [array]$Paths, [string]$EnvNote,
                         [array]$LocalSensitive, [array]$Items, [object]$Guards) {
    $findings = @()
    if (-not $IsRepo) {
        $findings += [ordered]@{ category = 'repository'; severity = 'error'; message = 'not a Git repository (.git not found)'; source = ''; kind = '' }
    }
    if (-not $Files.Readme)    { $findings += [ordered]@{ category = 'project-files'; severity = 'warning'; message = 'README not found'; source = ''; kind = '' } }
    if (-not $Files.License)   { $findings += [ordered]@{ category = 'project-files'; severity = 'warning'; message = 'LICENSE not found'; source = ''; kind = '' } }
    if (-not $Files.Gitignore) { $findings += [ordered]@{ category = 'project-files'; severity = 'warning'; message = '.gitignore not found'; source = ''; kind = '' } }
    if (-not $Files.Metadata)  { $findings += [ordered]@{ category = 'project-files'; severity = 'warning'; message = 'no project metadata (package.json, pyproject.toml, go.mod, ...)'; source = ''; kind = '' } }
    foreach ($d in $DocIssues) {
        $findings += [ordered]@{ category = 'documentation'; severity = 'warning'; message = $d.Message; source = $d.Source; kind = $d.Kind }
    }
    foreach ($s in $Secrets) {
        $src = ""
        if ($s -match ' -> (.+)$') { $src = $Matches[1] }
        $findings += [ordered]@{ category = 'secrets'; severity = 'error'; message = "possible secret: $s"; source = $src; kind = '' }
    }
    if ($EnvNote) {
        $findings += [ordered]@{ category = 'environment'; severity = 'warning'; message = $EnvNote; source = '.env'; kind = '' }
    }
    foreach ($s in $LocalSensitive) {
        $findings += [ordered]@{ category = 'secrets'; severity = 'warning'; message = "sensitive local file is untracked and not ignored: $s"; source = $s; kind = '' }
    }
    foreach ($p in $Paths) {
        $src = ""
        if ($p -match ' -> (.+)$') { $src = $Matches[1] }
        $findings += [ordered]@{ category = 'personal-paths'; severity = 'warning'; message = "personal path: $p"; source = $src; kind = '' }
    }
    $result = [ordered]@{
        tool       = 'github-project-launch-kit'
        version    = $script:Version
        root       = $Root
        mode       = $(if ($Apply) { 'apply' } else { 'dry-run' })
        strict     = [bool]$Strict
        isGitRepo  = $IsRepo
        guards     = [ordered]@{ branch = $Guards['Branch']; dependabot = $Guards['Dependabot']; secretPush = $Guards['SecretPush'] }
        findings   = @($findings)
        checklist  = @($Items)
        exitCode   = $Code
    }
    $result | ConvertTo-Json -Depth 6
}

# --- main ---------------------------------------------------------------------

function Main {
    if (-not (Test-CommandAvailable "git")) { Err "git not found - install https://git-scm.com"; exit 1 }
    if (-not (Test-Path -LiteralPath $Path)) { Err "folder not found: $Path"; exit 1 }
    $root = (Resolve-Path -LiteralPath $Path).Path

    if (-not $script:JsonOut) {
        Write-Host "GitHub Project Launch Kit"
        Write-Host "version: $script:Version"
        Write-Host "folder : $root"
        if ($Apply) { Write-Host "mode   : apply" }
        else        { Write-Host "mode   : dry run (nothing will be changed)" }
    }

    if ($Apply) {
        $script:fRuleset = Join-Path ([IO.Path]::GetTempPath()) "launch-kit-ruleset.json"
        $script:fSecret  = Join-Path ([IO.Path]::GetTempPath()) "launch-kit-secret.json"
        [IO.File]::WriteAllText($script:fRuleset, $script:BranchJson, $script:Utf8)
        [IO.File]::WriteAllText($script:fSecret,  $script:SecretJson,  $script:Utf8)
    }

    try {
        # 1. Repository
        Section "Repository"
        $isRepo = Test-GitRepo $root
        if ($isRepo) { Ok "Git repository detected" }
        else         { Err "not a Git repository (.git not found)" }

        # 2. Project files
        Section "Project files"
        $files = Get-ProjectFiles $root
        if ($files.Readme)    { Ok "README: $($files.Readme)" }        else { Warn "README not found" }
        if ($files.License)   { Ok "LICENSE: $($files.License)" }      else { Warn "LICENSE not found" }
        if ($files.Gitignore) { Ok ".gitignore present" }              else { Warn ".gitignore not found" }
        if ($files.Metadata)  { Ok "project metadata: $($files.Metadata)" } else { Warn "no project metadata (package.json, pyproject.toml, go.mod, ...)" }

        # 3. Documentation drift (missing documented files / manifest conflicts)
        Section "Documentation"
        $docIssues = @()
        if ($files.Readme) {
            $docIssues = @(Get-DocDrift $root $files)
            if ($docIssues.Count -eq 0) { Ok "documentation matches the project" }
            else { foreach ($d in $docIssues) { Warn ("{0} [{1}]" -f $d.Message, $d.Source) } }
        }
        else { Warn "no README to check for documented setup drift" }

        # 4. Secrets & personal paths
        Section "Secrets & personal paths"
        $secrets = @(Find-Secrets $root)
        $paths   = @(Find-PersonalPaths $root)
        $localSensitive = @(Find-LocalSensitive $root)
        $envNote = Get-EnvNote $root $files
        if ($secrets.Count -gt 0) { foreach ($s in $secrets) { Err "possible secret: $s" } }
        else { Ok "no obvious secrets in tracked files" }
        if ($envNote) { Warn $envNote }
        foreach ($s in $localSensitive) { Warn "sensitive local file is untracked and not ignored: $s" }
        if ($paths.Count -gt 0) { foreach ($p in $paths) { Warn "personal path: $p" } }
        else { Ok "no personal paths found" }

        # 5. GitHub protections
        Section "GitHub protections"
        $slug = ""
        if ($isRepo) {
            $r = Invoke-Native "git" @("-C", $root, "remote", "get-url", "origin")
            $slug = ConvertTo-GithubSlug $r.Output
        }
        $guards = Invoke-GuardChecks $slug $Apply
        Show-Guards $guards $Apply

        # 6. Launch checklist
        Section "Launch checklist"
        $docItems = @($docIssues | ForEach-Object { "Fix documentation drift: " + $_.Message })
        $sensitiveItems = @($localSensitive | ForEach-Object { "Ignore or remove sensitive local file: $_" })
        $pending = @($docItems) + @(Get-PendingGuardItems $guards) + @($sensitiveItems)
        $items = @(New-Checklist $isRepo $files $secrets $paths $envNote $pending)
        Show-Checklist $items
        if ($Apply) { Write-ChecklistFile $root $items }
    }
    finally {
        if ($Apply) { Remove-Item $script:fRuleset, $script:fSecret -ErrorAction SilentlyContinue }
    }

    $localWarn = 0
    if (-not $files.Readme)    { $localWarn++ }
    if (-not $files.License)   { $localWarn++ }
    if (-not $files.Gitignore) { $localWarn++ }
    if (-not $files.Metadata)  { $localWarn++ }
    if ($envNote)              { $localWarn++ }
    $localWarn += $docIssues.Count + $paths.Count + $localSensitive.Count
    $code = 0
    if ((-not $isRepo) -or ($secrets.Count -gt 0)) { $code = 1 }
    elseif ($Strict -and $localWarn -gt 0) { $code = 2 }

    if (-not $script:JsonOut) {
        Write-Host ""
        if ($Apply) { Ok "Done. Nothing was deleted, force-pushed or published." }
        else        { Warn "dry run - nothing changed. Re-run with -Apply to enable guards and write LAUNCH-CHECKLIST.md." }
        if ($Strict) {
            if ($code -eq 2) { Warn "strict: $localWarn local finding(s) remain" }
            elseif ($code -eq 0) { Ok "strict: no actionable local findings" }
        }
    }

    if ($script:JsonOut) {
        Write-JsonResult $root $isRepo $code $files $docIssues $secrets $paths $envNote $localSensitive $items $guards
    }
    exit $code
}

# --- entry point --------------------------------------------------------------
# Run only when invoked directly; skipped when dot-sourced by the tests.
if ($MyInvocation.InvocationName -ne '.') { Main }
