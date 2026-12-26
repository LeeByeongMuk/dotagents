"""Preview a handoff, or send one authorized subtask to a new Herdr pane."""

import argparse
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys


# External workers get a bounded assignment, never the coordinator's long-running mode.
CHOICES = {
    "quick": ("sonnet", "medium", "low"),
    "standard": ("sonnet", "high", "medium"),
    "complex": ("opus", "max", "high"),
    "review": ("opus", "max", "high"),
}


def select(args, parser):
    alias, claude_effort, agy_effort = CHOICES[args.task]
    if args.agent == "claude":
        model = alias if args.model is None else args.model
        effort = args.effort or claude_effort
    else:
        model = args.model
        effort = args.effort or agy_effort
        if not model or "orchestrator" in model.lower():
            parser.error("choose a single --model from agy models")
        if effort not in ("low", "medium", "high"):
            parser.error("unsupported agy effort")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", model):
        parser.error("invalid model ID")
    return dict(agent=args.agent, model=model, effort=effort)


def herdr(*args, timeout=40):
    # A failed client may print the submitted prompt. Do not relay its command or output.
    try:
        proc = subprocess.run(["herdr", *args], stdin=subprocess.DEVNULL, capture_output=True,
                              timeout=timeout, check=True)
        result = json.loads(proc.stdout)["result"]
        if not isinstance(result, dict):
            raise ValueError
        return result
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        raise RuntimeError(f"herdr {args[0]} {args[1]} failed. Check the pane before retrying.") from None


def dispatch(plan, prompt):
    cwd = Path.cwd()
    created = herdr("pane", "split", "--current", "--direction", "right", "--no-focus",
                    "--cwd", str(cwd))["pane"]
    pane, terminal = created["pane_id"], created["terminal_id"]
    if not isinstance(pane, str) or not re.fullmatch(r"w[0-9]+:p[0-9]+", pane):
        raise RuntimeError("invalid pane ID")
    if not isinstance(terminal, str) or not terminal or created.get("agent"):
        raise RuntimeError("expected a new shell terminal")
    name = "task-" + secrets.token_hex(6)
    print(f"Herdr pane {pane}, agent {name}", file=sys.stderr, flush=True)
    if created.get("cwd") and Path(created["cwd"]).resolve() != cwd:
        raise RuntimeError("unexpected pane directory. No agent started.")

    def same_agent(info):
        return (info["pane_id"] == pane and info["terminal_id"] == terminal
                and info["name"] == name and info.get("agent") in (None, plan["agent"]))

    started = herdr("agent", "start", name, "--kind", plan["agent"], "--pane", pane, "--",
                    "--model", plan["model"], "--effort", plan["effort"])["agent"]
    if (not same_agent(started) or started["agent_status"] not in ("idle", "done")
            or started.get("interactive_ready") is False
            or (started.get("cwd") and Path(started["cwd"]).resolve() != cwd)):
        raise RuntimeError("new agent is not ready. No prompt sent.")
    # The unique alias expires with the agent. Never send input to a raw shell or reuse a pane.
    reply = herdr("agent", "prompt", name, prompt, "--wait", "--timeout", "120000",
                  timeout=130)["agent"]
    if not same_agent(reply):
        raise RuntimeError("agent changed. Verify delivery before retrying.")
    status = reply["agent_status"]
    if status == "blocked":
        raise RuntimeError("agent blocked. Inspect the approval or question in the new pane.")
    if status not in ("idle", "done"):
        raise RuntimeError("agent status unresolved. Check the pane before retrying.")
    return dict(pane=pane, name=name, status=status)


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--agent", required=True, choices=("claude", "agy"))
    parser.add_argument("--task", required=True, choices=CHOICES)
    parser.add_argument("--model", help="model ID or alias, required for agy")
    parser.add_argument("--effort", choices=("low", "medium", "high", "xhigh", "max"))
    parser.add_argument("--run", action="store_true", help="send one approved brief from stdin")
    args = parser.parse_args()
    plan = select(args, parser)
    if not args.run:
        print(json.dumps(plan))
        return
    if os.environ.get("HERDR_ENV") != "1":
        parser.error("run from inside the authorized Herdr pane")
    if not shutil.which("herdr") or not shutil.which(args.agent):
        parser.error("Herdr or the selected agent is not installed")
    if sys.stdin.isatty():
        parser.error("pipe a single authorized brief on stdin")
    # Include room for a final newline and one character proving excess input.
    brief = sys.stdin.read(8194).removesuffix("\n")
    if not brief.strip() or len(brief) > 8192 or not brief.isprintable():
        parser.error("expected one nonempty printable line of at most 8192 characters")
    prompt = "위임 범위를 지키고 재위임하지 마세요. 결과와 확인 근거를 알려 주세요. " + brief
    try:
        result = dispatch(plan, prompt)
    except (KeyError, TypeError, ValueError, OSError):
        sys.exit("Unexpected Herdr response. Check the pane before retrying.")
    except RuntimeError as error:
        sys.exit(str(error))
    print(json.dumps(result))


if __name__ == "__main__":
    main()
