{
  lib,
  pkgs,
  aiUnits,
}:
let
  unitRegex = names: "(${lib.concatStringsSep "|" names})[.]service";
in
(pkgs.formats.yaml { }).generate "ai.yml" {
  groups = [
    {
      name = "ai-stack";
      rules = [
        {
          alert = "AiUnitFailed";
          expr = lib.concatStringsSep " or " (
            lib.mapAttrsToList (
              host: names:
              ''node_systemd_unit_state{host="${host}",name=~"${unitRegex names}",state="failed"} == 1''
            ) aiUnits
          );
          for = "5m";
          labels.severity = "warning";
          annotations.summary = "{{ $labels.name }} failed on {{ $labels.host }}";
        }
        {
          alert = "AiServiceRestartLoop";
          expr = ''increase(systemd_service_restart_total{host="yifuwuqi",name=~"${unitRegex aiUnits.yifuwuqi}"}[15m]) >= 2'';
          labels.severity = "warning";
          annotations.summary = "{{ $labels.name }} is restarting repeatedly on {{ $labels.host }}";
        }
        {
          alert = "LlamaQueueBacklog";
          expr = ''llamacpp:requests_deferred{job="llama-cpp"} > 0'';
          for = "15m";
          labels.severity = "warning";
          annotations.summary = "Requests queued in loaded model {{ $labels.model }} on {{ $labels.host }}";
        }
      ];
    }
  ];
}
