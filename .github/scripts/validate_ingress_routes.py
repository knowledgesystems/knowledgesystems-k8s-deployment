#!/usr/bin/env python3
"""Require Traefik IngressRoutes instead of Kubernetes Ingresses in cbioportal-prod.

Traefik is the cluster's ingress controller; nginx-class Ingresses are only kept
for backwards compatibility. Every Ingress still in the manifests is listed in
the allowlist, so a PR that adds a new one fails, and an entry must be removed
when its Ingress is migrated to an IngressRoute.

Each Ingress is keyed as "<path relative to the cluster dir>::<metadata.name>".
The check is offline: it reads only the manifests in this repository.

usage: validate_ingress_routes.py [--print-current]
  --print-current  print the keys of every Ingress found, to seed the allowlist
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
CLUSTER_DIR = Path("argocd/aws/203403084713/clusters/cbioportal-prod")
ALLOWLIST = ROOT / ".github/ingress-allowlist.txt"
KIND_LINE = re.compile(r"^kind:\s*Ingress\s*$", re.MULTILINE)
NAME_LINE = re.compile(r"^  name:\s*['\"]?([^'\"\s#]+)", re.MULTILINE)


def ingress_keys(path: Path) -> list[str]:
    rel = path.relative_to(ROOT / CLUSTER_DIR).as_posix()
    text = path.read_text(encoding="utf-8")
    if not KIND_LINE.search(text):
        return []
    try:
        docs = list(yaml.safe_load_all(text))
    except yaml.YAMLError:
        # Templated or otherwise unparseable YAML: fall back to a line scan so an
        # Ingress can't slip through by breaking the parser.
        keys = []
        for doc in re.split(r"^---\s*$", text, flags=re.MULTILINE):
            if KIND_LINE.search(doc):
                name = NAME_LINE.search(doc)
                keys.append(f"{rel}::{name.group(1) if name else '?'}")
        return keys
    return [
        f"{rel}::{(doc.get('metadata') or {}).get('name', '?')}"
        for doc in docs
        if isinstance(doc, dict) and doc.get("kind") == "Ingress"
    ]


def current_keys() -> set[str]:
    keys: set[str] = set()
    for path in sorted((ROOT / CLUSTER_DIR).rglob("*")):
        if path.suffix in {".yaml", ".yml"} and path.is_file():
            keys.update(ingress_keys(path))
    return keys


def allowed_keys() -> set[str]:
    lines = ALLOWLIST.read_text(encoding="utf-8").splitlines()
    return {s for s in (line.split("#", 1)[0].strip() for line in lines) if s}


def main(argv: list[str]) -> int:
    found = current_keys()
    if "--print-current" in argv[1:]:
        print("\n".join(sorted(found)))
        return 0

    allowed = allowed_keys()
    new = sorted(found - allowed)
    stale = sorted(allowed - found)

    for key in new:
        path, name = key.split("::", 1)
        print(
            f"::error file={CLUSTER_DIR / path}::Ingress '{name}' is new. Use a Traefik "
            "IngressRoute (plus a cert-manager Certificate) instead; see "
            "apps/cbioportal-go/cbioportal-java-reference.yaml for an example."
        )
    for key in stale:
        print(
            f"::error file={ALLOWLIST.relative_to(ROOT)}::'{key}' no longer exists. "
            "Remove it from the allowlist."
        )

    if new or stale:
        return 1
    print(f"OK: no new Ingresses ({len(found)} existing ones allowlisted).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
