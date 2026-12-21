args:
let
  policy = import ../../../modules/hardening;
in
policy.contract (args // { hardening = policy; })
