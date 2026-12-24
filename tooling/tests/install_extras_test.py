"""Exercise optional installer prompts through the real CLIs and local fixtures."""
import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch


REPO = Path(sys.argv[1]).resolve()
sys.path.insert(0, str(REPO / "tooling/scripts"))
import install_extras
from install_extras import run_extras


def invoke(kinds, hosts, home, state, answers, on_input=None):
    prompts = []
    replies = iter(answers)

    def answer(prompt):
        prompts.append(prompt)
        if on_input:
            on_input(prompt)
        return next(replies)

    output = io.StringIO()
    with patch("builtins.input", side_effect=answer), contextlib.redirect_stdout(output):
        result = run_extras(kinds, hosts, home, state)
    assert next(replies, None) is None, (prompts, output.getvalue())
    return result, output.getvalue(), prompts


def git(repo, *args):
    env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0")
    result = subprocess.run(["git", "-C", str(repo), "-c", "core.hooksPath=/dev/null", *args],
                            env=env, text=True, capture_output=True, check=True)
    return result.stdout.strip()


STUB = '''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
log = Path(os.environ["STUB_LOG"])
with log.open("a") as stream:
    stream.write(json.dumps(sys.argv[1:]) + "\\n")
print("host-secret-canary")
if os.environ.get("STUB_FAIL"):
    sys.exit(1)
config = Path(os.environ["HOME"]) / ".claude.json"
data = json.loads(config.read_text()) if config.exists() else {}
servers = data.setdefault("mcpServers", {})
verb = sys.argv[2]
name = sys.argv[5]
if verb == "add-json" and name not in servers:
    servers[name] = json.loads(sys.argv[6])
elif verb == "remove" and name in servers:
    del servers[name]
else:
    sys.exit(1)
config.write_text(json.dumps(data))
'''


with tempfile.TemporaryDirectory(prefix="dotagents-extras-test-") as directory:
    base = Path(directory).resolve()
    stub = base / "claude"
    stub.write_text(STUB)
    stub.chmod(0o755)
    log = base / "host-cli-log"
    mcp_registry = base / "mcp.toml"
    mcp_registry.write_text("""schema_version = 1
[[servers]]
id = "alpha"
hosts = ["claude"]
source = "https://example.test/alpha"
license = "MIT"
command = "alpha-server"
[[servers]]
id = "beta"
hosts = ["claude"]
source = "https://example.test/beta"
license = "MIT"
command = "beta-server"
""")
    source = base / "source"
    source.mkdir()
    git(source, "init", "-q")
    git(source, "config", "user.name", "Fixture")
    git(source, "config", "user.email", "fixture@example.test")
    for name in ("sample", "second"):
        skill = source / name
        skill.mkdir()
        (skill / "SKILL.md").write_text(f"---\nname: {name}\ndescription: local fixture\n---\n")
    git(source, "add", ".")
    git(source, "commit", "-qm", "fixture")
    revision = git(source, "rev-parse", "HEAD")
    skills_registry = base / "skills.toml"
    skills_registry.write_text("""schema_version = 1
[[skills]]
id = "sample"
kind = "external"
source_id = "fixture"
path = "sample/SKILL.md"
hosts = ["codex", "gemini"]
[[skills]]
id = "second"
kind = "external"
source_id = "fixture"
path = "second/SKILL.md"
hosts = ["claude", "codex"]
[[skills]]
id = "owned"
kind = "owned"
hosts = ["codex"]
""")
    lock = base / "sources.lock"
    lock.write_text(f'lock_version = 1\n[[sources]]\nid = "fixture"\nurl = "{source.as_uri()}"\nrevision = "{revision}"\n')
    # Even if the invoking shell selected another Claude config, tests may only
    # touch isolated homes, the fake host executable and the local Git source.
    private = {"CLAUDE_CONFIG_DIR", "CLAUDE_CODE_CUSTOM_OAUTH_URL", "CLAUDE_BIN", "DOTAGENTS_HOME", "XDG_STATE_HOME",
               "DOTAGENTS_MCP_FILE", "DOTAGENTS_SKILLS_FILE", "DOTAGENTS_SOURCES_FILE", "STUB_FAIL"}
    environment = {key: value for key, value in os.environ.items() if key not in private}
    environment.update(CLAUDE_BIN=str(stub), STUB_LOG=str(log), DOTAGENTS_MCP_FILE=str(mcp_registry),
                       DOTAGENTS_SKILLS_FILE=str(skills_registry), DOTAGENTS_SOURCES_FILE=str(lock))
    home = base / "home"
    home.mkdir()
    state = home / "state"
    config = home / ".claude.json"
    record = state / "dotagents/mcp-servers.json"
    foreign = {"command": "user-beta", "env": {"TOKEN": "user-secret-canary"}}
    config.write_text(json.dumps({"mcpServers": {"beta": foreign}}))
    with patch.dict(os.environ, environment, clear=True):
        print("scenario: MCP skip, selection back, preview and default no are non-mutating")
        result, output, prompts = invoke({"mcp"}, {"codex"}, home, state, [])
        assert result and not prompts and not state.exists() and not log.exists()
        result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["b", "y", "n", ""])
        assert result and "conflict: beta" in output and "plan: exclude beta" in output
        assert not state.exists() and not log.exists() and "user-secret-canary" not in output
        assert json.loads(config.read_text())["mcpServers"] == {"beta": foreign}

        print("scenario: MCP conflicts block apply and exclusions preserve user servers")
        result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["y", "y", ""])
        assert not result and not state.exists() and not log.exists() and "user-secret-canary" not in output
        result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["y", "n", "y"])
        assert result and "host-secret-canary" not in output and "user-secret-canary" not in output
        actual = json.loads(config.read_text())["mcpServers"]
        assert actual["beta"] == foreign and actual["alpha"]["command"] == "alpha-server"
        receipt = json.loads(record.read_text())["hosts"]["claude"]
        assert receipt["excluded"] == ["beta"] and set(receipt["servers"]) == {"alpha"}
        calls = log.read_text()
        result, output, prompts = invoke({"mcp"}, {"claude"}, home, state, ["", "", "y"])
        assert result and "beta 포함? [y/N" in prompts[1] and log.read_text() == calls
        # Explicit inclusion must preview the same conflict instead of deleting
        # the foreign definition or clearing exclusion on a failed sync.
        before = record.read_bytes()
        result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["", "y", ""])
        assert not result and record.read_bytes() == before and log.read_text() == calls
        config.write_text(json.dumps({"mcpServers": {"alpha": actual["alpha"]}}))
        result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["", "y", "y"])
        assert result and "plan: include beta" in output
        assert "excluded" not in json.loads(record.read_text())["hosts"]["claude"]

        print("scenario: MCP changed plan during consent is not silently applied")
        config.write_text(json.dumps({"mcpServers": {"alpha": actual["alpha"]}}))
        calls = log.read_text()
        def change_config(prompt):
            if "적용할까요" in prompt:
                config.write_text(json.dumps({"mcpServers": {"alpha": actual["alpha"], "beta": foreign}}))
        result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["", "", "y"], change_config)
        assert not result and log.read_text() == calls and "미리보기가 바뀌었습니다" in output
        config.write_text(json.dumps({"mcpServers": {"alpha": actual["alpha"]}}))
        declaration = mcp_registry.read_text()
        before = record.read_bytes()
        def change_command(prompt):
            if "적용할까요" in prompt:
                mcp_registry.write_text(declaration.replace("beta-server", "changed-server"))
        result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["", "", "y"], change_command)
        assert not result and log.read_text() == calls and record.read_bytes() == before
        assert "reviewed MCP selection" in output and "changed-server" not in output
        mcp_registry.write_text(declaration)

        print("scenario: an added MCP declaration during selection requires a new selection")
        def add_server(prompt):
            if "beta 포함?" in prompt:
                gamma = "[[servers]]" + declaration.split("[[servers]]")[1].replace('id = "alpha"', 'id = "gamma"')
                mcp_registry.write_text(declaration + gamma)
        result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["", "", ""], add_server)
        assert not result and log.read_text() == calls and record.read_bytes() == before
        assert "reviewed MCP selection" in output
        mcp_registry.write_text(declaration)

        print("scenario: a concurrent exclusion cannot change the menu's server selections")
        edited = json.loads(before)
        edited["hosts"]["claude"]["servers"].pop("alpha")
        edited["hosts"]["claude"]["excluded"] = ["alpha"]
        def change_exclusion(prompt):
            if "beta 포함?" in prompt:
                record.write_text(json.dumps(edited))
        result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["", "", ""], change_exclusion)
        assert not result and log.read_text() == calls and json.loads(record.read_text()) == edited
        assert "reviewed MCP selection" in output
        record.write_bytes(before)

        print("scenario: MCP CLI binds the actual apply to the reviewed command")
        real_command = install_extras._command
        def changed_before_apply(script, arguments, env, snapshot=None):
            if script == "mcp_servers.py" and "--apply" in arguments:
                mcp_registry.write_text(declaration.replace("beta-server", "changed-server"))
            return real_command(script, arguments, env, snapshot)
        with patch.object(install_extras, "_command", side_effect=changed_before_apply):
            result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["", "", "y"])
        assert not result and log.read_text() == calls and record.read_bytes() == before
        assert "reviewed MCP selection" in output and "changed-server" not in output
        mcp_registry.write_text(declaration)
        with patch.dict(os.environ, {"STUB_FAIL": "1"}):
            result, output, _ = invoke({"mcp"}, {"claude"}, home, state, ["", "", "y"])
        assert not result and "host-secret-canary" not in output

        print("scenario: skill choices and directory preview do not download before approval")
        dest = home / ".agents/skills"
        cache = state / "dotagents/external-skills"
        result, output, prompts = invoke({"skills"}, {"gemini"}, home, state, ["1", "b", "0"])
        assert result and "sample" in output and "second" not in output and "owned" not in output
        result, output, _ = invoke({"skills"}, {"codex"}, home, state, ["1", "1", "", "", ""])
        assert result and not dest.exists() and not cache.exists()
        result, output, _ = invoke({"skills"}, {"codex"}, home, state, ["1", "1", "", "", "y", ""])
        assert result and "preview only: no fetch or writes" in output
        assert not dest.exists() and not cache.exists()
        with patch("builtins.input", side_effect=["1", "1", "", "", "y", EOFError]), contextlib.redirect_stdout(io.StringIO()):
            assert run_extras({"skills"}, {"codex"}, home, state)
        assert not dest.exists() and not cache.exists()

        print("scenario: external CLI binds the fixed source to the actual apply")
        locked = lock.read_text()
        def changed_pin_before_apply(script, arguments, env, snapshot=None):
            if script == "external_skills.py" and "--apply" in arguments:
                lock.write_text(locked.replace(revision, "0" * 40))
            return real_command(script, arguments, env, snapshot)
        with patch.object(install_extras, "_command", side_effect=changed_pin_before_apply):
            result, output, _ = invoke({"skills"}, {"codex"}, home, state, ["1", "1", "", "", "y", "y"])
        assert not result and "reviewed external skill plan changed" in output
        assert "review-snapshot:" not in output and not dest.exists() and not cache.exists()
        lock.write_text(locked)

        print("scenario: explicit skill consent installs only selected skill and respects custom paths")
        custom_dest, custom_cache = home / "custom-skills", home / "custom-state"
        custom_dest.mkdir()
        custom_cache.mkdir()
        result, output, _ = invoke({"skills"}, {"codex"}, home, state,
                                  ["1", "2", str(custom_dest), str(custom_cache), "y"])
        assert result and (custom_dest / "second/SKILL.md").is_file() and "review-snapshot:" not in output
        assert not (custom_dest / "sample").exists() and not cache.exists()
        receipts = [json.loads(item.read_text()) for item in (custom_cache / "installs").iterdir()]
        assert len(receipts) == 1 and receipts[0]["host"] == "codex" and receipts[0]["revision"] == revision
        result, output, _ = invoke({"skills"}, {"codex"}, home, state, ["1", "1", "", "", "y", "y"])
        assert result and (dest / "sample/SKILL.md").is_file() and not (dest / "second").exists()
        assert (cache / "installs").is_dir()

        print("scenario: existing skill conflict and an aliased parent are preserved")
        (dest / "second").mkdir()
        (dest / "second/SKILL.md").write_text("user skill")
        result, output, _ = invoke({"skills"}, {"codex"}, home, state, ["1", "2", "", "", ""])
        assert not result and "unmanaged target exists; preserved" in output
        assert (dest / "second/SKILL.md").read_text() == "user skill"
        linked = home / "linked"
        linked.symlink_to(custom_dest)
        result, output, _ = invoke({"skills"}, {"codex"}, home, state, ["1", "1", str(linked)])
        assert not result and "symlink path component refused" in output

        print("scenario: EOF cancels before changes, older Python can still complete base install")
        with patch("builtins.input", side_effect=EOFError), contextlib.redirect_stdout(io.StringIO()):
            assert run_extras({"mcp", "skills"}, {"claude", "codex"}, home, state)
        with patch.object(sys, "version_info", (3, 10)), contextlib.redirect_stdout(io.StringIO()) as output:
            assert run_extras(set(), {"codex"}, home, state)
            assert not run_extras({"skills"}, {"codex"}, home, state)
            assert "Python 3.11" in output.getvalue()
