"""Write the NSIS uninstall commands for exactly the files the installer ships.

installer.nsi runs this at compile time: the user picks the install folder, so
the uninstaller must never remove anything it did not put there.

    python uninstall_list.py <staged app dir> <output .nsh>
"""

from __future__ import annotations

import sys
from pathlib import Path


def uninstall_script(app_dir: Path) -> str:
    """``Delete`` each shipped file, then drop shipped folders deepest-first.
    ``RMDir`` without ``/r`` keeps any folder that still holds user files."""
    entries = sorted(app_dir.rglob("*"))
    files = [entry for entry in entries if entry.is_file()]
    if not files:
        raise ValueError(f"no files to install under {app_dir}")
    folders = sorted((entry for entry in entries if entry.is_dir()),
                     key=lambda entry: len(entry.parts), reverse=True)
    python_folders = {file.parent for file in files if file.suffix == ".py"}

    lines = [f'Delete "{_target(app_dir, file)}"' for file in files]
    for folder in folders:
        if folder in python_folders:
            # Bytecode the sidecar wrote while running.
            lines.append(f'RMDir /r "{_target(app_dir, folder)}\\__pycache__"')
        lines.append(f'RMDir "{_target(app_dir, folder)}"')
    return "\n".join(lines) + "\n"


def _target(app_dir: Path, entry: Path) -> str:
    relative = "\\".join(entry.relative_to(app_dir).parts)
    return "$INSTDIR\\" + relative.replace("$", "$$")


if __name__ == "__main__":
    source, output = Path(sys.argv[1]), Path(sys.argv[2])
    # The BOM makes makensis read the file as UTF-8.
    output.write_text(uninstall_script(source), encoding="utf-8-sig")
