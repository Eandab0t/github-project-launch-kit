# Minimal JSON parser for tests/release-test.sh: validates a document as JSON
# and, in schema mode, checks the structure documented in README.md.
# POSIX awk only, so the release test needs no jq, python or node.
#
#   awk -v mode=schema -v want_exit=2 -v want_strict=true -v want_version=1.0.0 \
#       -f tests/json-check.awk output.json
#   awk -v mode=fields -f tests/json-check.awk output.json    # path<TAB>value
#
# Exit status is 0 for a valid document (and a conforming one in schema mode).

function json_bad(msg) {
    if (!failed) { failed = 1; reason = msg }
}

function json_ws(   c) {
    while (pos <= len) {
        c = substr(doc, pos, 1)
        if (c == " " || c == "\t" || c == "\n" || c == "\r") pos++
        else break
    }
}

function json_string(   c, e, out) {
    if (substr(doc, pos, 1) != "\"") {
        json_bad("a string was expected at offset " pos)
        return ""
    }
    pos++
    out = ""
    while (pos <= len) {
        c = substr(doc, pos, 1)
        if (c == "\"") { pos++; return out }
        if (c == "\\") {
            e = substr(doc, pos + 1, 1)
            if (e == "\"" || e == "\\" || e == "/" || e == "b" || e == "f" ||
                e == "n" || e == "r" || e == "t") {
                out = out c e
                pos += 2
            } else if (e == "u") {
                if (substr(doc, pos + 2, 4) !~ /^[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$/) {
                    json_bad("invalid \\u escape at offset " pos)
                    return ""
                }
                out = out substr(doc, pos, 6)
                pos += 6
            } else {
                json_bad("invalid escape at offset " pos)
                return ""
            }
        } else if (c ~ /[[:cntrl:]]/) {
            json_bad("control character inside a string at offset " pos)
            return ""
        } else {
            out = out c
            pos++
        }
    }
    json_bad("unterminated string")
    return ""
}

function json_emit(key, value) {
    if (mode == "fields") printf "%s\t%s\n", key, value
    if (mode == "schema") F[key] = value
}

function json_value(depth,   c, key, base, idx) {
    if (depth > 32) { json_bad("nesting deeper than 32 levels"); return }
    json_ws()
    c = substr(doc, pos, 1)
    if (c == "\"") { json_emit(path, json_string()); return }
    if (c == "{") {
        pos++
        base = path
        json_ws()
        if (substr(doc, pos, 1) == "}") { pos++; return }
        while (!failed) {
            json_ws()
            key = json_string()
            json_ws()
            if (substr(doc, pos, 1) != ":") {
                json_bad("':' was expected at offset " pos)
                return
            }
            pos++
            path = (base == "" ? key : base "." key)
            json_value(depth + 1)
            path = base
            json_ws()
            c = substr(doc, pos, 1)
            if (c == ",") {
                pos++
                json_ws()
                if (substr(doc, pos, 1) == "}") {
                    json_bad("trailing comma at offset " pos)
                    return
                }
                continue
            }
            if (c == "}") { pos++; return }
            json_bad("',' or '}' was expected at offset " pos)
            return
        }
        return
    }
    if (c == "[") {
        pos++
        base = path
        idx = 0
        json_ws()
        if (substr(doc, pos, 1) == "]") { pos++; json_emit(base, "#0"); return }
        while (!failed) {
            path = (base == "" ? "[" idx "]" : base "[" idx "]")
            json_value(depth + 1)
            idx++
            path = base
            json_ws()
            c = substr(doc, pos, 1)
            if (c == ",") {
                pos++
                json_ws()
                if (substr(doc, pos, 1) == "]") {
                    json_bad("trailing comma at offset " pos)
                    return
                }
                continue
            }
            if (c == "]") { pos++; json_emit(base, "#" idx); return }
            json_bad("',' or ']' was expected at offset " pos)
            return
        }
        return
    }
    if (substr(doc, pos, 4) == "true")  { pos += 4; json_emit(path, "true");  return }
    if (substr(doc, pos, 5) == "false") { pos += 5; json_emit(path, "false"); return }
    if (substr(doc, pos, 4) == "null")  { pos += 4; json_emit(path, "null");  return }
    if (match(substr(doc, pos), /^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][-+]?[0-9]+)?/)) {
        json_emit(path, substr(doc, pos, RLENGTH))
        pos += RLENGTH
        return
    }
    json_bad("unexpected character at offset " pos)
}

function json_schema(   k, parts, idx, n, cnt, guards) {
    if (F["tool"] != "github-project-launch-kit") json_bad("tool is \"" F["tool"] "\"")
    if (F["version"] != want_version) json_bad("version is \"" F["version"] "\", want " want_version)
    if (F["root"] == "") json_bad("root is missing")
    if (F["mode"] != "dry-run" && F["mode"] != "apply") json_bad("mode is \"" F["mode"] "\"")
    if (F["strict"] != want_strict) json_bad("strict is \"" F["strict"] "\", want " want_strict)
    if (F["isGitRepo"] != "true" && F["isGitRepo"] != "false")
        json_bad("isGitRepo is \"" F["isGitRepo"] "\"")
    if (F["exitCode"] != want_exit) json_bad("exitCode is \"" F["exitCode"] "\", want " want_exit)
    if (!("guards.branch" in F) || !("guards.dependabot" in F) || !("guards.secretPush" in F))
        json_bad("guards is missing a documented key")
    for (k in F) {
        if (k ~ /^guards\./) {
            guards++
            if (F[k] !~ /^(ok|pending|plan-limited|unavailable|manual|explain)$/)
                json_bad(k " is \"" F[k] "\"")
        }
        if (k ~ /^findings\[[0-9]+\]\./) {
            split(k, parts, ".")
            idx = parts[1]
            cnt[idx]++
            if (parts[2] == "category" &&
                F[k] !~ /^(repository|project-files|documentation|secrets|environment|personal-paths)$/)
                json_bad("finding category \"" F[k] "\"")
            if (parts[2] == "severity" && F[k] !~ /^(error|warning)$/)
                json_bad("finding severity \"" F[k] "\"")
        }
    }
    if (guards != 3) json_bad("guards has " guards " keys, want 3")
    if (F["findings"] == "") json_bad("findings is missing")
    for (n in cnt) if (cnt[n] != 5) json_bad("finding " n " has " cnt[n] " fields, want 5")
    if (F["checklist"] !~ /^#[1-9][0-9]*$/) json_bad("checklist is empty")
}

{ doc = doc $0 "\n" }

END {
    len = length(doc)
    pos = 1
    path = ""
    json_ws()
    if (substr(doc, pos, 1) != "{") {
        print "json-invalid: the top-level value is not an object"
        exit 1
    }
    pos = 1
    json_value(0)
    if (!failed) {
        json_ws()
        if (pos <= len) json_bad("trailing data at offset " pos)
    }
    if (failed) {
        print "json-invalid: " reason
        exit 1
    }
    if (mode == "schema") {
        json_schema()
        if (failed) {
            print "json-schema: " reason
            exit 1
        }
    }
    exit 0
}
