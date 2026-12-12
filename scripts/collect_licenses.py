"""Gather the license files of the packages the engine packs, into <folder>/licenses (the release's licenses/ folder).

The packaged program is a PyInstaller bundle of Python and the libraries below; their licenses travel with it.
Upstream's release has the same folder, made by hand. Run after the window is published and the engine built:

    python scripts/collect_licenses.py dist/DiscDiffractStudio

Nothing is downloaded: the texts come from the installed distributions (dist-info) and from the Python installation.
"""
import importlib.metadata as md
import os
import re
import shutil
import sys

# the distributions that end up in the release (the engine, the window's runtime is .NET: its license comes from the
# runtime pack's own files when the publish copies them, else THIRD-PARTY-NOTICES.md says where it is)
PACKAGES = [
    "numpy", "scipy", "pillow", "imageio-ffmpeg", "onnxruntime", "onnxruntime-gpu", "cupy-cuda13x", "fastrlock",
    "pyinstaller", "pyinstaller-hooks-contrib", "packaging", "protobuf", "setuptools", "typing-extensions",
    "coloredlogs", "flatbuffers", "humanfriendly", "sympy", "mpmath", "nvidia-cublas-cu12", "nvidia-cudnn-cu12",
]
LICENSE = re.compile(r"(?i)^(licen[cs]e|copying|copyright|notice|authors|third.?party|unlicense)")
SKIP_DIRS = {"__pycache__", "tests", "test", "docs", "examples"}


def files_of(dist):
    """Every license-like file of the distribution (dist-info/licenses, and the top of the package folder)."""
    out = []
    try:
        base = str(dist.locate_file(""))
    except Exception:                                    # a broken metadata folder
        return out
    info = dist._path if hasattr(dist, "_path") else None    # noqa: SLF001 (dist-info folder, when it is known)
    roots = []
    if info is not None:
        roots.append(str(info))
        roots.append(str(info / "licenses"))
    for root in roots:
        if not os.path.isdir(root):
            continue
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [d for d in dirnames if d.lower() not in SKIP_DIRS]
            depth = dirpath[len(root):].count(os.sep)
            if depth > 3:
                dirnames[:] = []
                continue
            for name in filenames:
                if LICENSE.match(name) or os.sep + "licenses" + os.sep in dirpath + os.sep:
                    out.append(os.path.join(dirpath, name))
    for sub in SKIP_DIRS:
        base = base.replace(os.sep + sub + os.sep, os.sep)  # not used; kept simple
    return sorted(set(out))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    target = os.path.join(sys.argv[1], "licenses")
    os.makedirs(target, exist_ok=True)
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    for name in ("LICENSE", "THIRD-PARTY-NOTICES.md"):
        src = os.path.join(here, name)
        if os.path.exists(src):
            shutil.copyfile(src, os.path.join(target, "disc-diffraction-studio-" + name))
    python_license = os.path.join(sys.base_prefix, "LICENSE.txt")
    if os.path.exists(python_license):
        shutil.copyfile(python_license, os.path.join(target, "python-%d.%d-%s" % (
            sys.version_info[0], sys.version_info[1], os.path.basename(python_license))))
    copied = 0
    for name in PACKAGES:
        try:
            dist = md.distribution(name)
        except md.PackageNotFoundError:
            continue
        safe = re.sub(r"[^A-Za-z0-9.]+", "-", name)
        for path in files_of(dist):
            stem = os.path.basename(path)
            dest = os.path.join(target, "%s-%s-%s" % (safe, dist.version, stem))
            if os.path.exists(dest):
                continue
            try:
                shutil.copyfile(path, dest)
                copied += 1
            except OSError:
                pass
    print("licenses: %d files in %s" % (copied + 3, target))


if __name__ == "__main__":
    sys.exit(main())
