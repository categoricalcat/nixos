# Login accounts and the credentials derived from them. mk-passwd bakes the
# names, the account module consumes the hashes, and the app modules read the
# generated entries, so adding a login is one edit here.
let
  # `passwords/<login>` is a crypt hash mk-passwd prompts for. `hosts = null`
  # consumes it on every host that holds a SOPS identity; a list restricts
  # consumption to those hosts.
  logins = {
    yi = {
      hosts = null;
    };
    workd = {
      hosts = [
        "yifuwuqi"
        "yitaishi"
        "yixiaoqing"
      ];
    };
    root = {
      hosts = [
        "yitaishi"
        "yixiaoqing"
      ];
    };
  };

  # Credentials derived from a login: mk-passwd mints them, the consumer
  # instance named by the attribute presents them. `key` is the entry under
  # `passwords/`; it may repeat across logins, so the pair is never keyed by
  # login alone.
  generated = {
    opencode-yi = {
      login = "yi";
      key = "opencode";
    };
  };

  names = builtins.attrNames logins ++ builtins.attrNames generated;
  # Every target resolves to the `passwords/` entry it writes.
  targets = builtins.listToAttrs (
    map (name: {
      inherit name;
      value = if generated ? ${name} then generated.${name}.key else name;
    }) names
  );
in
{
  inherit
    logins
    generated
    targets
    names
    ;

  # mk-passwd's baked environment, derived once so the script never has to
  # parse the registry's shape.
  generatedTargets = builtins.concatStringsSep " " (builtins.attrNames generated);
  targetArgs = builtins.concatStringsSep " " (map (name: "${name}=${targets.${name}}") names);
  usage = builtins.concatStringsSep "|" names;
}
