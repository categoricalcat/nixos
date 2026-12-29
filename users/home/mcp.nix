# Shared Firecrawl MCP registration for the managed agent clients.
{
  pkgs,
  lib,
  config,
  osConfig,
  ...
}:
let
  inherit (import ../../modules/addresses.nix) hosts;
  hostName = if osConfig != null then osConfig.networking.hostName else "";
  onYifuwuqi = hostName == "yifuwuqi";
  onYitaishi = hostName == "yitaishi" && config.home.username == "yi";
  firecrawl = hosts.yifuwuqi;
in
{
  config = lib.mkIf (onYifuwuqi || onYitaishi) {
    programs = {
      mcp = {
        enable = true;
        servers.firecrawl =
          if onYifuwuqi then
            {
              command = lib.getExe (pkgs.callPackage ../../packages/firecrawl-mcp { });
              env = {
                FIRECRAWL_API_URL = "http://localhost:${toString firecrawl.services.firecrawl.port}";
                FIRECRAWL_QUEUE_DB = firecrawl.services.postgresql.databases.firecrawl-mcp;
                FIRECRAWL_QUEUE_RUNTIME_ROLE = firecrawl.services.postgresql.databases.firecrawl-mcp;
                FIRECRAWL_QUEUE_SOCKET = firecrawl.services.postgresql.socketDir;
                SEARXNG_URL = "http://localhost:${toString firecrawl.services.searxng.port}";
              };
            }
          else
            {
              url = "http://${firecrawl.network.tailscale.ipv4.host}:${toString firecrawl.services.firecrawl-mcp.port}/mcp";
            };
      };

      antigravity-cli = {
        enable = true;
        package = null;
        enableMcpIntegration = true;
      };

      # Enabled on every host by the RTK home module.
      claude-code.enableMcpIntegration = true;
      codex.enableMcpIntegration = true;
    };

    # Cursor reads ~/.cursor/mcp.json; Home Manager generates the shared file.
    home.file.".cursor/mcp.json".source = config.xdg.configFile."mcp/mcp.json".source;
  };
}
