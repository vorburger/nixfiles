# Internal helper to reduce secret definition boilerplate.
# It automatically derives relative secret paths for NixOS modules and ragenix secretRules from the secret name.
# Either `hosts` (list of hostnames allowed to decrypt at boot, e.g. [ "titan" ]) or `publicKeys` must be specified.
let
  hasPrefix =
    prefix: str:
    builtins.stringLength str >= builtins.stringLength prefix
    && builtins.substring 0 (builtins.stringLength prefix) str == prefix;

  # Hardware admin keys (portable identities and YubiKeys) can administer/rekey any secret.
  isAdminRecipient = name: value: hasPrefix "portable-" name || hasPrefix "age1yubikey1" value;

  # Host SSH keys (`<host>`) and host-bound hardware identities (`<host>-*`, e.g. `ixo-tpm`)
  # are included only when `<host>` is listed in `hosts`.
  isHostRecipient =
    hosts: name: builtins.elem name hosts || builtins.any (h: hasPrefix "${h}-" name) hosts;

  unique = list: builtins.foldl' (acc: x: if builtins.elem x acc then acc else acc ++ [ x ]) [ ] list;

  selectRecipients =
    name: hosts: recipients:
    let
      missingHosts = builtins.filter (h: !(builtins.hasAttr h recipients)) hosts;
      matchingNames = builtins.filter (
        rName: isAdminRecipient rName recipients.${rName} || isHostRecipient hosts rName
      ) (builtins.attrNames recipients);
    in
    if missingHosts != [ ] then
      throw "mkSecret '${name}': unknown host(s) in secrets/recipients.nix: ${builtins.concatStringsSep ", " missingHosts}"
    else
      unique (map (rName: recipients.${rName}) matchingNames);
in
{
  mkSecret =
    {
      name,
      moduleName ? name,
      file ? ../secrets/encrypted/${name}.age,
      mode ? "0400",
      owner ? "root",
      group ? "root",
      hosts ? null,
      publicKeys ? null,
    }:
    if hosts == null && publicKeys == null then
      throw "mkSecret '${name}': must specify 'hosts' (e.g. [ \"titan\" ], or [ ] for admin-only) or 'publicKeys'"
    else
      {
        flake.nixosModules.${moduleName} = {
          age.secrets.${name} = {
            inherit
              file
              mode
              owner
              group
              ;
          };
        };

        flake.secretRules = recipients: {
          "encrypted/${name}.age".publicKeys =
            if publicKeys != null then
              (if builtins.isFunction publicKeys then publicKeys recipients else publicKeys)
            else
              selectRecipients name hosts recipients;
        };
      };
}
