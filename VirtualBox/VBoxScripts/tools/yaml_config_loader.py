#!/usr/bin/env python3
"""Load any YAML configuration and emit JSON or flattened shell variables."""

from __future__ import annotations

import argparse
import json
import os
import re
import shlex
import sys
from pathlib import Path
from typing import Any

import yaml


def fail(message: str) -> None:
    print(f"ERROR: {message}", file=sys.stderr)
    raise SystemExit(1)


def load_yaml(config_path: Path) -> Any:
    try:
        return yaml.safe_load(config_path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        fail(f"configuration file not found: {config_path}")
    except (OSError, UnicodeError) as exc:
        fail(f"cannot read configuration file {config_path}: {exc}")
    except yaml.YAMLError as exc:
        fail(f"invalid YAML in {config_path}: {exc}")


def normalize(value: Any, path: str = "root") -> Any:
    if isinstance(value, dict):
        result: dict[str, Any] = {}
        for key, child in value.items():
            if isinstance(key, (dict, list)) or key is None:
                fail(f"mapping key must be a scalar at {path}")
            normalized_key = str(key)
            if normalized_key in result:
                fail(f"duplicate mapping key after conversion at {path}: {normalized_key}")
            result[normalized_key] = normalize(child, f"{path}.{normalized_key}")
        return result
    if isinstance(value, list):
        return [normalize(child, f"{path}.{index}") for index, child in enumerate(value)]
    if value is None or isinstance(value, (str, int, float, bool)):
        return value
    if hasattr(value, "isoformat"):
        return value.isoformat()
    fail(f"unsupported YAML value type at {path}: {type(value).__name__}")


def expand_strings(value: Any) -> Any:
    if isinstance(value, dict):
        return {key: expand_strings(child) for key, child in value.items()}
    if isinstance(value, list):
        return [expand_strings(child) for child in value]
    if isinstance(value, str):
        return os.path.expanduser(os.path.expandvars(value))
    return value


def variable_component(component: str) -> str:
    result = re.sub(r"[^A-Za-z0-9_]", "_", component).upper()
    result = re.sub(r"_+", "_", result).strip("_")
    return result or "VALUE"


def scalar_text(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, bool):
        return "true" if value else "false"
    return str(value)


def flatten(value: Any, prefix: str = "") -> dict[str, str]:
    flattened: dict[str, str] = {}

    def add(name: str, item: Any) -> None:
        variable = name or "VALUE"
        if variable[0].isdigit():
            variable = f"_{variable}"
        if variable in flattened:
            fail(f"multiple YAML paths produce the variable name: {variable}")
        text = scalar_text(item)
        if "\0" in text:
            fail(f"YAML value for {variable} cannot contain a null byte")
        flattened[variable] = text

    def visit(item: Any, parts: list[str]) -> None:
        name = "_".join(parts)
        if isinstance(item, dict):
            if not item:
                add(f"{name}_COUNT" if name else "COUNT", 0)
            for key, child in item.items():
                visit(child, [*parts, variable_component(key)])
        elif isinstance(item, list):
            add(f"{name}_COUNT" if name else "COUNT", len(item))
            for index, child in enumerate(item):
                visit(child, [*parts, str(index)])
        else:
            add(name, item)

    initial = [variable_component(prefix)] if prefix else []
    visit(value, initial)
    return flattened


def emit_nul(values: dict[str, str]) -> None:
    output = bytearray()
    for key, value in values.items():
        output.extend(key.encode("utf-8"))
        output.append(0)
        output.extend(value.encode("utf-8"))
        output.append(0)
    sys.stdout.buffer.write(output)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("config", type=Path)
    parser.add_argument("--format", choices=("json", "env", "nul"), default="json")
    parser.add_argument("--prefix", default="", help="prefix flattened variable names")
    parser.add_argument(
        "--select",
        action="append",
        default=[],
        metavar="KEY",
        help="select a mapping key; repeat to descend through nested mappings",
    )
    parser.add_argument(
        "--expand-env",
        action="store_true",
        help="expand environment variables and ~ in all string values",
    )
    args = parser.parse_args()

    config = normalize(load_yaml(args.config))
    selected_path: list[str] = []
    for key in args.select:
        selected_path.append(key)
        if not isinstance(config, dict) or key not in config:
            fail(f"configuration key not found: {'.'.join(selected_path)}")
        config = config[key]
    if args.expand_env:
        config = expand_strings(config)

    if args.format == "json":
        json.dump(config, sys.stdout, indent=2)
        print()
        return

    values = flatten(config, args.prefix)
    if args.format == "nul":
        emit_nul(values)
    else:
        for key, value in values.items():
            print(f"{key}={shlex.quote(value)}")


if __name__ == "__main__":
    main()
