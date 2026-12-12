#!/usr/bin/env python3
"""Updates altstore-source.json with a newly built Muso.ipa release version."""

import argparse
import datetime
import json
import os
import sys


def main() -> int:
    parser = argparse.ArgumentParser(description="Update altstore-source.json for a new Muso release.")
    parser.add_argument("--source", default="altstore-source.json", help="Path to altstore-source.json")
    parser.add_argument("--version", required=True, help="Marketing version (e.g. 1.0.1)")
    parser.add_argument("--build-version", default="1", help="Build number string")
    parser.add_argument("--download-url", required=True, help="Direct HTTPS download URL to Muso.ipa")
    parser.add_argument("--ipa", help="Optional path to built Muso.ipa to auto-compute exact byte size")
    parser.add_argument("--size", type=int, default=None, help="Explicit byte size if --ipa is omitted")
    parser.add_argument("--min-os", default="26.2", help="Minimum iOS version (default: 26.2)")
    parser.add_argument("--notes", default="Bug fixes and improvements.", help="Release notes shown in AltStore/SideStore")
    parser.add_argument("--date", default=None, help="ISO-8601 UTC timestamp (defaults to now)")
    args = parser.parse_args()

    if not args.download_url.startswith("https://"):
        print("Error: --download-url must use https://", file=sys.stderr)
        return 1

    size = args.size
    if args.ipa:
        if not os.path.isfile(args.ipa):
            print(f"Error: IPA file not found: {args.ipa}", file=sys.stderr)
            return 1
        size = os.path.getsize(args.ipa)
    if size is None or size < 0:
        print("Error: Provide either --ipa or a non-negative --size", file=sys.stderr)
        return 1

    clean_version = args.version.lstrip("v")
    release_date = args.date or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    with open(args.source, "r", encoding="utf-8") as fh:
        manifest = json.load(fh)

    apps = manifest.get("apps", [])
    if not apps:
        print("Error: altstore-source.json has no entries under 'apps'", file=sys.stderr)
        return 1

    app = apps[0]
    versions = [v for v in app.get("versions", []) if v.get("version") != clean_version]
    versions.insert(0, {
        "version": clean_version,
        "buildVersion": str(args.build_version),
        "date": release_date,
        "localizedDescription": args.notes,
        "downloadURL": args.download_url,
        "size": int(size),
        "minOSVersion": args.min_os,
    })
    app["versions"] = versions

    with open(args.source, "w", encoding="utf-8") as fh:
        json.dump(manifest, fh, indent=2, ensure_ascii=False)
        fh.write("\n")

    print(f"Updated {args.source}: Muso v{clean_version} (build {args.build_version}, {size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
