{
  services = {
    chrony.enable = true;
    resolved.enable = false;
    openssh.enable = false;
  };
  yi.services.nfsClient.enable = true;
}
