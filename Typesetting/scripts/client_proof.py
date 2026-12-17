"""Run the Java 26.3 client acceptance check using the shared play client's Loom cache."""

from argparse import ArgumentParser
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys


def cached_client(play):
    args = play / "build/loom-cache/argFiles/runClient"
    launch = play / ".gradle/loom-cache/launch.cfg"
    if not args.is_file() or not launch.is_file():
        raise SystemExit("Run examples/play.py once to populate the common play-client Loom cache.")
    entries = shlex.split(args.read_text())
    classpath = entries[entries.index("-classpath") + 1].split(os.pathsep)
    # Use the test mod in place of the launcher mod while keeping pinned dependencies.
    local = play / "build"
    dependencies = [path for path in classpath if not Path(path).is_relative_to(local)]
    client_config = launch.read_text().split("clientArgs\n", 1)[1]
    return dependencies, shlex.split(client_config)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("pack", type=Path, help="Built Typesetting data pack ZIP")
    parser.add_argument("output", type=Path, help="New directory to save client log, receipt and screenshot")
    parser.add_argument("--figures", action="store_true", help="Check illustrated wall, dialog and book layouts")
    parser.add_argument("--resource-pack", type=Path, help="Install this font ZIP (defaults to the Lake build)")
    parser.add_argument("--java-home", type=Path, default=os.environ.get("ORIA_PLAY_JAVA_HOME")
                        or os.environ.get("JAVA_HOME") or "/opt/homebrew/opt/openjdk@25")
    args = parser.parse_args()
    example = Path(__file__).resolve().parents[1]
    resource_pack = args.resource_pack or example / ".lake/build/resourcepacks/Typesetting.spaces.zip"
    if not resource_pack.is_file():
        parser.error("Build resourcePackZip or supply --resource-pack with the matching ZIP.")
    play = example.parent / "play-client"
    source = example / "integration/client"
    dependencies, launch_args = cached_client(play)
    output = args.output.resolve()
    output.mkdir()
    mod = output / "mod"
    mod.mkdir()
    classpath = os.pathsep.join([str(mod), *dependencies])
    java_bin = args.java_home / "bin"
    subprocess.run([java_bin / "javac", "-cp", classpath, "-d", mod, source / "ClientProof.java"], check=True)
    shutil.copyfile(source / "resources/fabric.mod.json", mod / "fabric.mod.json")

    world = output / "saves/world/datapacks"
    world.mkdir(parents=True)
    shutil.copyfile(args.pack, world / "example.zip")
    resources = output / "resourcepacks"
    resources.mkdir()
    shutil.copyfile(resource_pack, resources / "spacing.zip")
    (output / "options.txt").write_text(
        "onboardAccessibility:false\ntutorialStep:none\nrenderDistance:6\n"
        "simulationDistance:5\nmaxFps:60\nenableVsync:false\npauseOnLostFocus:false\nguiScale:4\n"
        'resourcePacks:["file/spacing.zip"]\n', encoding="utf-8"
    )
    shutil.copyfile(source / "proof.json", output / "proof.json")
    shutil.copyfile(example / "assets/lorem.txt", output / "lorem.txt")
    cache = play / ".gradle/loom-cache"
    window_flags = ["-XstartOnFirstThread"] if sys.platform == "darwin" else []
    command = [
        java_bin / "java", *window_flags, f"-Dtypesetting.figures={args.figures}", "-Xmx1500m", "-Dfabric.development=true",
        "-Dfabric.defaultModDistributionNamespace=official", "-Dfabric.defaultMixinRemapType=static",
        f"-Djava.library.path={cache / 'natives/26.3'}", f"-Dlog4j.configurationFile={cache / 'log4j.xml'}",
        "-classpath", classpath, "net.fabricmc.loader.impl.launch.knot.KnotClient",
        *launch_args, "--gameDir", str(output), "--version", "26.3", "--username", "OriaPlayer",
        "--accessToken", "0", "--width", "1100", "--height", "760",
    ]
    log = output / "client.log"
    with log.open("wb") as stream:
        result = subprocess.run(command, cwd=output, stdout=stream, stderr=subprocess.STDOUT, timeout=220)
    receipt = output / "receipt.json"
    if args.figures:
        shots = [output / "screenshots" / f"typesetting-figure-{view}.png"
                 for view in ("wide", "narrow", "dialog", "uniform", "book")]
        if result.returncode or not receipt.is_file() or not all(p.is_file() for p in shots):
            raise SystemExit(f"Illustration acceptance failed. See {log}")
        print(f"Illustration receipts and screenshots saved under {output}")
        return
    screenshots = [output / "screenshots" / f"typesetting-{name}.png"
                   for name in ("wall", "menu", "dialog", "english-114", "english-192",
                                "plain-editor", "lorem-114", "lorem-75", "lorem-last", "lorem-book",
                                "lorem-uniform-114", "lorem-uniform-75",
                                "lorem-shared-normal-75", "lorem-shared-forced-75",
                                "lorem-shared-normal-114", "lorem-shared-forced-114")]
    if (result.returncode or not (output / "lorem.json").is_file() or not receipt.is_file() or not (output / "font-cases.json").is_file()
            or not all(path.is_file() for path in screenshots)):
        raise SystemExit(f"Client acceptance failed. See {log}")
    print(receipt.read_text())


if __name__ == "__main__":
    main()
