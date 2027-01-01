{
  config,
  lib,
  pkgs,
  ...
}:
let
  dataDir = "/data2/files/silo";
  mediaRoot = "/data/files";
  teliaRoot = "/mnt/telia";
  libraries = [
    "movies"
    "movies4k"
    "tvshows"
    "swemovies"
    "anime"
  ];
  # PCI address of the integrated graphics, not the current (NVIDIA) renderD128.
  intelPci = "0000:00:02.0";
  intelByPath = "/dev/dri/by-path/pci-${intelPci}-render";
  # Podman uses ':' as a --device separator, including in the source field.
  intelRender = "/dev/dri/silo-intel-render";
  containerRender = "/dev/dri/renderD128";
  mediaUid = toString config.users.users.plex.uid;
  mediaGid = toString config.users.groups.plex.gid;
  # Official build-3948, linux/amd64; upstream revision 3d87145415c1829d2ec5f761f5305a36c74d3898.
  image = "ghcr.io/silo-server/silo-server@sha256:7d764e0cfd58f7541495949ff4da070719f81f780274b0fc17095c6a5cfb6e40";
  masterKey = config.sops.secrets.silo-master-key.path;
  oidcSecret = config.sops.secrets.silo-oidc-client-secret.path;
  publicReady = "/run/silo/public-ready";
  clearPublicReady = "${pkgs.coreutils}/bin/rm -f -- ${publicReady}";
  readiness = pkgs.writeShellScript "silo-readiness" (builtins.readFile ./silo-readiness.sh);
in
{
  # NixOS' default render mode may be 0666. Tighten this Intel device only.
  services.udev.extraRules = ''
    SUBSYSTEM=="drm", KERNEL=="renderD*", KERNELS=="${intelPci}", ATTRS{vendor}=="0x8086", GROUP:="render", MODE:="0660", SYMLINK+="dri/silo-intel-render"
  '';

  sops.secrets = {
    silo-master-key = {
      sopsFile = ../secrets/silo.yaml;
      mode = "0400";
      restartUnits = [ "podman-silo.service" ];
    };
    silo-oidc-client-secret = {
      sopsFile = ../secrets/silo.yaml;
      mode = "0400";
      restartUnits = [ "podman-silo.service" ];
    };
  };

  virtualisation.oci-containers = {
    backend = "podman";
    containers.silo = {
      inherit image;
      networks = [ "silo" ];
      ports = [ "127.0.0.1:8185:8080/tcp" ];
      # Only the verified host render device; no card device, entire /dev/dri,
      # NVIDIA/CDI, or optional capabilities. The image maps the render GID.
      devices = [ "${intelRender}:${containerRender}:rw" ];
      volumes = [
        "${dataDir}/config:/config"
        "${dataDir}/transcode:/tmp/silo-transcode"
        "${dataDir}/download-artifacts:/tmp/silo-download-artifacts"
        "${masterKey}:/run/secrets/master-key:ro"
        "${oidcSecret}:/run/secrets/oidc-client-secret:ro"
        "${./silo-oidc.yaml}:/etc/silo-deployment.yaml:ro"
      ]
      ++ map (library: "${mediaRoot}/${library}:/mnt/media/${library}:ro,bind") libraries
      ++ map (library: "${teliaRoot}/${library}:/mnt/media/telia/${library}:ro,bind") libraries;
      environment = {
        TZ = "Europe/Stockholm";
        PUID = mediaUid;
        PGID = mediaGid;
        PORT = "8080";
        ENABLE_REDIS = "true";
        ENABLE_MEILISEARCH = "false";
        ENABLE_NODE_ACCESS = "false";
        FILE__SECRET_KEY = "/run/secrets/master-key";
        FILE__SILO_OIDC_CLIENT_SECRET = "/run/secrets/oidc-client-secret";
        SILO_CONFIG_FILE = "/etc/silo-deployment.yaml";
        SILO_PUBLIC_URL = "https://silo.basn.se";
        SILO_TRUSTED_PROXIES = "10.93.0.1/32,127.0.0.1/32";
        SILO_SIGNUP_ENABLED = "false";
        SILO_JELLYFIN_ENABLED = "false";
        SILO_AUDIOBOOKSHELF_ENABLED = "false";
        SILO_LAN_DISCOVERY = "false";
        SILO_NET_TCP_CONGESTION = "off";
        SILO_NET_TCP_SEND_BUFFER = "off";
        SILO_HW_ACCEL = "qsv";
        SILO_HW_DEVICE = containerRender;
        SILO_TRANSCODE_ENABLED = "true";
        SILO_TRANSCODE_DIR = "/tmp/silo-transcode";
        SILO_DOWNLOAD_ARTIFACT_DIR = "/tmp/silo-download-artifacts";
      };
      extraOptions = [
        "--stop-timeout=120"
        "--ip=10.93.0.9"
      ];
    };
  };

  # The release decision lives outside the application dataset and /run.
  # Activation creates the directory, never the operator's release file.
  systemd.tmpfiles.rules = [ "d /var/lib/silo-ingress 0755 root root -" ];

  systemd.services = {
    silo-network = {
      description = "Private Silo Podman bridge";
      path = [ config.virtualisation.podman.package ];
      serviceConfig.Type = "oneshot";
      script = ''
        podman network create --ignore --driver bridge --opt isolate=true \
          --subnet 10.93.0.0/24 --gateway 10.93.0.1 silo
      '';
    };

    silo-readiness = {
      description = "Silo public ingress readiness";
      after = [ "podman-silo.service" ];
      bindsTo = [ "podman-silo.service" ];
      partOf = [ "podman-silo.service" ];
      path = [
        pkgs.coreutils
        pkgs.curl
        pkgs.jq
      ];
      serviceConfig = {
        ExecStart = "${readiness} http://127.0.0.1:8185 ${publicReady}";
        ExecStopPost = clearPublicReady;
        Restart = "on-failure";
        RestartSec = "5s";
        TimeoutStopSec = "10s";
      };
    };

    podman-silo = {
      requires = [ "silo-network.service" ];
      wants = [ "silo-readiness.service" ];
      # Retry a dependency-blocked Silo start when rclone starts again,
      # without changing the existing rclone unit file.
      wantedBy = [ "rclone.service" ];
      after = [
        "silo-network.service"
        "rclone.service"
      ];
      partOf = [ "rclone.service" ];
      bindsTo = [
        "data-files.mount"
        "data2-files.mount"
        "rclone.service"
      ];
      unitConfig.RequiresMountsFor = [
        mediaRoot
        "/data2/files"
      ];
      path = [
        pkgs.coreutils
        pkgs.util-linux
      ];
      serviceConfig = {
        TimeoutStopSec = lib.mkForce "150s";
        RestartSec = "30s";
      };
      preStop = lib.mkBefore clearPublicReady;
      preStart = ''
        set -eu
        # A previous readiness result must never carry over to another start.
        ${clearPublicReady}

        fail() { echo "Silo startup blocked: $*" >&2; exit 1; }

        pci=/sys/bus/pci/devices/${intelPci}
        node="$(readlink -e '${intelRender}')" || fail "Intel PCI ${intelPci} render node is absent"
        name="''${node##*/}"
        sysDevice="/sys/class/drm/$name"
        [[ "$node" == /dev/dri/renderD* && -c "$node" ]] &&
          [[ "$(readlink -e '${intelByPath}')" == "$node" ]] &&
          [[ "$(cat "$pci/vendor")" == 0x8086 ]] &&
          [[ "$(readlink -e "$sysDevice/device")" == "$(readlink -e "$pci")" ]] &&
          [[ "$(basename "$(readlink -e "$pci/driver")")" == i915 ||
             "$(basename "$(readlink -e "$pci/driver")")" == xe ]] ||
          fail "render node does not belong to an Intel graphics driver on PCI ${intelPci}"
        read -r major minor < <(stat -c '%t %T' "$node")
        [[ "$(cat "$sysDevice/dev")" == "$((16#$major)):$((16#$minor))" ]] &&
          [[ "$(stat -c '%a:%u:%G' "$node")" == "660:0:render" ]] ||
          fail "Intel render node lacks the expected DRM identity or root:render 0660 permissions"

        check_mount() {
          [[ "$(findmnt -rn -M "$1" -o TARGET,SOURCE,FSTYPE)" == "$1 $2 zfs" ]] ||
            fail "$1 is not exactly the expected ZFS mount ($2)"
        }
        check_mount /data2/files data2/files
        check_mount ${mediaRoot} data/files

        for dir in ${toString (map (library: "${mediaRoot}/${library}") libraries)}; do
          [[ -d "$dir" && "$(realpath -e "$dir")" == "$dir" ]] &&
            [[ "$(findmnt -rn -T "$dir" -o TARGET,SOURCE,FSTYPE)" == "${mediaRoot} data/files zfs" ]] &&
            setpriv --reuid=${mediaUid} --regid=${mediaGid} --clear-groups \
              test -r "$dir" -a -x "$dir" ||
            fail "$dir is not a readable library on data/files"
        done

        # Inspect the kernel mount table without traversing the FUSE mount first.
        # Do not filter by source/type: a stacked mount must fail the exact match.
        telia_mount() {
          findmnt -rnC -M '${teliaRoot}' -o TARGET,SOURCE,FSTYPE,FSROOT,ID
        }
        telia="$(telia_mount)" &&
          [[ "$telia" =~ ^${teliaRoot}\ encrypted:/files/\ fuse\.rclone\ /\ [0-9]+$ ]] ||
          fail "${teliaRoot} must be exactly one encrypted:/files/ fuse.rclone mount"

        for dir in ${toString (map (library: "${teliaRoot}/${library}") libraries)}; do
          [[ -d "$dir" && "$(realpath -e "$dir")" == "$dir" ]] &&
            [[ "$(findmnt -rn -T "$dir" -o TARGET,SOURCE,FSTYPE,FSROOT,ID)" == "$telia" ]] &&
            setpriv --reuid=${mediaUid} --regid=${mediaGid} --clear-groups \
              test -r "$dir" -a -x "$dir" ||
            fail "$dir is not a readable library on the expected rclone mount"
        done
        [[ "$(telia_mount)" == "$telia" ]] ||
          fail "${teliaRoot} changed during library validation"

        for file in '${masterKey}' '${oidcSecret}'; do
          [[ -s "$file" && "$(stat -Lc '%a:%u:%g' "$file")" == "400:0:0" ]] ||
            fail "required SOPS credential is missing or not root-only ($file)"
        done

        for dir in '${dataDir}' '${dataDir}/config' '${dataDir}/transcode' '${dataDir}/download-artifacts'; do
          [[ ! -L "$dir" && "$(realpath -m "$dir")" == "$dir" ]] &&
            [[ "$(findmnt -rn -T "$dir" -o TARGET,SOURCE,FSTYPE 2>/dev/null ||
              findmnt -rn -T "$(dirname "$dir")" -o TARGET,SOURCE,FSTYPE)" == "/data2/files data2/files zfs" ]] ||
            fail "$dir is not on data2/files or traverses a symlink"
          if [[ ! -e "$dir" ]]; then
            install -d -m 0700 -- "$dir"
          fi
          [[ -d "$dir" ]] || fail "$dir is not a directory"
        done
        [[ "$(stat -c '%a:%u:%g' '${dataDir}')" == "700:0:0" ]] ||
          fail "${dataDir} must be root:root mode 0700"
      '';
    };
  };
}
