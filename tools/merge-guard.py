"""Refuses an agent's merge of a SpektraMac pull request that changes its tests: the maintainer merges it (#399).

A Claude Code PreToolUse hook in the maintainer's own settings runs origin/main's copy of this script before each
Bash command and each change to a pull request's auto-merge, with the hook's JSON on standard input and the main
checkout's path as its argument (CONTRIBUTING.md, Merging):

    /usr/bin/python3 -I -c "$(git -C <checkout> show origin/main:tools/merge-guard.py)" <checkout>

What it does:
- `gh pr merge <number>` of a pull request that changes a file in tools/guarded-paths (main's copy, so a pull
  request's change to the list doesn't apply to itself): refused, naming the files, for the maintainer to merge on
  GitHub or in their own terminal, where the hook doesn't run. Not a permission prompt: one is clicked through
  without reading, as seen on #414. Any other pull request: no answer, so the merge goes ahead like any other command,
  and main's rules on GitHub still require the gate's status.
- `gh pr merge --auto`, and turning auto-merge on: refused. Auto-merge stays armed after later pushes, so a pull
  request armed before it changed a test would merge without this check.
- `gh pr merge --admin`, which skips main's rules, and merging through `gh api`: refused.
- Changing the repository's settings or rules (`gh repo edit`, `gh api` writing to the repository, its rulesets or
  its branch protection): refused, for the maintainer to do.

It guards against an agent turning a failing check green by loosening a test, not against one hiding a merge from
it: it reads only the command Claude runs, so a merge inside a script file isn't seen. Anything else gets no answer,
quickly: the hook runs before every Bash command in every Claude Code session on the Mac. Where it can't check a
merge, it refuses.
"""

import fnmatch
import json
import os
import re
import shlex
import subprocess
import sys

REPOSITORY = "nainajnahO/SpektraMac"
SEPARATORS = set(";&|()\n")
SHELLS = {"bash", "sh", "zsh"}
WRAPPERS = {"command", "exec", "time", "nohup", "env"}
# gh pr merge's and gh api's options that take a value, so their value isn't read as the pull request or endpoint.
MERGE_VALUE_OPTIONS = {"-b", "--body", "-F", "--body-file", "-t", "--subject", "-A", "--author-email",
                       "--match-head-commit", "-R", "--repo"}
API_VALUE_OPTIONS = {"-X", "--method", "-H", "--header", "-f", "--raw-field", "-F", "--field", "--input", "-q",
                     "--jq", "-t", "--template", "--hostname", "--cache", "-p", "--preview"}
API_FIELD_OPTIONS = {"-f", "--raw-field", "-F", "--field", "--input"}

GUARDED = ("#{number} changes what decides whether SpektraMac's tests pass ({files}; see tools/guarded-paths). Only "
           "the maintainer merges it: don't merge it, tell them it's ready.")
NO_AUTO_MERGE = ("Auto-merge isn't used for SpektraMac: it stays armed after later pushes, so a pull request could "
                 "merge a test change unchecked. Once the gate has passed, merge with `gh pr merge <number>`, which "
                 "tools/merge-guard.py checks.")
NO_ADMIN = "`gh pr merge --admin` skips main's rules on GitHub. Merge with `gh pr merge <number>`."
NO_API_MERGE = ("Merge SpektraMac's pull requests with `gh pr merge <number>`, which tools/merge-guard.py checks, "
                "not through `gh api`.")
NAME_IT = "Name the pull request, `gh pr merge <number>`, so tools/merge-guard.py can check its files."
SETTINGS = ("This changes SpektraMac's settings or rules on GitHub, which only the maintainer does: tell them what "
            "to change and why.")


def answer(decision, reason):
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": decision,
                                             "permissionDecisionReason": reason}}))
    sys.exit(0)


def without_here_documents(command):
    """The command without its here-documents' lines, which are text, not commands."""
    kept, endings = [], []
    for line in command.split("\n"):
        if endings:
            if line.strip() == endings[0]:
                endings.pop(0)
            continue
        kept.append(line)
        endings = [match.group(2) for match in
                   re.finditer(r"(?<!<)<<(?!<)-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1", line)]
    return "\n".join(kept)


def simple_commands(command):
    """Each simple command's words, with variable assignments and wrappers such as `env` dropped, and the
    commands of `bash -c '…'` read too."""
    lexer = shlex.shlex(without_here_documents(command), posix=True, punctuation_chars=";&|()\n")
    lexer.whitespace = " \t\r"
    lexer.whitespace_split = True
    words = []
    for token in list(lexer) + ["\n"]:
        if set(token) <= SEPARATORS:
            while words and (re.match(r"[A-Za-z_][A-Za-z0-9_]*=", words[0])
                             or os.path.basename(words[0]) in WRAPPERS):
                words.pop(0)
            if words and os.path.basename(words[0]) in SHELLS and "-c" in words[1:-1]:
                yield from simple_commands(words[words.index("-c") + 1])
            elif words:
                yield words
            words = []
        else:
            words.append(token)


def run(arguments, cwd):
    return subprocess.run(arguments, cwd=cwd, capture_output=True, text=True, check=True).stdout


def repository_of(cwd):
    """owner/name of the GitHub repository cwd is in, or None."""
    try:
        url = run(["git", "remote", "get-url", "origin"], cwd).strip()
    except (OSError, subprocess.CalledProcessError):
        return None
    match = re.search(r"github\.com[:/]([^/]+/[^/]+?)(\.git)?$", url)
    return match.group(1) if match else None


def is_ours(repository):
    """Whether repository, as owner/name, a github.com address or a pull request's URL, is SpektraMac's."""
    if repository is None:
        return False
    name = re.sub(r"^(https?://)?(www\.)?github\.com/", "", repository).removesuffix(".git")
    return "/".join(name.split("/")[:2]).lower() == REPOSITORY.lower()


def options_and_arguments(words, value_options):
    """The words' options, as (option, value) pairs, and their other arguments."""
    options, arguments, i = [], [], 0
    while i < len(words):
        word = words[i]
        if word.startswith("--") and "=" in word:
            options.append(tuple(word.split("=", 1)))
        elif word in value_options:
            options.append((word, words[i + 1] if i + 1 < len(words) else ""))
            i += 1
        elif word.startswith("-X") and len(word) > 2:
            options.append(("-X", word[2:]))
        elif word.startswith("-"):
            options.append((word, None))
        else:
            arguments.append(word)
        i += 1
    return options, arguments


def check_merge(words, cwd, checkout):
    options, arguments = options_and_arguments(words, MERGE_VALUE_OPTIONS)
    names = {name for name, _ in options}
    if "--disable-auto" in names:
        return
    repository = next((value for name, value in options if name in ("-R", "--repo")), None)
    if arguments and re.match(r"https?://", arguments[0]):
        repository = arguments[0]
    if not is_ours(repository if repository is not None else repository_of(cwd)):
        return
    if "--auto" in names:
        answer("deny", NO_AUTO_MERGE)
    if "--admin" in names:
        answer("deny", NO_ADMIN)
    if not arguments:
        answer("deny", NAME_IT)
    try:
        number = run(["gh", "pr", "view", arguments[0], "--repo", REPOSITORY, "--json", "number", "--jq", ".number"],
                     cwd).strip()
        files = run(["gh", "api", "--paginate", f"repos/{REPOSITORY}/pulls/{number}/files",
                     "--jq", ".[] | .filename, (.previous_filename // empty)"], cwd).split()
        run(["git", "fetch", "--quiet", "origin", "main"], checkout)
        patterns = [line.strip() for line in run(["git", "show", "origin/main:tools/guarded-paths"], checkout).split("\n")
                    if line.strip() and not line.startswith("#")]
    except (OSError, subprocess.CalledProcessError) as error:
        details = getattr(error, "stderr", None) or str(error)
        answer("deny", f"tools/merge-guard.py couldn't check this merge's files: {details.strip()}. Try again; if "
                       "it keeps failing, tell the maintainer.")
    guarded = sorted({path for path in files for pattern in patterns
                      if (path.startswith(pattern) if pattern.endswith("/") else fnmatch.fnmatchcase(path, pattern))})
    if guarded:
        shown = ", ".join(guarded[:8]) + (f" and {len(guarded) - 8} more" if len(guarded) > 8 else "")
        answer("deny", GUARDED.format(number=number, files=shown))


def check_api(words, cwd):
    options, arguments = options_and_arguments(words, API_VALUE_OPTIONS)
    if not arguments:
        return
    endpoint = arguments[0].lstrip("/")
    method = next((value for name, value in options if name in ("-X", "--method")), None)
    if method is None:
        method = "POST" if any(name in API_FIELD_OPTIONS for name, _ in options) else "GET"
    if endpoint == "graphql":
        query = " ".join(value or "" for _, value in options)
        if "mutation" in query and re.search(r"mergePullRequest|enablePullRequestAutoMerge", query):
            answer("deny", NO_API_MERGE)
        if "mutation" in query and re.search(r"Ruleset|BranchProtection|updateRepository\b", query):
            answer("deny", SETTINGS)
        return
    if method.upper() == "GET":
        return
    if "{owner}" in endpoint or "{repo}" in endpoint:
        repository = repository_of(cwd)
        if repository is None:
            return
        owner, name = repository.split("/")
        endpoint = endpoint.replace("{owner}", owner).replace("{repo}", name)
    ours = re.escape(REPOSITORY)
    if re.fullmatch(rf"repos/{ours}/pulls/\d+/merge", endpoint, re.IGNORECASE):
        answer("deny", NO_API_MERGE)
    if re.fullmatch(rf"repos/{ours}(/rulesets(/.*)?|/branches/[^/]+/protection(/.*)?)?", endpoint, re.IGNORECASE):
        answer("deny", SETTINGS)


def check_repository_edit(words, cwd):
    _, arguments = options_and_arguments(words, {"--default-branch", "--description", "-d", "--homepage", "-h",
                                                 "--add-topic", "--remove-topic", "--visibility",
                                                 "--template-repository"})
    if is_ours(arguments[0] if arguments else repository_of(cwd)):
        answer("deny", SETTINGS)


def main():
    try:
        event = json.load(sys.stdin)
        tool, given = event.get("tool_name"), event.get("tool_input") or {}
        cwd = event.get("cwd") or os.getcwd()
    except (ValueError, AttributeError):
        return
    checkout = sys.argv[1] if len(sys.argv) > 1 else cwd
    if tool == "mcp__ccd_pr__set_auto_merge":
        if given.get("enabled") and REPOSITORY.lower() in str(given.get("url", "")).lower():
            answer("deny", NO_AUTO_MERGE)
        return
    command = given.get("command") if tool == "Bash" else None
    if not isinstance(command, str) or "gh" not in command:
        return
    try:
        for words in simple_commands(command):
            if os.path.basename(words[0]) != "gh":
                continue
            if words[1:3] == ["pr", "merge"]:
                check_merge(words[3:], cwd, checkout)
            elif words[1:2] == ["api"]:
                check_api(words[2:], cwd)
            elif words[1:3] == ["repo", "edit"]:
                check_repository_edit(words[3:], cwd)
    except Exception:  # Quoting shlex can't follow, or a mistake here: only a merge or a write to GitHub needs a look.
        if re.search(r"(^|[;&|(\n])\s*gh\s+(pr\s+merge|api|repo\s+edit)\b", command):
            answer("deny", "tools/merge-guard.py couldn't read this command to check it: run the merge, or the "
                           "write to GitHub, as a plain command of its own.")


if __name__ == "__main__":
    main()
