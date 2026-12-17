#!/usr/bin/env python3
"""Build a Lake datapack and play it in a disposable Minecraft world."""

import argparse
from collections import deque
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import subprocess
import sys
import tempfile
from zipfile import BadZipFile, ZIP_DEFLATED, ZipFile

EXAMPLES = Path(__file__).resolve().parent
CLIENT = EXAMPLES / "play-client"
DATA_PACK = "example.zip"
WORLD = "world"

PROJECTS = {
    "rsalab": ("RsaLab", "RsaLab.pack", "/function rsa_lab:keygen"),
    "linktiles": ("LinkTiles", "LinkTiles.game", "/trigger link.action set 1"),
    "chip8": ("Chip8", "Chip8.game", "/function chip8:place"),
    "nca": ("Nca", "Nca.game", "/function nca:help"),
    "spider": ("Spider", "Spider.game", "/function spider:spawn"),
    "typesetting": ("Typesetting", "Typesetting.game", "/trigger type.action set 1"),
}


def build_datapack(project, module, spec):
    target = f"+{module}:datapackZip" if module else ":datapackZip"
    subprocess.run(["lake", "build", target], cwd=project, check=True)
    outputs = json.loads(subprocess.check_output(
        ["lake", "--no-build", "--json", "query", target], cwd=project, encoding="utf-8"
    ))
    directories = [outputs] if isinstance(outputs, str) else outputs
    packs = set()
    for directory in directories:
        folder = project / directory
        entries = json.loads((folder / "manifest.json").read_text(encoding="utf-8"))
        packs.update(folder / name for name in entries if name.endswith(".zip"))
    if spec:
        packs = {pack for pack in packs if pack.stem == spec}
    if len(packs) != 1:
        found = ", ".join(sorted(pack.stem for pack in packs))
        if found:
            raise ValueError(f"Multiple datapacks built ({found}). Select one with --spec.")
        if spec:
            raise ValueError(f"Lake did not export the datapack {spec}.")
        raise ValueError("Lake did not export a datapack. Check the project's Oria specification.")
    return packs.pop()


def resource_packs(project, explicit):
    if explicit:
        return [pack.expanduser().resolve() for pack in explicit]
    candidates = [project / "resourcepack", project / "resourcepack.zip"]
    directory = project / "resourcepacks"
    if directory.is_dir():
        candidates.extend(sorted(p for p in directory.iterdir()
                                 if p.suffix.lower() == ".zip" or (p / "pack.mcmeta").is_file()))
    return [pack for pack in candidates if pack.exists()]


def install_resource(source, folder, number):
    base = f"pack-{number}"
    if source.is_dir():
        if not (source / "pack.mcmeta").is_file():
            raise ValueError(f"Resource pack has no pack.mcmeta: {source}")
        shutil.copytree(source, folder / base)
        return f"file/{base}"
    target = folder / f"{base}.zip"
    with ZipFile(source) as archive:
        files = archive.namelist()
        if "pack.mcmeta" in files:
            shutil.copyfile(source, target)
        else:
            # GitHub's source archives wrap the native pack in a project directory.
            manifests = [PurePosixPath(name) for name in files
                         if PurePosixPath(name).name == "pack.mcmeta"]
            if len(manifests) != 1:
                raise ValueError(f"Expected one pack.mcmeta in resource pack {source}")
            prefix = manifests[0].parent.as_posix() + "/"
            with ZipFile(target, "w", compression=ZIP_DEFLATED) as flattened:
                for item in archive.infolist():
                    if item.is_dir() or not item.filename.startswith(prefix):
                        continue
                    name = item.filename.removeprefix(prefix)
                    member = PurePosixPath(name)
                    if member.is_absolute() or ".." in member.parts or "\\" in name:
                        raise ValueError(f"Invalid resource path in {source}: {name}")
                    flattened.writestr(name, archive.read(item))
    return f"file/{target.name}"


def prepare(run, project, pack, resources, command, smoke):
    world = run / "saves" / WORLD / "datapacks"
    world.mkdir(parents=True)
    shutil.copyfile(pack, world / DATA_PACK)
    folder = run / "resourcepacks"
    folder.mkdir()
    selected = [install_resource(path, folder, i) for i, path in enumerate(resources, 1)]
    (run / "session.json").write_text(json.dumps({
        "title": f"Oria Play - {project.name}", "resourcePacks": selected,
        "startCommand": command, "smoke": smoke,
    }), encoding="utf-8")
    (run / "options.txt").write_text(
        "onboardAccessibility:false\ntutorialStep:none\nrenderDistance:6\n"
        "simulationDistance:5\nmaxFps:60\npauseOnLostFocus:false\n"
        f"resourcePacks:{json.dumps(selected)}\n", encoding="utf-8"
    )


def launch(run, offline, smoke):
    java_home = os.environ.get("ORIA_PLAY_JAVA_HOME") or os.environ.get("JAVA_HOME")
    if not java_home and Path("/opt/homebrew/opt/openjdk@25/bin/java").is_file():
        java_home = "/opt/homebrew/opt/openjdk@25"
    java = str(Path(java_home) / "bin" / "java") if java_home else "java"
    command = [java]
    if java_home:
        command.append(f"-Dorg.gradle.java.home={java_home}")
    command.extend(["-classpath", str(CLIENT / "gradle/wrapper/gradle-wrapper.jar"),
                    "org.gradle.wrapper.GradleWrapperMain", "--console=plain",
                    f"-PoriaPlayDir={run}"])
    if offline:
        command.append("--offline")
    command.append("runClient")
    log = run / "launcher.log"
    print(f"Starting Minecraft in {run}\nClient log: {log}", flush=True)
    with log.open("wb") as stream:
        client = subprocess.run(command, cwd=CLIENT, stdout=stream, stderr=subprocess.STDOUT)
    receipt = run / "ready"
    if client.returncode or (smoke and not receipt.is_file()):
        with log.open(errors="replace") as stream:
            sys.stderr.writelines(deque(stream, maxlen=60))
        client.check_returncode()
        raise RuntimeError("Minecraft exited before loading the world.")
    if smoke:
        print(receipt.read_text().strip(), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path, help="path to a Lake project directory or lakefile")
    parser.add_argument("--module", help="build only this Lean module's datapack ZIP facet")
    parser.add_argument("--spec", help="select one exported specification by its qualified Lean name")
    parser.add_argument("--resource-pack", type=Path, action="append",
                        help="resource ZIP or directory to load, repeatable")
    parser.add_argument("--offline", action="store_true", help="run Gradle offline using cached dependencies")
    parser.add_argument("--smoke", action="store_true", help="close after verifying that the new world is ready")
    args = parser.parse_args()

    project = args.project.expanduser().resolve()
    if project.is_file() and project.name in {"lakefile.lean", "lakefile.toml"}:
        project = project.parent
    if not any((project / name).is_file() for name in ("lakefile.lean", "lakefile.toml")):
        parser.error(f"expected a Lake project at {project}")

    module, spec, command = PROJECTS.get(project.name.casefold(), (None, None, None))
    if args.module:
        module, spec = args.module, None
    try:
        pack = build_datapack(project, module, args.spec or spec)
        resources = resource_packs(project, args.resource_pack)
        with tempfile.TemporaryDirectory(prefix="oria-play-") as temporary:
            run = Path(temporary)
            prepare(run, project, pack, resources, command, args.smoke)
            launch(run, args.offline, args.smoke)
    except KeyboardInterrupt:
        return 130
    except subprocess.CalledProcessError as error:
        return error.returncode if error.returncode > 0 else 128 - error.returncode
    except (BadZipFile, OSError, RuntimeError, ValueError) as error:
        print(f"play.py: {error}", file=sys.stderr)
        return 1
    print("Temporary world removed.", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
