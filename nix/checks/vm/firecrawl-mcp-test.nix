{ firecrawlMcpPackage, hostConfig }:
{ lib, ... }:
let
  allAddresses = import ../../../modules/addresses.nix;
  systemdHardening = (import ../../../modules/hardening).baseline;
  host = allAddresses.hosts.yifuwuqi;
  firecrawlPort = host.services.firecrawl.port;
  mcpPort = host.services.firecrawl-mcp.port;
  searxngPort = host.services.searxng.port;
  postgresCfg = host.services.postgresql;
  firecrawlDb = postgresCfg.databases.firecrawl-mcp;
  tsHost = host.network.tailscale.ipv4.host;
  agents = lib.attrNames host.agentInstances;
  runtimeLogins = {
    workd = hostConfig.home-manager.users.workd.programs.mcp.servers.firecrawl.env.FIRECRAWL_QUEUE_USER;
  };
  stdioCommand = lib.concatStringsSep " " [
    "env"
    "FIRECRAWL_API_URL=http://127.0.0.1:${toString firecrawlPort}"
    "FIRECRAWL_QUEUE_DB=${firecrawlDb}"
    "FIRECRAWL_QUEUE_SOCKET=${postgresCfg.socketDir}"
    "SEARXNG_URL=http://127.0.0.1:${toString searxngPort}"
    "mcp-stdio-probe"
    (lib.getExe firecrawlMcpPackage)
  ];
in
{
  name = "firecrawl-mcp";

  nodes.server =
    { lib, pkgs, ... }:
    let
      noopService = {
        wantedBy = [ "multi-user.target" ];
        # Replace container readiness probes from the firecrawl module offline.
        serviceConfig = lib.mkForce {
          ExecStart = lib.getExe' pkgs.coreutils "true";
          RemainAfterExit = true;
          Type = "oneshot";
        };
      };

      upstreamStub = pkgs.writers.writePython3 "firecrawl-searx-stub" { } ''
        import http.server
        import json
        import sys
        import urllib.parse

        port = int(sys.argv[1])
        CONFIG = {
            "categories": ["general", "it"],
            "engines": [
                {
                    "categories": ["general", "it"],
                    "enabled": True,
                    "name": "duckduckgo",
                    "paging": True,
                    "shortcut": "ddg",
                    "time_range_support": True,
                }
            ],
        }


        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                parsed = urllib.parse.urlparse(self.path)
                if parsed.path == "/":
                    self._json(200, {"ok": True})
                elif parsed.path == "/config":
                    self._json(200, CONFIG)
                elif parsed.path == "/search":
                    q = urllib.parse.parse_qs(parsed.query).get("q", [""])[0]
                    self._json(
                        200,
                        {
                            "results": [
                                {
                                    "engine": "duckduckgo",
                                    "title": f"hit:{q}",
                                    "url": "https://example.org/search",
                                }
                            ]
                        },
                    )
                else:
                    self._json(404, {"error": "not found"})

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length) if length > 0 else b"{}"
                payload = json.loads(raw.decode() or "{}")
                url = payload.get("url", "https://example.org")
                if self.path == "/v2/scrape":
                    self._json(
                        200,
                        {
                            "data": {"markdown": f"# vm-scrape {url}"},
                            "success": True,
                        },
                    )
                elif self.path == "/v2/map":
                    self._json(200, {"links": [url], "success": True})
                else:
                    self._json(404, {"error": "not found"})

            def _json(self, status, body):
                data = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def log_message(self, *args):
                pass


        http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
      '';

      mcpProbe = pkgs.writers.writePython3Bin "mcp-http-probe" { } ''
        import json
        import sys
        import urllib.request

        endpoint = sys.argv[1]


        def parse_sse_or_json(content_type, raw):
            text = raw.decode()
            if "text/event-stream" not in content_type:
                return json.loads(text)
            messages = []
            for line in text.splitlines():
                if line.startswith("data:"):
                    payload = line[5:].strip()
                    if payload:
                        messages.append(json.loads(payload))
            assert messages, f"empty SSE response: {text!r}"
            return messages[-1]


        def post(body, session_id=None, expect_body=True):
            headers = {
                "Accept": "application/json, text/event-stream",
                "Content-Type": "application/json",
            }
            if session_id:
                headers["Mcp-Session-Id"] = session_id
            req = urllib.request.Request(
                endpoint,
                data=json.dumps(body).encode(),
                headers=headers,
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=15) as resp:
                sid = (
                    resp.headers.get("mcp-session-id")
                    or resp.headers.get("Mcp-Session-Id")
                    or session_id
                )
                ctype = resp.headers.get("content-type", "")
                raw = resp.read()
                if not expect_body or not raw.strip():
                    return None, sid
                return parse_sse_or_json(ctype, raw), sid


        def call_tool(session_id, req_id, name, arguments):
            return post(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "method": "tools/call",
                    "params": {"name": name, "arguments": arguments},
                },
                session_id=session_id,
            )


        init_resp, sid = post(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": "2025-06-18",
                    "capabilities": {},
                    "clientInfo": {"name": "vm-test", "version": "1"},
                },
            }
        )
        assert "result" in init_resp, init_resp
        assert sid, "missing Mcp-Session-Id header from mcp-proxy"

        post(
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            session_id=sid,
            expect_body=False,
        )

        listed, sid = post(
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            session_id=sid,
        )
        tools = listed["result"]["tools"]
        names = sorted(t["name"] for t in tools)
        assert names == ["map", "scrape", "search"], names
        for tool in tools:
            assert "async" not in tool["inputSchema"]["properties"], tool

        async_call, sid = call_tool(
            sid,
            3,
            "scrape",
            {"url": "https://example.org", "async": True},
        )
        assert async_call["result"].get("isError") is True, async_call
        async_text = async_call["result"]["content"][0]["text"]
        assert "async_requires_isolated_session" in async_text, async_text

        job_call, sid = call_tool(
            sid,
            4,
            "job",
            {
                "action": "status",
                "jobId": "00000000-0000-0000-0000-000000000000",
            },
        )
        assert job_call["result"].get("isError") is True, job_call
        job_text = job_call["result"]["content"][0]["text"]
        assert "async_requires_isolated_session" in job_text, job_text

        scraped, sid = call_tool(
            sid,
            5,
            "scrape",
            {"url": "https://example.org/vm"},
        )
        assert scraped["result"].get("isError") is not True, scraped
        scrape_text = scraped["result"]["content"][0]["text"]
        assert "vm-scrape https://example.org/vm" in scrape_text, scrape_text

        searched, sid = call_tool(sid, 6, "search", {"query": "vm-query"})
        assert searched["result"].get("isError") is not True, searched
        search_text = searched["result"]["content"][0]["text"]
        assert "hit:vm-query" in search_text, search_text
        print("PROXY_OK")
      '';

      stdioProbe = pkgs.writers.writePython3Bin "mcp-stdio-probe" { } ''
        import json
        import subprocess
        import sys
        import time

        proc = subprocess.Popen(
            [sys.argv[1]],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
        )


        def rpc(req_id, method, params=None):
            msg = {"jsonrpc": "2.0", "id": req_id, "method": method}
            if params is not None:
                msg["params"] = params
            proc.stdin.write(json.dumps(msg) + "\n")
            proc.stdin.flush()
            return json.loads(proc.stdout.readline())


        init_r = rpc(1, "initialize", {"protocolVersion": "2025-06-18"})
        assert "result" in init_r, init_r

        listed = rpc(2, "tools/list")["result"]["tools"]
        names = [t["name"] for t in listed]
        assert "job" in names, names

        sync_r = rpc(
            3,
            "tools/call",
            {
                "name": "scrape",
                "arguments": {"url": "https://example.org/stdio"},
            },
        )
        assert sync_r["result"].get("isError") is not True, sync_r
        sync_text = sync_r["result"]["content"][0]["text"]
        assert "vm-scrape https://example.org/stdio" in sync_text, sync_r

        async_r = rpc(
            4,
            "tools/call",
            {
                "name": "scrape",
                "arguments": {
                    "url": "https://example.org/stdio-async",
                    "async": True,
                },
            },
        )
        job_id = json.loads(async_r["result"]["content"][0]["text"])["jobId"]

        for step in range(25):
            st = rpc(
                100 + step,
                "tools/call",
                {
                    "name": "job",
                    "arguments": {"action": "status", "jobId": job_id},
                },
            )
            state = json.loads(st["result"]["content"][0]["text"])["state"]
            if state == "succeeded":
                break
            time.sleep(0.05)

        res = rpc(
            200,
            "tools/call",
            {
                "name": "job",
                "arguments": {"action": "result", "jobId": job_id},
            },
        )
        assert res["result"].get("isError") is not True, res
        res_text = res["result"]["content"][0]["text"]
        assert "vm-scrape https://example.org/stdio-async" in res_text, res

        proc.stdin.close()
        assert proc.wait() == 0
        print("STDIO_OK")
      '';

      # Run the probe with the deployed mounts and account, without loading
      # ingress credentials or starting the web servers.
      agentProbes = lib.genAttrs agents (
        name:
        let
          unit = hostConfig.systemd.services.${name};
        in
        {
          environment = {
            inherit (unit.environment) HOME FIRECRAWL_QUEUE_USER;
          };
          path = [ stdioProbe ];
          serviceConfig = {
            inherit (unit.serviceConfig)
              User
              Group
              WorkingDirectory
              BindPaths
              InaccessiblePaths
              UMask
              ProtectSystem
              ProtectHome
              RemoveIPC
              NoNewPrivileges
              CapabilityBoundingSet
              BindReadOnlyPaths
              ;
            Type = "oneshot";
          };
          script = ''
            test ! -r /home/visible
            test -w "$HOME"
            test "$(id -un)" = "${host.agentInstances.${name}.user}"
            test "$FIRECRAWL_QUEUE_USER" = "${
              host.services.firecrawl-mcp.interactiveLogins.${host.agentInstances.${name}.user}
            }"
            test "$(umask)" = 0077
            test -r "$HOME/.agents/skills/nixos/SKILL.md"
            for file in ${
              if host.agentInstances.${name}.app == "dsh" then
                ".dsh/cordis.patch.yml .dsh/AGENTS.md"
              else
                ".config/opencode/opencode.json .config/opencode/AGENTS.md"
            }; do
              test -r "$HOME/$file"
              test ! -w "$HOME/$file"
            done
            ${stdioCommand}
          '';
        }
      );
    in
    {
      imports = [
        ../../../modules/services/postgresql.nix
        ../../../modules/services/ai/firecrawl.nix
      ];

      # Supply the Home Manager MCP definition consumed by the firecrawl service
      # module without evaluating unrelated user GUI/editor home modules inside the VM.
      options.home-manager.users = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
      };

      config = {
        _module.args = {
          inherit allAddresses systemdHardening;
        };

        networking = {
          hostName = "yifuwuqi";
          useNetworkd = true;
          useDHCP = false;
          nftables.enable = true;
          firewall.enable = false;
          interfaces.eth1.ipv4.addresses = [
            {
              address = tsHost;
              prefixLength = 10;
            }
          ];
        };

        virtualisation = {
          memorySize = 2048;
          # Disable real OCI container pulls inside the offline VM test.
          oci-containers.containers = lib.mkForce { };
        };

        users.groups = lib.genAttrs host.agentUsers (_: { });
        users.users = lib.genAttrs host.agentUsers (name: {
          inherit (hostConfig.users.users.${name}) isNormalUser group home;
        });

        services.postgresql.enable = true;

        home-manager.users.yi.programs.mcp.servers.firecrawl = {
          command = lib.getExe firecrawlMcpPackage;
          env = {
            FIRECRAWL_API_URL = "http://127.0.0.1:${toString firecrawlPort}";
            FIRECRAWL_QUEUE_DB = firecrawlDb;
            FIRECRAWL_QUEUE_RUNTIME_ROLE = firecrawlDb;
            FIRECRAWL_QUEUE_SOCKET = postgresCfg.socketDir;
            SEARXNG_URL = "http://127.0.0.1:${toString searxngPort}";
          };
        };

        yi.services.firecrawl = {
          enable = true;
          mcp.enable = true;
        };

        systemd.services = agentProbes // {
          init-firecrawl-network = noopService;
          podman-firecrawl-redis = noopService;
          podman-firecrawl-postgres = noopService;
          podman-firecrawl-rabbitmq = noopService;
          podman-firecrawl-playwright = noopService;
          tailscaled = noopService;

          podman-firecrawl = {
            wantedBy = [ "multi-user.target" ];
            # Replace podman container ExecStart and curl probe with the local HTTP stub.
            serviceConfig = lib.mkForce {
              ExecStart = "${upstreamStub} ${toString firecrawlPort}";
              Restart = "always";
            };
          };

          searx = {
            description = "Stub SearXNG for Firecrawl MCP VM test";
            wantedBy = [ "multi-user.target" ];
            serviceConfig = {
              ExecStart = "${upstreamStub} ${toString searxngPort}";
              Restart = "always";
            };
          };
        };

        environment.systemPackages = [
          firecrawlMcpPackage
          pkgs.curl
          pkgs.postgresql_18
          mcpProbe
          stdioProbe
        ];
      };
    };

  testScript = ''
    start_all()
    server.wait_for_unit("postgresql.target")
    server.wait_for_unit("firecrawl-mcp-migrate.service")
    server.wait_for_open_port(${toString firecrawlPort})
    server.wait_for_open_port(${toString searxngPort})
    server.wait_for_unit("firecrawl-mcp.service")
    server.wait_for_unit("multi-user.target")
    server.wait_for_open_port(${toString mcpPort}, "${tsHost}")

    failed = server.succeed("systemctl --failed --no-legend").strip()
    assert failed == "", f"unexpected failed units: {failed}"

    # Verify systemd boot ordering timestamps: postgresql -> migrate -> mcp
    pg_t = int(server.succeed("systemctl show -p ActiveEnterTimestampMonotonic --value postgresql.service").strip())
    mig_exit = int(server.succeed("systemctl show -p InactiveExitTimestampMonotonic --value firecrawl-mcp-migrate.service").strip())
    mig_enter = int(server.succeed("systemctl show -p ActiveEnterTimestampMonotonic --value firecrawl-mcp-migrate.service").strip())
    mcp_start = int(server.succeed("systemctl show -p ExecMainStartTimestampMonotonic --value firecrawl-mcp.service").strip())
    assert pg_t <= mig_exit or pg_t <= mig_enter, (pg_t, mig_exit, mig_enter)
    assert mig_enter <= mcp_start, (mig_enter, mcp_start)

    # Verify confinement: Firecrawl MCP runs under dynamic firecrawl-mcp user with isolated root
    mcp_pid = server.succeed("systemctl show -p MainPID --value firecrawl-mcp.service").strip()
    assert int(mcp_pid) > 0, f"bad MainPID: {mcp_pid}"
    mcp_user = server.succeed(f"ps -o user= -p {mcp_pid}").strip()
    assert mcp_user == "${firecrawlDb}", f"expected user ${firecrawlDb}, got {mcp_user}"
    root_dir = server.succeed("systemctl show -p RootDirectory --value firecrawl-mcp.service").strip()
    assert root_dir.startswith("/run/"), f"expected confined RootDirectory, got {root_dir}"

    # Verify schema version = 2, DML-only enforcement for runtime role, and owner separation
    ver = server.succeed(
        "su -s /bin/sh postgres -c 'psql -d ${firecrawlDb} -Atc \"SELECT version FROM mcp_v1.schema_version WHERE id\"'"
    ).strip()
    assert ver == "2", f"expected schema version 2, got {ver!r}"

    server.fail(
        "su -s /bin/sh postgres -c 'psql -d ${firecrawlDb} -v ON_ERROR_STOP=1 -c \"SET ROLE \\\"${firecrawlDb}\\\"; CREATE TABLE mcp_v1.evil(id int);\"'"
    )
    server.fail(
        "su -s /bin/sh postgres -c 'psql -d ${firecrawlDb} -v ON_ERROR_STOP=1 -c \"SET ROLE \\\"${firecrawlDb}\\\"; UPDATE mcp_v1.schema_version SET version = 99;\"'"
    )

    # Unmatched local users are rejected on firecrawl-mcp database
    server.fail(
        "su -s /bin/sh nobody -c 'psql -h ${postgresCfg.socketDir} -d ${firecrawlDb} -U nobody -c \"SELECT 1\"'"
    )
    server.fail(
        "su -s /bin/sh nobody -c 'psql -h ${postgresCfg.socketDir} -d ${firecrawlDb} -U ${firecrawlDb} -c \"SELECT 1\"'"
    )

    # Test the configured role and reject impersonation for every restricted client.
    def peer_login(user: str, role: str) -> str:
        return (
            f"su -s /bin/sh {user} -c 'psql -XAt -h ${postgresCfg.socketDir} "
            f"-d ${firecrawlDb} -U {role} -c \"SELECT current_user\"' 2>&1"
        )

    runtime_logins = ${builtins.toJSON runtimeLogins}
    for user, role in runtime_logins.items():
        login = server.succeed(peer_login(user, role)).strip()
        assert login == "${firecrawlDb}", (user, login)
        for denied_role in ("yi", "${firecrawlDb}-owner", "postgres"):
            error = server.fail(peer_login(user, denied_role))
            assert "Peer authentication failed" in error, error

    # Local yi connects over peer auth and transitions into DML runtime role with isolated session_user
    roles = server.succeed(
        "su -s /bin/sh yi -c 'psql -h ${postgresCfg.socketDir} -d ${firecrawlDb} -U yi -XAtc \"BEGIN; SET LOCAL ROLE \\\"${firecrawlDb}\\\"; SELECT session_user || chr(58) || current_user;\"'"
    ).strip().splitlines()[-1]
    assert roles == "yi:${firecrawlDb}", f"unexpected roles output: {roles!r}"

    # Drive real HTTP /mcp requests over Tailscale-bound mcp-proxy (:24012)
    out = server.succeed("mcp-http-probe http://${tsHost}:${toString mcpPort}/mcp").strip()
    assert out == "PROXY_OK", out

    # Confirm cache persisted under firecrawl-mcp role scope (not yi)
    cached_scopes = server.succeed(
        "su -s /bin/sh postgres <<'EOF'\n"
        "psql -d ${firecrawlDb} -Atc \"SELECT count(*) FROM mcp_v1.results WHERE scope LIKE '${firecrawlDb}:%'\"\n"
        "EOF"
    ).strip()
    assert int(cached_scopes) >= 2, f"expected >=2 cached entries under ${firecrawlDb} scope, got {cached_scopes}"

    # Exercise the real stdio client, including async jobs, for each Unix identity.
    server.succeed("touch /home/visible && chmod 644 /home/visible")
    for agent in ${builtins.toJSON agents}:
        server.succeed(f"systemctl start {agent}.service")
    for account, db_login in {"yi": "", "workd": runtime_logins["workd"]}.items():
        stdio_out = server.succeed(
            f"su -s /bin/sh {account} -c 'FIRECRAWL_QUEUE_USER={db_login} ${stdioCommand}'"
        ).strip()
        assert stdio_out == "STDIO_OK", (account, stdio_out)

    yi_cached = server.succeed(
        "su -s /bin/sh postgres <<'EOF'\n"
        "psql -d ${firecrawlDb} -Atc \"SELECT count(*) FROM mcp_v1.results WHERE scope LIKE 'yi:%'\"\n"
        "EOF"
    ).strip()
    assert int(yi_cached) >= 1, f"expected yi scope entry, got {yi_cached}"

    # PostgreSQL restart recovery: restart postgresql.service and verify mcp-proxy handles new /mcp requests
    server.succeed("systemctl restart postgresql.service")
    server.wait_for_unit("postgresql.target")
    server.wait_for_unit("firecrawl-mcp.service")
    server.wait_for_open_port(${toString mcpPort}, "${tsHost}")
    out_after = server.succeed("mcp-http-probe http://${tsHost}:${toString mcpPort}/mcp").strip()
    assert out_after == "PROXY_OK", out_after
  '';
}
