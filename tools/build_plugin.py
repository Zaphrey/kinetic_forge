"""Builds the Roblox plugin into Studio's local plugins folder, with no tools beyond Python.

Turns roblox/KineticForgeMain into a .rbxmx model file (Roblox's XML format) and writes it to
%LOCALAPPDATA%/Roblox/Plugins, where Studio loads it as a local plugin. Studio reloads a local
plugin when its file changes, so rebuilding is enough to try a change.

Files map to instances like this:
- name.luau             ModuleScript
- name.server.luau      Script (Server RunContext)
- name.client.luau      Script (Client RunContext)
- name.legacy.luau      Script (Legacy RunContext)
- name.plugin.luau      Script (Plugin RunContext)
- name.local.luau       LocalScript
- name/                 Folder, or the script its init.*.luau file makes, holding the rest
Editor-only files (.d.luau type definitions, Python, anything not .luau) are left out.

Usage: python tools/build_plugin.py [output path]
"""
import os
import sys
from pathlib import Path
from xml.sax.saxutils import escape

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "roblox" / "KineticForgeMain"
FILE_NAME = "KineticForge.rbxmx"

# Suffix: (class, RunContext). RunContext values: 0 Legacy, 1 Server, 2 Client, 3 Plugin
SCRIPT_KINDS = {
    ".server.luau": ("Script", 1),
    ".client.luau": ("Script", 2),
    ".legacy.luau": ("Script", 0),
    ".plugin.luau": ("Script", 3),
    ".local.luau": ("LocalScript", None),
    ".luau": ("ModuleScript", None),
}


def script_kind(path: Path) -> tuple[str, str, int | None] | None:
    """(instance name, class, RunContext) for a script file, or None if it isn't one."""
    name = path.name
    if not name.endswith(".luau") or name.endswith(".d.luau"):
        return None

    # Longest suffix first, so .server.luau isn't taken as a plain .luau
    for suffix, (class_name, run_context) in SCRIPT_KINDS.items():
        if name.endswith(suffix):
            return name[: -len(suffix)], class_name, run_context
    return None


def cdata(text: str) -> str:
    # A CDATA section can't contain "]]>", so it's split across two sections there
    return "<![CDATA[" + text.replace("]]>", "]]]]><![CDATA[>") + "]]>"


class Builder:
    def __init__(self) -> None:
        self.referent = 0
        self.scripts = 0

    def item(self, class_name: str, name: str, source: str | None, run_context: int | None,
             children: list[str], depth: int) -> str:
        pad = "\t" * depth
        self.referent += 1
        lines = [f'{pad}<Item class="{class_name}" referent="RBX{self.referent}">', f"{pad}\t<Properties>",
                 f'{pad}\t\t<string name="Name">{escape(name)}</string>']

        if run_context is not None:
            lines.append(f'{pad}\t\t<token name="RunContext">{run_context}</token>')
        if source is not None:
            lines.append(f'{pad}\t\t<ProtectedString name="Source">{cdata(source)}</ProtectedString>')
            self.scripts += 1

        lines.append(f"{pad}\t</Properties>")
        lines.extend(children)
        lines.append(f"{pad}</Item>")
        return "\n".join(lines)

    def directory(self, path: Path, depth: int) -> str | None:
        """The instance a directory makes: the script its init file makes, or else a Folder.
        None when it holds nothing to build."""
        init = None
        for child in path.iterdir():
            kind = script_kind(child) if child.is_file() else None
            if kind and kind[0] == "init":
                init = (child, kind)

        children = []
        for child in sorted(path.iterdir(), key=lambda p: p.name.lower()):
            if init and child == init[0]:
                continue
            built = self.directory(child, depth + 1) if child.is_dir() else self.file(child, depth + 1)
            if built:
                children.append(built)

        if init:
            file, (_, class_name, run_context) = init
            return self.item(class_name, path.name, read(file), run_context, children, depth)
        if not children:
            return None
        return self.item("Folder", path.name, None, None, children, depth)

    def file(self, path: Path, depth: int) -> str | None:
        kind = script_kind(path)
        if not kind:
            return None
        name, class_name, run_context = kind
        return self.item(class_name, name, read(path), run_context, [], depth)


def read(path: Path) -> str:
    # Studio expects \n line endings
    return path.read_text(encoding="utf-8").replace("\r\n", "\n")


def plugins_folder() -> Path:
    local = os.environ.get("LOCALAPPDATA")
    if not local:
        sys.exit("LOCALAPPDATA isn't set, so Studio's plugins folder can't be found. Pass an output path instead.")
    return Path(local) / "Roblox" / "Plugins"


def main() -> None:
    output = Path(sys.argv[1]) if len(sys.argv) > 1 else plugins_folder() / FILE_NAME

    builder = Builder()
    tree = builder.directory(SOURCE, 1)
    if tree is None:
        sys.exit(f"Nothing to build in {SOURCE}")

    xml = ('<roblox xmlns:xmime="http://www.w3.org/2005/05/xmlmime" '
           'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" '
           'xsi:noNamespaceSchemaLocation="http://www.roblox.com/roblox.xsd" version="4">\n'
           f"{tree}\n</roblox>\n")

    output.parent.mkdir(parents=True, exist_ok=True)
    # Written beside the output first and then swapped in, so Studio never loads a half-written file
    temporary = output.with_suffix(output.suffix + ".tmp")
    temporary.write_text(xml, encoding="utf-8", newline="\n")
    temporary.replace(output)
    print(f"Built {builder.scripts} scripts into {output}")

    # Any other copy in the plugins folder loads too, and two copies fight over the same toolbar
    others = [p.name for p in output.parent.glob("*KineticForge*") if p != output and p.suffix in (".rbxm", ".rbxmx")]
    if others:
        print(f"Warning: other Kinetic Forge plugin files are in {output.parent} and will load as well: "
              f"{', '.join(others)}. Delete them to keep only this build.")


if __name__ == "__main__":
    main()
