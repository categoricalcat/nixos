# Container identity policy: pin range, `pin` helper, and the parser shared by
# declaring modules, the container-identity contract, and the runtime
# security-monitor audit.
{ lib }:
let
  min = 330;
  max = 399;
  toNum = s: if builtins.isString s && builtins.match "[0-9]+" s != null then lib.toInt s else null;
  pin =
    id:
    if builtins.isInt id && id >= min && id <= max then
      id
    else
      throw "container identity ${toString id} is outside ${toString min}-${toString max}";
  parse =
    c:
    let
      parts = lib.splitString ":" c.user;
    in
    if (c.user or null) != null then
      {
        uid = toNum (builtins.head parts);
        gid = if lib.length parts > 1 then toNum (lib.elemAt parts 1) else null;
        rootReason = c.rootReason or null;
      }
    else
      {
        uid = toNum (c.environment.PUID or null);
        gid = toNum (c.environment.PGID or null);
        rootReason = c.rootReason or null;
      };
in
{
  inherit
    min
    max
    pin
    parse
    ;
}
