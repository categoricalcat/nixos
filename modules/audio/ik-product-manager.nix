{
  fetchzip,
}:
let
  version = "1.1.16";
in
# IK's CDN publishes no checksum; trust-on-first-use.
fetchzip {
  name = "ik-product-manager-setup-${version}";
  url = "https://g1.ikmultimedia.com/plugins/ProductManager/ik_product_manager_${version}.zip";
  hash = "sha256-DUxn/nK8XFotJTXnL3iaaiCI2u2Oh6xDttFBSlLjbmk=";
  # The CDN answers 403 without IK's site as referer
  curlOptsList = [
    "--referer"
    "https://www.ikmultimedia.com/"
  ];
  passthru = {
    inherit version;
  };
  meta.description = "IK Multimedia Product Manager installer";
}
