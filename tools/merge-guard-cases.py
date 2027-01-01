"""Checks tools/merge-guard.py's answers to the hook's input for each kind of command: tools/merge-guard-cases.py.

Runs the guard as the hook does, on past pull requests whose files don't change (#383 changed only App/, #387 also
AppTests/, #396 only docs/, #414 removed AppTests/ from tools/guarded-paths), with this checkout's tools/guarded-paths
as main's, in a repository of its own. Needs gh signed in. Prints each answer, with how long it took, and exits 1 if
any differs from what's expected. "guarded" is a refusal that names the pull request's guarded files, told apart from
the other refusals, such as a check that failed.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

tools = os.path.dirname(os.path.abspath(__file__))
guard = os.path.join(tools, "merge-guard.py")
cwd = os.path.dirname(tools)
url = "https://github.com/nainajnahO/SpektraMac/pull/"

# A repository whose origin's main holds this checkout's list, as the hook reads main's.
fixture = tempfile.mkdtemp()
origin, checkout = os.path.join(fixture, "origin"), os.path.join(fixture, "checkout")
os.makedirs(os.path.join(origin, "tools"))
with open(os.path.join(tools, "guarded-paths")) as source, open(os.path.join(origin, "tools", "guarded-paths"), "w") as copy:
    copy.write(source.read())
for arguments in (["init", "-q", "-b", "main"], ["add", "-A"],
                  ["-c", "user.name=cases", "-c", "user.email=cases@localhost", "commit", "-qm", "List"]):
    subprocess.run(["git", "-C", origin] + arguments, check=True)
subprocess.run(["git", "clone", "-q", origin, checkout], check=True)

bash = [
    ("ls -la", None),
    ("gh pr merge 383 --squash", None),
    ("gh pr merge 387 --squash", "guarded"),
    ("gh pr merge 396", None),
    ("cd /tmp && gh pr merge 387", "guarded"),
    ("gh pr merge 414", "guarded"),
    ("gh pr merge 383 --auto --squash", "deny"),
    ("gh pr merge 383 --admin", "deny"),
    ("gh pr merge --squash", "deny"),
    ("gh pr merge 383 --disable-auto", None),
    ("gh api -X PUT repos/nainajnahO/SpektraMac/pulls/383/merge", "deny"),
    ("gh api -X PUT 'repos/{owner}/{repo}/pulls/383/merge'", "deny"),
    ("gh api --method=PUT /repos/nainajnahO/spektramac/pulls/383/merge", "deny"),
    ("gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }'", "deny"),
    ("gh api graphql -f query='mutation { enablePullRequestAutoMerge(input: {pullRequestId: \"x\"}) { clientMutationId } }'", "deny"),
    ("gh api graphql -f query='query { viewer { login } }'", None),
    ("gh api 'repos/{owner}/{repo}/rulesets'", None),
    ("gh api -X PUT 'repos/{owner}/{repo}/rulesets/25434456' --input rules.json", "deny"),
    ("gh api -X PATCH repos/nainajnahO/SpektraMac -F allow_auto_merge=false", "deny"),
    ("gh api repos/nainajnahO/SpektraMac -f description=x", "deny"),
    ("gh api -XDELETE repos/nainajnahO/SpektraMac/branches/main/protection", "deny"),
    ("gh api 'repos/{owner}/{repo}/statuses/abc123' -f state=success -f context=gate/fast", None),
    ("gh api -X POST repos/nainajnahO/SpektraMac/issues/1/comments -f body=hi", None),
    ("gh repo edit --enable-auto-merge=false", "deny"),
    ("gh repo edit cli/cli --description x", None),
    ("gh pr merge 1 -R cli/cli", None),
    ("gh pr merge 1 --repo=https://github.com/cli/cli", None),
    ("gh pr create --title x --body \"then gh pr merge 387\"", None),
    ("git commit -m \"$(cat <<'EOF'\nMerge it with gh pr merge 387\nEOF\n)\"", None),
    ("cat > notes.txt <<'EOF'\ngh pr merge 387\nEOF", None),
    ("cat <<< 'gh pr merge 387'", None),
    ("bash -c 'gh pr merge 387'", "guarded"),
    ("GH_PAGER= gh pr merge 387", "guarded"),
    ("env GH_PAGER=cat gh pr merge 387", "guarded"),
    ("cd somewhere\ngh pr merge 387 --squash", "guarded"),
    ("gh pr merge 387 \"", "deny"),
    ("gh pr merge " + url + "387", "guarded"),
    ("gh pr merge https://github.com/cli/cli/pull/1", None),
    ("gh pr merge 387 2>&1 | tail -5", "guarded"),
    ("/opt/homebrew/bin/gh pr merge 387", "guarded"),
    ("gh pr view 387 && echo 'gh pr merge'", None),
    ("gh pr merge 99999", "deny"),
]
other = [
    ({"tool_name": "mcp__ccd_pr__set_auto_merge", "tool_input": {"enabled": True, "url": url + "383"}}, "deny"),
    ({"tool_name": "mcp__ccd_pr__set_auto_merge", "tool_input": {"enabled": False, "url": url + "383"}}, None),
    ({"tool_name": "mcp__ccd_pr__set_auto_merge", "tool_input": {"enabled": True, "url": "https://github.com/cli/cli/pull/1"}}, None),
    ({"tool_name": "Read", "tool_input": {"file_path": "/etc/hosts"}}, None),
    ({"tool_name": "Bash"}, None),
]
cases = [({"tool_name": "Bash", "tool_input": {"command": c}}, e) for c, e in bash] + other
cases += [("", None), ("not json", None), ("[1, 2]", None)]

failures = 0
for given, expected in cases:
    text = given if isinstance(given, str) else json.dumps({**given, "cwd": cwd, "hook_event_name": "PreToolUse"})
    start = time.monotonic()
    result = subprocess.run(["/usr/bin/python3", "-I", guard, checkout], input=text, capture_output=True, text=True)
    elapsed = (time.monotonic() - start) * 1000
    decision, reason = None, ""
    if result.stdout.strip():
        output = json.loads(result.stdout)["hookSpecificOutput"]
        decision, reason = output["permissionDecision"], output["permissionDecisionReason"]
        if decision == "deny" and "changes what decides" in reason:
            decision = "guarded"
    ok = decision == expected and result.returncode == 0 and not result.stderr
    failures += not ok
    label = given if isinstance(given, str) else given.get("tool_input", {}).get("command") or json.dumps(given["tool_input"] if "tool_input" in given else given)
    print(f"{'ok  ' if ok else 'FAIL'} {elapsed:5.0f} ms  {str(decision):7}  {label!r:.90}")
    if not ok:
        print(f"        exit {result.returncode}; {reason[:200]} {result.stderr.strip()[:300]}")
shutil.rmtree(fixture)
print(f"{len(cases) - failures} of {len(cases)} as expected")
sys.exit(1 if failures else 0)
