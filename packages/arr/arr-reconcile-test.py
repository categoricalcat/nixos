"""Unit and invariant tests for arr-reconcile.py against evaluated targets."""

from __future__ import annotations

import contextlib
import copy
import importlib.util
import io
import json
import sys
import tempfile
from pathlib import Path
from typing import Any


def load_module(path: Path) -> Any:
    spec = importlib.util.spec_from_file_location("arr_reconcile", path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class FakeClient:
    def __init__(self, store: dict[str, list[dict[str, Any]]]) -> None:
        self.store = store
        self.writes: list[tuple[str, str, dict[str, Any] | None]] = []
        self.seq = 100

    def req(
        self, method: str, path: str, payload: Any = None, timeout: float = 10.0
    ) -> Any:
        clean = path.split("?", 1)[0]
        if method == "GET":
            return copy.deepcopy(self.store.get(clean, []))
        self.writes.append((method, clean, copy.deepcopy(payload)))
        if method == "POST":
            self.seq += 1
            item = copy.deepcopy(payload) | {"id": self.seq}
            self.store.setdefault(clean, []).append(item)
            return item
        coll, item_id = clean.split("/", 1)
        if method == "DELETE":
            self.store[coll] = [c for c in self.store[coll] if str(c["id"]) != item_id]
            return {}
        for idx, cur in enumerate(self.store[coll]):
            if str(cur["id"]) == item_id:
                masked = copy.deepcopy(payload)
                for field in masked.get("fields", []):
                    if (
                        field.get("privacy") == "apiKey"
                        or field.get("name") == "apiKey"
                    ):
                        field["value"] = "********"
                self.store[coll][idx] = masked
                return masked
        raise AssertionError(f"missing {clean}")


def run_tests(script_path: Path, targets_path: Path) -> None:
    mod = load_module(script_path)
    targets = json.loads(targets_path.read_text(encoding="utf-8"))

    with tempfile.TemporaryDirectory() as tmp:
        cdir = Path(tmp)
        for bad in (None, "", "\n", "a\nb\n", "a\rb"):
            cdir.joinpath("prowlarr").unlink(
                missing_ok=True
            ) if bad is None else cdir.joinpath("prowlarr").write_text(bad)
            try:
                mod.load_credentials(cdir, ["prowlarr"])
                raise AssertionError(f"accepted bad credential {bad!r}")
            except RuntimeError:
                pass
        cdir.joinpath("prowlarr").write_text("pkey\r\n")
        assert mod.load_credentials(cdir, ["prowlarr"]) == {"prowlarr": "pkey"}

    assert (
        mod.get_field(
            mod.set_fields({"fields": []}, {"missing": 1}, insert=False), "missing"
        )
        is None
    )
    assert (
        mod.get_field(
            mod.set_fields({"fields": []}, {"missing": 1}, insert=True), "missing"
        )
        == 1
    )
    assert mod.strip_masked({"fields": [{"name": "apiKey", "value": "secret"}]}) == {
        "fields": [{"name": "apiKey"}]
    }

    hosts = mod.prowlarr_hosts(targets["prowlarrUrl"], targets["prowlarrDomain"])
    u1 = mod.normalize_prowlarr_url(
        f"https://{targets['prowlarrDomain']}/4/", targets["prowlarrUrl"], hosts
    )
    assert u1 == f"{targets['prowlarrUrl']}/4/"
    assert (
        mod.normalize_prowlarr_url(
            f" https://{targets['prowlarrDomain']}:443/4/ ",
            targets["prowlarrUrl"],
            hosts,
        )
        == u1
    )
    assert mod.normalize_prowlarr_url(u1, targets["prowlarrUrl"], hosts) == u1
    assert (
        mod.normalize_prowlarr_url(
            "https://other.example/1/", targets["prowlarrUrl"], hosts
        )
        is None
    )

    assert (
        mod.root_folder_payload(
            [{"path": "/persist/media/movies/"}],
            "/persist/media/movies",
            "radarr",
            "v3",
            [],
            [],
        )
        is None
    )
    rf = mod.root_folder_payload(
        [],
        "/persist/media/music",
        "lidarr",
        "v1",
        [{"id": 7, "name": "All-in-One"}],
        [{"id": 3, "name": "Standard"}],
    )
    assert (
        rf is not None
        and rf["defaultQualityProfileId"] == 7
        and rf["defaultMetadataProfileId"] == 3
    )

    p_client = FakeClient(
        {
            "appprofile": [{"id": 1, "name": "Standard"}],
            "indexerproxy": [
                {
                    "id": 1,
                    "implementation": "FlareSolverr",
                    "tags": [9],
                    "fields": [{"name": "host", "value": "http://127.0.0.1:8191/"}],
                }
            ],
            "indexer": [
                {
                    "id": 9,
                    "name": targets["torrentIndexer"]["name"],
                    "implementation": "Torznab",
                    "fields": [],
                },
                {
                    "id": 2,
                    "name": "LimeTorrents",
                    "definitionName": "limetorrents",
                    "implementation": "Cardigann",
                    "fields": [],
                },
            ],
            "indexer/schema": [
                {
                    "implementation": "Cardigann",
                    "definitionName": "0daykie",
                    "appProfileId": 0,
                    "enable": True,
                    "fields": [{"name": "definitionFile", "value": "0daykie"}],
                },
                {
                    "implementation": "Cardigann",
                    "definitionName": targets["torrentIndexer"]["definitionName"],
                    "appProfileId": 0,
                    "enable": True,
                    "fields": [
                        {
                            "name": "definitionFile",
                            "value": targets["torrentIndexer"]["definitionName"],
                        },
                        {"name": "indexer", "value": 5},
                    ],
                },
            ],
            "applications": [
                {
                    "id": 1,
                    "name": "Radarr",
                    "implementation": "Radarr",
                    "syncLevel": "addOnly",
                    "fields": [
                        {"name": "prowlarrUrl", "value": "https://prowlarr.aset.love"},
                        {"name": "baseUrl", "value": "https://radarr.aset.love"},
                        {"name": "apiKey", "value": "********", "privacy": "apiKey"},
                        {"name": "syncCategories", "value": [2000]},
                    ],
                },
                {
                    "id": 2,
                    "name": "Radarr (stale)",
                    "implementation": "Radarr",
                    "syncLevel": "addOnly",
                    "fields": [
                        {"name": "prowlarrUrl", "value": "https://prowlarr.aset.love"},
                        {"name": "baseUrl", "value": "https://radarr.aset.love"},
                        {"name": "apiKey", "value": "********", "privacy": "apiKey"},
                    ],
                },
            ],
            "applications/schema": [
                {
                    "implementation": impl,
                    "fields": [
                        {"name": "prowlarrUrl", "value": ""},
                        {"name": "baseUrl", "value": ""},
                        {"name": "apiKey", "value": "", "privacy": "apiKey"},
                    ],
                }
                for impl in ("Radarr", "Sonarr", "Readarr", "Lidarr")
            ],
        }
    )
    keys = {k: f"{k}-key" for k in ("prowlarr", *targets["apps"].keys())}
    assert mod.reconcile_prowlarr(p_client, targets, keys) is True
    assert p_client.store["indexerproxy"][0]["tags"] == [9]
    ti = next(
        i
        for i in p_client.store["indexer"]
        if i["name"] == targets["torrentIndexer"]["name"]
    )
    assert ti["appProfileId"] == 1 and ti["enable"] is True
    assert (
        mod.get_field(ti, "definitionFile")
        == targets["torrentIndexer"]["definitionName"]
    )
    assert any(
        m == "POST" and p == "indexer" and pl is not None and pl["enable"] is False
        for m, p, pl in p_client.writes
    )
    app_write = next(
        i for i, (_, p, _) in enumerate(p_client.writes) if p.startswith("applications")
    )
    idx_write = next(
        i for i, (_, p, _) in enumerate(p_client.writes) if p.startswith("indexer/")
    )
    assert app_write < idx_write
    assert mod.get_field(p_client.store["applications"][0], "syncCategories") == [2000]
    assert len(p_client.store["applications"]) == len(targets["apps"])
    p_client.writes.clear()
    assert mod.reconcile_prowlarr(p_client, targets, keys) is False
    assert all(w[1].startswith("applications/") for w in p_client.writes)

    l_client = FakeClient(
        {
            "rootFolder": [],
            "qualityprofile": [{"id": 7, "name": "All-in-One"}],
            "metadataprofile": [{"id": 3, "name": "Standard"}],
            "downloadclient": [
                {
                    "id": 1,
                    "implementation": "QBittorrent",
                    "enable": False,
                    "fields": [
                        {"name": "host", "value": "old"},
                        {"name": "port", "value": 8080},
                        {"name": "useSsl", "value": True},
                        {"name": "urlBase", "value": "/x"},
                        {"name": "musicCategory", "value": ""},
                    ],
                }
            ],
            "indexer": [
                {
                    "id": 5,
                    "implementation": "Torznab",
                    "enable": False,
                    "enableRss": False,
                    "fields": [
                        {
                            "name": "baseUrl",
                            "value": f"https://{targets['prowlarrDomain']}/1/",
                        },
                        {"name": "apiKey", "value": "********"},
                    ],
                },
                {
                    "id": 7,
                    "implementation": "Torznab",
                    "enable": True,
                    "fields": [
                        {"name": "baseUrl", "value": "http://unknown.example/7"},
                        {"name": "apiKey", "value": "********"},
                    ],
                },
            ],
            "indexer/schema": [
                {
                    "implementation": "Torznab",
                    "fields": [
                        {"name": "baseUrl", "value": ""},
                        {"name": "apiPath", "value": "/api"},
                        {"name": "apiKey", "value": ""},
                        {"name": "categories", "value": []},
                    ],
                }
            ],
        }
    )
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        mutations = mod.reconcile_app(
            l_client,
            "lidarr",
            targets["apps"]["lidarr"],
            targets,
            hosts,
            keys["prowlarr"],
            2,
        )
    assert mutations == 3
    out = buf.getvalue()
    assert "normalizing" in out
    assert "is not a known Prowlarr listener" in out and "unknown.example" in out
    unknown = next(i for i in l_client.store["indexer"] if i["id"] == 7)
    assert mod.get_field(unknown, "baseUrl") == "http://unknown.example/7"
    assert (
        mod.get_field(l_client.store["downloadclient"][0], "musicCategory") == "music"
    )
    assert any("LimeTorrents" in i.get("name", "") for i in l_client.store["indexer"])
    assert any(
        m == "POST" and p == "indexer" and pl is not None and pl["enableRss"] is False
        for m, p, pl in l_client.writes
    )

    class AuthFlakyClient:
        def __init__(self, fails: int) -> None:
            self.fails = fails

        def req(
            self, method: str, path: str, payload: Any = None, timeout: float = 10.0
        ) -> Any:
            if self.fails > 0:
                self.fails -= 1
                raise RuntimeError(f"{method} {path} -> HTTP 401: Unauthorized")
            return {"version": "1"}

    mod.wait_ready(
        {"prowlarr": AuthFlakyClient(1)}, deadline_sec=5.0, auth_grace_sec=5.0
    )
    try:
        mod.wait_ready(
            {"prowlarr": AuthFlakyClient(2)}, deadline_sec=5.0, auth_grace_sec=0.0
        )
        raise AssertionError("expected HTTP 401 after auth_grace_sec")
    except RuntimeError as err:
        assert "HTTP 401" in str(err)

    print("arr-reconcile: all unit and invariant tests passed")


if __name__ == "__main__":
    run_tests(Path(sys.argv[1]), Path(sys.argv[2]))
