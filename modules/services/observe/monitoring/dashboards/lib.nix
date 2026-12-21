let
  panels = import ./panels.nix;

  mkDashboard =
    {
      uid,
      title,
      panels ? [ ],
      templating ? [ ],
    }:
    {
      inherit uid title panels;
      schemaVersion = 39;
      tags = [ ];
      timezone = "browser";
      refresh = "10s";
    }
    // (if templating == [ ] then { } else { templating.list = templating; });

  mkGridPos = x: y: w: h: {
    inherit
      x
      y
      w
      h
      ;
  };

  mkLokiDataLink =
    {
      title ? "View logs in Loki",
      host ? "\${__field.labels.host}",
      unit ? "\${__field.labels.name}",
      queryExtra ? "",
    }:
    let
      query =
        if queryExtra != "" then
          "{host=\\\"${host}\\\",unit=\\\"${unit}\\\"} ${queryExtra}"
        else
          "{host=\\\"${host}\\\",unit=\\\"${unit}\\\"}";
    in
    {
      inherit title;
      url = "/explore?schemaVersion=1&panes={\"a\":{\"datasource\":\"loki\",\"queries\":[{\"datasource\":{\"type\":\"loki\",\"uid\":\"loki\"},\"editorMode\":\"code\",\"expr\":\"${query}\",\"queryType\":\"range\",\"refId\":\"A\"}],\"range\":{\"from\":\"\${__from}\",\"to\":\"\${__to}\"}}}";
      targetBlank = true;
    };

  defaultLokiLinks = [ (mkLokiDataLink { }) ];

  mkHostVariable = hostVarQuery: {
    name = "host";
    label = "Host";
    type = "query";
    datasource = {
      type = "prometheus";
      uid = "prometheus";
    };
    definition = hostVarQuery;
    query = {
      qryType = 1;
      query = hostVarQuery;
      refId = "PrometheusVariableQueryEditor-VariableQuery";
    };
    refresh = 1;
    sort = 1;
    hide = 0;
    includeAll = true;
    multi = false;
    current = {
      selected = true;
      text = "All";
      value = "$__all";
    };
    options = [ ];
    regex = "";
    skipUrlSync = false;
  };

  # 24 divides the stat counts both boards pass (2 and 3). A fixed width of 6
  # left a hole once the combined 4-stat row was split.
  mkStatRow =
    items:
    let
      count = builtins.length items;
      width = 24 / count;
    in
    builtins.genList (
      index:
      panels.mkStat (
        builtins.elemAt items index
        // {
          gridPos = mkGridPos (index * width) 0 width 4;
        }
      )
    ) count;

  mkTopRow =
    {
      y,
      groupLabel,
      items,
    }:
    builtins.genList (
      index:
      panels.mkTimeseries (
        builtins.elemAt items index
        // {
          gridPos = mkGridPos (index * 8) y 8 8;
          legendFormat = "{{host}} {{${groupLabel}}}";
        }
      )
    ) (builtins.length items);
in
panels
// {
  inherit
    defaultLokiLinks
    mkDashboard
    mkGridPos
    mkHostVariable
    mkLokiDataLink
    mkStatRow
    mkTopRow
    ;
}
