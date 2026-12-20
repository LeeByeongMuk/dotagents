#!/usr/bin/env python3
"""Declared global MCP servers, applied through the host CLI. Preview unless --apply."""
import sys

if sys.version_info < (3, 11):
    sys.exit("error: mcp-servers requires Python 3.11 or newer (stdlib tomllib)")

import argparse
import contextlib
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import stat
import subprocess
import tomllib
from types import SimpleNamespace

# The registry helpers live beside this file. Importing them must not leave
# bytecode in a checkout that live installs link to.
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from external_skills import ID, keyed, mutation_lock, require, write_record

ROOT = Path(__file__).resolve().parents[2]
HOSTS = ("claude",)
HOST_TIMEOUT = 120  # seconds; a host command that hangs must not hold the lock for good
ENV_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\Z")
PRINTABLE_NAME = re.compile(r"[A-Za-z0-9_.-]{1,64}\Z")
SERVER_FIELDS = {"id", "hosts", "source", "license", "command", "args", "env"}
PENDING = {
    "add": "declared but missing from the host config",
    "update": "the applied definition differs from the declaration",
    "record": "already matches the declaration; it becomes managed and only the apply record changes",
    "remove": "no longer declared but still applied",
    "forget": "no longer declared and already absent; only the apply record changes",
    "release": "no longer declared and changed since it was applied; kept on the host and no longer managed",
    "exclude": "kept out of this machine's sync by choice; only the apply record changes",
    "include": "no longer excluded on this machine; only the apply record changes",
    "cancel": "no longer declared; cancel the unfinished inclusion without changing the host",
}
REMOVAL = {
    "remove": "recorded and unchanged since",
    "forget": "already absent; only the apply record changes",
    "release": "changed since it was recorded; kept on the host and no longer managed",
    "include": "the exclusion ends with the apply record; the host is not changed",
    "cancel": "cancel the unfinished inclusion without changing the host",
}
# An excluded server is let go of rather than removed, whatever state it is in.
EXCLUDED = {
    "release": "excluded on this machine; kept on the host and no longer managed",
    "forget": "excluded on this machine and already absent; only the apply record changes",
}
RECORD_ONLY = ("record", "forget", "release", "exclude", "include", "cancel")
CONFLICT = {
    "foreign": "a server with this name has a different definition and no apply record",
    "modified": "it was changed after dotagents applied it",
}


class Terminated(BaseException):
    """SIGTERM or SIGHUP. Not an Exception: helpers that take any OSError for a
    missing file (os.path.exists and the like) would swallow the request."""


class Stop:
    """A stop request ends the run, but never in the middle of one server."""
    deferred = False
    requested = False


def on_stop(*_):
    Stop.requested = True
    if not Stop.deferred:
        raise Terminated("terminated")
    # Otherwise the host command in flight is finished and recorded first.


@contextlib.contextmanager
def one_server():
    if Stop.requested:
        raise Terminated("terminated")  # the request could not interrupt the code it arrived in
    Stop.deferred = True
    try:
        yield
    finally:
        Stop.deferred = False
    if Stop.requested:
        raise Terminated("terminated")


def plain(value):
    return not any(ord(char) < 32 or ord(char) == 127 for char in value)


def strings(value, valid):
    return isinstance(value, list) and all(isinstance(item, str) and valid(item) for item in value)


def required_text(value):
    return isinstance(value, str) and bool(value) and value == value.strip() and plain(value)


def declared(path):
    require(path.is_file() and not path.is_symlink(), "MCP registry is missing or linked: " + str(path))
    with path.open("rb") as stream:
        data = tomllib.load(stream)
    require(type(data.get("schema_version")) is int and data["schema_version"] == 1
            and set(data) <= {"schema_version", "servers"},
            "MCP registry must use schema_version 1 and declare only servers")
    servers = keyed(data.get("servers", []))
    for name, entry in servers.items():
        extra = sorted(set(entry) - SERVER_FIELDS)
        require(not extra, f"MCP server {name} has unsupported fields: " + ", ".join(extra))
        hosts, env = entry.get("hosts"), entry.get("env", [])
        require(strings(hosts, HOSTS.__contains__) and hosts and len(set(hosts)) == len(hosts),
                f"MCP server {name} must list supported hosts ({', '.join(HOSTS)})")
        for field in ("source", "license", "command"):
            require(required_text(entry.get(field)), f"MCP server {name} needs a {field}")
        require(re.fullmatch(r"https://\S+", entry["source"]), f"MCP server {name} source must be an HTTPS URL")
        require(strings(entry.get("args", []), plain), f"MCP server {name} args must be a list of strings")
        # Names only: a value could be a secret and has no place in the registry.
        require(strings(env, ENV_NAME.fullmatch) and len(set(env)) == len(env),
                f"MCP server {name} env must list unique environment variable names")
    return servers


def definition(entry):
    return {"command": entry["command"], "args": list(entry.get("args", [])), "env": sorted(entry.get("env", []))}


def is_definition(value):
    return (isinstance(value, dict) and set(value) == {"command", "args", "env"}
            and required_text(value["command"]) and strings(value["args"], plain)
            and strings(value["env"], ENV_NAME.fullmatch) and value["env"] == sorted(set(value["env"])))


def host_entry(server):
    # The host expands ${NAME} when it starts the server, so no value is stored.
    return {"type": "stdio", "command": server["command"], "args": server["args"],
            "env": {name: "${" + name + "}" for name in server["env"]}}


def observed(entry):
    """Reduce a host entry to the declared form; None when it holds anything else."""
    if not isinstance(entry, dict) or set(entry) - {"type", "command", "args", "env"}:
        return None
    command, args, env = entry.get("command"), entry.get("args", []), entry.get("env", {})
    if (entry.get("type", "stdio") != "stdio" or not isinstance(command, str) or not isinstance(env, dict)
            or not strings(args, lambda _: True)
            # A literal value is never a declared reference, so the entry is not ours.
            or any(value != "${" + name + "}" for name, value in env.items())):
        return None
    return {"command": command, "args": args, "env": sorted(env)}


def regular_file_exists(path, label, *, follow_symlinks=True):
    # Never mistake an inaccessible file for a missing one and forget ownership.
    try:
        mode = path.stat(follow_symlinks=follow_symlinks).st_mode
    except FileNotFoundError:
        return False
    require(stat.S_ISREG(mode), f"{label} must be a regular file: {path}")
    return True


def unique_fields(pairs):
    # A repeated key could hide a user server or silently replace an exclusion.
    result = dict(pairs)
    require(len(result) == len(pairs), "duplicate JSON field")
    return result


def valid_host_record(record):
    if not isinstance(record, dict) or not {"config", "servers"} <= set(record) <= {
            "config", "servers", "excluded", "pending_include"}:
        return False
    for key in ("excluded", "pending_include"):
        if key in record:
            names = record[key]
            if not names or not strings(names, ID.fullmatch) or len(set(names)) != len(names):
                return False
    servers = record["servers"]
    pending = set(record.get("pending_include", []))
    return (isinstance(record["config"], str) and Path(record["config"]).is_absolute()
            and isinstance(servers, dict) and (servers or "excluded" in record or "pending_include" in record)
            and pending.isdisjoint(record.get("excluded", []))
            and (not pending or not pending.issubset(servers))
            and all(ID.fullmatch(name) and is_definition(server) for name, server in servers.items()))


def load_state(path):
    if not regular_file_exists(path, "MCP apply record", follow_symlinks=False):
        return {"version": 1, "hosts": {}}
    try:
        state = json.loads(path.read_bytes(), object_pairs_hook=unique_fields)
        version = state["version"]
        valid = type(version) is int and version == 1 and set(state) == {"version", "hosts"} and state["hosts"] and all(
            host in HOSTS and valid_host_record(record) for host, record in state["hosts"].items())
    except (ValueError, KeyError, TypeError, AttributeError):
        valid = False
    require(valid, "invalid MCP apply record: " + str(path))
    return state


def host_config(home):
    """The file the Claude CLI keeps user-scope servers in, as observed on 2.1.336."""
    # Claude normalizes ".." before testing for a legacy config. A symlink
    # followed by ".." otherwise tests one directory and writes to another.
    chosen = os.environ.get("CLAUDE_CONFIG_DIR")
    base = Path(os.path.abspath(chosen or home))
    legacy = (base if chosen else base / ".claude") / ".config.json"
    # A legacy config takes over from .claude.json as soon as it exists, even empty.
    return legacy if regular_file_exists(legacy, "host config") else base / ".claude.json"


def host_servers(config):
    if not regular_file_exists(config, "host config"):
        return {}
    content = config.read_bytes()
    if not content.strip():
        return {}  # 2.1.336 starts an empty config file from its defaults
    try:
        data = json.loads(content, object_pairs_hook=unique_fields)
    except ValueError:
        raise ValueError("host config is not valid JSON: " + str(config)) from None
    servers = data.get("mcpServers", {}) if isinstance(data, dict) else None
    require(isinstance(servers, dict), "host config has no readable mcpServers object: " + str(config))
    return servers


def plan(desired, recorded, actual, excluded=frozenset()):
    """Compare declaration, apply record and host config. Only recorded servers are ours.

    `desired` already leaves out the excluded names; they are passed so that a
    recorded server this machine now excludes is let go of, never removed."""
    steps, conflicts = [], []
    for name in sorted(set(desired) | set(recorded)):
        want, ours, present = desired.get(name), recorded.get(name), name in actual
        seen = observed(actual[name]) if present else None
        if want is None:
            # No longer declared: take back what is still ours and let go of
            # what the user changed, so a retired server never blocks a sync.
            steps.append(("forget" if not present else
                          "remove" if seen == ours and name not in excluded else "release", name))
        elif not present:
            steps.append(("add", name))
        elif seen == want:
            steps.append(("keep" if ours == want else "record", name))
        elif ours is not None and seen == ours:
            steps.append(("update", name))
        else:
            conflicts.append((name, "foreign" if ours is None else "modified"))
    return steps, conflicts


def selection_snapshot(host, config, declared_servers, state, actual):
    """Bind a terminal selection to the declarations and ownership it reviewed.

    Only the comparisons the planner makes are needed for observed servers.
    Never include an unowned server's command, arguments or environment values
    in the snapshot. Unrelated settings may change without affecting the plan.
    """
    recorded = state["hosts"].get(host, {}).get("servers", {})
    comparisons = {}
    for name in set(actual) & (set(declared_servers) | set(recorded)):
        seen = observed(actual[name])
        comparisons[name] = [name in declared_servers and seen == declared_servers[name],
                             name in recorded and seen == recorded[name]]
    data = [host, str(config), declared_servers, state, comparisons]
    return hashlib.sha256(json.dumps(data, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def blocked(conflicts):
    return ("sync is blocked by " + ", ".join(name for name, _ in conflicts) + "; nothing was changed. For each one, "
            "keep this machine's server by rerunning with --exclude NAME, or take the declared one by removing "
            "yours first (claude mcp remove -s user NAME)")


def check_config(home, config):
    selected = host_config(home).resolve()
    require(selected == config, f"the Claude config changed from {config} to {selected} during this run; "
            "rerun to review the selected config")


def host_cli(home, config, verb, name, *extra):
    check_config(home, config)
    command = [os.environ.get("CLAUDE_BIN") or "claude", "mcp", verb, "-s", "user", name, *extra]
    environment = dict(os.environ)
    environment.pop("DOTAGENTS_EXPECTED_MCP_SELECTION", None)
    if os.environ.get("DOTAGENTS_HOME"):
        environment["HOME"] = str(home)  # keep the CLI on the home this command inspects
    # The host's own output is discarded: its errors can quote config content.
    # The command is printed instead so the failure can be reproduced by hand.
    try:
        status = subprocess.run(command, env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, timeout=HOST_TIMEOUT).returncode
    except subprocess.TimeoutExpired:
        raise RuntimeError(f"host command did not finish within {HOST_TIMEOUT} seconds: {shlex.join(command)}") from None
    if status != 0:
        raise RuntimeError(f"host command failed with exit status {status}; run it yourself to see why: "
                           + shlex.join(command))


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("action", choices=("list", "status", "sync", "remove"))
    parser.add_argument("--host", choices=HOSTS)
    parser.add_argument("--exclude", action="append", default=[], metavar="ID",
                        help="with sync: keep this declared server out of this machine's sync")
    parser.add_argument("--include", action="append", default=[], metavar="ID",
                        help="with sync: stop excluding this server")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true")
    mode.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    require(not args.apply or args.action in ("sync", "remove"), "--apply requires sync or remove")
    require(args.action == "sync" or not (args.exclude or args.include), "--exclude and --include require sync")
    expected_snapshot = os.environ.get("DOTAGENTS_EXPECTED_MCP_SELECTION")
    require(expected_snapshot is None or (args.action == "sync" and re.fullmatch(r"[0-9a-f]{64}", expected_snapshot)),
            "invalid expected MCP selection")
    require(all(ID.fullmatch(name) for name in args.exclude + args.include), "--exclude and --include take a server ID")
    require(not set(args.exclude) & set(args.include), "a server cannot be excluded and included in the same run")
    own_registry = ROOT / "agents/registry/mcp.toml"
    registry = Path(os.environ.get("DOTAGENTS_MCP_FILE") or own_registry)
    if args.action == "list":
        require(not args.host, "list does not take a host")
        for name, entry in declared(registry).items():
            print("\t".join((name, ",".join(entry["hosts"]), shlex.join([entry["command"], *entry.get("args", [])]),
                             ",".join(entry.get("env", [])) or "-", entry["source"])))
        return 0
    require(args.host, "choose --host (" + ", ".join(HOSTS) + ")")
    host = args.host
    home = Path(os.environ.get("DOTAGENTS_HOME") or Path.home())
    state_path = Path(os.environ.get("XDG_STATE_HOME") or home / ".local/state") / "dotagents/mcp-servers.json"
    # Doctor judges the installed checkout's declaration. Name it in the hint
    # when it is not this checkout's own, so the preview shows what was judged.
    preview = f"./tooling/scripts/mcp-servers.sh sync --host {host}"
    if os.path.realpath(registry) != os.path.realpath(own_registry):
        preview = f"DOTAGENTS_MCP_FILE={shlex.quote(str(registry))} {preview}"

    state = load_state(state_path)
    if host not in state["hosts"] and args.action != "sync":
        # Opt-in boundary: without an apply record nothing here is ours to diagnose or remove.
        print(f"skip: global MCP servers ({host}) are not applied on this machine"
              + ("" if args.action == "remove" else f"; preview with {preview}"))
        return 0
    require(not os.environ.get("CLAUDE_CODE_CUSTOM_OAUTH_URL"),
            "CLAUDE_CODE_CUSTOM_OAUTH_URL is set; the Claude CLI may then keep its config in another file, "
            "which this command does not follow")
    config = host_config(home).resolve()

    def survey():
        current = load_state(state_path)
        record = current["hosts"].get(host, {"config": str(config), "servers": {}})
        # The record already contains the resolved path selected at apply time.
        # Resolving it again could transfer ownership to a newly linked profile.
        require(record["config"] == str(config),
                f"the apply record belongs to {record['config']}, but this environment selects {config}; "
                "rerun with the same CLAUDE_CONFIG_DIR")
        # Removal owns the applied state and does not need a readable declaration.
        offered = {} if args.action == "remove" else {
            name: definition(entry) for name, entry in declared(registry).items() if host in entry["hosts"]}
        was_excluded = set(record.get("excluded", []))
        pending = set(record.get("pending_include", []))
        for name in args.exclude:
            require(name in offered, f"cannot exclude {name}: it is not declared for {host}")
        for name in args.include:
            require(name in was_excluded or name in pending,
                    f"cannot include {name}: it is not excluded on this machine")
        # An exclusion is this machine's choice to leave a declared name alone:
        # the server is not applied, adopted or removed here, whatever the host holds.
        guarded = (was_excluded | set(args.exclude)) - set(args.include)
        desired = {name: server for name, server in offered.items() if name not in guarded}
        actual = host_servers(config)
        if expected_snapshot is not None:
            require(selection_snapshot(host, config, offered, current, actual) == expected_snapshot,
                    "the reviewed MCP selection or configuration changed; reselect and preview it")
        # Older interrupted syncs can list an excluded name as still owned.
        # Including it again must use the ordinary rules for an unowned server.
        newly_included = was_excluded.intersection(args.include)
        servers = {name: server for name, server in record["servers"].items() if name not in newly_included}
        found, clashes = plan(desired, servers, actual, guarded)
        # Removal ends every exclusion together with the record it lives in.
        kept = set() if args.action == "remove" else guarded
        choices = ([("exclude", name) for name in sorted(kept - was_excluded)]
                   + [("include", name) for name in sorted(was_excluded - kept)]
                   + [("cancel", name) for name in sorted(pending - offered.keys() - servers.keys())])
        choice = SimpleNamespace(
            excluded=kept, guarded=guarded, reported=kept & set(offered),
            including=(pending | newly_included) & desired.keys(),
            # Exclusions that already stood before this run and need no step.
            standing=sorted(name for name in kept & was_excluded
                            if name in offered and name not in record["servers"]))
        steps = found + choices if args.action == "remove" else choices + found
        return current, servers, desired, actual, steps, clashes, choice

    state, servers, desired, actual, steps, conflicts, choice = survey()
    changes = [step for step in steps if step[0] != "keep"]
    reasons = REMOVAL if args.action == "remove" else PENDING

    def why(step, name):
        return EXCLUDED[step] if step in EXCLUDED and name in choice.guarded else reasons[step]

    def left_alone(name):
        return ("this machine keeps its own server under this name" if name in actual
                else "the declared server is not applied on this machine")

    def notes():
        # An excluded name is reported on its own line, not as an unmanaged server.
        unmanaged = sorted(set(actual) - set(desired) - set(servers) - choice.reported)
        if unmanaged:
            print("note: unmanaged user-scope MCP servers are left untouched: "
                  + ", ".join(name if PRINTABLE_NAME.fullmatch(name) else "<unprintable name>" for name in unmanaged))
        for other in (home / ".claude.json", home / ".claude/.claude.json", home / ".claude/.config.json"):
            if other.is_file() and not (config.exists() and other.samefile(config)):
                print(f"note: another Claude config exists at {other}; sessions that select it read their own MCP servers")

    def apply_changes():
        lock = state_path.parent / ".mcp-servers.lock"
        state_path.parent.mkdir(parents=True, exist_ok=True)

        def save(exclusions):
            # A saved exclusion relinquishes ownership in the same write.
            owned = {name: server for name, server in servers.items() if name not in exclusions}
            # Keep the whole --include selection retryable across partial adds.
            # Only verified entries in servers grant ownership for removal.
            unfinished = not choice.including.issubset(owned)
            if owned or exclusions or unfinished:
                state["hosts"][host] = {"config": str(config), "servers": owned}
                if exclusions:
                    state["hosts"][host]["excluded"] = sorted(exclusions)
                if unfinished:
                    state["hosts"][host]["pending_include"] = sorted(choice.including)
            else:
                state["hosts"].pop(host, None)
            if state["hosts"]:
                write_record(state_path, state)
            else:
                state_path.unlink(missing_ok=True)

        def expect(step, name):
            # The host config is not locked: a session or the user may have
            # changed this server since the plan was made.
            again, _ = plan({name: desired[name]} if name in desired else {},
                            {name: servers[name]} if name in servers else {}, host_servers(config), choice.guarded)
            require(again == [(step, name)], f"{name} changed on the host while this run was in progress; "
                    "it was left as it is, rerun to review it")

        unseen = f"the host CLI succeeded but {config} does not show the change; check CLAUDE_CONFIG_DIR"
        try:
            with mutation_lock(lock):
                # The preview ran without the lock. Do not silently substitute a
                # different plan, even if the new plan would be conflict-free.
                check_config(home, config)
                current, _, wanted, _, planned, clashes, _ = survey()
                require(not clashes, blocked(clashes))
                require(current == state and wanted == desired and planned == steps,
                        "the MCP plan changed while acquiring the lock; rerun to review it")
                # This machine's exclusions are recorded before any host command,
                # so a later failure does not lose the choice. Additions go next.
                # They cannot lose anything, so a CLI that writes to another
                # config file is caught before any removal.
                # Removal clears exclusions only after all host operations finish.
                order = {"exclude": 0, "include": 3 if args.action == "remove" else 0, "add": 1, "cancel": 3}
                for step, name in sorted(steps, key=lambda item: (order.get(item[0], 2), item[1])):
                    if step == "keep":
                        continue
                    with one_server():
                        if step in ("exclude", "include", "cancel"):
                            save(choice.excluded)
                            print(f"applied: {step} {name}")
                            continue
                        expect(step, name)
                        # The record is saved after every server, so a failure
                        # leaves the finished ones recorded. A replaced server
                        # stays recorded between its two host commands: if the
                        # second one fails, the next run reports it and adds it.
                        if step in ("update", "remove"):
                            host_cli(home, config, "remove", name)
                            require(name not in host_servers(config), unseen)
                        if step in ("add", "update"):
                            host_cli(home, config, "add-json", name,
                                     json.dumps(host_entry(desired[name]), separators=(",", ":")))
                            stored = host_servers(config)
                            require(name in stored, unseen)
                            require(observed(stored[name]) == desired[name],
                                    f"the host stored {name} in a form this command does not recognise; "
                                    "it was left in place and not recorded")
                        if step in ("remove", "forget", "release"):
                            del servers[name]
                        else:
                            servers[name] = desired[name]
                        save(choice.guarded)
                        print(f"applied: {step} {name}")
        except FileExistsError as error:
            if str(error.filename) != str(lock):
                raise
            raise RuntimeError(f"another mcp-servers run holds {lock}; remove it only if no run is active") from None

    if args.action == "status":
        for step, name in steps:
            if step == "keep":
                print(f"ok: global MCP server ({name})")
            else:
                print(f"pending: global MCP server ({name}): {why(step, name)}; preview with {preview}", file=sys.stderr)
        for name in choice.standing:
            print(f"excluded: global MCP server ({name}): {left_alone(name)}")
        for name, kind in conflicts:
            print(f"conflict: global MCP server ({name}): {CONFLICT[kind]}; review it before changing it", file=sys.stderr)
        notes()
        return 1 if changes or conflicts else 0

    print(f"config: {config}")
    for step, name in steps:
        print(f"ok: {name} (in sync)" if step == "keep" else f"plan: {step} {name} ({why(step, name)})")
    for name in choice.standing:
        print(f"excluded: {name} ({left_alone(name)})")
    for name, kind in conflicts:
        print(f"conflict: {name} ({CONFLICT[kind]}); preserved", file=sys.stderr)
    notes()
    # A sync applies the whole declaration, less this machine's exclusions, or
    # nothing. Only a declared name that is not excluded can conflict; a removal
    # lets go of changed servers instead of stopping.
    require(not conflicts, blocked(conflicts))
    if not changes:
        print("nothing to change")
    elif not args.apply:
        print("preview only: no host command or record changes; rerun with --apply")
    else:
        binary = os.environ.get("CLAUDE_BIN") or "claude"
        require(all(step in RECORD_ONLY for step, _ in changes) or shutil.which(binary),
                "Claude Code CLI was not found: " + binary)
        apply_changes()
    return 0


if __name__ == "__main__":
    for number in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, on_stop)
    # Diagnostics go to stderr and the plan to stdout. Keep the two in the order
    # they were written when a pipe or an agent captures them together.
    sys.stdout.reconfigure(line_buffering=True)
    try:
        sys.exit(main())
    except (ValueError, OSError, KeyError, TypeError, RuntimeError, tomllib.TOMLDecodeError, KeyboardInterrupt, Terminated) as error:
        sys.exit("error: " + (str(error) or "interrupted"))
