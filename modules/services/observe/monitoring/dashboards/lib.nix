let
  panels = import ./panels.nix;

  mkDashboard =
    {
      uid,
      title,
      panels ? [ ],
      templating ? [ ],
      refresh ? "10s",
    }:
    {
      inherit
        uid
        title
        panels
        refresh
        ;
      schemaVersion = 39;
      tags = [ ];
      timezone = "browser";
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

  mkCustomVariable = name: label: values: {
    inherit name label;
    type = "custom";
    query = builtins.concatStringsSep "," values;
    includeAll = true;
    multi = true;
    current = {
      selected = true;
      text = [ "All" ];
      value = [ "$__all" ];
    };
    options = [ ];
    hide = 0;
    skipUrlSync = false;
  };

  # The stat count must divide 24. A fixed width of 6 left a hole once the
  # combined 4-stat row was split.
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
    mkCustomVariable
    mkDashboard
    mkGridPos
    mkHostVariable
    mkLokiDataLink
    mkStatRow
    mkTopRow
    ;
}
