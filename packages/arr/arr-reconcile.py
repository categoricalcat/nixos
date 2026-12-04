"""Idempotent declarative reconciler for Prowlarr and *arr REST APIs."""

from __future__ import annotations

import copy
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable
from pathlib import Path
from typing import Any

ENABLE_FLAGS = (
    "enable",
    "enableRss",
    "enableAutomaticSearch",
    "enableInteractiveSearch",
)


def load_credentials(cred_dir: Path, names: list[str]) -> dict[str, str]:
    keys: dict[str, str] = {}
    for name in names:
        path = cred_dir / name
        if not path.is_file():
            raise RuntimeError(f"missing credential: {name}")
        raw = path.read_text(encoding="utf-8").removesuffix("\n").removesuffix("\r")
        if not raw or "\n" in raw or "\r" in raw:
            raise RuntimeError(f"invalid credential for {name}")
        keys[name] = raw
    return keys


def get_field(item: dict[str, Any], name: str, default: Any = None) -> Any:
    return next(
        (
            f.get("value", default)
            for f in item.get("fields", [])
            if f.get("name") == name
        ),
        default,
    )


def set_fields(
    item: dict[str, Any], updates: dict[str, Any], *, insert: bool = False
) -> dict[str, Any]:
    out = copy.deepcopy(item)
    by_name = {f.get("name"): f for f in out.get("fields", []) if "name" in f}
    for name, value in updates.items():
        if name in by_name:
            by_name[name]["value"] = value
        elif insert:
            out.setdefault("fields", []).append({"name": name, "value": value})
    return out


def strip_masked(item: dict[str, Any]) -> dict[str, Any]:
    out = copy.deepcopy(item)
    for field in out.get("fields", []):
        if field.get("privacy") == "apiKey" or field.get("name") == "apiKey":
            field.pop("value", None)
    return out


def prowlarr_hosts(prowlarr_url: str, prowlarr_domain: str) -> set[str]:
    parsed = urllib.parse.urlparse(prowlarr_url)
    domain = prowlarr_domain.lower()
    hosts = {domain, f"{domain}:80", f"{domain}:443", parsed.netloc.lower()}
    if parsed.port is not None:
        hosts.update({f"127.0.0.1:{parsed.port}", f"localhost:{parsed.port}"})
    return hosts


def normalize_prowlarr_url(
    raw_url: str, prowlarr_url: str, known_hosts: set[str]
) -> str | None:
    cleaned = raw_url.strip()
    parsed = urllib.parse.urlparse(cleaned)
    if parsed.netloc.lower() not in known_hosts:
        return None
    target_base = prowlarr_url.rstrip("/")
    target = urllib.parse.urlparse(target_base)
    prefix = target.path.rstrip("/")
    if (
        parsed.scheme == target.scheme
        and parsed.netloc.lower() == target.netloc.lower()
        and (not prefix or parsed.path.startswith(f"{prefix}/"))
    ):
        return cleaned
    rel = (
        parsed.path[len(prefix) :]
        if prefix and parsed.path.startswith(f"{prefix}/")
        else parsed.path
    )
    return f"{target_base}{rel or '/'}"


def root_folder_payload(
    existing: list[dict[str, Any]],
    target_path: str,
    app_name: str,
    api_ver: str,
    qps: list[dict[str, Any]],
    mps: list[dict[str, Any]],
) -> dict[str, Any] | None:
    if any(
        str(rf.get("path", "")).rstrip("/") == target_path.rstrip("/")
        for rf in existing
    ):
        return None
    if api_ver == "v3":
        return {"path": target_path}
    qp = next(
        (p for p in qps if p.get("name") in ("All-in-One", "Standard")), None
    ) or (qps[0] if qps else None)
    mp = next((p for p in mps if p.get("name") == "Standard"), None) or (
        mps[0] if mps else None
    )
    if qp is None or mp is None:
        raise RuntimeError(f"missing quality or metadata profile for {app_name}")
    return {
        "name": app_name.capitalize(),
        "path": target_path,
        "defaultQualityProfileId": qp["id"],
        "defaultMetadataProfileId": mp["id"],
        "defaultMonitorOption": "all",
        "defaultNewItemMonitorOption": "all",
        "defaultTags": [],
    }


class ServarrClient:
    def __init__(self, base_url: str, api_version: str, api_key: str) -> None:
        self.base = f"{base_url.rstrip('/')}/api/{api_version}"
        self.api_key = api_key

    def req(
        self, method: str, path: str, payload: Any = None, timeout: float = 10.0
    ) -> Any:
        url = f"{self.base}/{path.lstrip('/')}"
        data = None if payload is None else json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(
            url,
            data=data,
            method=method,
            headers={"X-Api-Key": self.api_key, "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read().decode("utf-8")
                return json.loads(raw) if raw else None
        except urllib.error.HTTPError as err:
            body = err.read().decode("utf-8", "replace")[:400]
            raise RuntimeError(f"{method} {url} -> HTTP {err.code}: {body}") from err


def upsert(
    client: Any,
    endpoint: str,
    match_fn: Callable[[dict[str, Any]], bool],
    patch_fn: Callable[[dict[str, Any], bool], dict[str, Any]],
    schema_match: str | Callable[[dict[str, Any]], bool] | None = None,
    *,
    force_put: bool = False,
) -> bool:
    items = client.req("GET", endpoint)
    cur = next((i for i in items if match_fn(i)), None)
    if cur is None:
        if schema_match is None:
            return False
        pred = (
            (lambda s: (s.get("implementation") or "").lower() == schema_match.lower())
            if isinstance(schema_match, str)
            else schema_match
        )
        schema = next(
            (
                copy.deepcopy(s)
                for s in client.req("GET", f"{endpoint}/schema")
                if pred(s)
            ),
            None,
        )
        if schema is None:
            raise RuntimeError(f"{endpoint} schema missing for {schema_match}")
        payload = patch_fn(schema, True)
        # CreateProvider runs live Test() when enabled even with forceSave=true;
        # UpdateProvider skips Test(), so create disabled then enable via PUT.
        disabled = {f: False for f in ENABLE_FLAGS if payload.get(f) is True}
        created = client.req("POST", f"{endpoint}?forceSave=true", payload | disabled)
        if disabled and isinstance(created, dict) and "id" in created:
            client.req(
                "PUT",
                f"{endpoint}/{created['id']}?forceSave=true",
                payload | {"id": created["id"]},
            )
        return True
    updated = patch_fn(copy.deepcopy(cur), False)
    drifted = strip_masked(updated) != strip_masked(cur)
    if not drifted and not force_put:
        return False
    client.req("PUT", f"{endpoint}/{cur['id']}?forceSave=true", updated)
    return drifted


def wait_ready(
    clients: dict[str, ServarrClient],
    deadline_sec: float = 180.0,
    auth_grace_sec: float = 30.0,
) -> None:
    now = time.monotonic()
    deadline, auth_grace, pending, last_err = (
        now + deadline_sec,
        now + auth_grace_sec,
        dict(clients),
        "",
    )
    while pending and time.monotonic() < deadline:
        for name in list(pending):
            try:
                pending[name].req("GET", "system/status", timeout=3.0)
                del pending[name]
            except RuntimeError as err:
                if (
                    "HTTP 401" in str(err) or "HTTP 403" in str(err)
                ) and time.monotonic() >= auth_grace:
                    raise
                last_err = str(err)
            except (urllib.error.URLError, TimeoutError, OSError) as err:
                last_err = f"{name}: {err}"
        if pending:
            time.sleep(1.0)
    if pending:
        raise RuntimeError(
            f"timed out waiting for {', '.join(sorted(pending))}: {last_err}"
        )


def reconcile_prowlarr(
    prowlarr: ServarrClient, targets: dict[str, Any], keys: dict[str, str]
) -> bool:
    ti = targets["torrentIndexer"]
    upsert(
        prowlarr,
        "indexerproxy",
        lambda p: (p.get("implementation") or "").lower() == "flaresolverr",
        lambda item, c: set_fields(
            item | ({"name": "FlareSolverr"} if c else {}),
            {"host": targets["flaresolverrUrl"]},
            insert=c,
        ),
        "FlareSolverr",
    )
    changed = False
    existing_apps = prowlarr.req("GET", "applications")
    for name, cfg in targets["apps"].items():
        dups = [
            a for a in existing_apps if (a.get("implementation") or "").lower() == name
        ]
        for extra in dups[1:]:
            print(
                f"arr-reconcile: removing duplicate Prowlarr app id={extra['id']} name={extra.get('name')} impl={extra.get('implementation')}"
            )
            prowlarr.req("DELETE", f"applications/{extra['id']}")
            changed = True
        changed |= upsert(
            prowlarr,
            "applications",
            lambda a, n=name: (a.get("implementation") or "").lower() == n,
            lambda item, c, n=name, u=cfg["url"]: set_fields(
                item
                | ({"name": n.capitalize()} if c else {})
                | {"syncLevel": "fullSync"},
                {
                    "prowlarrUrl": targets["prowlarrUrl"],
                    "baseUrl": u,
                    "apiKey": keys[n],
                },
                insert=c,
            ),
            name,
            force_put=True,
        )
    for app in prowlarr.req("GET", "applications"):
        p_url = str(get_field(app, "prowlarrUrl", ""))
        if targets["prowlarrDomain"] in p_url:
            print(
                f"arr-reconcile: warning Prowlarr app still references {targets['prowlarrDomain']}: id={app.get('id')} name={app.get('name')} impl={app.get('implementation')} prowlarrUrl={p_url}"
            )
    app_profiles = prowlarr.req("GET", "appprofile")
    app_profile = next(
        (p for p in app_profiles if p.get("name") == "Standard"),
        app_profiles[0] if app_profiles else None,
    )
    if app_profile is None:
        raise RuntimeError("missing Prowlarr app profile")
    profile_id = int(app_profile["id"])
    stale = next(
        (
            i
            for i in prowlarr.req("GET", "indexer")
            if i.get("name") == ti["name"]
            and (i.get("implementation") or "").lower() != "cardigann"
        ),
        None,
    )
    if stale is not None:
        prowlarr.req("DELETE", f"indexer/{stale['id']}")
    changed |= upsert(
        prowlarr,
        "indexer",
        lambda i: (
            (
                (i.get("implementation") or "").lower() == "cardigann"
                and (i.get("definitionName") or "").lower() == ti["definitionName"]
            )
            or i.get("name") == ti["name"]
        ),
        lambda item, _c: (
            item
            | {
                "name": ti["name"],
                "enable": True,
                "appProfileId": item.get("appProfileId") or profile_id,
            }
        ),
        lambda s: (
            (s.get("implementation") or "").lower() == "cardigann"
            and (s.get("definitionName") or "").lower() == ti["definitionName"]
        ),
    )
    return changed


def reconcile_app(
    client: ServarrClient,
    name: str,
    cfg: dict[str, Any],
    targets: dict[str, Any],
    known_hosts: set[str],
    prowlarr_key: str,
    lt_id: int | None,
) -> int:
    mutations = 0
    rf_path = "rootfolder" if cfg["apiVersion"] == "v3" else "rootFolder"
    existing_rfs = client.req("GET", rf_path)
    if not any(
        str(rf.get("path", "")).rstrip("/") == cfg["rootFolder"].rstrip("/")
        for rf in existing_rfs
    ):
        qps = client.req("GET", "qualityprofile") if cfg["apiVersion"] == "v1" else []
        mps = client.req("GET", "metadataprofile") if cfg["apiVersion"] == "v1" else []
        rf = root_folder_payload(
            existing_rfs, cfg["rootFolder"], name, cfg["apiVersion"], qps, mps
        )
        if rf is not None:
            client.req("POST", rf_path, rf)
            mutations += 1

    qb_updates = {
        k: targets["qbittorrent"][k] for k in ("host", "port", "useSsl", "urlBase")
    }
    if "categoryField" in cfg:
        qb_updates[cfg["categoryField"]] = cfg["category"]
    mutations += int(
        upsert(
            client,
            "downloadclient",
            lambda c: (c.get("implementation") or "").lower() == "qbittorrent",
            lambda item, c: set_fields(
                item | ({"name": "qBittorrent"} if c else {}) | {"enable": True},
                qb_updates,
                insert=c,
            ),
            "QBittorrent",
        )
    )

    for idx in client.req("GET", "indexer"):
        for field in idx.get("fields", []):
            if field.get("privacy") == "apiKey" or field.get("name") in (
                "apiKey",
                "baseUrl",
            ):
                continue
            val = str(field.get("value", ""))
            if targets["prowlarrDomain"] in val:
                print(
                    f"arr-reconcile: warning {name} indexer field={field.get('name')} id={idx.get('id')} name={idx.get('name')} val={val}"
                )
        raw_url = str(get_field(idx, "baseUrl", ""))
        norm = normalize_prowlarr_url(raw_url, targets["prowlarrUrl"], known_hosts)
        if norm is None:
            if targets["prowlarrDomain"] in raw_url:
                print(
                    f"arr-reconcile: warning {name} indexer unnormalized: id={idx.get('id')} name={idx.get('name')} impl={idx.get('implementation')} baseUrl={raw_url}"
                )
            elif raw_url:
                host = urllib.parse.urlparse(raw_url).netloc.lower() or raw_url
                print(
                    f"arr-reconcile: warning {name} indexer host={host} id={idx.get('id')} name={idx.get('name')} impl={idx.get('implementation')} baseUrl={raw_url} is not a known Prowlarr listener; repoint or delete the indexer"
                )
            continue
        if norm != raw_url:
            print(
                f"arr-reconcile: normalizing {name} indexer id={idx.get('id')} name={idx.get('name')} impl={idx.get('implementation')} {raw_url} -> {norm}"
            )
        upd = set_fields(
            idx | {f: True for f in ENABLE_FLAGS if f in idx},
            {"baseUrl": norm, "apiKey": prowlarr_key},
        )
        client.req("PUT", f"indexer/{idx['id']}?forceSave=true", upd)
        mutations += 1

    if name == "lidarr" and lt_id is not None:
        upsert(
            client,
            "indexer",
            lambda i: (
                (i.get("implementation") or "").lower() == "torznab"
                and str(get_field(i, "baseUrl", "")).rstrip("/").endswith(f"/{lt_id}")
            ),
            lambda item, c: set_fields(
                item
                | {"name": "LimeTorrents (Prowlarr)"}
                | dict.fromkeys(ENABLE_FLAGS, True),
                {
                    "baseUrl": f"{targets['prowlarrUrl'].rstrip('/')}/{lt_id}/",
                    "apiPath": "/api",
                    "apiKey": prowlarr_key,
                    "categories": get_field(item, "categories")
                    or [3000, 3010, 3020, 3030, 3040],
                },
                insert=c,
            ),
            "Torznab",
        )
    return mutations


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(f"usage: {argv[0]} <targets.json> <credentials-dir>", file=sys.stderr)
        return 2
    targets = json.loads(Path(argv[1]).read_text(encoding="utf-8"))
    keys = load_credentials(Path(argv[2]), ["prowlarr", *targets["apps"].keys()])
    prowlarr = ServarrClient(targets["prowlarrUrl"], "v1", keys["prowlarr"])
    apps = {
        n: ServarrClient(c["url"], c["apiVersion"], keys[n])
        for n, c in targets["apps"].items()
    }
    wait_ready({"prowlarr": prowlarr, **apps})

    lt = next(
        (
            i
            for i in prowlarr.req("GET", "indexer")
            if "limetorrents"
            in (i.get("definitionName") or i.get("name") or "").lower()
        ),
        None,
    )
    lt_id = int(lt["id"]) if lt is not None else None
    known_hosts = prowlarr_hosts(targets["prowlarrUrl"], targets["prowlarrDomain"])
    total = sum(
        reconcile_app(apps[n], n, c, targets, known_hosts, keys["prowlarr"], lt_id)
        for n, c in targets["apps"].items()
    )
    # Reconcile apps before Prowlarr so normalized *arr indexers match during sync;
    # trigger ApplicationIndexerSync async so remote tracker latency never fails switch.
    prowlarr_changed = reconcile_prowlarr(prowlarr, targets, keys)
    stale_apps = []
    for n, c in apps.items():
        idxs = c.req("GET", "indexer")
        if not any(any(bool(i.get(f)) for f in ENABLE_FLAGS) for i in idxs) or any(
            targets["prowlarrDomain"] in str(get_field(i, "baseUrl", "")) for i in idxs
        ):
            stale_apps.append(n)
    if prowlarr_changed or stale_apps:
        print(
            f"arr-reconcile: triggering ApplicationIndexerSync (prowlarr_changed={prowlarr_changed}, stale_apps={stale_apps})"
        )
        prowlarr.req(
            "POST", "command", {"name": "ApplicationIndexerSync", "forceSync": True}
        )
    print(
        f"arr-reconcile: done (prowlarr_changed={prowlarr_changed}, app_updates={total})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
