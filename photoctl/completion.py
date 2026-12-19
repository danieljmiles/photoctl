"""Shell completion for zsh, bash, and fish, read off the real parser.

Everything here comes from `build_parser()`, so a new command or flag
completes without a second list to keep in step.
"""

from __future__ import annotations

import argparse
import shlex
from collections.abc import Callable

#: The three names the installer links.
NAMES = ("photoctl", "pctl", "photos")

type Word = tuple[str, str]


def _subcommands(parser: argparse.ArgumentParser) -> argparse._SubParsersAction | None:
    return next((item for item in parser._actions if isinstance(item, argparse._SubParsersAction)), None)


def _words(parser: argparse.ArgumentParser) -> list[Word]:
    """What can follow this command: its actions, its fixed choices, its long flags."""

    words: list[Word] = []
    nested = _subcommands(parser)
    if nested is not None:
        words += [(item.dest, item.help or "") for item in nested._choices_actions]
    for action in parser._actions:
        if action is nested or action.help == argparse.SUPPRESS:
            continue
        if action.option_strings:
            flag = next((name for name in action.option_strings if name.startswith("--")), None)
            if flag:
                words.append((flag, (action.help or "").replace("%%", "%")))
        elif action.choices:
            words += [(str(choice), "") for choice in action.choices]
    return words


def table(parser: argparse.ArgumentParser) -> dict[str, list[Word]]:
    """`""`, `recent`, `mcp`, `mcp install`: each with the words that can follow."""

    found: dict[str, list[Word]] = {}

    def visit(current: argparse.ArgumentParser, path: str) -> None:
        found[path] = _words(current)
        nested = _subcommands(current)
        if nested is None:
            return
        for item in nested._choices_actions:
            visit(nested.choices[item.dest], f"{path} {item.dest}".strip())

    visit(parser, "")
    return found


def _zsh(commands: dict[str, list[Word]]) -> str:
    def items(words: list[Word]) -> str:
        return " ".join(shlex.quote(f"{word}:{text}" if text else word) for word, text in words)

    cases = "\n".join(
        f"    {shlex.quote(path)}) items=({items(words)}) ;;" for path, words in commands.items() if path
    )
    return f"""\
#compdef {" ".join(NAMES)}
_photoctl() {{
  local -a items flags
  local key="${{words[2]}}"
  if (( CURRENT == 2 )); then
    items=({items(commands[""])})
    _describe command items
    return
  fi
  [[ "$key" == mcp ]] && (( CURRENT > 3 )) && key="mcp ${{words[3]}}"
  case "$key" in
{cases}
  esac
  flags=("${{(@M)items:#-*}}")
  items=("${{(@)items:#-*}}")
  if [[ "$PREFIX" == -* ]]; then
    _describe -o option flags
  elif (( CURRENT == 3 && $#items )); then
    _describe argument items
  else
    _files
  fi
}}
compdef _photoctl {" ".join(NAMES)}"""


def _bash(commands: dict[str, list[Word]]) -> str:
    def items(words: list[Word]) -> str:
        return shlex.quote(" ".join(word for word, _ in words))

    cases = "\n".join(f"    {shlex.quote(path)}) words={items(words)} ;;" for path, words in commands.items() if path)
    return f"""\
_photoctl() {{
  local key="${{COMP_WORDS[1]}}" words=""
  if [ "$COMP_CWORD" -eq 1 ]; then
    key=""
    words={items(commands[""])}
  elif [ "$key" = mcp ] && [ "$COMP_CWORD" -gt 2 ]; then
    key="mcp ${{COMP_WORDS[2]}}"
  fi
  case "$key" in
{cases}
  esac
  COMPREPLY=( $(compgen -W "$words" -- "${{COMP_WORDS[COMP_CWORD]}}") )
}}
complete -o default -F _photoctl {" ".join(NAMES)}"""


def _fish(commands: dict[str, list[Word]]) -> str:
    lines: list[str] = []

    def add(condition: str, words: list[Word]) -> None:
        for word, text in words:
            value = f"-l {word[2:]}" if word.startswith("--") else f"-a {shlex.quote(word)}"
            note = f" -d {_fish_quote(text)}" if text else ""
            # Fish registers completions per command name, so each alias needs its own line.
            lines.extend(f"complete -c {name} -n {shlex.quote(condition)} {value}{note}" for name in NAMES)

    actions = " ".join(path.split()[1] for path in commands if path.startswith("mcp "))
    for path, words in commands.items():
        if not path:
            add("__fish_use_subcommand", words)
        elif path == "mcp":
            add(f"__fish_seen_subcommand_from mcp; and not __fish_seen_subcommand_from {actions}", words)
        else:
            add("; and ".join(f"__fish_seen_subcommand_from {word}" for word in path.split()), words)
    return "\n".join(lines)


def _fish_quote(text: str) -> str:
    return "'" + text.replace("\\", "\\\\").replace("'", "\\'") + "'"


RENDERERS: dict[str, Callable[[dict[str, list[Word]]], str]] = {"zsh": _zsh, "bash": _bash, "fish": _fish}


def render(shell: str, parser: argparse.ArgumentParser) -> str:
    """The script to source, or to save in the shell's completion folder."""

    return RENDERERS[shell](table(parser))
