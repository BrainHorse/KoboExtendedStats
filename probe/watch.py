"""Show new diagnostics on USB reconnect without copying the Kobo database."""
import argparse
from pathlib import Path
import time


def reports(directory):
    if not directory.is_dir():
        return []
    return sorted((f for pattern in ("check-*.log","trial-*.log")
                   for f in directory.glob(pattern)
                   if not f.is_symlink() and f.is_file()), key=lambda f: f.stat().st_mtime_ns)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path,
                        default=Path("/Volumes/KOBOeReader/.adds/readstats"))
    parser.add_argument("--wait", action="store_true", help="wait for a new report")
    args = parser.parse_args()
    seen = {p.name for p in reports(args.directory)} if args.wait else set()
    while True:
        try:
            files = [p for p in reports(args.directory) if p.name not in seen]
            if files:
                for path in files if args.wait else files[-1:]:
                    print(path.name)
                    with path.open("rb") as f:
                        data = f.read(65536).decode("utf-8", "replace")
                    print("".join(c for c in data if c.isprintable() or c in "\n\t"))
                return
        except OSError:
            if not args.wait:
                raise
        if not args.wait:
            raise SystemExit("No mounted reader or no reports.")
        time.sleep(2)


if __name__ == "__main__":
    main()
