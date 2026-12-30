{
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  services = allAddresses.hosts.yifuwuqi.services;
  postgres = services.postgresql;
  clients = services.firecrawl-mcp;
  package = pkgs.${postgres.packageAttr};
  schema = package.psqlSchema;
  dataDir = "${postgres.dataRoot}/${schema}";
  databaseNames = builtins.attrValues postgres.databases;
  firecrawlDb = postgres.databases.firecrawl-mcp;
  firecrawlOwnerRole = "${firecrawlDb}-owner";
  nonOwnerRoleClauses = {
    superuser = false;
    createdb = false;
    createrole = false;
    "inherit" = false;
    login = true;
  };
in
{
  config = lib.mkIf config.services.postgresql.enable {
    services.postgresql = {
      inherit package;
      inherit dataDir;
      # Decouple database collations from glibc (version stays 1 across OS
      # upgrades, avoiding template1 collation mismatch on CREATE DATABASE and
      # index invalidation) while keeping UTF-8 and Unicode ctype.
      initdbArgs = [
        "--encoding=UTF8"
        "--locale=C"
        "--locale-provider=builtin"
        "--builtin-locale=C.UTF-8"
      ];
      ensureDatabases = databaseNames;
      ensureUsers =
        map (name: {
          inherit name;
          ensureDBOwnership = true;
        }) (lib.filter (name: name != firecrawlDb) databaseNames)
        ++ [
          {
            name = firecrawlDb;
            ensureDBOwnership = false;
            ensureClauses = nonOwnerRoleClauses;
          }
          {
            name = firecrawlOwnerRole;
            ensureDBOwnership = false;
            ensureClauses = nonOwnerRoleClauses;
          }
          {
            name = "yi";
            ensureDBOwnership = false;
            ensureClauses.superuser = true;
          }
        ];

      # Explicit peer mapping for firecrawl-mcp separates schema ownership
      # (firecrawl-mcp-owner) from DML-only runtime queries (firecrawl-mcp) and
      # keeps unrelated local logins off the firecrawl-mcp database. Default
      # nixpkgs peer rules remain below for the other host databases.
      authentication = ''
        local all           postgres              peer map=postgres
        local ${firecrawlDb} ${firecrawlDb}       peer map=firecrawl-mcp
        local ${firecrawlDb} ${firecrawlOwnerRole} peer map=firecrawl-mcp
        local ${firecrawlDb} yi                   peer map=firecrawl-mcp
        local ${firecrawlDb} all                  reject
      '';
      identMap = ''
        firecrawl-mcp ${firecrawlDb}        ${firecrawlDb}
        firecrawl-mcp ${firecrawlOwnerRole} ${firecrawlOwnerRole}
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (user: role: "firecrawl-mcp ${user} ${role}") (
            clients.interactiveLogins // lib.genAttrs clients.agents (_: firecrawlDb)
          )
        )}
      '';
    };

    systemd = {
      services = {
        postgresql-setup.postStart = ''
          psql -d ${lib.escapeShellArg firecrawlDb} -v ON_ERROR_STOP=1 <<'SQL'
            ALTER DATABASE "${firecrawlDb}" OWNER TO "${firecrawlOwnerRole}";
            REVOKE ALL ON SCHEMA public FROM PUBLIC;
            DO $$
            DECLARE
              r record;
            BEGIN
              IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'mcp_v1') THEN
                ALTER SCHEMA mcp_v1 OWNER TO "${firecrawlOwnerRole}";
                REVOKE ALL ON SCHEMA mcp_v1 FROM PUBLIC, "${firecrawlDb}";
                GRANT USAGE ON SCHEMA mcp_v1 TO "${firecrawlDb}";
                FOR r IN SELECT tablename FROM pg_tables WHERE schemaname = 'mcp_v1' LOOP
                  EXECUTE format('ALTER TABLE mcp_v1.%I OWNER TO "${firecrawlOwnerRole}"', r.tablename);
                  EXECUTE format('REVOKE ALL ON TABLE mcp_v1.%I FROM PUBLIC, "${firecrawlDb}"', r.tablename);
                END LOOP;
                FOR r IN SELECT sequencename FROM pg_sequences WHERE schemaname = 'mcp_v1' LOOP
                  EXECUTE format('ALTER SEQUENCE mcp_v1.%I OWNER TO "${firecrawlOwnerRole}"', r.sequencename);
                  EXECUTE format('REVOKE ALL ON SEQUENCE mcp_v1.%I FROM PUBLIC, "${firecrawlDb}"', r.sequencename);
                END LOOP;
                GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA mcp_v1 TO "${firecrawlDb}";
                IF to_regclass('mcp_v1.schema_version') IS NOT NULL THEN
                  REVOKE INSERT, UPDATE, DELETE ON mcp_v1.schema_version FROM "${firecrawlDb}";
                END IF;
                GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA mcp_v1 TO "${firecrawlDb}";
              END IF;
            END $$;
          SQL
        '';

        # Socket-only with md5 on loopback; the cgroup filter is a second layer
        # behind the missing TCP listener.
        postgresql.serviceConfig.IPAddressAllow = [ "localhost" ];
      };

      tmpfiles.rules = [
        "d ${postgres.dataRoot} 0750 postgres postgres -"
        "d ${dataDir} 0750 postgres postgres -"
      ];
    };
  };
}
