#!/usr/bin/env python3
"""Preview or launch a Codex session with exact-model overrides."""
import sys

if sys.version_info < (3, 11):
    sys.exit("error: codex-model requires Python 3.11 or newer (stdlib tomllib)")

import argparse
import json
import os
from pathlib import Path
import re
import tomllib

CONFIG = Path(__file__).resolve().parents[2] / "agents/adapters/codex/models.toml"
MODEL_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*(?:[/:][A-Za-z0-9][A-Za-z0-9_.-]*)*")
BASE_EFFORTS = ("low", "medium", "high", "xhigh", "max")
ULTRA_EFFORTS = (*BASE_EFFORTS, "ultra")
# Match exact IDs from the adapter and evaluation fixtures. A provider alias
# or a future release may have different capabilities even within a family.
MODEL_EFFORTS = {
    "gpt-5.6-luna": BASE_EFFORTS,
    "gpt-5.6-terra": ULTRA_EFFORTS,
    "gpt-5.6-sol": ULTRA_EFFORTS,
    "gpt-6.1-sol": ULTRA_EFFORTS,
    "gpt-6.2-sol": ULTRA_EFFORTS,
    "gpt-6.2-astra": ULTRA_EFFORTS,
    "gpt-6.3-astra": (*ULTRA_EFFORTS, "persistent"),
}
EFFORTS = ("none", *ULTRA_EFFORTS, "persistent")


def load_models():
    with CONFIG.open("rb") as source:
        data = tomllib.load(source)
    if data.keys() != {"models"} or not isinstance(data["models"], dict):
        raise ValueError("expected only a models table")
    for model, options in data["models"].items():
        if not MODEL_ID.fullmatch(model) or not isinstance(options, dict):
            raise ValueError("expected a table per model ID")
        if options.keys() - {"effort", "guidance"}:
            raise ValueError(f"{model}: only effort and guidance are supported")
        guidance = options.get("guidance", "")
        if not isinstance(guidance, str) or "\0" in guidance:
            raise ValueError(f"{model}: expected guidance text without NUL")
    return data["models"]


def validate_effort(model, options):
    allowed = MODEL_EFFORTS.get(model, EFFORTS)
    if "effort" in options and options["effort"] not in allowed:
        raise ValueError(f"{model}: invalid effort (choose from {', '.join(allowed)})")


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--model", help="exact model ID (default: inherit Codex settings)")
    parser.add_argument("--prompt", help="initial user request, omitted from the preview")
    parser.add_argument("--run", action="store_true", help="start Codex instead of previewing")
    parser.add_argument("--check", action="store_true", help="validate all profiles offline without printing guidance")
    args = parser.parse_args()
    if args.check and (args.run or args.model is not None or args.prompt is not None):
        parser.error("--check cannot be combined with --run, --model or --prompt")
    if args.model is not None and not MODEL_ID.fullmatch(args.model):
        parser.error("invalid model ID")
    if args.prompt is not None and not args.prompt.strip():
        parser.error("expected a nonempty prompt")
    try:
        models = load_models()
        if args.check:
            for model, options in models.items():
                validate_effort(model, options)
            print(json.dumps({"checked": len(models)}))
            return
        options = models.get(args.model, {})
        validate_effort(args.model, options)
    except (ValueError, OSError) as exc:
        parser.error(f"{CONFIG.name}: {exc}")

    effort = options.get("effort")
    guidance = options.get("guidance", "").strip()
    if not args.run:
        print(json.dumps(dict(model=args.model, effort=effort, guidance=guidance), ensure_ascii=False))
        return

    argv = ["codex"]
    if args.model:
        argv.extend(["--model", args.model])
    if effort:
        argv.extend(["-c", f'model_reasoning_effort="{effort}"'])
    if guidance and not args.prompt:
        parser.error("this model has guidance; supply --prompt with a user request")
    if args.prompt:
        # Keep initial text positional even when it starts with a flag or subcommand.
        argv.extend(["--", f"{guidance}\n\n{args.prompt}" if guidance else args.prompt])
    try:
        os.execvp("codex", argv)
    except OSError as exc:
        parser.error(f"cannot start codex: {exc}")


if __name__ == "__main__":
    main()
