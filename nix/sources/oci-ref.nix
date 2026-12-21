src:
let
  registry = builtins.head (builtins.split "/" src.imageName);
  imageName =
    if builtins.match ".*[.:].*" registry != null then src.imageName else "docker.io/${src.imageName}";
in
"${imageName}@${src.imageDigest}"
